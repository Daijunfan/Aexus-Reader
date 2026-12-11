use super::files::{self, SourceFiles};
use super::types::{require, FoldExportErrorKind, FoldExportRequest};
use crate::db::{write_document, write_study, AexusDatabase};
use crate::models::{AexusDocument, PdfReadingFold, StudySet};
use crate::pdf_engine::PdfExportWork;
use crate::preferences::PreferenceCatalog;
use anyhow::{Context, Result};
use rusqlite::{Connection, TransactionBehavior};
use std::path::{Path, PathBuf};

mod documents;
mod records;

pub(super) struct Snapshot {
    pub document: AexusDocument,
    pub study: Option<StudySet>,
    pub folds: Vec<PdfReadingFold>,
    pub storage_root: PathBuf,
    pub protected_paths: Vec<PathBuf>,
    documents: Vec<AexusDocument>,
    records: records::Records,
    settings: Vec<(&'static str, String)>,
}

pub(super) fn protected_paths(conn: &Connection, root: &Path) -> Result<Vec<PathBuf>> {
    let mut query = conn.prepare("SELECT file_path,CASE WHEN json_valid(payload_json) THEN json_extract(payload_json,'$.filePath') END,CASE WHEN json_valid(payload_json) THEN json_extract(payload_json,'$.originalFilePath') END FROM documents")?;
    let mut paths = std::collections::BTreeSet::new();
    for row in query.query_map([], |row| Ok((row.get::<_, String>(0)?, row.get::<_, Option<String>>(1)?, row.get::<_, Option<String>>(2)?)))? {
        let (source, payload_source, original) = row?;
        for path in [Some(source), payload_source, original].into_iter().flatten().filter(|path| !path.is_empty()) {
            paths.insert(files::absolute_source(root, &path)?);
        }
    }
    Ok(paths.into_iter().collect())
}

impl Snapshot {
    pub(super) fn capture(
        db: &AexusDatabase, request: &FoldExportRequest, work: &PdfExportWork,
    ) -> Result<Self> {
        let root = db.storage_root();
        let storage_root = std::path::absolute(if root.as_os_str().is_empty() { Path::new(".") } else { &root })?;
        db.with_conn(|conn| {
            let tx = conn.transaction_with_behavior(TransactionBehavior::Deferred)?;
            work.check()?;
            let document = documents::document(&tx, &request.document_id)?;
            let study = request.study_set_id.as_deref()
                .map(|id| documents::study(&tx, id, &document.id)).transpose()?;
            let saved = document.pdf_reading_folds.as_deref().unwrap_or_default();
            let folds = if let Some(id) = request.fold_id {
                let matching = saved.iter().filter(|fold| uuid::Uuid::parse_str(&fold.id).ok() == Some(id)).collect::<Vec<_>>();
                require(!matching.is_empty(), FoldExportErrorKind::Unavailable, "Selected fold not found")?;
                require(matching.len() == 1, FoldExportErrorKind::Conflict, "Duplicate fold identity")?;
                vec![matching[0].clone()]
            } else {
                saved.to_vec()
            };
            let records = records::Records::capture(&tx, &document.id, study.as_ref().map(|s| s.id.as_str()), work)?;
            let mut settings = Vec::new();
            for key in ["reader.extended-note-mode", "reader.extended-note-margin-width"] {
                if let Some(value) = PreferenceCatalog::get_in(&tx, key)? { settings.push((key, value)); }
            }
            let documents = documents::dependencies(&tx, document.clone(), work)?;
            let protected_paths = protected_paths(&tx, &storage_root)?;
            tx.commit()?;
            Ok(Self { document, study, folds, storage_root, protected_paths, documents, records, settings })
        })
    }

    pub(super) fn install(
        &self, stage: &AexusDatabase, directory: &Path, sources: &mut SourceFiles, work: &PdfExportWork,
    ) -> Result<()> {
        let mut documents = self.documents.clone();
        for (index, document) in documents.iter_mut().enumerate() {
            work.check()?;
            if document.virtual_pdf.is_none() {
                let source = files::absolute_source(&self.storage_root, &document.file_path)?;
                sources.remember(&source)?;
                let target = directory.join(format!("source-{index}.pdf"));
                files::copy_file(&source, &target, work)?;
                document.file_path = target.to_str().context("Invalid temporary source path")?.to_owned();
            }
            document.original_file_path = None;
        }
        sources.verify(work)?;
        stage.with_transaction(|conn| {
            for document in &documents {
                work.check()?;
                write_document(conn, document)?;
            }
            if let Some(study) = &self.study { write_study(conn, study)?; }
            self.records.install(conn, work)?;
            for (key, value) in &self.settings { PreferenceCatalog::set_in(conn, key, value)?; }
            Ok(())
        })
    }

    pub(super) fn take_notes(&mut self) -> Vec<serde_json::Value> {
        std::mem::take(&mut self.records.notes)
    }
}

/// Only the private export database is changed; public virtual-document edit
/// guards must not reject replacing this frozen intermediate with physical pages.
pub(super) fn stage_source(stage: &AexusDatabase, source: &AexusDocument, path: &Path, pages: usize) -> Result<()> {
    let mut document = source.clone();
    document.file_path = path.to_str().context("Invalid temporary source path")?.to_owned();
    document.page_count = i32::try_from(pages)?;
    document.virtual_pdf = None;
    document.original_file_path = None;
    stage.with_transaction(|conn| write_document(conn, &document))
}

#[cfg(test)]
mod tests;
