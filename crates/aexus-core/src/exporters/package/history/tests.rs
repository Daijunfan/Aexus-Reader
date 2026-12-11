use super::{capture_history, HistorySnapshot};
use super::super::export_notebook_package;
use crate::models::{NotebookVersionInfo, StudySet};
use crate::{versions, AexusDatabase};
use anyhow::{Context, Result};
use rusqlite::params;
use serde_json::Value;
use std::io::{Cursor, Read};
use zip::{ZipArchive, ZipWriter};

struct Fixture {
    // Drop the SQLite connection before removing its files on Windows.
    db: AexusDatabase,
    study: StudySet,
    directory: tempfile::TempDir,
}

impl Fixture {
    fn new() -> Result<Self> {
        let directory = tempfile::tempdir()?;
        let db = AexusDatabase::open(directory.path().join("reader.sqlite"))?;
        let study = StudySet::new("first title", Vec::new());
        db.upsert_study_set(&study)?;
        Ok(Self { db, study, directory })
    }

    fn save(&self, note: &str) -> Result<NotebookVersionInfo> {
        versions::save_study_version(&self.db, &self.study.id, "manual", note)
    }

    fn capture(&self) -> Result<HistorySnapshot> {
        self.db.with_transaction(|conn| capture_history(conn, &self.study.id, "study"))
    }

    fn object(&self, digest: &str) -> Result<Vec<u8>> {
        self.db.with_conn(|conn| {
            Ok(conn.query_row(
                "SELECT bytes FROM notebook_version_objects WHERE hash=?",
                [digest],
                |row| row.get(0),
            )?)
        })
    }
}

fn archive(snapshot: &HistorySnapshot) -> Result<ZipArchive<Cursor<Vec<u8>>>> {
    let mut writer = ZipWriter::new(Cursor::new(Vec::new()));
    snapshot.write_to(&mut writer)?;
    Ok(ZipArchive::new(Cursor::new(writer.finish()?.into_inner()))?)
}

fn read_member(zip: &mut ZipArchive<Cursor<Vec<u8>>>, name: &str) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    zip.by_name(name)?.read_to_end(&mut bytes)?;
    Ok(bytes)
}

#[test]
fn captured_history_survives_database_changes_and_removal() -> Result<()> {
    let mut fixture = Fixture::new()?;
    let first = fixture.save("first captured note")?;
    fixture.study.title = "second title".into();
    fixture.db.upsert_study_set(&fixture.study)?;
    let second = fixture.save("second captured note")?;
    assert_ne!(first.digest, second.digest);
    let first_bytes = fixture.object(&first.digest)?;
    let second_bytes = fixture.object(&second.digest)?;
    let snapshot = fixture.capture()?;
    let frozen_digests = snapshot.digests();

    let mut changed_info = first.clone();
    changed_info.note = "changed after capture".into();
    fixture.db.with_transaction(|conn| {
        conn.execute(
            "UPDATE notebook_version_objects SET bytes=? WHERE hash=?",
            params![b"changed after capture".as_slice(), first.digest],
        )?;
        conn.execute(
            "UPDATE notebook_versions SET info_json=? WHERE id=?",
            params![serde_json::to_string(&changed_info)?, first.id],
        )?;
        conn.execute("DELETE FROM notebook_version_refs WHERE version_id=?", [&second.id])?;
        conn.execute("DELETE FROM notebook_versions WHERE id=?", [&second.id])?;
        conn.execute("DELETE FROM notebook_version_objects WHERE hash=?", [&second.digest])?;
        Ok(())
    })?;
    assert_ne!(fixture.object(&first.digest)?, first_bytes);
    drop(fixture);

    // No database connection or original database files remain at this point.
    let mut zip = archive(&snapshot)?;
    assert_eq!(zip.len(), frozen_digests.len());
    for (name, digest) in &frozen_digests {
        assert_eq!(crate::sha256_hex(&read_member(&mut zip, name)?), *digest);
    }
    assert_eq!(
        read_member(&mut zip, &format!("History/Objects/{}", first.digest))?,
        first_bytes,
    );
    assert_eq!(
        read_member(&mut zip, &format!("History/Objects/{}", second.digest))?,
        second_bytes,
    );
    let index: Value = serde_json::from_slice(&read_member(&mut zip, "History/cross-index.json")?)?;
    let entries = index["versions"].as_array().context("missing captured versions")?;
    assert_eq!(entries.len(), 2);
    assert!(entries.iter().any(|v| v["info"]["id"] == first.id && v["info"]["note"] == "first captured note"));
    assert!(entries.iter().any(|v| v["info"]["id"] == second.id && v["info"]["note"] == "second captured note"));
    Ok(())
}

#[test]
fn shared_version_object_is_written_once_without_losing_versions() -> Result<()> {
    let fixture = Fixture::new()?;
    let first = fixture.save("first version")?;
    let second = fixture.save("same content, separate version")?;
    assert_ne!(first.id, second.id);
    assert_eq!(first.digest, second.digest);

    let snapshot = fixture.capture()?;
    let mut zip = archive(&snapshot)?;
    let mut object_names = Vec::new();
    for index in 0..zip.len() {
        let member = zip.by_index(index)?;
        if member.name().starts_with("History/Objects/") {
            object_names.push(member.name().to_owned());
        }
    }
    assert_eq!(object_names, vec![format!("History/Objects/{}", first.digest)]);
    let index: Value = serde_json::from_slice(&read_member(&mut zip, "History/cross-index.json")?)?;
    let entries = index["versions"].as_array().context("missing captured versions")?;
    assert_eq!(entries.len(), 2);
    assert!(entries.iter().any(|v| v["info"]["id"] == first.id));
    assert!(entries.iter().any(|v| v["info"]["id"] == second.id));
    Ok(())
}

#[test]
fn corrupt_history_never_publishes_or_replaces_export_target() -> Result<()> {
    let fixture = Fixture::new()?;
    let version = fixture.save("corruption regression")?;
    fixture.db.with_conn(|conn| {
        conn.execute(
            "UPDATE notebook_version_objects SET bytes=? WHERE hash=?",
            params![b"invalid object contents".as_slice(), version.digest],
        )?;
        Ok(())
    })?;
    let target = fixture.directory.path().join("history.marginpkg");
    let export = || export_notebook_package(
        &fixture.db, Some(&fixture.study.id), None, false, true, &target,
    );
    let error = export().expect_err("corrupt history must reject export");
    assert!(error.to_string().contains("版本对象内容校验失败"));
    assert!(!target.exists());

    let previous = b"existing export must remain unchanged";
    std::fs::write(&target, previous)?;
    let error = export().expect_err("corrupt history must reject replacement");
    assert!(error.to_string().contains("版本对象内容校验失败"));
    assert_eq!(std::fs::read(&target)?, previous);
    Ok(())
}
