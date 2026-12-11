use super::*;
use crate::models::{now_millis, StudySet};
use crate::AexusDatabase;
use aexus_mind::{Sheet, Topic, Workbook};
use anyhow::{Context, Result};
use rusqlite::{params, Connection};
use serde_json::{json, Value};

mod roundtrip;
mod scopes;
mod view;
mod isolation;
mod rollback;
mod review;
mod continuation;
mod continuation_links;
mod native_guards;
mod materialization;
mod frame_extensions;
mod layout;
mod layout_boundaries;
mod layout_membership;
mod layout_failure;

const DETAILS: &str = "aexus.margin.nodeDetails";
const LEGACY: &str = "aexus.margin.legacyNodeID";

struct Fixture {
    db: AexusDatabase,
    study: StudySet,
    revision: i64,
    book: Workbook,
    scope: StudyHistoryScope,
}

fn populate(db: &AexusDatabase) -> Result<(StudySet, i64, Workbook)> {
    let study = StudySet::new("History fixture", Vec::new());
    let mut root = Topic::new("Original");
    root.notes = "original body".into();
    root.extras.insert(LEGACY.into(), json!(format!("legacy-{}", study.id)));
    root.extras.insert(DETAILS.into(), json!({
        "title": "Original", "bodyText": "original body", "comments": [],
        "tags": [], "colorIndex": 2, "createdAt": 12.125, "updatedAt": 13.125,
        "unknownNative": {"large": i64::MAX, "keep": ["opaque", true]}
    }));
    let first = Sheet::new("First", root);
    let mut second = Sheet::new("Second", Topic::new("Second root"));
    second.foreign_id = Some(format!("foreign-{}", second.id));
    let mut book = Workbook::new(vec![first, second]);
    book.metadata.insert("activeSheetId".into(), json!(book.sheets[0].id));
    book.metadata.insert("unrelated".into(), json!({"keep": [1, 2, 3]}));
    book.resources.insert("unused.bin".into(), "AAECAw==".into());
    db.create_study_with_workbook(&study, &book)?;
    let (revision, book) = db.get_study_workbook(&study.id)?.context("materialized fixture")?;
    Ok((study, revision, book))
}

fn fixture() -> Result<Fixture> {
    let db = AexusDatabase::open_in_memory()?;
    let (study, revision, book) = populate(&db)?;
    let scope = db.open_study_history(&study.id)?;
    Ok(Fixture { db, study, revision, book, scope })
}

fn title_edit(book: &Workbook, title: &str) -> StudyHistoryEdit {
    let sheet = &book.sheets[0];
    let topic = &sheet.root;
    StudyHistoryEdit::CardTitle {
        sheet_id: sheet.id.clone(),
        topic_id: topic.id.clone(),
        expected_title: topic.title.clone(),
        expected_native: topic.extras.get(DETAILS)
            .and_then(|details| details["title"].as_str())
            .map(|title| StudyNativeTitleExpectation {
                node_id: topic.extras.get(LEGACY).and_then(Value::as_str)
                    .unwrap_or(&topic.id).to_owned(),
                title: title.to_owned(),
            }),
        next_title: title.into(),
    }
}

fn save_title(
    f: &Fixture, revision: i64, book: &Workbook, title: &str,
    coalesce: Option<&StudyHistoryToken>,
) -> Result<RecordedWorkbookCommit> {
    Ok(f.db.save_study_workbook_recorded(
        &f.scope, &title_edit(book, title), revision, coalesce,
    )?)
}

fn token(receipt: &RecordedWorkbookCommit) -> Result<&StudyHistoryToken> {
    Ok(&receipt.history.as_ref().context("recorded history token")?.token)
}

fn native_id(book: &Workbook) -> &str {
    book.sheets[0].root.extras[LEGACY].as_str().expect("legacy fixture identity")
}

#[derive(Debug, Clone, PartialEq)]
struct NativeState {
    indexed_time: f64,
    payload: String,
}

fn native_state(db: &AexusDatabase, id: &str) -> Result<NativeState> {
    db.with_conn(|conn| {
        Ok(conn.query_row(
            "SELECT updated_at,payload_json FROM mindmap_nodes WHERE id=?1",
            [id], |row| Ok(NativeState { indexed_time: row.get(0)?, payload: row.get(1)? }),
        )?)
    })
}

fn native_body(db: &AexusDatabase, id: &str, body: &str, time: f64) -> Result<NativeState> {
    let mut payload: Value = serde_json::from_str(&native_state(db, id)?.payload)?;
    payload["bodyText"] = json!(body);
    payload["updatedAt"] = json!(time);
    let raw = format!("\n{}\t", serde_json::to_string(&payload)?);
    db.with_conn(|conn| {
        conn.execute("UPDATE mindmap_nodes SET payload_json=?2,updated_at=?3 WHERE id=?1",
            params![id, raw, time])?;
        Ok(())
    })?;
    native_state(db, id)
}

fn current(db: &AexusDatabase, study: &str) -> Result<(i64, Workbook)> {
    db.get_study_workbook(study)?.context("existing history workbook")
}

fn active(book: &Workbook) -> Option<&str> {
    book.metadata.get("activeSheetId").and_then(Value::as_str)
}

fn assert_active(book: &Workbook, sheet_id: &str) {
    let sheet = book.sheets.iter().find(|sheet| sheet.id == sheet_id).expect("selected sheet exists");
    assert!(active(book) == Some(sheet.id.as_str())
        || sheet.foreign_id.as_deref().is_some_and(|id| active(book) == Some(id)));
}

fn query_strings(conn: &Connection, sql: &str) -> Result<Vec<String>> {
    let mut query = conn.prepare(sql)?;
    let rows = query.query_map([], |row| row.get(0))?
        .collect::<rusqlite::Result<Vec<String>>>()?;
    Ok(rows)
}

fn assert_capture_idle(db: &AexusDatabase) -> Result<()> {
    db.with_conn(|conn| {
        for table in [
            "graph_history_capture_context", "graph_history_capture_prior",
            "graph_history_capture_rows", "graph_history_capture_cards",
        ] {
            let exists: bool = conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_temp_master WHERE type='table' AND name=?1)",
                [table], |row| row.get(0),
            )?;
            if exists {
                let count: i64 = conn.query_row(
                    &format!("SELECT count(*) FROM temp.{table}"), [], |row| row.get(0),
                )?;
                assert_eq!(count, 0, "{table} must not retain a capture draft");
            }
        }
        Ok(())
    })
}

fn save_book(
    f: &Fixture, source: &Workbook, submitted: &Workbook, revision: i64, group: &str,
) -> StudyHistoryResult<RecordedWorkbookCommit> {
    f.db.save_study_workbook_recorded(
        &f.scope, &StudyHistoryEdit::Workbook {
            source: Box::new(source.clone()), workbook: Box::new(submitted.clone()),
            history_group_id: group.into(),
        }, revision, None,
    )
}
