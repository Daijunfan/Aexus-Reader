//! Shared record selection and optimistic updates used by CLI domain commands.
use aexus_core::{models::{now_millis, AexusDocument, CategoryFolder, Excerpt, StudySet}, AexusDatabase};
use anyhow::{anyhow, Result};
use serde_json::json;
use std::collections::HashSet;

pub(super) fn nonempty<'a>(text: &'a str, label: &str) -> Result<&'a str> {
    let text = text.trim();
    anyhow::ensure!(!text.is_empty(), "{label} cannot be empty");
    Ok(text)
}

pub(super) fn check_page(doc: &AexusDocument, page: i32) -> Result<()> {
    anyhow::ensure!(
        (0..doc.page_count).contains(&page),
        "page {page} outside document ({} pages, indexed from zero)",
        doc.page_count
    );
    Ok(())
}

// Prefer an exact identifier to a title or abbreviated identifier. No mutation may
// pick an arbitrary record when more than one object matches the selector.
pub(super) fn select<'a>(
    raw: &str,
    rows: impl Iterator<Item = (&'a str, &'a str)>,
    kind: &str,
) -> Result<usize> {
    let text = nonempty(raw, kind)?;
    let folded = text.to_lowercase();
    let mut candidates = Vec::new();
    let mut exact = Vec::new();
    for (index, (id, title)) in rows.enumerate() {
        if id.eq_ignore_ascii_case(text) {
            exact.push(index);
        } else if title.to_lowercase() == folded || id.to_ascii_lowercase().starts_with(&folded) {
            candidates.push(index);
        }
    }
    let matches = if exact.is_empty() { candidates } else { exact };
    match matches.as_slice() {
        [index] => Ok(*index),
        [] => anyhow::bail!("{kind} not found: {text}"),
        _ => anyhow::bail!("ambiguous {kind}: {text}; use its complete ID"),
    }
}

pub(super) fn document(db: &AexusDatabase, raw: &str, trashed: bool) -> Result<AexusDocument> {
    let mut docs = db.list_documents(trashed)?;
    let index = select(
        raw,
        docs.iter().map(|d| (d.id.as_str(), d.title.as_str())),
        "document",
    )?;
    Ok(docs.swap_remove(index))
}

pub(super) fn study_set(db: &AexusDatabase, raw: &str, trashed: bool) -> Result<StudySet> {
    let mut studies = db.list_study_sets(trashed)?;
    let index = select(
        raw,
        studies.iter().map(|s| (s.id.as_str(), s.title.as_str())),
        "study set",
    )?;
    Ok(studies.swap_remove(index))
}

pub(super) fn find_folder(db: &AexusDatabase, raw: &str) -> Result<CategoryFolder> {
    let mut folders = db.list_folders()?;
    let index = select(
        raw,
        folders.iter().map(|f| (f.id.as_str(), f.name.as_str())),
        "folder",
    )?;
    Ok(folders.swap_remove(index))
}

pub(super) fn destination(db: &AexusDatabase, raw: &str) -> Result<Option<String>> {
    if ["root", "none", "uncategorized"]
        .iter()
        .any(|value| raw.eq_ignore_ascii_case(value))
    {
        Ok(None)
    } else {
        Ok(Some(find_folder(db, raw)?.id))
    }
}

pub(super) fn patch_document(
    db: &AexusDatabase,
    old: &AexusDocument,
    mut patch: serde_json::Value,
) -> Result<()> {
    patch["updatedAt"] = json!(now_millis());
    db.with_conn(|conn| {
        let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let current:String = tx.query_row("SELECT payload_json FROM documents WHERE id=?1",[&old.id],|r|r.get(0))?;
        anyhow::ensure!(serde_json::from_str::<AexusDocument>(&current)? == *old,"document changed; retry");
        let payload:String = tx.query_row("SELECT json_patch(?1,?2)",rusqlite::params![current,patch.to_string()],|r|r.get(0))?;
        let doc:AexusDocument = serde_json::from_str(&payload)?;
        tx.execute("UPDATE documents SET title=?2,folder_id=?3,is_trashed=?4,updated_at=?5,payload_json=?6 WHERE id=?1",
            rusqlite::params![doc.id,doc.title,doc.folder_id,doc.is_trashed,doc.updated_at,payload])?;
        tx.commit()?;
        Ok(())
    })
}

pub(super) fn patch_study(db: &AexusDatabase, old: &StudySet, mut patch: serde_json::Value) -> Result<()> {
    patch["updatedAt"] = json!(now_millis());
    db.with_conn(|conn| {
        let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let current:String = tx.query_row("SELECT payload_json FROM study_sets WHERE id=?1",[&old.id],|r|r.get(0))?;
        anyhow::ensure!(serde_json::from_str::<StudySet>(&current)? == *old,"study changed; retry");
        let payload:String = tx.query_row("SELECT json_patch(?1,?2)",rusqlite::params![current,patch.to_string()],|r|r.get(0))?;
        let study:StudySet = serde_json::from_str(&payload)?;
        tx.execute("UPDATE study_sets SET folder_id=?2,is_trashed=?3,updated_at=?4,payload_json=?5 WHERE id=?1",
            rusqlite::params![study.id,study.folder_id,study.is_trashed,study.updated_at,payload])?;
        tx.commit()?;
        Ok(())
    })
}

pub(super) fn move_item(
    db: &AexusDatabase,
    raw: &str,
    to: &str,
    kind: Option<&str>,
) -> Result<serde_json::Value> {
    anyhow::ensure!(
        matches!(kind, None | Some("doc" | "studyset" | "folder")),
        "type must be doc, studyset or folder"
    );
    let dest = destination(db, to)?;
    let docs = db.list_documents(false)?;
    let studies = db.list_study_sets(false)?;
    let folders = db.list_folders()?;
    let mut entries = Vec::new();
    if kind.is_none() || kind == Some("doc") {
        entries.extend(
            docs.iter()
                .enumerate()
                .map(|(i, d)| ("doc", i, d.id.as_str(), d.title.as_str())),
        );
    }
    if kind.is_none() || kind == Some("studyset") {
        entries.extend(
            studies
                .iter()
                .enumerate()
                .map(|(i, s)| ("studyset", i, s.id.as_str(), s.title.as_str())),
        );
    }
    if kind.is_none() || kind == Some("folder") {
        entries.extend(
            folders
                .iter()
                .enumerate()
                .map(|(i, f)| ("folder", i, f.id.as_str(), f.name.as_str())),
        );
    }
    let index = select(
        raw,
        entries.iter().map(|(_, _, id, title)| (*id, *title)),
        "item",
    )?;
    let (kind, i, id, _) = entries[index];
    match kind {
        "doc" => {
            super::ai_guard::check_document_allowed(id)?;
            patch_document(db,&docs[i],json!({"folderID":dest}))?
        }
        "studyset" => patch_study(db,&studies[i],json!({"folderID":dest}))?,
        _ => db.with_conn(|conn| {
            let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            let mut cursor = dest.clone();
            let mut seen = HashSet::new();
            while let Some(parent) = cursor {
                anyhow::ensure!(parent != id && seen.insert(parent.clone()),"folder move would create a cycle");
                cursor = tx.query_row("SELECT parent_id FROM folders WHERE id=?1",[parent],|r| r.get(0))?;
            }
            let changed = tx.execute("UPDATE folders SET parent_id=?2,payload_json=json_set(payload_json,'$.parentID',?2) WHERE id=?1",
                rusqlite::params![id,dest])?;
            anyhow::ensure!(changed==1,"folder disappeared");
            tx.commit()?;
            Ok(())
        })?,
    }
    Ok(json!({"id":id,"type":kind,"folderID":dest}))
}

pub(super) fn selected_study(db: &AexusDatabase, token: Option<&str>) -> Result<StudySet> {
    if let Some(token) = token {
        return study_set(db, token, false);
    }
    if let Some(id) = db.get_kv("active_studyset_id")? {
        if let Some(study) = db.get_study_set(&id)?.filter(|s| !s.is_trashed) {
            return Ok(study);
        }
    }
    let mut studies = db.list_study_sets(false)?;
    anyhow::ensure!(studies.len() == 1, "choose the study set with --studyset");
    Ok(studies.remove(0))
}

pub(super) fn merge_known_fields<T: serde::Serialize>(raw: &str, before: &T, after: &T) -> Result<String> {
    let mut target: serde_json::Value = serde_json::from_str(raw)?;
    let before = serde_json::to_value(before)?;
    let after = serde_json::to_value(after)?;
    for (key, value) in after
        .as_object()
        .ok_or_else(|| anyhow!("record is not an object"))?
    {
        if before.get(key) != Some(value) {
            target[key] = value.clone();
        }
    }
    Ok(serde_json::to_string(&target)?)
}

pub(super) fn excerpt(db: &AexusDatabase, raw: &str) -> Result<Excerpt> {
    if let Some(ex) = db.get_excerpt(raw)? {
        return Ok(ex);
    }
    let mut rows = db.list_excerpts(None, None)?;
    let i = select(
        raw,
        rows.iter().map(|e| (e.id.as_str(), e.text.as_str())),
        "excerpt",
    )?;
    Ok(rows.swap_remove(i))
}
