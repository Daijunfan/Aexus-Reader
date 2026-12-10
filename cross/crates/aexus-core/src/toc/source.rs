//! File-only source parsing; database state is resolved by the parent module.

use super::{assign_source_ids, markdown};
use crate::models::{AexusDocument, DocumentFormat, TocItem};
use crate::AexusDatabase;
use anyhow::{Context, Result};
use std::path::{Path, PathBuf};

/// Read the physical document's outline, falling back to bounded PDF headings.
///
/// Relative paths are rooted in this library. A materialized virtual PDF already
/// uses destination page order and must not have its source layout applied again.
pub fn load_source_toc(db: &AexusDatabase, document: &AexusDocument) -> Result<Vec<TocItem>> {
    load(&db.storage_root(), document, true)
}

/// Read native source headings for Reset, without heuristic PDF fallbacks.
///
/// An outline-free PDF returns an empty tree even when a heuristic tree is cached.
/// Markdown/EPUB use the same native source parser as ordinary source loading.
pub fn load_source_toc_without_heuristic(
    db: &AexusDatabase,
    document: &AexusDocument,
) -> Result<Vec<TocItem>> {
    load(&db.storage_root(), document, false)
}

fn input_path(storage_root: &Path, stored: &str) -> Result<PathBuf> {
    let stored = Path::new(stored);
    let path = if let Ok(suffix) = stored.strip_prefix("~") {
        dirs::home_dir().context("cannot resolve the document's home directory")?.join(suffix)
    } else {
        stored.to_owned()
    };
    Ok(if path.is_absolute() { path } else { storage_root.join(path) })
}

pub(super) fn load(
    storage_root: &Path,
    document: &AexusDocument,
    include_heuristic: bool,
) -> Result<Vec<TocItem>> {
    // These native source formats have no outline and do not require a file read.
    if matches!(document.format, DocumentFormat::Image | DocumentFormat::Media) {
        return Ok(Vec::new());
    }
    let path = input_path(storage_root, &document.file_path)?;
    let mut items = match document.format {
        DocumentFormat::Pdf => crate::pdf_engine::source_pdf_toc(&path, include_heuristic)?,
        DocumentFormat::Epub => crate::epub_engine::parse_epub(&path)?.toc,
        DocumentFormat::Markdown => {
            let extension = path.extension().and_then(|value| value.to_str())
                .unwrap_or("md").to_ascii_lowercase();
            if extension == "txt" {
                Vec::new()
            } else {
                let content = crate::import::read_office_or_text(&path, &extension)?;
                markdown::headings(&content)
            }
        }
        DocumentFormat::Image | DocumentFormat::Media => Vec::new(),
    };
    assign_source_ids(&document.id, &mut items);
    Ok(items)
}
