use crate::exporters::{export_notebook_package, verify_export_package};
use crate::{AexusDatabase, StudySet};
use aexus_mind::{Sheet, TaskInfo, Topic, Workbook};
use anyhow::{Context, Result};
use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use rusqlite::params;
use serde_json::{json, Value};
use std::fs::{self, File};
use std::io::Read;
use zip::ZipArchive;

const UNSAFE_INTEGER: i64 = 9_007_199_254_740_993;

struct Fixture {
    // Close SQLite before deleting the directory on Windows.
    db: AexusDatabase,
    study: StudySet,
    directory: tempfile::TempDir,
}

fn task_topic(title: &str, progress: i64) -> Topic {
    let mut topic = Topic::new(title);
    topic.task = Some(TaskInfo { progress, ..TaskInfo::default() });
    topic
}

impl Fixture {
    fn new() -> Result<Self> {
        let directory = tempfile::tempdir()?;
        let db = AexusDatabase::open(directory.path().join("reader.sqlite"))?;
        let study = StudySet::new("Task integer archive", Vec::new());
        let mut root = task_topic("Root", i64::MAX);
        root.children.push(task_topic("Legacy numeric child", i64::MIN));
        root.extras.insert("task".into(), json!({"progress": "vendor value"}));
        root.native_fields.insert("vendor".into(), json!({
            "task": {"progress": "do not parse this"}, "position": {"x": "opaque"},
        }));
        let mut sheet = Sheet::new("Tasks", root);
        let mut floating = task_topic("Floating", UNSAFE_INTEGER);
        floating.children.push(task_topic("Safe floating child", 50));
        sheet.floating.push(floating);
        let book = Workbook::single_sheet(sheet);
        db.create_study_with_workbook(&study, &book)?;
        let (revision, _) = db.get_study_workbook(&study.id)?.context("saved workbook")?;
        let wire_book: Workbook = serde_json::from_slice(&serde_json::to_vec(&book)?)?;
        db.save_study_workbook(&study.id, &wire_book, Some(revision))?;
        Ok(Self { db, study, directory })
    }

    fn raw(&self) -> Result<String> {
        self.db.with_conn(|conn| Ok(conn.query_row(
            "SELECT payload_json FROM study_mind_maps WHERE study_set_id=?",
            [&self.study.id], |row| row.get(0),
        )?))
    }

    fn replace_raw(&self, book: &Value) -> Result<()> {
        self.db.with_conn(|conn| {
            conn.execute("UPDATE study_mind_maps SET payload_json=? WHERE study_set_id=?",
                params![book.to_string(), self.study.id])?;
            Ok(())
        })
    }
}

fn member(zip: &mut ZipArchive<File>, name: &str) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    zip.by_name(name)?.read_to_end(&mut bytes)?;
    Ok(bytes)
}

fn embedded_workbook(bundle: &Value) -> Result<Value> {
    let encoded = bundle["xmindWorkbook"].as_str().context("missing embedded workbook")?;
    Ok(serde_json::from_slice(&STANDARD.decode(encoded)?)?)
}

#[test]
fn study_package_keeps_lossless_cross_tasks_and_emits_native_integer_tasks() -> Result<()> {
    let fixture = Fixture::new()?;
    let mut raw: Value = serde_json::from_str(&fixture.raw()?)?;
    assert_eq!(raw["sheets"][0]["root"]["task"]["progress"], json!(i64::MAX.to_string()));
    // Historical integer payloads and native CGPoint arrays remain valid raw carriers.
    raw["sheets"][0]["root"]["children"][0]["task"]["progress"] = json!(i64::MIN);
    raw["sheets"][0]["root"]["position"] = json!([12.5, -3.0]);
    fixture.replace_raw(&raw)?;
    let before = fixture.raw()?;
    let output = fixture.directory.path().join("tasks.marginpkg");
    export_notebook_package(&fixture.db, Some(&fixture.study.id), None, false, false, &output)?;
    verify_export_package(&output)?;
    assert_eq!(fixture.raw()?, before, "export must not migrate or mutate the database");

    let mut zip = ZipArchive::new(File::open(output)?)?;
    let native_bytes = member(&mut zip, "studyset.json")?;
    let cross_bytes = member(&mut zip, "studyset-cross.json")?;
    let manifest: Value = serde_json::from_slice(&member(&mut zip, "manifest.json")?)?;
    let native: Value = serde_json::from_slice(&native_bytes)?;
    let cross: Value = serde_json::from_slice(&cross_bytes)?;
    assert_eq!(manifest["payloadSHA256"], crate::sha256_hex(&native_bytes));
    assert_eq!(manifest["crossPayloadSHA256"], crate::sha256_hex(&cross_bytes));
    assert_eq!(cross["workbook"], raw);
    assert_eq!(embedded_workbook(&cross)?, raw);
    let book = embedded_workbook(&native)?;
    assert_eq!(book, native["workbook"]);
    for (pointer, expected) in [
        ("/sheets/0/root/task/progress", i64::MAX),
        ("/sheets/0/root/children/0/task/progress", i64::MIN),
        ("/sheets/0/floating/0/task/progress", UNSAFE_INTEGER),
        ("/sheets/0/floating/0/children/0/task/progress", 50),
    ] {
        assert_eq!(book.pointer(pointer).and_then(Value::as_i64), Some(expected));
    }
    for pointer in [
        "/sheets/0/root/position", "/sheets/0/root/vendor", "/sheets/0/root/extras/task",
    ] {
        assert_eq!(book.pointer(pointer), raw.pointer(pointer), "{pointer}");
    }
    Ok(())
}

#[test]
fn invalid_raw_task_progress_does_not_replace_an_existing_package() -> Result<()> {
    let fixture = Fixture::new()?;
    let mut raw: Value = serde_json::from_str(&fixture.raw()?)?;
    raw["sheets"][0]["root"]["task"]["progress"] = json!("+9007199254740993");
    fixture.replace_raw(&raw)?;
    let before = fixture.raw()?;
    let output = fixture.directory.path().join("existing.marginpkg");
    fs::write(&output, b"existing complete package")?;
    assert!(export_notebook_package(
        &fixture.db, Some(&fixture.study.id), None, false, false, &output,
    ).is_err());
    assert_eq!(fs::read(&output)?, b"existing complete package");
    assert_eq!(fixture.raw()?, before);
    Ok(())
}
