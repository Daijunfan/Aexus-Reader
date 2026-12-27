use super::*;
use anyhow::ensure;
use serde_json::{json, Value};
use std::collections::BTreeSet;

pub(in crate::db) mod capture;
pub(in crate::db) mod index;
pub(in crate::db) mod rows;

mod toc_settings;
#[cfg(test)]
mod tests;
#[cfg(test)]
#[path = "history/tests/row_helpers.rs"]
mod row_helper_tests;

const TABLES: &[&str] = &["folders","documents","document_pages","study_sets","study_mind_maps","excerpts",
    "virtual_excerpt_pages","virtual_excerpt_members","page_annotations","pdf_extended_notes","native_geometry",
    "mindmap_nodes","mindmap_frames","cross_links","flashcards","card_link_origins","review_logs","review_undo"];

fn schema(conn: &Connection) -> Result<()> {
    conn.execute_batch("CREATE TABLE IF NOT EXISTS cli_history_entries(
            seq INTEGER PRIMARY KEY AUTOINCREMENT,entry_id TEXT UNIQUE NOT NULL,label TEXT NOT NULL,undone INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS cli_history_rows(
            entry_id TEXT NOT NULL REFERENCES cli_history_entries(entry_id) ON DELETE CASCADE,
            table_name TEXT NOT NULL,row_key TEXT NOT NULL,before_row TEXT,after_row TEXT,
            PRIMARY KEY(entry_id,table_name,row_key));")?;
    Ok(())
}

fn install(conn: &Connection, table: &str) -> Result<()> {
    let sql = capture::table_sql(conn, table, "cli_history_prior", rows::RowEncoding::Legacy)?;
    let insert_scope = toc_settings::scope(table, "NEW.");
    conn.execute_batch(&format!("CREATE TEMP TRIGGER IF NOT EXISTS cli_pre_{table} BEFORE INSERT ON main.{table}
        WHEN EXISTS (SELECT 1 FROM cli_history_context) AND {insert_scope} BEGIN
        {} END;", sql.before_insert))?;
    for event in sql.events {
        let capture::EventSql { action, prefix, key, before, after } = event;
        let row_scope = toc_settings::scope(table, prefix);
        let entry = "(SELECT entry_id FROM cli_history_context)";
        let row = format!("entry_id={entry} AND table_name='{table}' AND row_key={key}");
        conn.execute_batch(&format!("CREATE TEMP TRIGGER IF NOT EXISTS cli_{action}_{table} AFTER {action} ON main.{table}
            WHEN EXISTS(SELECT 1 FROM cli_history_context) AND {row_scope} AND {before} IS NOT {after}
            BEGIN
            SELECT RAISE(ABORT,'offline history conflict') WHERE EXISTS(SELECT 1 FROM cli_history_rows WHERE {row} AND after_row IS NOT {before});
            DELETE FROM cli_history_entries WHERE undone=1;
            INSERT INTO cli_history_entries(entry_id,label) SELECT c.entry_id,c.label FROM cli_history_context c
                WHERE NOT EXISTS(SELECT 1 FROM cli_history_entries e WHERE e.entry_id=c.entry_id);
            INSERT INTO cli_history_rows(entry_id,table_name,row_key,before_row,after_row)
                SELECT {entry},'{table}',{key},{before},{after} WHERE NOT EXISTS(SELECT 1 FROM cli_history_rows WHERE {row});
            UPDATE cli_history_rows SET after_row={after} WHERE {row};
            DELETE FROM cli_history_entries WHERE seq IN (SELECT seq FROM cli_history_entries ORDER BY seq DESC LIMIT -1 OFFSET 40);
            END;"))?;
    }
    Ok(())
}

impl AexusDatabase {
    /// Opt one connection into recording an offline user command. Other handles are unaffected.
    pub fn enable_offline_history(&self, action_name: &str) -> Result<()> {
        ensure!(!action_name.trim().is_empty(),"撤销操作缺少标题");
        self.with_transaction(|conn| {
            schema(conn)?;
            conn.execute_batch("PRAGMA recursive_triggers=OFF;
                CREATE TEMP TABLE IF NOT EXISTS cli_history_prior(table_name TEXT PRIMARY KEY,payload TEXT);
                CREATE TEMP TABLE IF NOT EXISTS cli_history_context(entry_id TEXT PRIMARY KEY,label TEXT);
                DELETE FROM cli_history_context; DELETE FROM cli_history_prior;")?;
            for &table in TABLES { install(conn,table)?; }
            install(conn, toc_settings::TABLE)?;
            toc_settings::prevent_key_renames(conn)?;
            conn.execute("INSERT INTO cli_history_context VALUES(?1,?2)",params![uuid::Uuid::new_v4().to_string(),action_name])?;
            Ok(())
        })
    }

    pub fn offline_history_status(&self) -> Result<Value> {
        self.with_transaction(|conn| { schema(conn)?; status(conn,"undo-status",None) })
    }
    pub fn undo_offline(&self) -> Result<Value> { self.history_step(false) }
    pub fn redo_offline(&self) -> Result<Value> { self.history_step(true) }

    fn history_step(&self, redo: bool) -> Result<Value> {
        self.with_transaction(|conn| {
            schema(conn)?;
            conn.execute_batch("CREATE TEMP TABLE IF NOT EXISTS cli_history_context(entry_id TEXT PRIMARY KEY,label TEXT);
                DELETE FROM cli_history_context;")?;
            let action = if redo { "redo" } else { "undo" };
            let candidates = entries(conn,redo)?;
            let Some((id,label)) = candidates.first() else { return status(conn,action,None); };
            let mut query = conn.prepare("SELECT rowid,table_name,row_key,before_row,after_row FROM cli_history_rows
                WHERE entry_id=?1 AND before_row IS NOT after_row ORDER BY rowid")?;
            let mut changes = query.query_map([id], |row| Ok(rows::RowChange {
                ordinal: row.get(0)?, table: row.get(1)?, key: row.get(2)?,
                before: row.get(3)?, after: row.get(4)?,
            }))?.collect::<rusqlite::Result<Vec<_>>>()?;
            drop(query);
            if !redo { changes.reverse(); }
            let mut studies = BTreeSet::new();
            for change in &changes {
                let (table, key) = (&change.table, &change.key);
                let (prior, later) = (&change.before, &change.after);
                toc_settings::validate_change(table, key, prior.as_deref(), later.as_deref())?;
                let (expected,restore) = if redo { (prior,later) } else { (later,prior) };
                let existing = rows::read(conn, table, key, rows::RowEncoding::Legacy)?;
                ensure!(existing.as_ref()==expected.as_ref(),"撤销冲突：{table} 中的记录已由其他操作修改，操作历史保持不变");
                let mut restored: Option<Value> = restore.as_deref().map(serde_json::from_str).transpose()?;
                if let (Some(dest),Some(previous)) = (restored.as_mut(),existing.as_ref()) {
                    if table=="study_mind_maps" || table=="pdf_extended_notes" {
                        let prev: Value = serde_json::from_str(previous)?;
                        let next = prev["revision"].as_i64().unwrap_or(0)
                            .max(dest["revision"].as_i64().unwrap_or(0))
                            .checked_add(1)
                            .context("撤销版本超出范围")?;
                        dest["revision"]=json!(next);
                        if table=="pdf_extended_notes" {
                            if let Some(payload) = dest["payload_json"].as_str() {
                                let mut note: Value=serde_json::from_str(payload)?;
                                note["revision"]=json!(next);
                                dest["payload_json"]=json!(serde_json::to_string(&note)?);
                            }
                        }
                    }
                }
                rows::restore(conn, table, key, restored.as_ref())?;
                if restored.is_some() && (table=="study_mind_maps" || table=="pdf_extended_notes") {
                    let actual = rows::read(conn, table, key, rows::RowEncoding::Legacy)?
                        .ok_or(rusqlite::Error::QueryReturnedNoRows)?;
                    // Only the CLI's adjacent endpoints are rebased by its own state machine.
                    for side in ["before_row","after_row"] {
                        conn.execute(&format!("UPDATE cli_history_rows SET {side}=?1 WHERE table_name=?2 AND row_key=?3 AND {side} IS ?4"),
                            params![actual,table,key,restore])?;
                    }
                }
                index::update(conn,table,key,restored.as_ref(),expected.as_deref(),&mut studies)?;
            }
            index::rebuild_studies(conn, &studies)?;
            conn.execute("UPDATE cli_history_entries SET undone=?1 WHERE entry_id=?2",params![!redo,id])?;
            status(conn,action,Some(label))
        })
    }
}

fn entries(conn: &Connection, undone: bool) -> Result<Vec<(String,String)>> {
    let order = if undone { "ASC" } else { "DESC" };
    let mut q = conn.prepare(&format!("SELECT entry_id,label FROM cli_history_entries e WHERE undone=?1 AND EXISTS
        (SELECT 1 FROM cli_history_rows c WHERE c.entry_id=e.entry_id AND before_row IS NOT after_row) ORDER BY seq {order}"))?;
    let result = q.query_map([undone],|r| Ok((r.get(0)?,r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
    Ok(result)
}

fn status(conn: &Connection, action:&str, applied:Option<&String>) -> Result<Value> {
    let undo: Vec<_>=entries(conn,false)?.into_iter().map(|(_,s)|s).collect();
    let redo: Vec<_>=entries(conn,true)?.into_iter().map(|(_,s)|s).collect();
    Ok(json!({"ok":true,"mode":"offline","action":action,"applied":applied.is_some(),
        "message":applied.map(String::as_str).unwrap_or(""),"canUndo":!undo.is_empty(),"canRedo":!redo.is_empty(),
        "undoCount":undo.len(),"redoCount":redo.len(),"undoActionName":undo.first(),"redoActionName":redo.first(),
        "undoStackNames":undo,"redoStackNames":redo}))
}
