//! Atomic study creation and explicit document selection changes for library sheets.

mod creation;
mod documents;

use super::{single_payload, AexusDatabase};
use crate::models::{AexusDocument, MindMapLayoutStyle, StudySet};
use anyhow::{ensure, Result};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};

const STUDY_UNAVAILABLE: &str = "学习集已删除或移入回收站，无法保存关联文档";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateStudySetInput {
    pub title: String,
    #[serde(default)]
    pub document_ids: Vec<String>,
    #[serde(default)]
    pub folder_id: Option<String>,
    pub layout_style: MindMapLayoutStyle,
    pub cover_palette_index: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StudyDocumentSelectionChange {
    pub document_id: String,
    pub selected: bool,
}

impl AexusDatabase {
    /// Publish configuration, workbook and cover together. Call from a background worker.
    pub fn create_study_set_configured(&self, input: CreateStudySetInput) -> Result<StudySet> {
        self.with_transaction(|conn| creation::create(conn, input))
    }

    /// Merge explicit choices into the latest study under one writer reservation.
    ///
    /// The last choice for an ID wins; newly linked IDs follow their first request
    /// occurrence. Untouched associations and metadata belong to the current row.
    pub fn apply_study_document_selection(
        &self,
        study_id: &str,
        changes: &[StudyDocumentSelectionChange],
    ) -> Result<StudySet> {
        self.with_transaction(|conn| documents::apply(conn, study_id, changes))
    }
}

fn active_study(conn: &Connection, id: &str) -> Result<Option<StudySet>> {
    let study: Option<StudySet> = single_payload(
        conn,
        "SELECT payload_json FROM study_sets WHERE id=?1 AND is_trashed=0",
        id,
    )?;
    if let Some(study) = study.as_ref() {
        ensure!(study.id == id, "学习集记录标识不一致");
    }
    Ok(study.filter(|study| !study.is_trashed))
}

fn readable_document(conn: &Connection, id: &str) -> Result<bool> {
    let document: Option<AexusDocument> = single_payload(
        conn,
        "SELECT payload_json FROM documents WHERE id=?1 AND is_trashed=0",
        id,
    )?;
    if let Some(document) = document.as_ref() {
        ensure!(document.id == id, "文档记录标识不一致");
    }
    Ok(document.is_some_and(|document| !document.is_trashed))
}

#[cfg(test)]
mod tests;
