use crate::db::AexusDatabase;
use crate::models::{now_millis, Excerpt, NotebookVersionInfo, PageAnnotation, PdfExtendedNote, StudySet};
use aexus_mind::Workbook;
use aexus_review::Flashcard;
use anyhow::{anyhow, Result};
use chrono::Utc;
use rusqlite::params;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct StudyVersionSnapshot {
    study_set: StudySet,
    workbook: Option<Workbook>,
    excerpts: Vec<Excerpt>,
    annotations: Vec<PageAnnotation>,
    extended_notes: Vec<PdfExtendedNote>,
    flashcards: Vec<Flashcard>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VersionPreviewDiff {
    pub version_id: String,
    pub current_digest: String,
    pub target_digest: String,
    pub excerpt_delta: i64,
    pub flashcard_delta: i64,
    pub workbook_changed: bool,
    pub summary: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VersionStorageStats {
    pub version_count: usize,
    pub unique_object_count: usize,
    pub deduped_bytes: usize,
}

pub fn save_study_version(
    db: &AexusDatabase,
    study_set_id: &str,
    reason: &str,
    note: &str,
) -> Result<NotebookVersionInfo> {
    let study = db
        .get_study_set(study_set_id)?
        .ok_or_else(|| anyhow!("study set not found: {study_set_id}"))?;
    let workbook = db.get_study_workbook(study_set_id)?.map(|(_, w)| w);
    let excerpts = db.list_excerpts(Some(study_set_id), None)?;
    let mut annotations = Vec::new();
    let mut extended_notes = Vec::new();
    for doc_id in &study.document_ids {
        annotations.extend(db.list_annotations(study_set_id, doc_id, None)?);
        extended_notes.extend(db.list_extended_notes(study_set_id, doc_id)?);
    }
    let flashcards = db.list_flashcards(Some(study_set_id), None)?;

    let record_count = excerpts.len() + annotations.len() + extended_notes.len() + flashcards.len();
    let payload = StudyVersionSnapshot {
        study_set: study.clone(),
        workbook,
        excerpts,
        annotations,
        extended_notes,
        flashcards,
    };
    let bytes = serde_json::to_vec(&payload)?;
    let hash = hex::encode(Sha256::digest(&bytes));
    let version_id = Uuid::new_v4().to_string().to_uppercase();
    let created_at_us = Utc::now().timestamp_micros();

    let info = NotebookVersionInfo {
        id: version_id.clone(),
        owner_kind: "study".to_string(),
        owner_id: study_set_id.to_string(),
        owner_title: study.title,
        reason: reason.to_string(),
        note: note.to_string(),
        created_at: now_millis(),
        digest: hash.clone(),
        record_count,
        size_bytes: bytes.len(),
    };
    let info_json = serde_json::to_string(&info)?;

    db.with_conn(|conn| {
        conn.execute(
            "INSERT OR IGNORE INTO notebook_version_objects (hash, bytes) VALUES (?1, ?2)",
            params![hash, bytes],
        )?;
        conn.execute(
            "INSERT INTO notebook_versions (id, owner_kind, owner_id, created_at_us, info_json) VALUES (?1, 'study', ?2, ?3, ?4)",
            params![version_id, study_set_id, created_at_us, info_json],
        )?;
        conn.execute(
            "INSERT INTO notebook_version_refs (version_id, role, name, hash, extension) VALUES (?1, 'snapshot', 'study.json', ?2, 'json')",
            params![version_id, hash],
        )?;
        Ok(())
    })?;

    Ok(info)
}

pub fn list_versions(
    db: &AexusDatabase,
    owner_id: Option<&str>,
) -> Result<Vec<NotebookVersionInfo>> {
    db.with_conn(|conn| {
        let rows_raw: Vec<String> = if let Some(oid) = owner_id {
            let mut stmt = conn.prepare(
                "SELECT info_json FROM notebook_versions WHERE owner_id = ?1 ORDER BY created_at_us DESC",
            )?;
            let mapped = stmt.query_map(params![oid], |r| r.get(0))?;
            mapped.collect::<rusqlite::Result<Vec<_>>>()?
        } else {
            let mut stmt = conn.prepare(
                "SELECT info_json FROM notebook_versions ORDER BY created_at_us DESC",
            )?;
            let mapped = stmt.query_map([], |r| r.get(0))?;
            mapped.collect::<rusqlite::Result<Vec<_>>>()?
        };
        Ok(rows_raw
            .into_iter()
            .filter_map(|s| serde_json::from_str(&s).ok())
            .collect())
    })
}

pub fn preview_version_restore(db: &AexusDatabase, version_id: &str) -> Result<VersionPreviewDiff> {
    let (info, target_snap) = load_version_snapshot(db, version_id)?;
    let cur_excerpts = db.list_excerpts(Some(&info.owner_id), None)?;
    let cur_cards = db.list_flashcards(Some(&info.owner_id), None)?;
    let cur_wb = db.get_study_workbook(&info.owner_id)?.map(|(_, w)| w);
    let current_digest = hex::encode(Sha256::digest(
        serde_json::to_vec(&(&cur_excerpts, &cur_cards, &cur_wb))?,
    ));
    let excerpt_delta = target_snap.excerpts.len() as i64 - cur_excerpts.len() as i64;
    let flashcard_delta = target_snap.flashcards.len() as i64 - cur_cards.len() as i64;
    let workbook_changed = cur_wb != target_snap.workbook;
    let summary = format!(
        "摘录变化 {:+} 条 · 闪卡变化 {:+} 张 · 脑图{}",
        excerpt_delta,
        flashcard_delta,
        if workbook_changed { "有变更" } else { "无变更" }
    );
    Ok(VersionPreviewDiff {
        version_id: version_id.to_string(),
        current_digest,
        target_digest: info.digest,
        excerpt_delta,
        flashcard_delta,
        workbook_changed,
        summary,
    })
}

pub fn restore_version(db: &AexusDatabase, version_id: &str) -> Result<NotebookVersionInfo> {
    let (info, snap) = load_version_snapshot(db, version_id)?;
    // Auto-save safety snapshot before restoring
    let _ = save_study_version(db, &info.owner_id, "beforeRestore", "恢复前自动保护快照");

    db.upsert_study_set(&snap.study_set)?;
    if let Some(ref wb) = snap.workbook {
        db.save_study_workbook(&info.owner_id, wb, None)?;
    }
    db.with_conn(|conn| {
        conn.execute("DELETE FROM excerpts WHERE study_set_id = ?1", params![info.owner_id])?;
        conn.execute("DELETE FROM page_annotations WHERE study_set_id = ?1", params![info.owner_id])?;
        conn.execute("DELETE FROM pdf_extended_notes WHERE study_set_id = ?1", params![info.owner_id])?;
        conn.execute("DELETE FROM flashcards WHERE study_set_id = ?1", params![info.owner_id])?;
        Ok(())
    })?;
    for ex in &snap.excerpts {
        db.upsert_excerpt(ex)?;
    }
    for ann in &snap.annotations {
        db.upsert_annotation(ann)?;
    }
    for note in &snap.extended_notes {
        db.upsert_extended_note(note)?;
    }
    for card in &snap.flashcards {
        db.upsert_flashcard(card)?;
    }
    Ok(info)
}

pub fn delete_version(db: &AexusDatabase, version_id: &str) -> Result<()> {
    db.with_conn(|conn| {
        conn.execute("DELETE FROM notebook_versions WHERE id = ?1", params![version_id])?;
        conn.execute(
            "DELETE FROM notebook_version_objects WHERE hash NOT IN (SELECT hash FROM notebook_version_refs)",
            [],
        )?;
        Ok(())
    })
}

pub fn version_storage_stats(db: &AexusDatabase) -> Result<VersionStorageStats> {
    db.with_conn(|conn| {
        let vc: i64 = conn.query_row("SELECT COUNT(*) FROM notebook_versions", [], |r| r.get(0))?;
        let oc: i64 =
            conn.query_row("SELECT COUNT(*) FROM notebook_version_objects", [], |r| r.get(0))?;
        let bytes: i64 = conn.query_row(
            "SELECT COALESCE(SUM(LENGTH(bytes)), 0) FROM notebook_version_objects",
            [],
            |r| r.get(0),
        )?;
        Ok(VersionStorageStats {
            version_count: vc as usize,
            unique_object_count: oc as usize,
            deduped_bytes: bytes as usize,
        })
    })
}

pub fn compact_versions(db: &AexusDatabase) -> Result<VersionStorageStats> {
    db.with_conn(|conn| {
        conn.execute(
            "DELETE FROM notebook_version_objects WHERE hash NOT IN (SELECT hash FROM notebook_version_refs)",
            [],
        )?;
        conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE); VACUUM;")?;
        Ok(())
    })?;
    version_storage_stats(db)
}

fn load_version_snapshot(
    db: &AexusDatabase,
    version_id: &str,
) -> Result<(NotebookVersionInfo, StudyVersionSnapshot)> {
    db.with_conn(|conn| {
        let info_json: String = conn.query_row(
            "SELECT info_json FROM notebook_versions WHERE id = ?1",
            params![version_id],
            |r| r.get(0),
        )?;
        let info: NotebookVersionInfo = serde_json::from_str(&info_json)?;
        let bytes: Vec<u8> = conn.query_row(
            "SELECT o.bytes FROM notebook_version_refs r
             JOIN notebook_version_objects o ON r.hash = o.hash
             WHERE r.version_id = ?1 AND r.role = 'snapshot' LIMIT 1",
            params![version_id],
            |r| r.get(0),
        )?;
        let snap: StudyVersionSnapshot = serde_json::from_slice(&bytes)?;
        Ok((info, snap))
    })
}
