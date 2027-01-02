use super::{
    categories, normalize_sidebar_tag, read_study, write_document, write_page, write_study,
    AexusDatabase,
};
use crate::models::{now_millis, AexusDocument};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

pub const MIN_EMBEDDED_TEXT_CHARS: usize = 24;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentOcrStatus {
    pub total_pages: i32,
    pub indexed_ocr_pages: i32,
    pub text_pages: i32,
    pub scanned_candidate_pages: i32,
}

impl AexusDatabase {
    pub(crate) fn commit_import(
        &self,
        doc: &mut AexusDocument,
        pages: &[(i32, String, String)],
        tags: &[String],
        study_id: Option<&str>,
    ) -> Result<()> {
        let mut seen = HashSet::new();
        for token in tags {
            let name = normalize_sidebar_tag(token);
            if !name.is_empty() && seen.insert(name.clone()) {
                doc.tags.push(name);
            }
        }
        self.with_transaction(|conn| {
            if let Some(folder) = doc.folder_id.as_deref() {
                let exists: bool = conn.query_row(
                    "SELECT EXISTS(SELECT 1 FROM folders WHERE id=?)",
                    [folder],
                    |r| r.get(0),
                )?;
                ensure!(exists, "目标文件夹已移除");
            }
            let study = study_id
                .map(|id| {
                    read_study(conn, id)?
                        .filter(|s| !s.is_trashed)
                        .context("目标学习集已移除或在回收站中")
                })
                .transpose()?;
            if !doc.tags.is_empty() {
                categories::register(conn, &doc.tags)?;
            }
            write_document(conn, doc)?;
            for (index, title, body) in pages {
                write_page(conn, &doc.id, *index, title, body, "")?;
            }
            if let Some(mut study) = study {
                if !study.document_ids.contains(&doc.id) {
                    study.document_ids.push(doc.id.clone());
                }
                if study.active_document_id.is_none() {
                    study.active_document_id = Some(doc.id.clone());
                }
                study.updated_at = now_millis();
                write_study(conn, &study)?;
            }
            Ok(())
        })
    }

    pub fn save_imported_page_ocr_if_current(
        &self,
        doc: &AexusDocument,
        page: i32,
        expected_raw: &str,
        expected_ocr: &str,
        raw: &str,
        recognized: &str,
    ) -> Result<()> {
        self.with_transaction(|conn| {
            let payload: String = conn
                .query_row(
                    "SELECT payload_json FROM documents WHERE id=? AND is_trashed=0",
                    [&doc.id],
                    |r| r.get(0),
                )
                .optional()?
                .context("OCR source document is unavailable")?;
            let current: AexusDocument = serde_json::from_str(&payload)?;
            ensure!(
                current.format == doc.format
                    && current.file_path == doc.file_path
                    && current.original_file_path == doc.original_file_path
                    && current.virtual_pdf == doc.virtual_pdf
                    && current.file_size == doc.file_size
                    && current.page_count == doc.page_count
                    && (0..current.page_count).contains(&page),
                "OCR source revision changed"
            );
            let before: Option<(String, String)> = conn
                .query_row(
                    "SELECT coalesce(raw_text,''),coalesce(ocr_text,'') FROM document_pages
                WHERE document_id=? AND page_index=?",
                    params![doc.id, page],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()?;
            let (before_raw, before_ocr) = before.unwrap_or_default();
            ensure!(
                before_raw == expected_raw && before_ocr == expected_ocr,
                "page text or OCR changed; read it again"
            );
            write_page(conn, &doc.id, page, &current.title, raw, recognized)
        })
    }

    pub fn get_document_ocr_status(&self, document_id: &str) -> Result<DocumentOcrStatus> {
        self.with_conn(|conn| {
            let payload: String = conn
                .query_row(
                    "SELECT payload_json FROM documents WHERE id=? AND is_trashed=0",
                    [document_id],
                    |r| r.get(0),
                )
                .optional()?
                .context("OCR source document is unavailable")?;
            let doc: AexusDocument = serde_json::from_str(&payload)?;
            let total_pages = doc.page_count.max(0);
            let mut stmt = conn.prepare(
                "SELECT page_index, coalesce(raw_text,''), coalesce(ocr_text,'')
                 FROM document_pages WHERE document_id=?",
            )?;
            let mut pages: HashMap<i32, (String, String)> = HashMap::new();
            for row in stmt.query_map([document_id], |r| {
                Ok((r.get::<_, i32>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?))
            })? {
                let (idx, raw, ocr) = row?;
                pages.insert(idx, (raw, ocr));
            }
            let mut indexed_ocr_pages = 0;
            let mut text_pages = 0;
            let mut scanned_candidate_pages = 0;
            for idx in 0..total_pages {
                let (raw, ocr) = pages
                    .get(&idx)
                    .map_or(("", ""), |(r, o)| (r.as_str(), o.as_str()));
                let has_ocr = !ocr.trim().is_empty();
                let has_text =
                    raw.chars().filter(|ch| !ch.is_whitespace()).count() >= MIN_EMBEDDED_TEXT_CHARS;
                if has_ocr {
                    indexed_ocr_pages += 1;
                }
                if has_text {
                    text_pages += 1;
                }
                if !has_ocr && !has_text {
                    scanned_candidate_pages += 1;
                }
            }
            Ok(DocumentOcrStatus {
                total_pages,
                indexed_ocr_pages,
                text_pages,
                scanned_candidate_pages,
            })
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::DocumentFormat;

    #[test]
    fn ocr_save_survives_reading_progress_updates_and_reports_document_status() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut doc = AexusDocument::new("Scan", "/tmp/scan.pdf", DocumentFormat::Pdf, 3, 2048);
        db.commit_import(
            &mut doc,
            &[
                (0, "Scan".into(), "This page already has plenty of embedded searchable text content.".into()),
                (1, "Scan".into(), String::new()),
                (2, "Scan".into(), "   ".into()),
            ],
            &[],
            None,
        )?;

        let status_before = db.get_document_ocr_status(&doc.id)?;
        assert_eq!(
            status_before,
            DocumentOcrStatus {
                total_pages: 3,
                indexed_ocr_pages: 0,
                text_pages: 1,
                scanned_candidate_pages: 2,
            }
        );

        // Simulate user flipping pages / bookmarking (which advances documents.updated_at) while OCR runs.
        let mut moved = doc.clone();
        moved.bookmarks.push(2);
        moved.updated_at = doc.updated_at + 5000.0;
        db.upsert_document(&moved)?;

        db.save_imported_page_ocr_if_current(&doc, 1, "", "", "", "Recognized scanned page text")?;

        let status_after = db.get_document_ocr_status(&doc.id)?;
        assert_eq!(
            status_after,
            DocumentOcrStatus {
                total_pages: 3,
                indexed_ocr_pages: 1,
                text_pages: 1,
                scanned_candidate_pages: 1,
            }
        );
        Ok(())
    }
}
