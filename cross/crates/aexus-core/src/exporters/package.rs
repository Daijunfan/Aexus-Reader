//! Portable study and document package entry points.

mod archive;
mod assets;
mod geometry;
mod history;
mod import;
mod manifest;
mod snapshot;
mod standalone;
mod validation;
mod verify;
mod writer;

use crate::db::{self, AexusDatabase};
use crate::models::{now_millis, AexusDocument, StudySet};
use anyhow::{anyhow, ensure, Context, Result};
use rusqlite::Connection;
use serde_json::Value;
use std::fs::{self, File};
use std::io;
use std::path::Path;
use zip::ZipArchive;

use archive::{archive_names, directory_archive};
use import::import_study_archive;
use writer::write_study_package;

pub use verify::verify_export_package;

pub(super) fn export_package(
    db: &AexusDatabase,
    study_set_id: &str,
    out_path: &Path,
) -> Result<()> {
    export_notebook_package(db, Some(study_set_id), None, true, true, out_path)
}
pub fn export_notebook_package(
    db: &AexusDatabase,
    study_id: Option<&str>,
    doc_id: Option<&str>,
    include_documents: bool,
    include_history: bool,
    out_path: &Path,
) -> Result<()> {
    let study_set_id = match (study_id, doc_id) {
        (Some(id), None) if !id.is_empty() => id,
        (None, Some(id)) if !id.is_empty() => {
            return standalone::export(db, id, include_documents, include_history, out_path)
        }
        _ => return Err(anyhow!("请指定唯一的学习集或文档")),
    };
    write_study_package(
        db,
        study_set_id,
        include_documents,
        include_history,
        out_path,
        None,
    )
    .map(|_| ())
}

pub fn export_study_opkg_with_options(
    db: &AexusDatabase,
    study_id: &str,
    out: &Path,
    include_documents: bool,
    anki: &super::anki::AnkiStudyExportOptions,
) -> Result<Value> {
    // The native protocol includes versions by default when it includes source documents.
    write_study_package(
        db,
        study_id,
        include_documents,
        include_documents,
        out,
        Some(anki),
    )
}

#[derive(Clone, Copy, Default)]
pub(super) struct Destination<'a> {
    pub(super) folder: Option<&'a str>,
    pub(super) title: Option<&'a str>,
}

impl<'a> Destination<'a> {
    pub(super) fn new(folder: Option<&'a str>, title: Option<&'a str>) -> Self {
        Self {
            folder: folder.map(str::trim).filter(|s| !s.is_empty()),
            title: title.map(str::trim).filter(|s| !s.is_empty()),
        }
    }
    pub(super) fn validate(self, conn: &Connection) -> Result<()> {
        if let Some(id) = self.folder {
            let exists: bool = conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM folders WHERE id=?)",
                [id],
                |r| r.get(0),
            )?;
            ensure!(exists, "destination folder no longer exists");
        }
        Ok(())
    }
    fn update(self, title: &mut String, folder: &mut Option<String>) -> bool {
        let changed = self.title.is_some_and(|t| t != title.as_str())
            || self.folder.is_some_and(|f| Some(f) != folder.as_deref());
        if let Some(t) = self.title {
            *title = t.to_owned();
        }
        if let Some(f) = self.folder {
            *folder = Some(f.to_owned());
        }
        changed
    }
    fn study(self, conn: &Connection, mut row: StudySet) -> Result<StudySet> {
        if self.update(&mut row.title, &mut row.folder_id) {
            row.updated_at = now_millis();
            db::write_study(conn, &row)?;
        }
        Ok(row)
    }
    fn document(self, conn: &Connection, mut row: AexusDocument) -> Result<AexusDocument> {
        if self.update(&mut row.title, &mut row.folder_id) {
            row.updated_at = now_millis();
            db::write_document(conn, &row)?;
        }
        Ok(row)
    }
}

pub(super) fn import_package(db: &AexusDatabase, path: &Path) -> Result<StudySet> {
    match import_as(db, path, Destination::default(), true)? {
        ImportedNotebookPackage::Study(study) => Ok(*study),
        ImportedNotebookPackage::Document(_) => anyhow::bail!("expected a study package"),
    }
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(tag = "kind", content = "value", rename_all = "camelCase")]
pub enum ImportedNotebookPackage {
    Study(Box<StudySet>),
    Document(Box<AexusDocument>),
}

impl From<StudySet> for ImportedNotebookPackage {
    fn from(study: StudySet) -> Self {
        Self::Study(Box::new(study))
    }
}

pub fn import_notebook_package(db: &AexusDatabase, path: &Path) -> Result<ImportedNotebookPackage> {
    import_notebook_package_with_options(db, path, None, None)
}

pub fn import_notebook_package_with_options(
    db: &AexusDatabase,
    path: &Path,
    folder_id: Option<&str>,
    title: Option<&str>,
) -> Result<ImportedNotebookPackage> {
    import_as(db, path, Destination::new(folder_id, title), false)
}

fn import_as(
    db: &AexusDatabase,
    path: &Path,
    destination: Destination<'_>,
    study_only: bool,
) -> Result<ImportedNotebookPackage> {
    let extension = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default();
    if extension.eq_ignore_ascii_case("marginnotes") || extension.eq_ignore_ascii_case("mn4") {
        return super::import_legacy_marginnotes_sqlite_with_options(
            db,
            path,
            destination.folder,
            destination.title,
        )
        .map(ImportedNotebookPackage::from);
    }
    if let Some(format) = super::outline_import::OutlineFormat::from_extension(extension) {
        if !fs::symlink_metadata(path)?.is_dir() {
            return super::outline_import::import(db, path, format, destination)
                .map(ImportedNotebookPackage::from);
        }
    }
    let temp = tempfile::tempdir()?;
    let archived = temp
        .path()
        .join(path.file_name().context("missing input file name")?);
    if fs::symlink_metadata(path)?.is_dir() {
        directory_archive(path)?.persist(&archived)?;
    } else if extension.eq_ignore_ascii_case("json") {
        standalone::json_zip(path)?.persist(&archived)?;
    } else {
        io::copy(&mut File::open(path)?, &mut File::create(&archived)?)?;
    }
    let mut zip = ZipArchive::new(File::open(&archived)?)?;
    let entries = archive_names(&mut zip)?;
    let is_study = entries.contains("studyset.json");
    let is_document = entries.contains("document.json");
    ensure!(
        !(is_study && is_document),
        "package has conflicting notebook owners"
    );
    if entries.contains("opkg-manifest.json") {
        verify_export_package(&archived)?;
    }
    if is_document {
        ensure!(!study_only, "expected a study package");
        return standalone::import(db, zip, destination).map(|doc| ImportedNotebookPackage::Document(Box::new(doc)));
    }
    if is_study {
        return import_study_archive(db, zip, destination).map(ImportedNotebookPackage::from);
    }
    ensure!(
        entries.contains("collection.anki21")
            || entries.contains("collection.anki2")
            || entries.contains("collection.anki21b"),
        "unrecognized notebook package"
    );
    drop(zip);
    let imported =
        crate::anki_import::import_apkg(db, &archived, destination.folder, destination.title)?;
    let study = db
        .get_study_set(&imported.study_set_id)?
        .context("imported Anki study is unavailable")?;
    Ok(study.into())
}
