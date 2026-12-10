mod creation;
mod documents;

use super::{AexusDatabase, CreateStudySetInput, StudyDocumentSelectionChange};
use crate::models::{AexusDocument, DocumentFormat, MindMapLayoutStyle};
use anyhow::Result;
use rusqlite::params;

fn input(title: &str) -> CreateStudySetInput {
    CreateStudySetInput {
        title: title.into(),
        document_ids: Vec::new(),
        folder_id: None,
        layout_style: MindMapLayoutStyle::TreeRight,
        cover_palette_index: 0,
    }
}

fn document(db: &AexusDatabase, title: &str) -> Result<AexusDocument> {
    let document = AexusDocument::new(title, format!("/fixture/{title}.pdf"), DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&document)?;
    Ok(document)
}

fn choice(id: &str, selected: bool) -> StudyDocumentSelectionChange {
    StudyDocumentSelectionChange { document_id: id.into(), selected }
}

fn set_trash(db: &AexusDatabase, table: &str, id: &str, indexed: bool, payload: bool) -> Result<()> {
    db.with_transaction(|conn| {
        conn.execute(
            &format!("UPDATE {table} SET is_trashed=?1,
             payload_json=json_set(payload_json,'$.isTrashed',json(?2)) WHERE id=?3"),
            params![indexed, serde_json::to_string(&payload)?, id],
        )?;
        Ok(())
    })
}

fn study_row(db: &AexusDatabase, id: &str) -> Result<(String, f64)> {
    db.with_conn(|conn| {
        Ok(conn.query_row(
            "SELECT payload_json,updated_at FROM study_sets WHERE id=?1",
            [id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?)
    })
}

fn publication_counts(db: &AexusDatabase) -> Result<Vec<i64>> {
    db.with_conn(|conn| {
        let mut counts = Vec::new();
        for table in ["study_sets", "study_mind_maps", "mindmap_nodes", "aexus_fts"] {
            counts.push(conn.query_row(
                &format!("SELECT COUNT(*) FROM {table}"),
                [],
                |row| row.get(0),
            )?);
        }
        counts.push(conn.query_row(
            "SELECT COUNT(*) FROM app_kv WHERE key GLOB 'reader.studySet.coverPaletteIndex.*'",
            [],
            |row| row.get(0),
        )?);
        Ok(counts)
    })
}
