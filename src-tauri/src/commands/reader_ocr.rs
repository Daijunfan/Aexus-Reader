use super::{db_work, map_err, AppState, CmdResult};
use aexus_core::db::{DocumentOcrStatus, MIN_EMBEDDED_TEXT_CHARS};
use aexus_core::models::{AexusDocument, CodableRect, DocumentFormat};
use aexus_core::ocr::{
    adaptive_page_ocr_scale, is_fatal_ocr_error, list_supported_ocr_languages,
    prepare_page_image_for_ocr, save_ocr_png_fast, OcrCancelHandle, OcrLanguageOption, OcrOptions,
    OcrRecognitionMode, OcrResult, OcrSession,
};
use aexus_core::pdf_engine::render_pdf_page_rgba_uncached;
use aexus_core::preferences::PreferenceCatalog;
use aexus_core::AexusDatabase;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeSet, HashMap};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::{Emitter, Manager, State};
use tokio::sync::watch;

const OCR_PROGRESS_EVENT: &str = "aexus-ocr-progress";

struct OcrJobEntry {
    cancel: Arc<OcrCancelHandle>,
    done_rx: watch::Receiver<bool>,
}

#[derive(Default)]
struct OcrRegistryState {
    active: HashMap<String, OcrJobEntry>,
    restore_blockers: usize,
}

#[derive(Default)]
pub(crate) struct OcrJobRegistry {
    state: Mutex<OcrRegistryState>,
}

impl OcrJobRegistry {
    pub(crate) fn begin_restore_block(&self) {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        state.restore_blockers = state.restore_blockers.saturating_add(1);
    }

    pub(crate) fn end_restore_block(&self) {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        state.restore_blockers = state.restore_blockers.saturating_sub(1);
    }

    pub(crate) fn start(self: &Arc<Self>, document_id: &str) -> CmdResult<OcrJobGuard> {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if state.restore_blockers > 0 {
            return Err("正在恢复文库，请稍后再启动 OCR".into());
        }
        if state.active.contains_key(document_id) {
            return Err("OCR is already running for this document".into());
        }
        let token = Arc::new(OcrCancelHandle::new());
        let (done_tx, done_rx) = watch::channel(false);
        state.active.insert(
            document_id.to_owned(),
            OcrJobEntry {
                cancel: Arc::clone(&token),
                done_rx,
            },
        );
        Ok(OcrJobGuard {
            registry: Arc::clone(self),
            document_id: document_id.to_owned(),
            token,
            done_tx,
        })
    }

    fn finish(&self, document_id: &str, token: &Arc<OcrCancelHandle>) {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if state
            .active
            .get(document_id)
            .is_some_and(|current| Arc::ptr_eq(&current.cancel, token))
        {
            state.active.remove(document_id);
        }
    }

    pub(crate) fn cancel(&self, document_id: &str) -> bool {
        let handle = {
            let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            state.active.get(document_id).map(|entry| Arc::clone(&entry.cancel))
        };
        if let Some(handle) = handle {
            handle.cancel();
            true
        } else {
            false
        }
    }

    pub(crate) fn request_cancel_all(&self) {
        let handles: Vec<Arc<OcrCancelHandle>> = {
            let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            state.active.values().map(|entry| Arc::clone(&entry.cancel)).collect()
        };
        for handle in handles {
            handle.cancel();
        }
    }

    pub(crate) async fn cancel_all(&self) -> bool {
        self.cancel_all_with_timeout(Duration::from_secs(2)).await
    }

    pub(crate) async fn cancel_all_with_timeout(&self, timeout: Duration) -> bool {
        let mut entries: Vec<(Arc<OcrCancelHandle>, watch::Receiver<bool>)> = {
            let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            state
                .active
                .values()
                .map(|entry| (Arc::clone(&entry.cancel), entry.done_rx.clone()))
                .collect()
        };
        for (handle, _) in &entries {
            handle.cancel();
        }
        let drained = tokio::time::timeout(timeout, async {
            for (_, rx) in &mut entries {
                while !*rx.borrow_and_update() {
                    if rx.changed().await.is_err() {
                        break;
                    }
                }
            }
        })
        .await
        .is_ok();
        if !drained {
            return false;
        }
        self.state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .active
            .is_empty()
    }
}

pub(crate) struct OcrJobGuard {
    registry: Arc<OcrJobRegistry>,
    document_id: String,
    token: Arc<OcrCancelHandle>,
    done_tx: watch::Sender<bool>,
}

impl OcrJobGuard {
    pub(crate) fn token(&self) -> Arc<OcrCancelHandle> {
        Arc::clone(&self.token)
    }
}

impl Drop for OcrJobGuard {
    fn drop(&mut self) {
        self.registry.finish(&self.document_id, &self.token);
        let _ = self.done_tx.send(true);
    }
}

fn default_skip_pages_with_text() -> bool {
    true
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct DocumentOcrBatchOptions {
    pub pages: Option<Vec<i32>>,
    #[serde(default = "default_skip_pages_with_text")]
    pub skip_pages_with_text: bool,
    pub force_reocr: bool,
    pub languages: Option<Vec<String>>,
    pub mode: Option<OcrRecognitionMode>,
    pub join_paragraphs: Option<bool>,
}

impl Default for DocumentOcrBatchOptions {
    fn default() -> Self {
        Self {
            pages: None,
            skip_pages_with_text: true,
            force_reocr: false,
            languages: None,
            mode: None,
            join_paragraphs: None,
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentOcrBatchSummary {
    pub document_id: String,
    pub total_pages: usize,
    pub completed: usize,
    pub indexed: usize,
    pub skipped: usize,
    pub skipped_cached: usize,
    pub skipped_embedded: usize,
    pub empty_pages: usize,
    pub failed: usize,
    pub status: &'static str,
    pub last_error: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct OcrProgressEvent {
    document_id: String,
    current_page: i32,
    total_pages: usize,
    completed: usize,
    indexed: usize,
    skipped: usize,
    skipped_cached: usize,
    skipped_embedded: usize,
    empty_pages: usize,
    failed: usize,
    status: &'static str,
    last_error: Option<String>,
}

fn parse_saved_language_setting(raw: &str) -> Vec<String> {
    raw.split([',', '+'])
        .map(str::trim)
        .filter(|part| !part.is_empty() && !part.eq_ignore_ascii_case("auto"))
        .map(str::to_owned)
        .collect()
}

fn resolve_ocr_options(
    db: &AexusDatabase,
    languages: Option<Vec<String>>,
    mode: Option<OcrRecognitionMode>,
    join_paragraphs: Option<bool>,
) -> OcrOptions {
    let resolved_languages = languages.unwrap_or_else(|| {
        PreferenceCatalog::get(db, "reader.ocr-languages")
            .ok()
            .flatten()
            .map(|v| parse_saved_language_setting(&v))
            .unwrap_or_default()
    });
    let resolved_mode = mode.unwrap_or_else(|| {
        PreferenceCatalog::get(db, "reader.ocr-mode")
            .ok()
            .flatten()
            .map(|v| OcrRecognitionMode::from_pref(&v))
            .unwrap_or_default()
    });
    let resolved_join = join_paragraphs.unwrap_or_else(|| {
        PreferenceCatalog::get(db, "reader.ocr-merge-lines")
            .ok()
            .flatten()
            .map(|v| !matches!(v.trim().to_ascii_lowercase().as_str(), "false" | "0" | "no" | "off"))
            .unwrap_or(true)
    });
    OcrOptions {
        languages: resolved_languages,
        mode: resolved_mode,
        join_paragraphs: resolved_join,
    }
}

fn batch_ocr_status(cancelled: bool, indexed: usize, failed: usize) -> &'static str {
    if cancelled {
        "cancelled"
    } else if failed > 0 && indexed == 0 {
        "failed"
    } else {
        "completed"
    }
}

fn render_pdf_page_to_ocr_png(pdf_path: &Path, page_index: i32, out_png: &Path) -> Result<(), String> {
    let rgba = render_pdf_page_rgba_uncached(
        pdf_path,
        page_index,
        adaptive_page_ocr_scale(),
        true,
    )
    .map_err(map_err)?;
    let prepared = prepare_page_image_for_ocr(image::DynamicImage::ImageRgba8(rgba));
    save_ocr_png_fast(&prepared, out_png).map_err(map_err)?;
    Ok(())
}

fn document(db: &AexusDatabase, id: &str) -> CmdResult<AexusDocument> {
    db.get_document(id)
        .map_err(map_err)?
        .ok_or_else(|| "document not found".to_owned())
}

// The source can be replaced outside the library without a database change.
fn ocr_source_stamp(
    path: &Path,
) -> std::io::Result<(u64, std::time::SystemTime, Option<std::time::SystemTime>)> {
    let metadata = std::fs::metadata(path)?;
    Ok((metadata.len(), metadata.modified()?, metadata.created().ok()))
}

#[tauri::command]
pub async fn list_ocr_languages() -> CmdResult<Vec<OcrLanguageOption>> {
    tauri::async_runtime::spawn_blocking(list_supported_ocr_languages)
        .await
        .map_err(|e| format!("failed to list OCR languages: {e}"))
}

#[tauri::command]
pub async fn get_document_ocr_status(
    state: State<'_, AppState>,
    document_id: String,
) -> CmdResult<DocumentOcrStatus> {
    db_work(state, move |db| db.get_document_ocr_status(&document_id).map_err(map_err)).await
}

#[tauri::command]
pub async fn cancel_document_ocr(
    jobs: State<'_, Arc<OcrJobRegistry>>,
    document_id: String,
) -> CmdResult<bool> {
    Ok(jobs.cancel(&document_id))
}

#[tauri::command]
pub async fn start_document_ocr<R: tauri::Runtime>(
    window: tauri::WebviewWindow<R>,
    state: State<'_, AppState>,
    jobs: State<'_, Arc<OcrJobRegistry>>,
    document_id: String,
    options: Option<DocumentOcrBatchOptions>,
) -> CmdResult<DocumentOcrBatchSummary> {
    let options = options.unwrap_or_default();
    let db = Arc::clone(&state.db);
    let registry = Arc::clone(&jobs);
    let job_guard = registry.start(&document_id)?;
    let token = job_guard.token();
    tauri::async_runtime::spawn_blocking(move || {
        let _guard = job_guard;
        let doc = document(&db, &document_id)?;
        if doc.is_trashed
            || doc.virtual_pdf.is_some()
            || !matches!(doc.format, DocumentFormat::Pdf | DocumentFormat::Image)
        {
            return Err("OCR requires an available PDF or image document".into());
        }
        let path = Path::new(&doc.file_path);
        let target_pages: Vec<i32> = if let Some(requested) = options.pages {
            let mut set = BTreeSet::new();
            for p in requested {
                if (0..doc.page_count).contains(&p) {
                    set.insert(p);
                }
            }
            set.into_iter().collect()
        } else {
            (0..doc.page_count).collect()
        };
        let total_pages = target_pages.len();
        let ocr_options = resolve_ocr_options(
            &db,
            options.languages,
            options.mode,
            options.join_paragraphs,
        );
        let mut session =
            OcrSession::with_cancel_handle(ocr_options, (*token).clone()).map_err(map_err)?;
        let temp_dir = tempfile::tempdir().map_err(map_err)?;
        let temp_png = temp_dir.path().join("page.png");

        let mut completed = 0usize;
        let mut indexed = 0usize;
        let mut skipped = 0usize;
        let mut skipped_cached = 0usize;
        let mut skipped_embedded = 0usize;
        let mut empty_pages = 0usize;
        let mut failed = 0usize;
        let mut last_error: Option<String> = None;
        let mut cancelled = false;
        let mut last_page = 0i32;

        for page_index in target_pages {
            if token.is_cancelled() {
                cancelled = true;
                break;
            }
            last_page = page_index;
            let _ = window.emit(
                OCR_PROGRESS_EVENT,
                OcrProgressEvent {
                    document_id: doc.id.clone(),
                    current_page: page_index,
                    total_pages,
                    completed,
                    indexed,
                    skipped,
                    skipped_cached,
                    skipped_embedded,
                    empty_pages,
                    failed,
                    status: "running",
                    last_error: last_error.clone(),
                },
            );

            let (raw, previous) = match db.get_document_page_text(&doc.id, page_index) {
                Ok(pair) => pair,
                Err(err) => {
                    failed += 1;
                    completed += 1;
                    last_error = Some(map_err(err));
                    continue;
                }
            };
            let has_cached_ocr = !previous.trim().is_empty();
            let has_embedded_text =
                raw.chars().filter(|c| !c.is_whitespace()).count() >= MIN_EMBEDDED_TEXT_CHARS;
            if !options.force_reocr && has_cached_ocr {
                skipped_cached += 1;
                skipped += 1;
                completed += 1;
                continue;
            }
            if options.skip_pages_with_text && has_embedded_text && !options.force_reocr {
                skipped_embedded += 1;
                skipped += 1;
                completed += 1;
                continue;
            }

            let before = match ocr_source_stamp(path) {
                Ok(stamp) => stamp,
                Err(err) => {
                    failed += 1;
                    completed += 1;
                    last_error = Some(map_err(err));
                    continue;
                }
            };
            let recognize_res = if doc.format == DocumentFormat::Pdf {
                match render_pdf_page_to_ocr_png(path, page_index, &temp_png) {
                    Ok(()) => session.recognize(&temp_png).map_err(map_err),
                    Err(err) => Err(err),
                }
            } else {
                session.recognize(path).map_err(map_err)
            };

            if token.is_cancelled() {
                cancelled = true;
                break;
            }

            match recognize_res {
                Ok(result) => {
                    if result.text.trim().is_empty() {
                        empty_pages += 1;
                    } else if ocr_source_stamp(path).map_err(map_err).ok() != Some(before) {
                        failed += 1;
                        last_error = Some("Document file changed during OCR".into());
                    } else if let Err(err) = db.save_imported_page_ocr_if_current(
                        &doc,
                        page_index,
                        &raw,
                        &previous,
                        &raw,
                        &result.text,
                    ) {
                        failed += 1;
                        last_error = Some(map_err(err));
                    } else {
                        indexed += 1;
                    }
                }
                Err(err) => {
                    failed += 1;
                    completed += 1;
                    let fatal = is_fatal_ocr_error(&err);
                    last_error = Some(err);
                    if fatal {
                        break;
                    }
                    continue;
                }
            }
            completed += 1;
        }

        let status = batch_ocr_status(cancelled, indexed, failed);
        let _ = window.emit(
            OCR_PROGRESS_EVENT,
            OcrProgressEvent {
                document_id: doc.id.clone(),
                current_page: last_page,
                total_pages,
                completed,
                indexed,
                skipped,
                skipped_cached,
                skipped_embedded,
                empty_pages,
                failed,
                status,
                last_error: last_error.clone(),
            },
        );
        Ok(DocumentOcrBatchSummary {
            document_id: doc.id,
            total_pages,
            completed,
            indexed,
            skipped,
            skipped_cached,
            skipped_embedded,
            empty_pages,
            failed,
            status,
            last_error,
        })
    })
    .await
    .map_err(|e| format!("OCR batch task failed: {e}"))?
}

#[tauri::command]
pub async fn index_ocr_page<R: tauri::Runtime>(
    app: tauri::AppHandle<R>,
    document_id: String,
    page_index: i32,
    languages: Option<Vec<String>>,
    mode: Option<OcrRecognitionMode>,
    join_paragraphs: Option<bool>,
    force_reocr: Option<bool>,
) -> CmdResult<()> {
    let db = Arc::clone(&app.state::<AppState>().db);
    let registry = Arc::clone(app.state::<Arc<OcrJobRegistry>>().inner());
    let job_guard = registry.start(&document_id)?;
    let token = job_guard.token();
    tauri::async_runtime::spawn_blocking(move || {
        let _guard = job_guard;
        let doc = document(&db, &document_id)?;
        if doc.is_trashed
            || doc.virtual_pdf.is_some()
            || !(0..doc.page_count).contains(&page_index)
            || !matches!(doc.format, DocumentFormat::Pdf | DocumentFormat::Image)
        {
            return Err("OCR requires an available PDF or image page".into());
        }
        let path = Path::new(&doc.file_path);
        let before = ocr_source_stamp(path).map_err(map_err)?;
        let (raw, previous) = db
            .get_document_page_text(&doc.id, page_index)
            .map_err(map_err)?;
        if force_reocr == Some(false) && !previous.trim().is_empty() {
            return Ok(());
        }
        let ocr_options = resolve_ocr_options(&db, languages, mode, join_paragraphs);
        let mut session =
            OcrSession::with_cancel_handle(ocr_options, (*token).clone()).map_err(map_err)?;
        if token.is_cancelled() {
            return Err("OCR cancelled".into());
        }
        // No DB reservation is held while the native recognizer works. The
        // original PDF text and previously indexed OCR are checked on commit.
        let result = if doc.format == DocumentFormat::Pdf {
            let dir = tempfile::tempdir().map_err(map_err)?;
            let page = dir.path().join("page.png");
            render_pdf_page_to_ocr_png(path, page_index, &page)?;
            session.recognize(&page)
        } else {
            session.recognize(path)
        }
        .map_err(map_err)?;
        if token.is_cancelled() {
            return Err("OCR cancelled".into());
        }
        if result.text.trim().is_empty() {
            return Err("OCR returned no text".into());
        }
        if ocr_source_stamp(path).map_err(map_err)? != before {
            return Err("Document file changed during OCR".into());
        }
        db.save_imported_page_ocr_if_current(&doc, page_index, &raw, &previous, &raw, &result.text)
            .map_err(map_err)
    })
    .await
    .map_err(map_err)?
}

#[tauri::command]
pub async fn run_ocr_on_region(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
    rect: CodableRect,
    languages: Option<Vec<String>>,
    mode: Option<OcrRecognitionMode>,
    join_paragraphs: Option<bool>,
) -> CmdResult<OcrResult> {
    db_work(state, move |db| {
        let ocr_options = resolve_ocr_options(db, languages, mode, join_paragraphs);
        aexus_core::reader::run_ocr_on_region_with_options(
            db,
            &document_id,
            page_index,
            rect,
            &ocr_options,
        )
        .map_err(map_err)
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolve_ocr_options_splits_comma_and_plus_language_settings() {
        let db = AexusDatabase::open_in_memory().unwrap();
        PreferenceCatalog::set(&db, "reader.ocr-languages", "zh-Hans,en").unwrap();
        let resolved = resolve_ocr_options(&db, None, None, None);
        assert_eq!(resolved.languages, vec!["zh-Hans", "en"]);
        assert_eq!(
            aexus_core::ocr::normalize_language_tags(&resolved.languages).unwrap(),
            vec!["zh-Hans", "en"]
        );

        PreferenceCatalog::set(&db, "reader.ocr-languages", "zh-Hant+en, auto , ja").unwrap();
        let compound = resolve_ocr_options(&db, None, None, None);
        assert_eq!(compound.languages, vec!["zh-Hant", "en", "ja"]);
        assert_eq!(
            aexus_core::ocr::normalize_language_tags(&compound.languages).unwrap(),
            vec!["zh-Hant", "en", "ja"]
        );
    }

    #[test]
    fn batch_ocr_status_reports_failed_when_zero_indexed_even_with_skipped_pages() {
        assert_eq!(batch_ocr_status(false, 0, 3), "failed");
        assert_eq!(batch_ocr_status(false, 2, 1), "completed");
        assert_eq!(batch_ocr_status(false, 0, 0), "completed");
        assert_eq!(batch_ocr_status(true, 0, 3), "cancelled");
    }

    #[test]
    fn ocr_job_registry_prevents_concurrent_runs_and_cancels_active_job() {
        let registry = Arc::new(OcrJobRegistry::default());
        let guard = registry.start("doc-1").unwrap();
        let handle = guard.token();
        assert!(registry.start("doc-1").is_err());
        assert!(registry.cancel("doc-1"));
        assert!(handle.is_cancelled());
        drop(guard);
        assert!(!registry.cancel("doc-1"));
        assert!(registry.start("doc-1").is_ok());
    }

    #[tokio::test]
    async fn ocr_job_registry_enforces_restore_barrier_and_reports_cancel_timeout() {
        let registry = Arc::new(OcrJobRegistry::default());
        let guard = registry.start("doc-busy").unwrap();
        let handle = guard.token();

        registry.begin_restore_block();
        assert!(registry.start("doc-other").is_err());
        assert!(
            !registry
                .cancel_all_with_timeout(Duration::from_millis(40))
                .await,
            "running OCR job that has not dropped must report timeout"
        );
        assert!(handle.is_cancelled());

        let wait_reg = Arc::clone(&registry);
        let waiter = tokio::spawn(async move {
            wait_reg
                .cancel_all_with_timeout(Duration::from_secs(1))
                .await
        });
        tokio::time::sleep(Duration::from_millis(20)).await;
        drop(guard);
        assert!(waiter.await.unwrap());

        registry.end_restore_block();
        assert!(registry.start("doc-other").is_ok());
    }
}
