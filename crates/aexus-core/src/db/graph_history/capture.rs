use super::types::{EntryKind, StudyHistoryError};
use crate::db::history::{
    capture::table_sql,
    rows::{RowChange, RowEncoding},
};
use anyhow::{ensure, Result};
use rusqlite::{params, Connection, OptionalExtension};

mod scope;

/// The complete workbook and layout domain write set. FTS is rebuilt separately.
const TABLES: &[&str] = &[
    "study_sets", "study_mind_maps", "mindmap_nodes", "mindmap_frames", "cross_links",
    "excerpts", "virtual_excerpt_members", "pdf_extended_notes", "native_geometry",
    "flashcards", "card_link_origins", "review_undo",
];

fn initialize(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TEMP TABLE IF NOT EXISTS graph_history_capture_context(
            singleton INTEGER PRIMARY KEY CHECK(singleton=1),
            study_id TEXT NOT NULL,
            records_study INTEGER NOT NULL CHECK(records_study IN (0,1)),
            scope_mismatch INTEGER NOT NULL DEFAULT 0
        );
        CREATE TEMP TABLE IF NOT EXISTS graph_history_capture_prior(
            table_name TEXT PRIMARY KEY,payload TEXT
        );
        CREATE TEMP TABLE IF NOT EXISTS graph_history_capture_rows(
            ordinal INTEGER PRIMARY KEY,
            table_name TEXT NOT NULL,
            row_key TEXT NOT NULL,
            before_row TEXT,
            after_row TEXT,
            UNIQUE(table_name,row_key)
        );
        CREATE TEMP TABLE IF NOT EXISTS graph_history_capture_cards(
            card_id TEXT PRIMARY KEY NOT NULL
        );
        CREATE TEMP TABLE IF NOT EXISTS graph_history_capture_geometry(
            table_name TEXT NOT NULL,
            row_id TEXT NOT NULL,
            PRIMARY KEY(table_name,row_id)
        );",
    )?;
    Ok(())
}

fn install(conn: &Connection, table: &str) -> Result<()> {
    let trigger = format!("graph_history_capture_pre_{table}");
    let installed: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_temp_master WHERE type='trigger' AND name=?1)",
        [&trigger], |row| row.get(0),
    )?;
    if installed { return Ok(()); }
    let sql = table_sql(conn, table, "graph_history_capture_prior", RowEncoding::Exact)?;
    conn.execute_batch(&format!(
        "CREATE TEMP TRIGGER {trigger} BEFORE INSERT ON main.{table}
         WHEN EXISTS(SELECT 1 FROM graph_history_capture_context) BEGIN
         {} END;", sql.before_insert,
    ))?;
    for event in sql.events {
        let owner_check = if table == "review_undo" {
            // Keep every observed card ID, including intermediate changes which later cancel.
            [&event.before, &event.after].into_iter().map(|row| format!(
                "INSERT OR IGNORE INTO graph_history_capture_cards(card_id)
                 SELECT json_extract({row},'$.card_id') WHERE {row} IS NOT NULL;"
            )).collect::<String>()
        } else if table == "native_geometry" {
            [&event.before, &event.after].into_iter().map(|row| format!(
                "INSERT OR IGNORE INTO graph_history_capture_geometry(table_name,row_id)
                 SELECT json_extract({row},'$.table_name'),json_extract({row},'$.row_id') WHERE {row} IS NOT NULL;"
            )).collect::<String>()
        } else {
            let owner_field = if table == "study_sets" { "id" } else { "study_set_id" };
            let study_policy = if table == "study_sets" {
                format!(
                    " OR records_study=0 OR {0} IS NULL OR {1} IS NULL
                      OR json_extract(json_extract({0},'$.payload_json'),'$.id') IS NOT study_id
                      OR json_extract(json_extract({1},'$.payload_json'),'$.id') IS NOT study_id",
                    event.before, event.after,
                )
            } else { String::new() };
            format!(
                "UPDATE graph_history_capture_context SET scope_mismatch=1 WHERE
                 ({} IS NOT NULL AND json_extract({},'$.{owner_field}') IS NOT study_id)
                 OR ({} IS NOT NULL AND json_extract({},'$.{owner_field}') IS NOT study_id)
                 {study_policy};",
                event.before, event.before, event.after, event.after,
            )
        };
        conn.execute_batch(&format!(
            "CREATE TEMP TRIGGER graph_history_capture_{}_{table} AFTER {} ON main.{table}
             WHEN EXISTS(SELECT 1 FROM graph_history_capture_context) BEGIN
             INSERT INTO graph_history_capture_rows(table_name,row_key,before_row,after_row)
             SELECT '{table}',{},{},{} WHERE NOT EXISTS(
                 SELECT 1 FROM graph_history_capture_rows WHERE table_name='{table}' AND row_key={});
             UPDATE graph_history_capture_rows SET after_row={}
                 WHERE table_name='{table}' AND row_key={};
             {owner_check}
             END;",
            event.action, event.action, event.key, event.before, event.after,
            event.key, event.after, event.key,
        ))?;
    }
    Ok(())
}

/// Begin one independent capture inside the caller's existing write transaction.
pub(super) fn begin(conn: &Connection, study: &str, kind: EntryKind) -> Result<()> {
    initialize(conn)?;
    let active: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM graph_history_capture_context)", [], |row| row.get(0),
    )?;
    ensure!(!active, StudyHistoryError::InvalidEdit { message: "历史记录不能嵌套".into() });
    for &table in TABLES { install(conn, table)?; }
    conn.execute_batch(
        "DELETE FROM graph_history_capture_prior;
         DELETE FROM graph_history_capture_rows;
         DELETE FROM graph_history_capture_cards;
         DELETE FROM graph_history_capture_geometry;",
    )?;
    conn.execute(
        "INSERT INTO graph_history_capture_context(singleton,study_id,records_study) VALUES(1,?1,?2)",
        params![study, kind == EntryKind::Layout],
    )?;
    Ok(())
}

/// Validate all observed ownership before discarding no-op rows. On failure the caller rolls back.
pub(super) fn finish(conn: &Connection, study: &str) -> Result<Vec<RowChange>> {
    let context: Option<(String, bool, bool)> = conn.query_row(
        "SELECT study_id,scope_mismatch,records_study FROM graph_history_capture_context WHERE singleton=1",
        [], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
    ).optional()?;
    let (owner, mismatch, records_study) = context.ok_or_else(|| StudyHistoryError::InvalidEdit {
        message: "缺少当前历史记录上下文".into(),
    })?;
    ensure!(owner == study && !mismatch, StudyHistoryError::ScopeMismatch);
    let mut query = conn.prepare(
        "SELECT ordinal,table_name,row_key,before_row,after_row
         FROM graph_history_capture_rows ORDER BY ordinal",
    )?;
    let mut changes = query.query_map([], |row| Ok(RowChange {
        ordinal: row.get(0)?, table: row.get(1)?, key: row.get(2)?,
        before: row.get(3)?, after: row.get(4)?,
    }))?.collect::<rusqlite::Result<Vec<_>>>()?;
    drop(query);
    scope::validate(conn, study, records_study, &changes)?;
    changes.retain(|row| row.before != row.after);
    ensure!(
        !records_study || changes.iter().any(|row| row.table == "study_sets"),
        StudyHistoryError::ScopeMismatch,
    );
    conn.execute_batch(
        "DELETE FROM graph_history_capture_context;
         DELETE FROM graph_history_capture_prior;
         DELETE FROM graph_history_capture_rows;
         DELETE FROM graph_history_capture_cards;
         DELETE FROM graph_history_capture_geometry;",
    )?;
    Ok(changes)
}
