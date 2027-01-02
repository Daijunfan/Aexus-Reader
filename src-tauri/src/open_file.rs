use crate::AppState;
use aexus_core::exporters::{
    import_notebook_package, import_xmind_as_study, ImportedNotebookPackage,
};
use aexus_core::import::import_local_document;
use aexus_core::models::{AexusDocument, StudySet};
use aexus_core::portable_path::{
    canonicalize_portable, file_names_equivalent, paths_equivalent, strip_windows_verbatim,
};
use aexus_core::AexusDatabase;
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, Manager, Runtime, State};

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "kind", content = "item", rename_all = "camelCase")]
pub enum ExternalOpenResult {
    Document(Box<AexusDocument>),
    Study(Box<StudySet>),
}

#[derive(Default)]
pub struct OpenFileQueue {
    paths: Mutex<Vec<PathBuf>>,
}

impl OpenFileQueue {
    pub fn push_paths(&self, incoming: Vec<PathBuf>) -> bool {
        let valid: Vec<PathBuf> = incoming
            .into_iter()
            .filter(|p| is_supported_open_file(p) && is_openable_path(p))
            .map(|p| canonicalize_portable(&p).unwrap_or_else(|_| strip_windows_verbatim(&p)))
            .collect();
        if valid.is_empty() {
            return false;
        }
        let mut guard = self.paths.lock().unwrap_or_else(|e| e.into_inner());
        for path in valid {
            if !guard.iter().any(|existing| paths_equivalent(existing, &path)) {
                guard.push(path);
            }
        }
        true
    }

    pub fn drain_strings(&self) -> Vec<String> {
        let mut guard = self.paths.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .drain(..)
            .filter_map(|p| match p.into_os_string().into_string() {
                Ok(s) => Some(s),
                Err(os) => {
                    eprintln!(
                        "[open-file] skipped non-UTF-8 external path: {}",
                        os.to_string_lossy()
                    );
                    None
                }
            })
            .collect()
    }
}

fn is_directory_package_extension(ext: &str) -> bool {
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "marginpkg" | "opkg" | "rtfd" | "pages" | "key" | "numbers"
    )
}

fn is_openable_path(path: &Path) -> bool {
    if path.is_file() {
        return true;
    }
    path.is_dir()
        && path
            .extension()
            .and_then(|e| e.to_str())
            .is_some_and(is_directory_package_extension)
}

pub fn is_supported_open_file(path: &Path) -> bool {
    let raw = path.to_string_lossy();
    if raw.contains("aexus-reader-drag") {
        return false;
    }
    let Some(ext) = path.extension().and_then(|e| e.to_str()) else {
        return false;
    };
    is_directory_package_extension(ext)
        || matches!(
            ext.to_ascii_lowercase().as_str(),
            "pdf"
                | "epub"
                | "md"
                | "markdown"
                | "txt"
                | "docx"
                | "pptx"
                | "xmind"
                | "png"
                | "jpg"
                | "jpeg"
                | "webp"
                | "mp3"
                | "mp4"
                | "m4a"
                | "wav"
                | "mov"
                | "webm"
        )
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "ios", target_os = "android"))]
pub fn focus_main_window<R: Runtime>(app: &AppHandle<R>) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "ios", target_os = "android"))]
pub fn enqueue_and_emit<R: Runtime>(app: &AppHandle<R>, paths: Vec<PathBuf>) {
    let Some(queue) = app.try_state::<OpenFileQueue>() else {
        return;
    };
    if !queue.push_paths(paths) {
        return;
    }
    let _ = app.emit("aexus://open-external-files", ());
    focus_main_window(app);
}

fn find_or_import_external_document_canonical(
    db: &AexusDatabase,
    canonical: &Path,
) -> anyhow::Result<AexusDocument> {
    // Reuse an existing non-trashed library document if this exact source file was already imported.
    let existing = db.list_documents(false)?;
    for doc in existing {
        let matched = [doc.original_file_path.as_deref(), Some(doc.file_path.as_str())]
            .into_iter()
            .flatten()
            .filter(|candidate| !candidate.is_empty())
            .any(|candidate| {
                let candidate_path = Path::new(candidate);
                if paths_equivalent(candidate_path, canonical) {
                    return true;
                }
                if file_names_equivalent(candidate_path, canonical) {
                    return canonicalize_portable(candidate_path)
                        .map(|existing_canonical| paths_equivalent(&existing_canonical, canonical))
                        .unwrap_or(false);
                }
                false
            });
        if matched {
            return Ok(doc);
        }
    }

    import_local_document(db, canonical, None)
}

fn find_or_import_external_item(
    db: &AexusDatabase,
    path: &Path,
) -> anyhow::Result<ExternalOpenResult> {
    if !is_supported_open_file(path) {
        anyhow::bail!("不支持打开该文件格式：{}", path.display());
    }
    let canonical = canonicalize_portable(path)?;
    if !is_openable_path(&canonical) {
        anyhow::bail!("文件不存在：{}", path.display());
    }
    let ext = canonical
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    match ext.as_str() {
        "xmind" => Ok(ExternalOpenResult::Study(Box::new(import_xmind_as_study(
            db, &canonical,
        )?))),
        "opkg" | "marginpkg" => match import_notebook_package(db, &canonical)? {
            ImportedNotebookPackage::Study(study) => Ok(ExternalOpenResult::Study(study)),
            ImportedNotebookPackage::Document(doc) => Ok(ExternalOpenResult::Document(doc)),
        },
        _ => Ok(ExternalOpenResult::Document(Box::new(
            find_or_import_external_document_canonical(db, &canonical)?,
        ))),
    }
}

#[tauri::command]
pub fn take_pending_open_files(queue: State<'_, OpenFileQueue>) -> Vec<String> {
    queue.drain_strings()
}

#[tauri::command]
pub async fn open_external_item(
    path: String,
    state: State<'_, AppState>,
) -> Result<ExternalOpenResult, String> {
    let db = state.db.clone();
    tokio::task::spawn_blocking(move || find_or_import_external_item(&db, Path::new(&path)))
        .await
        .map_err(|e| format!("打开外部文件任务失败：{e}"))?
        .map_err(|e| format!("{e:#}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn supported_open_file_filters_extensions_and_drag_stage() {
        assert!(is_supported_open_file(Path::new("/tmp/book.epub")));
        assert!(is_supported_open_file(Path::new("/tmp/paper.PDF")));
        assert!(is_supported_open_file(Path::new("/tmp/notes.md")));
        assert!(is_supported_open_file(Path::new("/tmp/readme.txt")));
        assert!(is_supported_open_file(Path::new("/tmp/README.TXT")));
        assert!(is_supported_open_file(Path::new("/tmp/map.xmind")));
        assert!(is_supported_open_file(Path::new("/tmp/deck.opkg")));
        assert!(is_supported_open_file(Path::new("/tmp/archive.marginpkg")));
        assert!(is_supported_open_file(Path::new("/tmp/notes.rtfd")));
        assert!(is_supported_open_file(Path::new("/tmp/doc.pages")));
        assert!(is_supported_open_file(Path::new("/tmp/slides.key")));
        assert!(is_supported_open_file(Path::new("/tmp/sheet.numbers")));
        assert!(is_supported_open_file(Path::new("/tmp/report.docx")));
        assert!(is_supported_open_file(Path::new("/tmp/slides.pptx")));
        assert!(!is_supported_open_file(Path::new("/tmp/archive.zip")));
        assert!(!is_supported_open_file(Path::new(
            "/tmp/aexus-reader-drag/session/book.pdf"
        )));
    }

    #[test]
    fn open_file_queue_accepts_macos_directory_packages_and_rejects_plain_dirs() {
        let temp = tempfile::tempdir().unwrap();
        let pkg_dir = temp.path().join("Study.marginpkg");
        let rtfd_dir = temp.path().join("Notes.rtfd");
        let plain_dir = temp.path().join("PlainFolder.pdf");
        std::fs::create_dir_all(&pkg_dir).unwrap();
        std::fs::create_dir_all(&rtfd_dir).unwrap();
        std::fs::create_dir_all(&plain_dir).unwrap();

        let queue = OpenFileQueue::default();
        assert!(queue.push_paths(vec![pkg_dir.clone(), rtfd_dir.clone(), plain_dir.clone()]));
        let drained = queue.drain_strings();
        assert_eq!(drained.len(), 2);
        assert!(drained.iter().any(|p| p.ends_with("Study.marginpkg")));
        assert!(drained.iter().any(|p| p.ends_with("Notes.rtfd")));
        assert!(!drained.iter().any(|p| p.ends_with("PlainFolder.pdf")));
    }

    #[test]
    fn find_or_import_external_document_deduplicates_repeat_opens() {
        let temp = tempfile::tempdir().unwrap();
        let db = AexusDatabase::open(temp.path().join("reader.sqlite")).unwrap();
        let md_path = temp.path().join("TestNote.md");
        std::fs::write(&md_path, "# Hello Aexus\n\nBody text.").unwrap();

        let ExternalOpenResult::Document(first) =
            find_or_import_external_item(&db, &md_path).unwrap()
        else {
            panic!("expected document result");
        };
        let ExternalOpenResult::Document(second) =
            find_or_import_external_item(&db, &md_path).unwrap()
        else {
            panic!("expected document result");
        };
        assert_eq!(first.id, second.id);
        assert_eq!(db.list_documents(false).unwrap().len(), 1);
    }

    #[test]
    fn find_or_import_external_document_imports_and_deduplicates_txt() {
        let temp = tempfile::tempdir().unwrap();
        let db = AexusDatabase::open(temp.path().join("reader.sqlite")).unwrap();
        let txt_path = temp.path().join("PlainNotes.txt");
        std::fs::write(&txt_path, "Plain text line 1\nLine 2.").unwrap();

        let ExternalOpenResult::Document(first) =
            find_or_import_external_item(&db, &txt_path).unwrap()
        else {
            panic!("expected document result");
        };
        assert_eq!(first.format, aexus_core::models::DocumentFormat::Markdown);
        let ExternalOpenResult::Document(second) =
            find_or_import_external_item(&db, &txt_path).unwrap()
        else {
            panic!("expected document result");
        };
        assert_eq!(first.id, second.id);
        assert_eq!(db.list_documents(false).unwrap().len(), 1);
    }

    #[test]
    fn find_or_import_external_item_routes_xmind_and_opkg_to_study_sets() {
        let temp = tempfile::tempdir().unwrap();
        let db = AexusDatabase::open(temp.path().join("reader.sqlite")).unwrap();

        let xmind_path = temp.path().join("SampleMap.xmind");
        let wb = aexus_mind::Workbook::single_sheet(aexus_mind::Sheet::new(
            "Main",
            aexus_mind::Topic::new("Root Topic"),
        ));
        aexus_mind::write_xmind_file(&wb, &xmind_path).unwrap();

        let ExternalOpenResult::Study(xmind_study) =
            find_or_import_external_item(&db, &xmind_path).unwrap()
        else {
            panic!("expected Study result for .xmind");
        };
        assert!(!xmind_study.id.is_empty());

        let opkg_path = temp.path().join("Exported.opkg");
        aexus_core::exporters::export_study_opkg(&db, &xmind_study.id, &opkg_path).unwrap();
        let db2 = AexusDatabase::open(temp.path().join("reader2.sqlite")).unwrap();
        let ExternalOpenResult::Study(opkg_study) =
            find_or_import_external_item(&db2, &opkg_path).unwrap()
        else {
            panic!("expected Study result for .opkg");
        };
        assert_eq!(opkg_study.title, xmind_study.title);
        assert_eq!(db2.list_study_sets(false).unwrap().len(), 1);
    }
}
