use anyhow::Result;
use rusqlite::Connection;

/// Connection-local facts outlive individual IPC calls, but never a database connection.
pub(super) fn initialize(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TEMP TABLE IF NOT EXISTS graph_history_scopes(
            scope_id TEXT PRIMARY KEY NOT NULL,
            study_id TEXT NOT NULL
        );
        CREATE TEMP TABLE IF NOT EXISTS graph_history_entries(
            entry_id TEXT PRIMARY KEY NOT NULL,
            scope_id TEXT NOT NULL,
            ordinal INTEGER NOT NULL,
            head TEXT NOT NULL,
            group_key TEXT NOT NULL,
            undone INTEGER NOT NULL DEFAULT 0 CHECK(undone IN (0,1)),
            UNIQUE(scope_id,ordinal)
        );
        CREATE TEMP TABLE IF NOT EXISTS graph_history_rows(
            entry_id TEXT NOT NULL,
            ordinal INTEGER NOT NULL,
            table_name TEXT NOT NULL,
            row_key TEXT NOT NULL,
            before_row TEXT,
            after_row TEXT,
            PRIMARY KEY(entry_id,table_name,row_key),
            UNIQUE(entry_id,ordinal)
        );",
    )?;
    Ok(())
}

pub(super) fn exists(conn: &Connection) -> Result<bool> {
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_temp_master
         WHERE type='table' AND name='graph_history_scopes')",
        [], |row| row.get(0),
    )?)
}
