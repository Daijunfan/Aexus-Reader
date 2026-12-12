use super::{active_study, readable_document, StudyDocumentSelectionChange, STUDY_UNAVAILABLE};
use crate::models::{now_millis, StudySet};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Connection};
use std::collections::{HashMap, HashSet};

pub(super) fn apply(
    conn: &Connection,
    study_id: &str,
    changes: &[StudyDocumentSelectionChange],
) -> Result<StudySet> {
    let study = active_study(conn, study_id)?.context(STUDY_UNAVAILABLE)?;
    let mut choices = HashMap::with_capacity(changes.len());
    let mut order = Vec::with_capacity(changes.len());
    for change in changes {
        let id = change.document_id.as_str();
        if choices.insert(id, change.selected).is_none() {
            order.push(id);
        }
    }

    let mut seen = HashSet::new();
    let mut document_ids = Vec::new();
    for id in &study.document_ids {
        if choices.get(id.as_str()) != Some(&false) && seen.insert(id.as_str()) {
            document_ids.push(id.clone());
        }
    }
    for id in order {
        if choices.get(id) == Some(&true) && !seen.contains(id) && readable_document(conn, id)? {
            seen.insert(id);
            document_ids.push(id.to_owned());
        }
    }

    let mut active_document_id = None;
    if let Some(id) = study.active_document_id.as_ref() {
        if seen.contains(id.as_str()) && readable_document(conn, id)? {
            active_document_id = Some(id.clone());
        }
    }
    if active_document_id.is_none() {
        for id in &document_ids {
            if readable_document(conn, id)? {
                active_document_id = Some(id.clone());
                break;
            }
        }
    }
    if document_ids == study.document_ids && active_document_id == study.active_document_id {
        return Ok(study);
    }

    ensure!(study.updated_at.is_finite(), "学习集更新时间无效");
    let updated_at = now_millis().max(study.updated_at + 1.0);
    ensure!(
        updated_at.is_finite() && updated_at > study.updated_at,
        "学习集更新时间无法推进",
    );
    let changed = conn.execute(
        "UPDATE study_sets SET updated_at=?1,
         payload_json=json_set(payload_json,'$.documentIDs',json(?2),
         '$.activeDocumentID',?3,'$.updatedAt',json(?4))
         WHERE id=?5 AND is_trashed=0",
        params![
            updated_at,
            serde_json::to_string(&document_ids)?,
            active_document_id,
            serde_json::to_string(&updated_at)?,
            study_id,
        ],
    )?;
    ensure!(changed == 1, "{STUDY_UNAVAILABLE}");
    if study.attached_notebooks.is_some() {
        super::super::attached_notebooks::repair(conn, Some(study_id))?;
    }
    active_study(conn, study_id)?.context(STUDY_UNAVAILABLE)
}
