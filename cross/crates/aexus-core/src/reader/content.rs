use super::ReaderError;
use crate::import::read_office_or_text;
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
