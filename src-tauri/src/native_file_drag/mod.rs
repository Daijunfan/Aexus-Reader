#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "windows")]
mod windows;

use crate::presentation::HostWindowMode;
use crate::AppState;
use aexus_core::models::DocumentFormat;
use aexus_core::AexusDatabase;
use anyhow::{bail, Context, Result};
use serde::Serialize;
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};
use tauri::{Emitter, Runtime, State, WebviewWindow};
use uuid::Uuid;

const DRAG_STAGE_ROOT: &str = "aexus-reader-drag";
const STALE_STAGE_AGE: Duration = Duration::from_secs(2 * 60 * 60);
const ACTIVE_STAGE_PROTECTION: Duration = Duration::from_secs(10 * 60);
const MAX_STAGE_SESSIONS: usize = 32;
const MAX_STAGE_TOTAL_BYTES: u64 = 512 * 1024 * 1024;
const MAX_STEM_CHARS: usize = 110;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeDragOutcome {
    pub started: bool,
    pub staged_paths: Vec<String>,
    pub stage_root: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeDragEndPayload {
    pub operation: String,
}

fn default_extension(format: DocumentFormat) -> &'static str {
    match format {
        DocumentFormat::Pdf => "pdf",
        DocumentFormat::Epub => "epub",
        DocumentFormat::Markdown => "md",
        DocumentFormat::Image => "png",
        DocumentFormat::Media => "mp4",
    }
}

pub(crate) fn sanitize_drag_filename(title: &str, ext: &str) -> String {
    let clean_ext: String = ext
        .trim_start_matches('.')
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .collect::<String>()
        .to_ascii_lowercase();
    let suffix = if clean_ext.is_empty() {
        String::new()
    } else {
        format!(".{clean_ext}")
    };

    let mut base = title.trim().to_owned();
    if !suffix.is_empty() && base.to_ascii_lowercase().ends_with(&suffix) {
        let keep = base.len().saturating_sub(suffix.len());
        base.truncate(keep);
    }

    let sanitized: String = base
        .chars()
        .map(|c| {
            if matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') || c.is_control() {
                '_'
            } else {
                c
            }
        })
        .collect();
    let trimmed = sanitized.trim().trim_matches('.');
    let stem: String = if trimmed.is_empty() {
        "document".into()
    } else {
        trimmed.chars().take(MAX_STEM_CHARS).collect::<String>().trim_end().to_owned()
    };
    let stem = if stem.is_empty() { "document".into() } else { stem };
    format!("{stem}{suffix}")
}

fn drag_stage_root() -> PathBuf {
    std::env::temp_dir().join(DRAG_STAGE_ROOT)
}

fn stage_drag_file(source: &Path, dest: &Path) -> std::io::Result<()> {
    #[cfg(target_os = "macos")]
    {
        use std::ffi::{c_char, c_int, CString};
        use std::os::unix::ffi::OsStrExt;
        extern "C" {
            fn clonefile(src: *const c_char, dst: *const c_char, flags: u32) -> c_int;
        }
        if let (Ok(src_c), Ok(dst_c)) = (
            CString::new(source.as_os_str().as_bytes()),
            CString::new(dest.as_os_str().as_bytes()),
        ) {
            // APFS copy-on-write clone is O(1) and keeps the library copy isolated if a drop target edits in place.
            if unsafe { clonefile(src_c.as_ptr(), dst_c.as_ptr(), 0) } == 0 {
                return Ok(());
            }
        }
    }
    std::fs::copy(source, dest).map(|_| ())
}

fn is_direct_child_of_stage_root(session_dir: &Path, root: &Path) -> bool {
    let Some(parent) = session_dir.parent() else {
        return false;
    };
    if parent == root {
        return true;
    }
    let canonical_root = aexus_core::portable_path::canonicalize_portable(root);
    let canonical_parent = aexus_core::portable_path::canonicalize_portable(parent);
    matches!((canonical_root, canonical_parent), (Ok(r), Ok(p)) if r == p)
}

fn remove_stage_session_dir(session_dir: &Path, root: &Path) -> bool {
    if !is_direct_child_of_stage_root(session_dir, root) {
        return false;
    }
    std::fs::remove_dir_all(session_dir).is_ok()
}

fn dir_size_bytes(dir: &Path) -> u64 {
    let mut total = 0u64;
    let Ok(entries) = std::fs::read_dir(dir) else {
        return 0;
    };
    for entry in entries.flatten() {
        let Ok(meta) = entry.metadata() else {
            continue;
        };
        if meta.is_file() {
            total = total.saturating_add(meta.len());
        } else if meta.is_dir() {
            total = total.saturating_add(dir_size_bytes(&entry.path()));
        }
    }
    total
}

pub(crate) fn cleanup_stale_drag_stages_default() {
    cleanup_stale_drag_stages(&drag_stage_root());
}

fn cleanup_stale_drag_stages(root: &Path) {
    cleanup_stale_drag_stages_with_limits(
        root,
        STALE_STAGE_AGE,
        MAX_STAGE_SESSIONS,
        MAX_STAGE_TOTAL_BYTES,
        ACTIVE_STAGE_PROTECTION,
    );
}

fn cleanup_stale_drag_stages_with_limits(
    root: &Path,
    max_age: Duration,
    max_sessions: usize,
    max_total_bytes: u64,
    hot_protection: Duration,
) {
    let Ok(entries) = std::fs::read_dir(root) else {
        return;
    };
    let now = SystemTime::now();
    let mut retained: Vec<(PathBuf, SystemTime, u64)> = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        let modified = entry
            .metadata()
            .and_then(|m| m.modified())
            .unwrap_or(SystemTime::UNIX_EPOCH);
        let stale = now
            .duration_since(modified)
            .ok()
            .is_some_and(|age| age > max_age);
        if stale {
            let _ = std::fs::remove_dir_all(&path);
        } else {
            let bytes = dir_size_bytes(&path);
            retained.push((path, modified, bytes));
        }
    }
    retained.sort_by_key(|(_, modified, _)| *modified);
    let mut total_bytes: u64 = retained.iter().map(|(_, _, b)| *b).sum();
    let mut count = retained.len();
    for (path, modified, bytes) in retained {
        if count <= max_sessions && total_bytes <= max_total_bytes {
            break;
        }
        if !hot_protection.is_zero()
            && now
                .duration_since(modified)
                .map_or(true, |age| age < hot_protection)
        {
            continue;
        }
        if std::fs::remove_dir_all(&path).is_ok() {
            count = count.saturating_sub(1);
            total_bytes = total_bytes.saturating_sub(bytes);
        }
    }
}

fn unique_filename(dir: &Path, desired: &str, used: &mut HashSet<String>) -> PathBuf {
    let lower = desired.to_ascii_lowercase();
    if used.insert(lower) {
        return dir.join(desired);
    }
    let path = Path::new(desired);
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("document");
    let ext = path.extension().and_then(|s| s.to_str()).unwrap_or("");
    for index in 2..=9999 {
        let candidate = if ext.is_empty() {
            format!("{stem} ({index})")
        } else {
            format!("{stem} ({index}).{ext}")
        };
        if used.insert(candidate.to_ascii_lowercase()) {
            return dir.join(candidate);
        }
    }
    dir.join(format!("{}_{desired}", Uuid::new_v4().simple()))
}

struct StageDirGuard {
    dir: PathBuf,
    committed: bool,
}

impl StageDirGuard {
    fn new(dir: PathBuf) -> Self {
        Self {
            dir,
            committed: false,
        }
    }

    fn commit(mut self) {
        self.committed = true;
    }
}

impl Drop for StageDirGuard {
    fn drop(&mut self) {
        if !self.committed {
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }
}

pub(crate) fn prepare_drag_files(
    db: &AexusDatabase,
    document_ids: &[String],
    root: &Path,
) -> Result<Vec<PathBuf>> {
    prepare_drag_files_with(db, document_ids, root, stage_drag_file)
}

fn prepare_drag_files_with(
    db: &AexusDatabase,
    document_ids: &[String],
    root: &Path,
    mut stager: impl FnMut(&Path, &Path) -> std::io::Result<()>,
) -> Result<Vec<PathBuf>> {
    if document_ids.is_empty() {
        bail!("未选择可拖出的文档");
    }
    cleanup_stale_drag_stages(root);
    let short_id = &Uuid::new_v4().simple().to_string()[..12];
    let session_dir = root.join(short_id);
    std::fs::create_dir_all(&session_dir).context("无法创建拖出临时目录")?;
    let stage_guard = StageDirGuard::new(session_dir.clone());

    let mut seen_ids = HashSet::new();
    let mut used_names = HashSet::new();
    let mut staged = Vec::new();
    for raw_id in document_ids {
        let id = raw_id.trim();
        if id.is_empty() || !seen_ids.insert(id.to_owned()) {
            continue;
        }
        let Some(doc) = db.get_document(id)? else {
            continue;
        };
        let source = PathBuf::from(&doc.file_path);
        if !source.is_file() {
            continue;
        }
        let ext = source
            .extension()
            .and_then(|s| s.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| default_extension(doc.format));
        let clean_name = sanitize_drag_filename(&doc.title, ext);
        let dest = unique_filename(&session_dir, &clean_name, &mut used_names);
        stager(&source, &dest)
            .with_context(|| format!("无法准备拖出文件：{}", doc.title))?;
        let canonical = aexus_core::portable_path::canonicalize_portable(&dest).unwrap_or(dest);
        staged.push(canonical);
    }

    if staged.is_empty() {
        bail!("所选文档的原文件不存在或不可读");
    }
    stage_guard.commit();
    Ok(staged)
}

#[tauri::command]
pub async fn start_native_file_drag<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    mode: State<'_, HostWindowMode>,
    document_ids: Vec<String>,
) -> Result<NativeDragOutcome, String> {
    let db = state.db.clone();
    let stage_root = drag_stage_root();
    let stage_root_for_work = stage_root.clone();
    let staged_paths = tokio::task::spawn_blocking(move || {
        prepare_drag_files(&db, &document_ids, &stage_root_for_work)
    })
    .await
    .map_err(|e| format!("准备拖出任务失败: {e}"))?
    .map_err(|e| format!("{e:#}"))?;

    let stage_root_str = aexus_core::portable_path::canonicalize_portable(&stage_root)
        .unwrap_or_else(|_| stage_root.clone())
        .to_string_lossy()
        .into_owned();
    let staged_strings: Vec<String> = staged_paths
        .iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect();

    let session_dir = staged_paths
        .first()
        .and_then(|p| p.parent())
        .map(Path::to_path_buf);

    if mode.headless {
        let _ = window.emit(
            "aexus://native-drag-end",
            NativeDragEndPayload {
                operation: "headless".into(),
            },
        );
        return Ok(NativeDragOutcome {
            started: true,
            staged_paths: staged_strings,
            stage_root: stage_root_str,
        });
    }

    #[cfg(target_os = "macos")]
    {
        match macos::start_drag(&window, &staged_paths) {
            Ok(true) => Ok(NativeDragOutcome {
                started: true,
                staged_paths: staged_strings,
                stage_root: stage_root_str,
            }),
            Ok(false) => {
                if let Some(dir) = session_dir {
                    let _ = remove_stage_session_dir(&dir, &stage_root);
                }
                let _ = window.emit(
                    "aexus://native-drag-end",
                    NativeDragEndPayload {
                        operation: "cancelled".into(),
                    },
                );
                Ok(NativeDragOutcome {
                    started: false,
                    staged_paths: Vec::new(),
                    stage_root: stage_root_str,
                })
            }
            Err(err) => {
                if let Some(dir) = session_dir {
                    let _ = remove_stage_session_dir(&dir, &stage_root);
                }
                Err(format!("{err:#}"))
            }
        }
    }

    #[cfg(target_os = "windows")]
    {
        if let Err(err) = windows::start_drag(&window, &staged_paths) {
            if let Some(dir) = session_dir {
                let _ = remove_stage_session_dir(&dir, &stage_root);
            }
            return Err(format!("{err:#}"));
        }
        Ok(NativeDragOutcome {
            started: true,
            staged_paths: staged_strings,
            stage_root: stage_root_str,
        })
    }

    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        if let Some(dir) = session_dir {
            let _ = remove_stage_session_dir(&dir, &stage_root);
        }
        let _ = (window, staged_paths);
        Err("当前平台暂不支持系统级文件拖出".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use aexus_core::models::AexusDocument;

    #[test]
    fn sanitize_drag_filename_preserves_clean_title_and_extension() {
        assert_eq!(
            sanitize_drag_filename("01_主动精读与认知重构指南", "pdf"),
            "01_主动精读与认知重构指南.pdf"
        );
        assert_eq!(
            sanitize_drag_filename("Paper: A/B*Test?.PDF", "pdf"),
            "Paper_ A_B_Test_.pdf"
        );
        assert_eq!(sanitize_drag_filename("...", "epub"), "document.epub");
    }

    #[test]
    fn prepare_drag_files_copies_with_deduped_readable_names() {
        let temp = tempfile::tempdir().unwrap();
        let db = AexusDatabase::open(temp.path().join("reader.sqlite")).unwrap();
        let src1 = temp.path().join("uuid-1111.pdf");
        let src2 = temp.path().join("uuid-2222.pdf");
        std::fs::write(&src1, b"%PDF-1.4\none").unwrap();
        std::fs::write(&src2, b"%PDF-1.4\ntwo").unwrap();

        let mut doc1 = AexusDocument::new(
            "认知重构指南",
            src1.to_string_lossy(),
            DocumentFormat::Pdf,
            1,
            12,
        );
        doc1.id = "doc-1".into();
        let mut doc2 = AexusDocument::new(
            "认知重构指南",
            src2.to_string_lossy(),
            DocumentFormat::Pdf,
            1,
            12,
        );
        doc2.id = "doc-2".into();
        db.upsert_document(&doc1).unwrap();
        db.upsert_document(&doc2).unwrap();

        let stage_root = temp.path().join("drag-stage");
        let staged = prepare_drag_files(&db, &["doc-1".into(), "doc-2".into()], &stage_root).unwrap();
        assert_eq!(staged.len(), 2);
        let names: Vec<String> = staged
            .iter()
            .map(|p| p.file_name().unwrap().to_string_lossy().into_owned())
            .collect();
        assert_eq!(names, vec!["认知重构指南.pdf", "认知重构指南 (2).pdf"]);
        assert_eq!(std::fs::read(&staged[0]).unwrap(), b"%PDF-1.4\none");
        assert_eq!(std::fs::read(&staged[1]).unwrap(), b"%PDF-1.4\ntwo");

        let session_dir = staged[0].parent().unwrap();
        assert!(remove_stage_session_dir(session_dir, &stage_root));
        assert!(!session_dir.exists());
        let unrelated = temp.path().join("keep-me");
        std::fs::create_dir_all(&unrelated).unwrap();
        assert!(!remove_stage_session_dir(&unrelated, &stage_root));
        assert!(unrelated.exists());
    }

    #[test]
    fn prepare_drag_files_cleans_up_stage_dir_immediately_on_mid_batch_failure() {
        let temp = tempfile::tempdir().unwrap();
        let db = AexusDatabase::open(temp.path().join("reader.sqlite")).unwrap();
        let src1 = temp.path().join("a.pdf");
        let src2 = temp.path().join("b.pdf");
        std::fs::write(&src1, b"%PDF-1.4\na").unwrap();
        std::fs::write(&src2, b"%PDF-1.4\nb").unwrap();

        let mut doc1 = AexusDocument::new("Doc A", src1.to_string_lossy(), DocumentFormat::Pdf, 1, 10);
        doc1.id = "doc-a".into();
        let mut doc2 = AexusDocument::new("Doc B", src2.to_string_lossy(), DocumentFormat::Pdf, 1, 10);
        doc2.id = "doc-b".into();
        db.upsert_document(&doc1).unwrap();
        db.upsert_document(&doc2).unwrap();

        let stage_root = temp.path().join("drag-stage-fail");
        let mut calls = 0usize;
        let err = prepare_drag_files_with(
            &db,
            &["doc-a".into(), "doc-b".into()],
            &stage_root,
            |src, dst| {
                calls += 1;
                if calls == 1 {
                    stage_drag_file(src, dst)
                } else {
                    Err(std::io::Error::new(std::io::ErrorKind::PermissionDenied, "injected copy failure"))
                }
            },
        )
        .unwrap_err();
        assert!(format!("{err:#}").contains("Doc B"));
        let remaining: Vec<_> = std::fs::read_dir(&stage_root)
            .unwrap()
            .flatten()
            .collect();
        assert!(
            remaining.is_empty(),
            "partial stage_dir must be removed immediately on mid-batch error"
        );
    }

    #[test]
    fn cleanup_stale_drag_stages_enforces_session_and_byte_caps() {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().join("stages");
        for i in 0..4 {
            let dir = root.join(format!("s{i}"));
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(dir.join("file.bin"), vec![0u8; 64]).unwrap();
            std::thread::sleep(Duration::from_millis(15));
        }
        cleanup_stale_drag_stages_with_limits(&root, Duration::from_secs(7200), 2, 128, Duration::ZERO);
        let mut names: Vec<String> = std::fs::read_dir(&root)
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        assert_eq!(names.len(), 2);
        assert_eq!(names, vec!["s2", "s3"]);
    }

    #[test]
    fn cleanup_stale_drag_stages_protects_hot_sessions_over_byte_cap() {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().join("hot-stages");
        let dir = root.join("recent-big");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("huge.bin"), vec![0u8; 256]).unwrap();
        cleanup_stale_drag_stages_with_limits(
            &root,
            Duration::from_secs(7200),
            32,
            64,
            ACTIVE_STAGE_PROTECTION,
        );
        assert!(dir.exists(), "fresh staged drag session within 10-minute hot window must survive byte cap");
    }
}
