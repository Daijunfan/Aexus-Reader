use super::types::{
    EntryKind, HistoryDirection, StudyHistoryCommit, StudyHistoryError, StudyHistoryScope, StudyHistoryToken,
};
use crate::db::history::rows::RowChange;
use anyhow::{ensure, Result};
use rusqlite::{params, Connection, OptionalExtension};

mod publish;
mod schema;

/// The mounted editor retains at most forty logical entries, independently of other editors.
const HISTORY_CAPACITY: i64 = 40;

pub(super) struct StoredEntry {
    pub(super) id: String,
    pub(super) kind: EntryKind,
    pub(super) changes: Vec<RowChange>,
    head: String,
}

struct Header {
    id: String,
    head: String,
    group: String,
    undone: bool,
}

pub(super) fn open(conn: &Connection, study: &str) -> Result<StudyHistoryScope> {
    schema::initialize(conn)?;
    let scope = StudyHistoryScope(uuid::Uuid::new_v4().to_string());
    conn.execute(
        "INSERT INTO graph_history_scopes(scope_id,study_id) VALUES(?1,?2)",
        params![scope.as_str(), study],
    )?;
    Ok(scope)
}

pub(super) fn close(conn: &Connection, scope: &StudyHistoryScope) -> Result<()> {
    study(conn, scope)?;
    conn.execute(
        "DELETE FROM graph_history_rows WHERE entry_id IN
         (SELECT entry_id FROM graph_history_entries WHERE scope_id=?1)",
        [scope.as_str()],
    )?;
    conn.execute("DELETE FROM graph_history_entries WHERE scope_id=?1", [scope.as_str()])?;
    conn.execute("DELETE FROM graph_history_scopes WHERE scope_id=?1", [scope.as_str()])?;
    Ok(())
}

pub(super) fn study(conn: &Connection, scope: &StudyHistoryScope) -> Result<String> {
    ensure!(schema::exists(conn)?, StudyHistoryError::Expired);
    let owner: Option<String> = conn.query_row(
        "SELECT study_id FROM graph_history_scopes WHERE scope_id=?1",
        [scope.as_str()],
        |row| row.get(0),
    ).optional()?;
    Ok(owner.ok_or(StudyHistoryError::Expired)?)
}

fn header(conn: &Connection, scope: &StudyHistoryScope, token: &StudyHistoryToken) -> Result<Header> {
    study(conn, scope)?;
    let (id, head) = token.as_str().split_once(':').ok_or(StudyHistoryError::Expired)?;
    let row: Option<(String, String, String, bool)> = conn.query_row(
        "SELECT scope_id,head,group_key,undone FROM graph_history_entries WHERE entry_id=?1",
        [id],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
    ).optional()?;
    let (owner, current_head, group, undone) = row.ok_or(StudyHistoryError::Expired)?;
    ensure!(owner == scope.as_str(), StudyHistoryError::ScopeMismatch);
    ensure!(head == current_head, StudyHistoryError::Superseded);
    Ok(Header { id: id.to_owned(), head: current_head, group, undone })
}

fn top(conn: &Connection, scope: &StudyHistoryScope, direction: HistoryDirection) -> Result<Option<String>> {
    let sql = match direction {
        HistoryDirection::Undo =>
            "SELECT entry_id FROM graph_history_entries WHERE scope_id=?1 AND undone=0 ORDER BY ordinal DESC LIMIT 1",
        HistoryDirection::Redo =>
            "SELECT entry_id FROM graph_history_entries WHERE scope_id=?1 AND undone=1 ORDER BY ordinal ASC LIMIT 1",
    };
    Ok(conn.query_row(sql, [scope.as_str()], |row| row.get(0)).optional()?)
}

fn require_top(conn: &Connection, scope: &StudyHistoryScope, row: &Header, direction: HistoryDirection) -> Result<()> {
    let expected_undone = direction == HistoryDirection::Redo;
    ensure!(
        row.undone == expected_undone && top(conn, scope, direction)?.as_deref() == Some(row.id.as_str()),
        StudyHistoryError::InvalidEdit { message: "历史记录不在当前方向的栈顶".into() },
    );
    Ok(())
}

fn changes(conn: &Connection, id: &str) -> Result<Vec<RowChange>> {
    let mut query = conn.prepare(
        "SELECT ordinal,table_name,row_key,before_row,after_row
         FROM graph_history_rows WHERE entry_id=?1 ORDER BY ordinal",
    )?;
    let result = query.query_map([id], |row| Ok(RowChange {
        ordinal: row.get(0)?, table: row.get(1)?, key: row.get(2)?,
        before: row.get(3)?, after: row.get(4)?,
    }))?.collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(result)
}

pub(super) fn entry(
    conn: &Connection, scope: &StudyHistoryScope, token: &StudyHistoryToken, direction: HistoryDirection,
) -> Result<StoredEntry> {
    let row = header(conn, scope, token)?;
    require_top(conn, scope, &row, direction)?;
    let kind = EntryKind::from_group(&row.group);
    Ok(StoredEntry { kind, changes: changes(conn, &row.id)?, id: row.id, head: row.head })
}

pub(super) fn publish(
    conn: &Connection, scope: &StudyHistoryScope, group_key: &str, rows: &[RowChange],
    coalesce_with: Option<&StudyHistoryToken>,
) -> Result<Option<StudyHistoryCommit>> {
    publish::publish(conn, scope, group_key, rows, coalesce_with)
}

/// The caller has already guarded and restored all rows in the same transaction.
pub(super) fn restored(
    conn: &Connection, scope: &StudyHistoryScope, entry: &StoredEntry, direction: HistoryDirection,
) -> Result<StudyHistoryToken> {
    let old = StudyHistoryToken(format!("{}:{}", entry.id, entry.head));
    let row = header(conn, scope, &old)?;
    require_top(conn, scope, &row, direction)?;
    let head = uuid::Uuid::new_v4().to_string();
    let count = conn.execute(
        "UPDATE graph_history_entries SET head=?1,undone=?2
         WHERE entry_id=?3 AND scope_id=?4 AND head=?5",
        params![head, direction == HistoryDirection::Undo, row.id, scope.as_str(), row.head],
    )?;
    ensure!(count == 1, StudyHistoryError::Superseded);
    Ok(StudyHistoryToken(format!("{}:{head}", row.id)))
}

/// Rebase only an exactly matching stored workbook endpoint, including its view and revision.
pub(super) fn rebase_row(
    conn: &Connection, scope: &StudyHistoryScope, table: &str, key: &str, old: &str, actual: &str,
) -> Result<()> {
    ensure!(
        table == super::WORKBOOK_TABLE || table == "pdf_extended_notes",
        StudyHistoryError::ScopeMismatch
    );
    let owner = study(conn, scope)?;
    if table == super::WORKBOOK_TABLE {
        let identity: serde_json::Value = serde_json::from_str(key)?;
        ensure!(identity["study_set_id"].as_str() == Some(owner.as_str()), StudyHistoryError::ScopeMismatch);
    } else {
        let row: serde_json::Value = serde_json::from_str(actual)?;
        ensure!(row["study_set_id"].as_str() == Some(owner.as_str()), StudyHistoryError::ScopeMismatch);
    }
    if old == actual { return Ok(()); }
    for side in ["before_row", "after_row"] {
        conn.execute(
            &format!("UPDATE graph_history_rows SET {side}=?1
                WHERE table_name=?2 AND row_key=?3 AND {side}=?4
                AND entry_id IN (SELECT entry_id FROM graph_history_entries WHERE scope_id=?5)"),
            params![actual, table, key, old, scope.as_str()],
        )?;
    }
    Ok(())
}

pub(super) fn rebase_workbook(
    conn: &Connection, scope: &StudyHistoryScope, key: &str, old: &str, actual: &str,
) -> Result<()> {
    rebase_row(conn, scope, super::WORKBOOK_TABLE, key, old, actual)
}

/// A Study replay snapshots its legal live state for the next inverse operation.
/// The caller chooses the domain policy; this function only publishes both exact endpoints.
pub(super) fn replace_study_endpoints(
    conn: &Connection,
    scope: &StudyHistoryScope,
    entry: &StoredEntry,
    direction: HistoryDirection,
    current: &str,
    actual: &str,
) -> Result<()> {
    let owner = study(conn, scope)?;
    let key = super::study_state::key(&owner);
    let (before, after) = match direction {
        HistoryDirection::Undo => (actual, current),
        HistoryDirection::Redo => (current, actual),
    };
    let changed = conn.execute(
        "UPDATE graph_history_rows SET before_row=?1,after_row=?2
         WHERE entry_id=?3 AND table_name='study_sets' AND row_key=?4
         AND entry_id IN (SELECT entry_id FROM graph_history_entries WHERE scope_id=?5)",
        params![before, after, entry.id, key, scope.as_str()],
    )?;
    ensure!(changed == 1, StudyHistoryError::ScopeMismatch);
    Ok(())
}
