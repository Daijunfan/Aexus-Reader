use super::ReaderError;
use crate::import::read_office_or_text;
use crate::models::{AexusDocument, DocumentFormat};
use crate::AexusDatabase;
use std::path::Path;

/// Read a registered text or Office document using the existing import decoder.
pub fn get_markdown_content(
    db: &AexusDatabase,
    document_id: &str,
) -> Result<String, ReaderError> {
    let document = db
        .get_document(document_id)?
        .ok_or(ReaderError::DocumentNotFound)?;
    let path = Path::new(&document.file_path);
    let extension = path
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or("md")
        .to_ascii_lowercase();
    Ok(read_office_or_text(path, &extension)?)
}

/// Persist edited Markdown/plain-text source back to disk and refresh FTS5 search.
pub fn save_markdown_content(
    db: &AexusDatabase,
    document_id: &str,
    content: &str,
) -> Result<AexusDocument, ReaderError> {
    let mut document = db
        .get_document(document_id)?
        .ok_or(ReaderError::DocumentNotFound)?;
    if document.is_trashed || document.format != DocumentFormat::Markdown {
        return Err(ReaderError::UnsupportedEditableDocument);
    }
    let path = Path::new(&document.file_path);
    let extension = path
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if !matches!(extension.as_str(), "md" | "markdown" | "txt") {
        return Err(ReaderError::UnsupportedEditableDocument);
    }
    std::fs::write(path, content.as_bytes())?;
    document.file_size = content.len() as i64;
    let saved = db.update_document(document)?;
    db.upsert_document_page(&saved.id, 0, &saved.title, content, "")?;
    Ok(saved)
}
