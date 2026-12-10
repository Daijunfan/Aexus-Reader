use crate::models::StudySet;
use anyhow::{ensure, Result};
use rusqlite::{Connection, OptionalExtension};
use std::collections::BTreeSet;

fn unique(ids: &[String]) -> bool {
    ids.iter().all(|id| !id.is_empty()) && ids.iter().collect::<BTreeSet<_>>().len() == ids.len()
}

pub(super) fn valid_current(study: &StudySet) -> bool {
    unique(&study.document_ids)
        && study.active_document_id.as_ref().is_none_or(|id| study.document_ids.contains(id))
        && study.attached_notebooks.iter().flatten().all(|pair| {
            pair.source_document_id != pair.notebook_document_id
                && study.document_ids.contains(&pair.source_document_id)
                && study.document_ids.contains(&pair.notebook_document_id)
        })
}

/// Native UndoAndHistory: only prior notebook IDs absent from live membership are removed.
pub(super) fn restored_ids(target: &StudySet, live: &StudySet) -> Vec<String> {
    let old_notebooks: BTreeSet<_> = target.attached_notebooks.iter().flatten()
        .map(|pair| &pair.notebook_document_id).collect();
    let mut ids = target.document_ids.clone();
    ids.retain(|id| !old_notebooks.contains(id) || live.document_ids.contains(id));
    for pair in live.attached_notebooks.iter().flatten() {
        for id in [&pair.source_document_id, &pair.notebook_document_id] {
            if !ids.contains(id) { ids.push(id.clone()); }
        }
    }
    ids
}

pub(super) fn permits(expected: &StudySet, live: &StudySet) -> bool {
    let repaired = restored_ids(expected, live);
    unique(&expected.document_ids) && unique(&repaired) && valid_current(live)
        && repaired.iter().collect::<BTreeSet<_>>() == live.document_ids.iter().collect::<BTreeSet<_>>()
}

pub(super) fn restored_active(
    target: &StudySet, live: &StudySet, ids: &[String],
) -> Result<Option<String>> {
    let active = match &target.active_document_id {
        Some(id) if !ids.contains(id) => live.active_document_id.clone(),
        _ => target.active_document_id.clone(),
    };
    ensure!(active.as_ref().is_none_or(|id| ids.contains(id)), "Study active document is unavailable");
    Ok(active)
}

pub(super) fn available(conn: &Connection, ids: &[String]) -> Result<bool> {
    if !unique(ids) { return Ok(false); }
    let mut query = conn.prepare_cached(
        "SELECT is_trashed=0 AND CASE WHEN json_valid(payload_json)
         THEN COALESCE(json_extract(payload_json,'$.id')=?1 AND
              (json_type(payload_json,'$.isTrashed') IS NULL
               OR json_type(payload_json,'$.isTrashed')='false'),0) ELSE 0 END
         FROM documents WHERE id=?1",
    )?;
    for id in ids {
        if query.query_row([id], |row| row.get::<_, bool>(0)).optional()? != Some(true) {
            return Ok(false);
        }
    }
    Ok(true)
}
