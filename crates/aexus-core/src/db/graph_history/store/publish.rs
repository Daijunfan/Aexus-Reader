use super::{changes, header, study, top, HISTORY_CAPACITY};
use super::super::types::{
    HistoryDirection, StudyHistoryCommit, StudyHistoryError, StudyHistoryScope, StudyHistoryToken,
};
use crate::db::history::rows::RowChange;
use anyhow::{ensure, Result};
use rusqlite::{params, Connection};
use std::collections::HashMap;

fn combined(previous: &[RowChange], next: &[RowChange]) -> Option<Vec<RowChange>> {
    let mut result = previous.to_vec();
    let mut positions: HashMap<(String, String), usize> = previous.iter().enumerate()
        .map(|(index, row)| ((row.table.clone(), row.key.clone()), index)).collect();
    for row in next {
        let key = (row.table.clone(), row.key.clone());
        if let Some(&index) = positions.get(&key) {
            if result[index].after != row.before { return None; }
            result[index].after = row.after.clone();
        } else {
            positions.insert(key, result.len());
            result.push(row.clone());
        }
    }
    result.retain(|row| row.before != row.after);
    Some(result)
}

fn write_rows(conn: &Connection, id: &str, rows: &[RowChange]) -> Result<()> {
    conn.execute("DELETE FROM graph_history_rows WHERE entry_id=?1", [id])?;
    let mut insert = conn.prepare(
        "INSERT INTO graph_history_rows(entry_id,ordinal,table_name,row_key,before_row,after_row)
         VALUES(?1,?2,?3,?4,?5,?6)",
    )?;
    for (index, row) in rows.iter().enumerate() {
        let ordinal = i64::try_from(index).ok().and_then(|value| value.checked_add(1))
            .ok_or(StudyHistoryError::CapacityExceeded)?;
        insert.execute(params![id, ordinal, row.table, row.key, row.before, row.after])?;
    }
    Ok(())
}

fn clear_redo(conn: &Connection, scope: &StudyHistoryScope) -> Result<()> {
    conn.execute(
        "DELETE FROM graph_history_rows WHERE entry_id IN
         (SELECT entry_id FROM graph_history_entries WHERE scope_id=?1 AND undone=1)",
        [scope.as_str()],
    )?;
    conn.execute(
        "DELETE FROM graph_history_entries WHERE scope_id=?1 AND undone=1",
        [scope.as_str()],
    )?;
    Ok(())
}

fn trim(conn: &Connection, scope: &StudyHistoryScope) -> Result<()> {
    conn.execute(
        "DELETE FROM graph_history_rows WHERE entry_id IN
         (SELECT entry_id FROM graph_history_entries WHERE scope_id=?1
          ORDER BY ordinal DESC LIMIT -1 OFFSET ?2)",
        params![scope.as_str(), HISTORY_CAPACITY],
    )?;
    conn.execute(
        "DELETE FROM graph_history_entries WHERE entry_id IN
         (SELECT entry_id FROM graph_history_entries WHERE scope_id=?1
          ORDER BY ordinal DESC LIMIT -1 OFFSET ?2)",
        params![scope.as_str(), HISTORY_CAPACITY],
    )?;
    Ok(())
}

pub(super) fn publish(
    conn: &Connection, scope: &StudyHistoryScope, group_key: &str, rows: &[RowChange],
    coalesce_with: Option<&StudyHistoryToken>,
) -> Result<Option<StudyHistoryCommit>> {
    study(conn, scope)?;
    let requested = coalesce_with.map(|token| header(conn, scope, token)).transpose()?;
    ensure!(!group_key.is_empty(), StudyHistoryError::InvalidEdit { message: "历史编辑缺少分组身份".into() });
    let rows: Vec<RowChange> = rows.iter().filter(|row| row.before != row.after).cloned().collect();
    if rows.is_empty() { return Ok(None); }
    let mut merged = None;
    let has_redo: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM graph_history_entries WHERE scope_id=?1 AND undone=1)",
        [scope.as_str()], |row| row.get(0),
    )?;
    if let Some(previous) = requested.filter(|row| !row.undone && row.group == group_key && !has_redo) {
        if top(conn, scope, HistoryDirection::Undo)?.as_deref() == Some(previous.id.as_str()) {
            if let Some(rows) = combined(&changes(conn, &previous.id)?, &rows) {
                merged = Some((previous.id, rows));
            }
        }
    }
    clear_redo(conn, scope)?;
    let head = uuid::Uuid::new_v4().to_string();
    let (id, coalesced) = if let Some((id, rows)) = merged {
        write_rows(conn, &id, &rows)?;
        conn.execute("UPDATE graph_history_entries SET head=?1 WHERE entry_id=?2", params![head, id])?;
        (id, true)
    } else {
        let ordinal: i64 = conn.query_row(
            "SELECT COALESCE(MAX(ordinal),0) FROM graph_history_entries WHERE scope_id=?1",
            [scope.as_str()], |row| row.get(0),
        )?;
        let ordinal = ordinal.checked_add(1).ok_or(StudyHistoryError::CapacityExceeded)?;
        let id = uuid::Uuid::new_v4().to_string();
        conn.execute(
            "INSERT INTO graph_history_entries(entry_id,scope_id,ordinal,head,group_key)
             VALUES(?1,?2,?3,?4,?5)",
            params![id, scope.as_str(), ordinal, head, group_key],
        )?;
        write_rows(conn, &id, &rows)?;
        (id, false)
    };
    trim(conn, scope)?;
    Ok(Some(StudyHistoryCommit { token: StudyHistoryToken(format!("{id}:{head}")), coalesced }))
}
