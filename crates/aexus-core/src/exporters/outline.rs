mod scope;
use crate::db::{read_study, snapshot_study_workbook, AexusDatabase};
use crate::models::{AexusDocument, Excerpt, StudySet};
use aexus_mind::Workbook;
use anyhow::{Context, Result};
use rusqlite::Connection;
pub use scope::{
    export_study_outline_configured, export_study_outline_scoped, scoped_study_workbook,
};
use serde::de::DeserializeOwned;
use std::io::Write;
use std::path::Path;

pub(super) struct StudyOutline {
    pub(super) study: StudySet,
    pub(super) book: Workbook,
    pub(super) documents: Vec<AexusDocument>,
    pub(super) excerpts: Vec<Excerpt>,
    virtual_sources: Vec<(String, String, String)>,
}

fn records<T: DeserializeOwned>(conn: &Connection, sql: &str, study_id: &str) -> Result<Vec<T>> {
    let mut statement = conn.prepare(sql)?;
    let mut records = Vec::new();
    for row in statement.query_map([study_id], |r| r.get::<_, String>(0))? {
        records.push(serde_json::from_str(&row?)?);
    }
    Ok(records)
}

fn virtual_sources(
    conn: &Connection,
    study: Option<&str>,
    document: Option<&str>,
) -> Result<Vec<(String, String, String)>> {
    let mut stmt=conn.prepare("SELECT m.excerpt_id,m.group_id,m.document_id FROM virtual_excerpt_members m
        WHERE (?1 IS NULL OR m.study_set_id=?1) AND (?2 IS NULL OR EXISTS(
        SELECT 1 FROM virtual_excerpt_members a WHERE a.group_id=m.group_id AND a.study_set_id=m.study_set_id AND a.document_id=?2))")?;
    let rows = stmt.query_map(rusqlite::params![study, document], |r| {
        Ok((r.get(0)?, r.get(1)?, r.get(2)?))
    })?;
    Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
}

impl StudyOutline {
    pub(super) fn protect_output(&self, db: &AexusDatabase, out: &Path) -> Result<()> {
        let parent = out
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        std::fs::create_dir_all(parent)?;
        let full = parent
            .canonicalize()?
            .join(out.file_name().context("missing export file name")?);
        let target = if full.try_exists()? {
            full.canonicalize()?
        } else {
            full
        };
        if let Ok(source_db) = db.db_path.canonicalize() {
            anyhow::ensure!(source_db != target, "export would overwrite the library");
        }
        for managed in [db.managed_documents_dir(), db.media_dir()] {
            if let Ok(dir) = managed.canonicalize() {
                anyhow::ensure!(
                    !target.starts_with(dir),
                    "export would replace a managed library asset"
                );
            }
        }
        for document in &self.documents {
            for raw in std::iter::once(document.file_path.as_str())
                .chain(document.original_file_path.as_deref())
                .filter(|s| !s.is_empty())
            {
                if let Ok(file) = Path::new(raw).canonicalize() {
                    anyhow::ensure!(
                        !target.starts_with(file),
                        "export would replace a source document"
                    );
                }
            }
        }
        Ok(())
    }
    pub(super) fn read(db: &AexusDatabase, id: &str) -> Result<Self> {
        db.with_conn(|conn| {
            let tx = conn.transaction()?;
            let study = read_study(&tx, id)?.context("找不到学习集")?;
            let book = snapshot_study_workbook(&tx, &study)?;
            let excerpts = records(&tx, "SELECT payload_json FROM excerpts WHERE study_set_id=?1
                ORDER BY document_id,page_index,created_at,id", id)?;
            let documents = records(&tx, "SELECT d.payload_json FROM documents d WHERE d.id IN (
                SELECT value FROM study_sets s, json_each(s.payload_json,'$.documentIDs') WHERE s.id=?1
                UNION SELECT document_id FROM excerpts WHERE study_set_id=?1) ORDER BY d.title,d.id", id)?;
            let virtual_sources=virtual_sources(&tx,Some(id),None)?;
            tx.commit()?;
            Ok(Self { study, book, documents, excerpts,virtual_sources })
        })
    }
}

pub(super) fn write_file(out: &Path, bytes: &[u8]) -> Result<()> {
    let parent = out
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    std::fs::create_dir_all(parent)?;
    let mut file = tempfile::NamedTempFile::new_in(parent)?;
    file.write_all(bytes)?;
    if let Ok(existing) = std::fs::metadata(out) {
        file.as_file().set_permissions(existing.permissions())?;
    }
    file.as_file().sync_all()?;
    file.persist(out)
        .with_context(|| format!("写入 {}", out.display()))?;
    Ok(())
}
