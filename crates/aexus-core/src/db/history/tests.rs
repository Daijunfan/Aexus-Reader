mod row_snapshots;

use crate::models::{AexusDocument, DocumentFormat, TocItem};
use crate::{toc, AexusDatabase};
use anyhow::{Context, Result};
use lopdf::{dictionary, Document, Object, Stream};
use rusqlite::params;
use serde_json::json;
use std::path::Path;

#[derive(Debug, PartialEq)]
struct OutlineState {
    payload: String,
    updated_at: f64,
    virtual_toc: Option<String>,
    custom_toc: Option<String>,
}

fn state(db: &AexusDatabase, id: &str) -> Result<OutlineState> {
    db.with_conn(|conn| {
        Ok(conn.query_row(
            "SELECT payload_json,updated_at,
             (SELECT value FROM app_kv WHERE key='virtual_toc.v1.' || ?1),
             (SELECT value FROM app_kv WHERE key='custom_toc.' || ?1)
             FROM documents WHERE id=?1",
            [id],
            |row| Ok(OutlineState {
                payload: row.get(0)?, updated_at: row.get(1)?,
                virtual_toc: row.get(2)?, custom_toc: row.get(3)?,
            }),
        )?)
    })
}

fn item(id: &str) -> TocItem {
    TocItem { id: id.into(), title: id.into(), page_index: 0, level: 0, anchor: None, children: Vec::new() }
}

fn fixture(path: &Path) -> Result<(AexusDatabase, AexusDocument)> {
    let db = AexusDatabase::open_in_memory()?;
    let mut document = AexusDocument::new("Outline", path.to_string_lossy(), DocumentFormat::Pdf, 1, 0);
    document.updated_at = 1_000.0;
    document.custom_toc = Some(vec![item("payload")]);
    db.upsert_document(&document)?;
    Ok((db, document))
}

fn effective(db: &AexusDatabase, id: &str) -> Result<Vec<TocItem>> {
    let document = db.get_document(id)?.context("missing outline document")?;
    toc::effective_toc(db, &document)
}

fn write_outline_free_pdf(path: &Path) -> Result<()> {
    let mut pdf = Document::with_version("1.5");
    let pages = pdf.new_object_id();
    let contents = pdf.add_object(Stream::new(dictionary! {}, Vec::new()));
    let page = pdf.add_object(dictionary! {
        "Type" => "Page", "Parent" => pages, "Contents" => contents,
        "MediaBox" => vec![0.into(), 0.into(), 600.into(), 800.into()],
        "Resources" => dictionary! {},
    });
    pdf.objects.insert(pages, dictionary! {
        "Type" => "Pages", "Kids" => vec![Object::Reference(page)], "Count" => 1,
    }.into());
    let catalog = pdf.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
    pdf.trailer.set("Root", catalog);
    pdf.save(path)?;
    Ok(())
}

#[test]
fn outline_insert_replace_and_reset_restore_effective_trees_on_undo_redo() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("outline-free.pdf");
    write_outline_free_pdf(&path)?;
    for action in ["insert", "replace", "reset"] {
        for existing_override in [false, true] {
            let (db, document) = fixture(&path)?;
            db.set_kv(&format!("custom_toc.{}", document.id), &serde_json::to_string(&[item("legacy")])?)?;
            if existing_override {
                db.set_kv(
                    &format!("virtual_toc.v1.{}", document.id),
                    &json!({"version": 1, "items": [item("virtual")], "nativeField": {"keep": true}}).to_string(),
                )?;
            }
            let before = state(&db, &document.id)?;
            let before_items = effective(&db, &document.id)?;
            db.enable_offline_history("Edit document outline")?;
            let edited = match action {
                "insert" => toc::insert_toc_item(&db, &document.id, document.updated_at, "Added".into(), 0)?,
                "replace" => toc::replace_toc_items(
                    &db, toc::capture_toc_snapshot(&db, &document.id)?, vec![item("replacement")],
                )?,
                "reset" => toc::reset_toc(&db, &document.id, document.updated_at)?,
                _ => unreachable!(),
            };
            let after = state(&db, &document.id)?;
            assert_ne!(before, after);
            assert_eq!(effective(&db, &document.id)?, edited.items);
            if action == "reset" { assert!(edited.items.is_empty()); }
            assert_eq!(db.offline_history_status()?["undoCount"], 1);
            assert_eq!(db.undo_offline()?["applied"], true);
            assert_eq!(state(&db, &document.id)?, before);
            assert_eq!(effective(&db, &document.id)?, before_items);
            assert_eq!(db.redo_offline()?["applied"], true);
            assert_eq!(state(&db, &document.id)?, after);
            assert_eq!(effective(&db, &document.id)?, edited.items);
        }
    }
    Ok(())
}

#[test]
fn outline_setting_preimages_survive_replace_upsert_and_delete_without_tracking_preferences() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let legacy = "custom_toc.document";
    let virtual_key = "virtual_toc.v1.document";
    let legacy_before = "\n[ ]\n";
    let virtual_before = r#" { "version" : 1, "items" : [] } "#;
    let ignored = [
        "theme", "backup.directory", "customXtoc.document", "virtualXtoc.v1.document",
        "virtual_toc.v2.document", "CUSTOM_TOC.document", "custom_toc",
    ];
    db.set_kv(legacy, legacy_before)?;
    db.set_kv(virtual_key, virtual_before)?;
    for key in ignored { db.set_kv(key, "before")?; }
    db.enable_offline_history("Edit outline settings")?;
    db.with_transaction(|conn| {
        conn.execute("INSERT OR REPLACE INTO app_kv(key,value) VALUES(?1,'intermediate')", [legacy])?;
        conn.execute(
            "INSERT INTO app_kv(key,value) VALUES(?1,'after') ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            [legacy],
        )?;
        conn.execute("DELETE FROM app_kv WHERE key=?1", [virtual_key])?;
        conn.execute("INSERT INTO app_kv(key,value) VALUES(?1,'temporary')", [virtual_key])?;
        conn.execute("DELETE FROM app_kv WHERE key=?1", [virtual_key])?;
        for key in ignored {
            conn.execute("UPDATE app_kv SET value='after' WHERE key=?1", [key])?;
        }
        Ok(())
    })?;
    let recorded: Vec<String> = db.with_conn(|conn| {
        let mut query = conn.prepare(
            "SELECT json_extract(row_key,'$.key') FROM cli_history_rows WHERE table_name='app_kv' ORDER BY row_key",
        )?;
        let rows = query.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    })?;
    assert_eq!(recorded, vec![legacy.to_owned(), virtual_key.to_owned()]);
    assert_eq!(db.offline_history_status()?["undoCount"], 1);
    assert_eq!(db.undo_offline()?["applied"], true);
    assert_eq!(db.get_kv(legacy)?.as_deref(), Some(legacy_before));
    assert_eq!(db.get_kv(virtual_key)?.as_deref(), Some(virtual_before));
    for key in ignored { assert_eq!(db.get_kv(key)?.as_deref(), Some("after")); }
    assert_eq!(db.redo_offline()?["applied"], true);
    assert_eq!(db.get_kv(legacy)?.as_deref(), Some("after"));
    assert_eq!(db.get_kv(virtual_key)?, None);
    Ok(())
}

#[test]
fn a_later_outline_setting_conflict_rolls_back_the_document_and_history_entry() -> Result<()> {
    for prefix in ["custom_toc.", "virtual_toc.v1."] {
        let (db, document) = fixture(Path::new("not-opened.pdf"))?;
        let key = format!("{prefix}{}", document.id);
        db.set_kv(&key, "before")?;
        let before = state(&db, &document.id)?;
        db.enable_offline_history("Edit document outline")?;
        db.with_transaction(|conn| {
            // Record the setting first, so Undo restores the document before it
            // reaches the conflicting setting and must roll that restoration back.
            conn.execute("UPDATE app_kv SET value='after' WHERE key=?1", [&key])?;
            conn.execute(
                "UPDATE documents SET updated_at=2000,payload_json=json_set(payload_json,
                 '$.updatedAt',2000,'$.customToc',json(?1)) WHERE id=?2",
                params![serde_json::to_string(&[item("after")])?, document.id],
            )?;
            Ok(())
        })?;
        let after = state(&db, &document.id)?;
        db.with_conn(|conn| {
            // Simulate a committed write from an unrecorded handle.
            conn.execute("DELETE FROM cli_history_context", [])?;
            conn.execute("UPDATE app_kv SET value='concurrent' WHERE key=?1", [&key])?;
            Ok(())
        })?;
        let concurrent = state(&db, &document.id)?;
        let error = db.undo_offline().expect_err("a changed outline setting must conflict");
        assert_eq!(error.to_string(), "撤销冲突：app_kv 中的记录已由其他操作修改，操作历史保持不变");
        assert_eq!(state(&db, &document.id)?, concurrent);
        let status = db.offline_history_status()?;
        assert_eq!(status["undoCount"], 1);
        assert_eq!(status["redoCount"], 0);
        db.set_kv(&key, "after")?;
        assert_eq!(db.undo_offline()?["applied"], true);
        assert_eq!(state(&db, &document.id)?, before);
        assert_eq!(db.redo_offline()?["applied"], true);
        assert_eq!(state(&db, &document.id)?, after);
    }
    Ok(())
}

#[test]
fn recording_rejects_outline_key_renames_without_restricting_other_settings() -> Result<()> {
    for (from, to) in [
        ("custom_toc.document", "plain.destination"),
        ("plain.source", "virtual_toc.v1.document"),
    ] {
        let db = AexusDatabase::open_in_memory()?;
        db.set_kv(from, "original")?;
        db.enable_offline_history("Edit outline settings")?;
        let error = db.with_transaction(|conn| {
            conn.execute("UPDATE app_kv SET key=?1 WHERE key=?2", params![to, from])?;
            Ok(())
        }).expect_err("renaming a recorded outline setting must be explicit delete/insert");
        assert!(error.to_string().contains("cannot rename outline setting keys"));
        assert_eq!(db.get_kv(from)?.as_deref(), Some("original"));
        assert_eq!(db.get_kv(to)?, None);
        db.set_kv("preference.old", "kept")?;
        db.with_conn(|conn| {
            conn.execute("UPDATE app_kv SET key='preference.new' WHERE key='preference.old'", [])?;
            Ok(())
        })?;
        assert_eq!(db.get_kv("preference.new")?.as_deref(), Some("kept"));
        assert_eq!(db.offline_history_status()?["undoCount"], 0);
    }
    Ok(())
}

#[test]
fn replay_rejects_settings_outside_the_outline_namespaces_and_mismatched_row_keys() -> Result<()> {
    for wrong_key in [false, true] {
        let db = AexusDatabase::open_in_memory()?;
        db.set_kv("theme", "after")?;
        db.enable_offline_history("Edit outline settings")?;
        db.set_kv("custom_toc.document", "after")?;
        db.with_conn(|conn| {
            if wrong_key {
                conn.execute(
                    "UPDATE cli_history_rows SET row_key=json_object('key','theme'),
                     after_row=json_object('key','theme','value','after') WHERE table_name='app_kv'", [],
                )?;
            } else {
                conn.execute(
                    "UPDATE cli_history_rows SET before_row=json_object('key','theme','value','before')
                     WHERE table_name='app_kv'", [],
                )?;
            }
            Ok(())
        })?;
        let error = db.undo_offline().expect_err("history cannot restore unrelated preferences");
        assert!(error.to_string().contains(if wrong_key { "非目录设置" } else { "设置键不一致" }));
        assert_eq!(db.get_kv("theme")?.as_deref(), Some("after"));
        assert_eq!(db.get_kv("custom_toc.document")?.as_deref(), Some("after"));
        assert_eq!(db.offline_history_status()?["undoCount"], 1);
    }
    Ok(())
}

#[test]
fn maximum_workbook_revision_rejects_undo_without_changing_document_workbook_or_stack() -> Result<()> {
    use crate::models::StudySet;
    use aexus_mind::{Sheet, Topic, Workbook};

    let (db, document) = fixture(Path::new("not-opened.pdf"))?;
    let study = StudySet::new("History", vec![document.id.clone()]);
    let workbook = Workbook::single_sheet(Sheet::new("History", Topic::new("Root")));
    db.create_study_with_workbook(&study, &workbook)?;
    db.enable_offline_history("Edit workbook and document")?;
    db.with_transaction(|conn| {
        // Undo reaches this row after restoring the document, so overflow must
        // also roll back an earlier replay write, not just skip the workbook.
        conn.execute(
            "UPDATE study_mind_maps SET revision=?1 WHERE study_set_id=?2",
            params![i64::MAX, study.id],
        )?;
        conn.execute(
            "UPDATE documents SET updated_at=2000,
             payload_json=json_set(payload_json,'$.updatedAt',2000) WHERE id=?1",
            [&document.id],
        )?;
        Ok(())
    })?;
    let recorded_revision: i64 = db.with_conn(|conn| {
        Ok(conn.query_row(
            "SELECT json_extract(after_row,'$.revision') FROM cli_history_rows
             WHERE table_name='study_mind_maps'", [], |row| row.get(0),
        )?)
    })?;
    assert_eq!(recorded_revision, i64::MAX);
    let document_before = state(&db, &document.id)?;
    let workbook_before: (i64, String) = db.with_conn(|conn| {
        Ok(conn.query_row(
            "SELECT revision,payload_json FROM study_mind_maps WHERE study_set_id=?1",
            [&study.id], |row| Ok((row.get(0)?, row.get(1)?)),
        )?)
    })?;
    let stack_before = db.offline_history_status()?;
    assert_eq!(stack_before["undoCount"], 1);
    let error = db.undo_offline().expect_err("undo revision must not overflow");
    assert_eq!(error.to_string(), "撤销版本超出范围");
    assert_eq!(state(&db, &document.id)?, document_before);
    let workbook_after: (i64, String) = db.with_conn(|conn| {
        Ok(conn.query_row(
            "SELECT revision,payload_json FROM study_mind_maps WHERE study_set_id=?1",
            [&study.id], |row| Ok((row.get(0)?, row.get(1)?)),
        )?)
    })?;
    assert_eq!(workbook_after, workbook_before);
    assert_eq!(db.offline_history_status()?, stack_before);
    Ok(())
}
