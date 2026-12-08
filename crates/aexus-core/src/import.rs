use crate::db::AexusDatabase;
use crate::epub_engine::parse_epub;
use crate::models::{AexusDocument, DocumentFormat};
use crate::pdf_engine::{generate_pdf_cover_thumbnail, inspect_pdf};
use anyhow::{anyhow, Context, Result};
use std::path::Path;
use uuid::Uuid;

/// Imports a local file into Aexus Reader's managed storage (`ManagedDocuments/<docID>/`),
/// extracts text into FTS5, and generates a native cover thumbnail when possible.
pub fn import_local_document(
    db: &AexusDatabase,
    source_path: &Path,
    folder_id: Option<String>,
) -> Result<AexusDocument> {
    if !source_path.exists() {
        return Err(anyhow!("source file not found: {}", source_path.display()));
    }
    let file_name = source_path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled")
        .to_string();
    let ext = source_path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    let title = source_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or(&file_name)
        .to_string();
    let format = DocumentFormat::detect_from_ext(&ext);
    let doc_id = Uuid::new_v4().to_string().to_uppercase();

    let managed_dir = db.managed_documents_dir().join(&doc_id);
    std::fs::create_dir_all(&managed_dir)?;
    let managed_path = managed_dir.join(&file_name);
    std::fs::copy(source_path, &managed_path)
        .with_context(|| format!("copy {} to managed library", source_path.display()))?;
    let file_size = std::fs::metadata(&managed_path)?.len() as i64;

    let mut doc = AexusDocument::new(
        title.clone(),
        managed_path.to_string_lossy().to_string(),
        format,
        1,
        file_size,
    );
    doc.id = doc_id.clone();
    doc.original_file_path = Some(source_path.to_string_lossy().to_string());
    doc.folder_id = folder_id;

    match format {
        DocumentFormat::Pdf => {
            if let Ok((page_count, _infos, toc, texts)) = inspect_pdf(&managed_path) {
                doc.page_count = page_count.max(1);
                if !toc.is_empty() {
                    doc.custom_toc = Some(toc);
                }
                for (i, t) in texts.iter().enumerate() {
                    let _ = db.upsert_document_page(&doc.id, i as i32, &doc.title, t, "");
                }
            }
            let cover_path = db.media_dir().join(format!("cover_{}.png", doc.id));
            if generate_pdf_cover_thumbnail(&managed_path, &cover_path).is_ok() {
                doc.cover_image_path = Some(cover_path.to_string_lossy().to_string());
            }
        }
        DocumentFormat::Epub => {
            if let Ok(parsed) = parse_epub(&managed_path) {
                if !parsed.title.is_empty() {
                    doc.title = parsed.title;
                }
                doc.page_count = parsed.chapters.len().max(1) as i32;
                doc.custom_toc = Some(parsed.toc);
                for ch in &parsed.chapters {
                    let _ = db.upsert_document_page(
                        &doc.id,
                        ch.index,
                        &format!("{} · {}", doc.title, ch.title),
                        &ch.plain_text,
                        "",
                    );
                }
            }
        }
        DocumentFormat::Markdown => {
            let text = read_office_or_text(&managed_path, &ext)?;
            let sections = (text.len() / 2400).max(1) as i32;
            doc.page_count = sections;
            let _ = db.upsert_document_page(&doc.id, 0, &doc.title, &text, "");
        }
        DocumentFormat::Image => {
            doc.page_count = 1;
            doc.cover_image_path = Some(managed_path.to_string_lossy().to_string());
        }
        DocumentFormat::Media => {
            doc.page_count = 1;
            doc.media_info = Some(crate::models::MediaDocumentInfo {
                duration_ms: 0,
                has_video: matches!(ext.as_str(), "mp4" | "mov" | "m4v" | "webm"),
                mime_type: Some(match ext.as_str() {
                    "mp3" => "audio/mpeg",
                    "m4a" => "audio/mp4",
                    "wav" => "audio/wav",
                    "mov" => "video/quicktime",
                    _ => "video/mp4",
                }
                .to_string()),
            });
        }
    }

    db.upsert_document(&doc)?;
    Ok(doc)
}

/// Extracts readable text from Markdown/TXT/HTML/RTF/DOCX/PPTX/XLSX for universal reading & FTS5 indexing.
pub fn read_office_or_text(path: &Path, ext: &str) -> Result<String> {
    match ext {
        "docx" | "pptx" | "xlsx" => extract_ooxml_text(path),
        _ => Ok(std::fs::read_to_string(path)
            .unwrap_or_else(|_| String::from_utf8_lossy(&std::fs::read(path).unwrap_or_default()).to_string())),
    }
}

fn extract_ooxml_text(path: &Path) -> Result<String> {
    use std::io::Read;
    let f = std::fs::File::open(path)?;
    let mut archive = zip::ZipArchive::new(f)?;
    let tag_re = regex::Regex::new(r"<[^>]+>").unwrap();
    let mut parts = Vec::new();
    for i in 0..archive.len() {
        let mut entry = archive.by_index(i)?;
        let name = entry.name().to_string();
        if (name.starts_with("word/document")
            || name.starts_with("ppt/slides/slide")
            || name.starts_with("xl/sharedStrings"))
            && name.ends_with(".xml")
        {
            let mut xml = String::new();
            if entry.read_to_string(&mut xml).is_ok() {
                let plain = tag_re
                    .replace_all(&xml, " ")
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");
                if !plain.is_empty() {
                    parts.push(plain);
                }
            }
        }
    }
    Ok(parts.join("\n\n"))
}
