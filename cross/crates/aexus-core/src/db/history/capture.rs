use super::rows::{self, RowEncoding};
use anyhow::{ensure, Result};
use rusqlite::{params, Connection};

pub(in crate::db) struct EventSql {
    pub action: &'static str,
    pub prefix: &'static str,
    pub key: String,
    pub before: String,
    pub after: String,
}

pub(in crate::db) struct TableSql {
    /// Body of a BEFORE INSERT trigger; the caller supplies activation and scope policy.
    pub before_insert: String,
    pub events: [EventSql; 3],
}

/// Share persisted-row projections without coupling independent history state machines.
/// The private prior table must have (table_name TEXT PRIMARY KEY, payload TEXT).
pub(in crate::db) fn table_sql(
    conn: &Connection, table: &str, prior_table: &str, encoding: RowEncoding,
) -> Result<TableSql> {
    ensure!(!prior_table.is_empty() && prior_table.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_'),
        "无效的历史前像表");
    let columns = rows::columns(conn, table)?;
    let old = rows::object(&columns.all, "OLD.", encoding);
    let current = rows::object(&columns.all, "", encoding);
    let lookup = columns.keys.iter().map(|column| format!("\"{column}\" IS NEW.\"{column}\""))
        .collect::<Vec<_>>().join(" AND ");
    // NEW can retain a JSON subtype or a numeric form that SQLite stores differently.
    let stored = format!("(SELECT {current} FROM {table} WHERE {lookup})");
    let prior = format!("(SELECT payload FROM {prior_table} WHERE table_name='{table}')");
    let before_insert = format!(
        "DELETE FROM {prior_table} WHERE table_name='{table}';
         INSERT INTO {prior_table}(table_name,payload) SELECT '{table}',{current} FROM {table} WHERE {lookup};"
    );
    let new_key = rows::object(&columns.keys, "NEW.", encoding);
    let old_key = rows::object(&columns.keys, "OLD.", encoding);
    Ok(TableSql {
        before_insert,
        events: [
            EventSql { action: "INSERT", prefix: "NEW.", key: new_key.clone(), before: prior, after: stored.clone() },
            EventSql { action: "UPDATE", prefix: "NEW.", key: new_key, before: old.clone(), after: stored },
            EventSql { action: "DELETE", prefix: "OLD.", key: old_key, before: old, after: "NULL".into() },
        ],
    })
}

type ContextRow = (i64, Option<String>, Option<String>);

pub(in crate::db) struct CliContext {
    rows: Option<Vec<ContextRow>>,
}

/// Pause an already enabled CLI recorder within the caller's transaction.
/// On an operation error, the outer transaction must roll back, restoring this context.
pub(in crate::db) fn pause_cli(conn: &Connection) -> Result<CliContext> {
    ensure!(!conn.is_autocommit(), "暂停历史记录需要事务");
    let exists: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_temp_master WHERE type='table' AND name='cli_history_context')",
        [], |row| row.get(0),
    )?;
    if !exists { return Ok(CliContext { rows: None }); }
    let mut query = conn.prepare("SELECT rowid,entry_id,label FROM temp.cli_history_context ORDER BY rowid")?;
    let rows = query.query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(query);
    conn.execute("DELETE FROM temp.cli_history_context", [])?;
    Ok(CliContext { rows: Some(rows) })
}

/// Resume only after the independent operation and its index/canonical work succeeded.
pub(in crate::db) fn resume_cli(conn: &Connection, paused: CliContext) -> Result<()> {
    ensure!(!conn.is_autocommit(), "恢复历史记录需要事务");
    if let Some(rows) = paused.rows {
        let count: i64 = conn.query_row("SELECT COUNT(*) FROM temp.cli_history_context", [], |row| row.get(0))?;
        ensure!(count == 0, "暂停期间历史记录上下文已变化");
        let mut insert = conn.prepare("INSERT INTO temp.cli_history_context(rowid,entry_id,label) VALUES(?1,?2,?3)")?;
        for (rowid, entry, label) in rows { insert.execute(params![rowid, entry, label])?; }
    }
    Ok(())
}
