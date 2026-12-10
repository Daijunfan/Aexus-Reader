use super::StudyHistoryError;
use aexus_mind::Workbook;
use anyhow::Result;
use rusqlite::Connection;
use serde_json::json;

mod merge;
mod model;
mod ownership;

/// Continue exactly the source-to-submitted intent on this transaction's canonical graph.
/// Neither a new revision nor a freshly hydrated BASE authorizes an unrelated old value.
pub(super) fn compose(
    conn: &Connection,
    study: &str,
    source: &Workbook,
    submitted: &Workbook,
    current: &Workbook,
) -> Result<Workbook> {
    let mut source = model::flatten(source)?;
    let mut submitted = model::flatten(submitted)?;
    let current = model::flatten(current)?;
    let native = ownership::protect(conn, study, &mut source, &mut submitted, &current)?;
    let mut merged = merge::value(Some(&source), Some(&submitted), Some(&current), study)?
        .ok_or_else(|| invalid("工作簿不能被移除"))?;
    native.apply(&mut merged)?;
    model::rebuild(merged)
}

fn invalid(message: &str) -> anyhow::Error {
    StudyHistoryError::InvalidEdit { message: message.to_owned() }.into()
}

fn conflict(study: &str) -> anyhow::Error {
    StudyHistoryError::RowConflict {
        table: "study_mind_maps".into(),
        key: json!({"study_set_id":study}).to_string(),
    }.into()
}

fn native_conflict(table: &str, id: &str) -> anyhow::Error {
    StudyHistoryError::RowConflict {
        table: table.to_owned(),
        key: json!({"id":id}).to_string(),
    }.into()
}
