use super::ReaderError;
use crate::import::import_local_document;
use crate::models::{AexusDocument, VirtualPdfLayout};
use crate::pdf_engine::{generate_blank_notebook_pdf, materialize_virtual_pdf};
use crate::AexusDatabase;
use std::collections::{hash_map::Entry, HashMap};
use std::path::{Path, PathBuf};

/// Generate and import a notebook using the existing paper-style and page rules.
pub fn create_blank_notebook(
    db: &AexusDatabase,
    title: String,
    paper_style: &str,
    pages: usize,
    folder_id: Option<String>,
) -> Result<AexusDocument, ReaderError> {
    // Let the PDF generator open its own handle, including on Windows.
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("notebook.pdf");
    generate_blank_notebook_pdf(&path, paper_style, pages)?;
    import_notebook(db, &path, title, folder_id, None, Some(paper_style.to_owned()))
}

/// Materialize the selected source pages and retain their virtual-page metadata.
pub fn create_virtual_pdf(
    db: &AexusDatabase,
    title: String,
    layout: VirtualPdfLayout,
) -> Result<AexusDocument, ReaderError> {
    let mut document_paths = HashMap::new();
    for page in &layout.pages {
        if let Entry::Vacant(entry) = document_paths.entry(page.document_id.clone()) {
            if let Some(document) = db.get_document(entry.key())? {
                entry.insert(PathBuf::from(document.file_path));
            }
        }
    }
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("virtual.pdf");
    materialize_virtual_pdf(&layout, &document_paths, &path)?;
    import_notebook(db, &path, title, None, Some(layout), None)
}

fn import_notebook(
    db: &AexusDatabase,
    path: &Path,
    title: String,
    folder_id: Option<String>,
    layout: Option<VirtualPdfLayout>,
    notebook_paper_style: Option<String>,
) -> Result<AexusDocument, ReaderError> {
    let mut document = import_local_document(db, path, folder_id)?;
    // Preserve the caller's exact title; import options intentionally trim titles.
    document.title = title;
    if let Some(layout) = layout {
        document.virtual_pdf = Some(layout);
    }
    if let Some(style) = notebook_paper_style {
        document.notebook_paper_style = Some(style);
    }
    db.upsert_document(&document)?;
    Ok(document)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blank_notebook_persists_paper_style_through_sqlite() {
        let dir = tempfile::tempdir().unwrap();
        let db = AexusDatabase::open(dir.path().join("library.sqlite")).unwrap();
        let created = create_blank_notebook(&db, "Grid Draft".into(), "grid", 2, None).unwrap();
        assert_eq!(created.notebook_paper_style.as_deref(), Some("grid"));
        let reloaded = db.get_document(&created.id).unwrap().unwrap();
        assert_eq!(reloaded.notebook_paper_style.as_deref(), Some("grid"));
    }
}
