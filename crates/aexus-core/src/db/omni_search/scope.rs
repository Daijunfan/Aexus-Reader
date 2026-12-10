use super::graph::GraphNode;
use super::sources::is_live_document;
use super::types::OmniSearchScope;
use crate::db::search_index::IndexedScope;
use crate::models::StudySet;
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};

pub(super) struct Scope<'a> {
    pub request: &'a OmniSearchScope,
    mounted_document_ids: Vec<String>,
}

pub(super) fn live_study(conn: &Connection, id: &str) -> Result<Option<StudySet>> {
    let payload: Option<String> = conn.query_row(
        "SELECT payload_json FROM study_sets WHERE id=?1 AND is_trashed=0",
        [id], |row| row.get(0),
    ).optional()?;
    let Some(payload) = payload else { return Ok(None); };
    let Ok(study) = serde_json::from_str::<StudySet>(&payload) else { return Ok(None); };
    Ok((study.id == id && !study.is_trashed).then_some(study))
}

impl<'a> Scope<'a> {
    pub(super) fn load(conn: &Connection, request: &'a OmniSearchScope) -> Result<Option<Self>> {
        let mounted_document_ids = if let Some(id) = &request.study_set_id {
            let Some(study) = live_study(conn, id)? else { return Ok(None); };
            study.document_ids
        } else {
            Vec::new()
        };
        if let Some(id) = &request.document_id {
            if !is_live_document(conn, id)? { return Ok(None); }
        }
        Ok(Some(Self { request, mounted_document_ids }))
    }

    pub(super) fn indexed(&self) -> IndexedScope<'_> {
        IndexedScope {
            study_set_id: self.request.study_set_id.as_deref(),
            document_id: self.request.document_id.as_deref(),
            mounted_document_ids: &self.mounted_document_ids,
        }
    }

    pub(super) fn permits_node(&self, node: &GraphNode) -> bool {
        self.request.study_set_id.as_deref().is_none_or(|id| id == node.study_set_id)
            && self.request.document_id.as_deref().is_none_or(|id| Some(id) == node.document_id.as_deref())
    }

    pub(super) fn permits_active(&self, study_id: &str) -> bool {
        self.request.study_set_id.as_deref().is_none_or(|id| id == study_id)
    }

    /// Stream one study at a time; never retain all library workbooks for a search.
    pub(super) fn visit_studies(
        &self,
        conn: &Connection,
        mut visit: impl FnMut(&StudySet) -> Result<bool>,
    ) -> Result<()> {
        let mut statement = conn.prepare(
            "SELECT s.id,s.payload_json FROM study_sets s WHERE s.is_trashed=0
             AND (?1 IS NULL OR s.id=?1)
             AND (?1 IS NOT NULL OR ?2 IS NULL OR EXISTS(
                 SELECT 1 FROM json_each(
                     CASE WHEN json_valid(s.payload_json) THEN s.payload_json ELSE '{}' END,
                     '$.documentIDs'
                 ) d WHERE d.value=?2
             ))
             ORDER BY s.updated_at DESC,s.id ASC",
        )?;
        let mut rows = statement.query(params![
            self.request.study_set_id, self.request.document_id,
        ])?;
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let payload: String = row.get(1)?;
            let Ok(study) = serde_json::from_str::<StudySet>(&payload) else { continue; };
            if study.id != id || study.is_trashed { continue; }
            if !visit(&study)? { break; }
        }
        Ok(())
    }
}
