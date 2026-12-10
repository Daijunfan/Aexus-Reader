use super::DETAILS;
use crate::db::{HistoryDirection, RecordedWorkbookCommit, StudyHistoryEdit, StudyNativeTitleExpectation};
use crate::{AexusDatabase, StudySet};
use aexus_mind::Workbook;
use anyhow::{Context, Result};
use rusqlite::params;
use serde_json::{json, Value};

const NODE: &str = "legacy-card";

fn projected_card() -> Result<(AexusDatabase, StudySet, i64, Workbook)> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Canvas", vec![]);
    db.upsert_study_set(&study)?;
    let row = json!({
        "id": NODE, "studySetID": study.id, "title": "Original",
        "bodyText": "body", "comments": [], "tags": ["tag"], "colorIndex": 2,
        "createdAt": 1.0, "updatedAt": 2.0
    });
    db.with_conn(|conn| {
        conn.execute("INSERT INTO mindmap_nodes(id,study_set_id,updated_at,payload_json)
            VALUES(?1,?2,2,?3)", params![NODE, study.id, row.to_string()])?;
        Ok(())
    })?;
    let (revision, book) = db.load_or_create_workbook(&study.id)?;
    let card = &book.sheets[0].root.children[0];
    assert_eq!(card.extras["aexusColorIndex"], 2);
    assert_eq!(card.style.fill, None);
    Ok((db, study, revision, book))
}

fn rename(book: &Workbook) -> StudyHistoryEdit {
    let sheet = &book.sheets[0];
    StudyHistoryEdit::CardTitle {
        sheet_id: sheet.id.clone(),
        topic_id: sheet.root.children[0].id.clone(),
        expected_title: "Original".into(),
        expected_native: Some(StudyNativeTitleExpectation {
            node_id: NODE.into(), title: "Original".into(),
        }),
        next_title: "Edited".into(),
    }
}

fn check_receipt(db: &AexusDatabase, study: &StudySet, saved: &RecordedWorkbookCommit) -> Result<()> {
    let (revision, fresh) = db.get_study_workbook(&study.id)?.context("saved workbook")?;
    assert_eq!(revision, saved.revision);
    assert_eq!(fresh, saved.workbook);
    Ok(())
}

#[test]
fn first_recorded_card_title_preserves_inherited_fill_and_all_unrelated_fields() -> Result<()> {
    let (db, study, revision, original) = projected_card()?;
    let scope = db.open_study_history(&study.id)?;
    let saved = db.save_study_workbook_recorded(&scope, &rename(&original), revision, None)?;
    check_receipt(&db, &study, &saved)?;
    let raw: String = db.with_conn(|conn| Ok(conn.query_row(
        "SELECT payload_json FROM mindmap_nodes WHERE id=?1", [NODE], |row| row.get(0),
    )?))?;
    let native: Value = serde_json::from_str(&raw)?;
    assert_eq!(native["title"], "Edited");
    assert!(native["updatedAt"].as_f64().context("native timestamp")? > 2.0);
    let mut expected = original.clone();
    let card = &mut expected.sheets[0].root.children[0];
    card.title = "Edited".into();
    let details = card.extras.get_mut(DETAILS).context("projected card")?;
    details["title"] = json!("Edited");
    details["updatedAt"] = native["updatedAt"].clone();
    assert_eq!(saved.workbook, expected);

    let token = &saved.history.as_ref().context("title token")?.token;
    let undo = db.restore_study_history(&scope, token, HistoryDirection::Undo, saved.revision)?;
    assert_eq!(undo.workbook, original);
    let token = &undo.history.as_ref().context("redo token")?.token;
    let redo = db.restore_study_history(&scope, token, HistoryDirection::Redo, undo.revision)?;
    assert_eq!(redo.workbook, expected);
    Ok(())
}

#[test]
fn native_body_and_title_keep_explicit_fill_until_a_real_recolor() -> Result<()> {
    let (db, study, revision, mut book) = projected_card()?;
    let custom = "#123456";
    book.sheets[0].root.children[0].style.fill = Some(custom.into());
    let revision = db.save_study_workbook(&study.id, &book, Some(revision))?;
    db.with_conn(|conn| {
        conn.execute("UPDATE mindmap_nodes SET updated_at=3,
            payload_json=json_set(payload_json,'$.bodyText','native body','$.updatedAt',3)
            WHERE id=?1", [NODE])?;
        Ok(())
    })?;
    let scope = db.open_study_history(&study.id)?;
    let saved = db.save_study_workbook_recorded(&scope, &rename(&book), revision, None)?;
    check_receipt(&db, &study, &saved)?;
    let card = &saved.workbook.sheets[0].root.children[0];
    assert_eq!(card.style.fill.as_deref(), Some(custom));
    assert_eq!(card.notes, "native body");
    assert_eq!(card.extras[DETAILS]["bodyText"], "native body");

    let mut recolored = saved.workbook;
    recolored.sheets[0].root.children[0].extras.get_mut(DETAILS)
        .context("projected card")?["colorIndex"] = json!(8);
    let (_, fresh) = db.save_study_workbook_canonical(&study.id, &recolored, Some(saved.revision))?;
    let card = &fresh.sheets[0].root.children[0];
    assert_eq!(card.extras["aexusColorIndex"], 8);
    assert_eq!(card.style.fill.as_deref(), Some(crate::tokens::highlight_palette()[8].card_header));
    assert_eq!(card.notes, "native body");
    Ok(())
}
