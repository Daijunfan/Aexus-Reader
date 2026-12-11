//! Native Study snapshot policy used only by recorded Layout entries.
use super::StudyHistoryError;
use crate::db::history::rows::{self, RowEncoding};
use crate::models::{now_millis, MindMapLayoutStyle, StudySet};
use anyhow::{ensure, Context, Result};
use rusqlite::Connection;
use serde_json::{json, Value};

mod ink;
mod notebooks;
mod payload;
mod raw;
#[cfg(test)]
mod tests;

pub(super) const TABLE: &str = "study_sets";

pub(super) fn key(study: &str) -> String { json!({"id": study}).to_string() }

fn conflict(study: &str) -> anyhow::Error {
    StudyHistoryError::RowConflict { table: TABLE.into(), key: key(study) }.into()
}

struct Record {
    row: Value,
    payload: String,
    model: StudySet,
}

fn decode(raw: &str, study: &str) -> Result<Record> {
    let row: Value = serde_json::from_str(raw)?;
    ensure!(row["id"].as_str() == Some(study), StudyHistoryError::ScopeMismatch);
    let payload = row["payload_json"].as_str().context("Study payload is missing")?.to_owned();
    let mut model: StudySet = serde_json::from_str(&payload)?;
    ensure!(model.id == study, StudyHistoryError::ScopeMismatch);
    ensure!(!model.is_trashed && row["is_trashed"].as_i64() == Some(0), conflict(study));
    ensure!(row["title"].as_str() == Some(model.title.as_str())
        && row["folder_id"].as_str() == model.folder_id.as_deref(), conflict(study));
    let stamp = payload::clock(&payload)?;
    let indexed = match &row["updated_at"] {
        Value::Object(value) => value.get("$aexus_sql_real").and_then(Value::as_str)
            .context("Study indexed timestamp is invalid")?.parse::<f64>()?,
        Value::Number(value) => value.to_string().parse::<f64>()?,
        _ => return Err(conflict(study)),
    };
    // Swift writes SQL seconds and JSON milliseconds; Core writes milliseconds to both.
    // The one-time native-index migration cannot cover later writes from a Swift process.
    ensure!(stamp.is_finite() && indexed.is_finite()
        && (stamp == indexed || stamp == indexed * 1000.0), conflict(study));
    ensure!(model.created_at.is_finite() && model.split_ratio.is_finite()
        && model.split_ratio > 0. && model.split_ratio < 1., conflict(study));
    // The receipt is typed, but its clock comes from the raw number, not serde's optional float parser.
    model.updated_at = stamp;
    Ok(Record { row, payload, model })
}

fn stable_columns(row: &Value) -> Result<serde_json::Map<String, Value>> {
    let mut columns = row.as_object().context("Study row is invalid")?.clone();
    columns.remove("payload_json");
    columns.remove("updated_at");
    Ok(columns)
}

/// Allow only proven view/attachment/display changes; return the actual inverse snapshot.
pub(super) fn guard(
    conn: &Connection, study: &str, row_key: &str, expected: Option<&str>,
) -> Result<String> {
    ensure!(row_key == key(study), StudyHistoryError::ScopeMismatch);
    let expected = expected.ok_or_else(|| conflict(study))?;
    let actual = rows::read(conn, TABLE, row_key, RowEncoding::Exact)?
        .ok_or_else(|| conflict(study))?;
    let accepted = (|| -> Result<bool> {
        let (a, b) = (decode(expected, study)?, decode(&actual, study)?);
        Ok(stable_columns(&a.row)? == stable_columns(&b.row)?
            && payload::same_business(&a.payload, &a.model, &b.payload, &b.model)?
            && notebooks::permits(&a.model, &b.model)
            && notebooks::available(conn, &b.model.document_ids)?
            && ink::permits(&a.payload, &b.payload)?)
    })();
    match accepted {
        Ok(true) => Ok(actual),
        Ok(false) => Err(conflict(study)),
        Err(error) if error.downcast_ref::<StudyHistoryError>() == Some(&StudyHistoryError::ScopeMismatch)
            || error.downcast_ref::<rusqlite::Error>().is_some() => Err(error),
        Err(_) => Err(conflict(study)),
    }
}

/// Restore only Study. Other participating rows keep their actual historical clocks.
pub(super) fn restore(
    conn: &Connection, study: &str, target: Option<&str>, current_raw: &str,
) -> Result<()> {
    let target = target.ok_or_else(|| conflict(study))?;
    let mut target = decode(target, study)?;
    let live = decode(current_raw, study)?;
    // Also catch a trigger changing Study during an earlier row's replay.
    ensure!(rows::guard(conn, TABLE, &key(study), Some(current_raw), RowEncoding::Exact)?, conflict(study));
    let ids = notebooks::restored_ids(&target.model, &live.model);
    ensure!(notebooks::available(conn, &ids)?, conflict(study));
    let active = notebooks::restored_active(&target.model, &live.model, &ids)?;
    let layers = ink::restore(conn, &target.payload, &live.payload)?;
    let fields = raw::object(&live.payload)?;
    let attached = if live.model.attached_notebooks.as_ref().is_some_and(|pairs| !pairs.is_empty()) {
        payload::field(&fields, "attachedNotebooks")
    } else {
        None
    };
    let mut restored = payload::patch(
        conn, &target.payload, "$.documentIDs", Some(&serde_json::to_string(&ids)?),
    )?;
    restored = payload::patch(conn, &restored, "$.activeDocumentID",
        Some(&serde_json::to_string(&active)?))?;
    restored = payload::patch(conn, &restored, "$.attachedNotebooks", attached)?;
    restored = payload::patch(conn, &restored, "$.inkLayersByDocument", layers.as_deref())?;
    // Native upsertStudySet generates Date() on every restore; it does not replay the old clock.
    let now = now_millis();
    restored = payload::patch(conn, &restored, "$.updatedAt", Some(&serde_json::to_string(&now)?))?;
    target.row["updated_at"] = json!(now);
    target.row["payload_json"] = Value::String(restored);
    rows::restore(conn, TABLE, &key(study), Some(&target.row))
}

/// Read the actual transaction result for the receipt, never for a typed rewrite.
pub(super) fn read(conn: &Connection, study: &str) -> Result<StudySet> {
    let raw = rows::read(conn, TABLE, &key(study), RowEncoding::Exact)?
        .ok_or_else(|| conflict(study))?;
    Ok(decode(&raw, study)?.model)
}

pub(super) fn guard_layout(
    conn: &Connection, study: &str, expected_style: MindMapLayoutStyle,
) -> Result<()> {
    let current = read(conn, study)?;
    ensure!(current.layout_style == expected_style && notebooks::valid_current(&current)
        && notebooks::available(conn, &current.document_ids)?, conflict(study));
    Ok(())
}
