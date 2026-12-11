use super::{
    categories, normalize_sidebar_tag, read_study, write_document, write_page, write_study,
    AexusDatabase,
};
use crate::models::{now_millis, AexusDocument};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, OptionalExtension};
use std::collections::HashSet;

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
                    && current.updated_at == doc.updated_at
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
}
