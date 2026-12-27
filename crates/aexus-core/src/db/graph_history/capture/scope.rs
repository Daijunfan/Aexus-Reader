use super::super::types::StudyHistoryError;
use crate::db::history::rows::RowChange;
use anyhow::{ensure, Result};
use rusqlite::{Connection, OptionalExtension};
use serde_json::Value;
use std::collections::HashSet;

pub(super) fn validate(
    conn: &Connection, study: &str, records_study: bool, changes: &[RowChange],
) -> Result<()> {
    let mut captured_cards = HashSet::new();
    let mut captured_excerpts = HashSet::new();
    for change in changes {
        ensure!(super::TABLES.contains(&change.table.as_str()), StudyHistoryError::ScopeMismatch);
        if change.table == "study_sets" {
            ensure!(
                records_study && change.before.is_some() && change.after.is_some(),
                StudyHistoryError::ScopeMismatch,
            );
        }
        let key: Value = serde_json::from_str(&change.key)?;
        let key = key.as_object().ok_or(StudyHistoryError::ScopeMismatch)?;
        for raw in [&change.before, &change.after].into_iter().flatten() {
            let row: Value = serde_json::from_str(raw)?;
            // A primary-key rewrite cannot masquerade as a replacement of the old identity.
            ensure!(
                key.iter().all(|(name, value)| row.get(name) == Some(value)),
                StudyHistoryError::RowConflict { table: change.table.clone(), key: change.key.clone() },
            );
            if change.table != "review_undo" && change.table != "native_geometry" {
                let owner = if change.table == "study_sets" { "id" } else { "study_set_id" };
                ensure!(row[owner].as_str() == Some(study), StudyHistoryError::ScopeMismatch);
            }
            if change.table == "study_sets" {
                let payload = row["payload_json"].as_str().ok_or(StudyHistoryError::ScopeMismatch)?;
                let payload: Value = serde_json::from_str(payload)?;
                ensure!(payload["id"].as_str() == Some(study), StudyHistoryError::ScopeMismatch);
            }
            if change.table == "flashcards" {
                let id = row["id"].as_str().ok_or(StudyHistoryError::ScopeMismatch)?;
                captured_cards.insert(id.to_owned());
            }
            if change.table == "excerpts" {
                let id = row["id"].as_str().ok_or(StudyHistoryError::ScopeMismatch)?;
                captured_excerpts.insert(id.to_owned());
            }
            if change.table == "native_geometry" {
                ensure!(
                    row["table_name"].as_str() == Some("excerpts") && row["row_id"].as_str().is_some(),
                    StudyHistoryError::ScopeMismatch,
                );
            }
        }
    }
    let mut query = conn.prepare("SELECT card_id FROM graph_history_capture_cards")?;
    let cards = query.query_map([], |row| row.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(query);
    let mut owner = conn.prepare("SELECT study_set_id FROM flashcards WHERE id=?1")?;
    for card in cards {
        let actual: Option<String> = owner.query_row([&card], |row| row.get(0)).optional()?;
        let allowed = actual.as_deref().map_or_else(
            || captured_cards.contains(&card),
            |actual| actual == study,
        );
        ensure!(allowed, StudyHistoryError::ScopeMismatch);
    }
    let mut query = conn.prepare("SELECT table_name,row_id FROM graph_history_capture_geometry")?;
    let geometries = query.query_map([], |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(query);
    let mut excerpt_owner = conn.prepare("SELECT study_set_id FROM excerpts WHERE id=?1")?;
    for (table_name, row_id) in geometries {
        ensure!(table_name == "excerpts", StudyHistoryError::ScopeMismatch);
        let actual: Option<String> = excerpt_owner.query_row([&row_id], |row| row.get(0)).optional()?;
        let allowed = actual.as_deref().map_or_else(
            || captured_excerpts.contains(&row_id),
            |actual| actual == study,
        );
        ensure!(allowed, StudyHistoryError::ScopeMismatch);
    }
    Ok(())
}
