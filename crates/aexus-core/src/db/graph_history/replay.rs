use super::{
    canonical_receipt, current_workbook, edit, history, next_revision, store, study_state, workbook_key,
    EntryKind, HistoryDirection, RecordedWorkbookCommit, StudyHistoryCommit, StudyHistoryError,
    StudyHistoryScope, StudyHistoryToken, WORKBOOK_TABLE,
};
use anyhow::{Context, Result};
use history::rows::{self, RowEncoding};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::collections::BTreeSet;

const EXTENDED_NOTES_TABLE: &str = "pdf_extended_notes";

fn advance_note_revision(dest: &mut Value, previous: &str) -> Result<()> {
    let prev: Value = serde_json::from_str(previous)?;
    let next = prev["revision"]
        .as_i64()
        .unwrap_or(0)
        .max(dest["revision"].as_i64().unwrap_or(0))
        .checked_add(1)
        .context("笔记版本超出范围")?;
    dest["revision"] = json!(next);
    if let Some(payload) = dest["payload_json"].as_str() {
        let mut note: Value = serde_json::from_str(payload)?;
        note["revision"] = json!(next);
        dest["payload_json"] = json!(serde_json::to_string(&note)?);
    }
    Ok(())
}

pub(super) fn restore(
    conn: &Connection,
    scope: &StudyHistoryScope,
    token: &StudyHistoryToken,
    direction: HistoryDirection,
    expected_revision: i64,
) -> Result<RecordedWorkbookCommit> {
    let study = store::study(conn, scope)?;
    let (revision, current) = current_workbook(conn, &study, Some(expected_revision))?;
    let entry = store::entry(conn, scope, token, direction)?;
    let mut plan: Vec<_> = entry.changes.iter().collect();
    plan.sort_by_key(|change| change.ordinal);
    if direction == HistoryDirection::Undo { plan.reverse(); }
    let key = workbook_key(&study);
    let books = plan.iter().filter(|change| change.table == WORKBOOK_TABLE).count();
    anyhow::ensure!(books == 1, "历史记录缺少唯一工作簿端点");
    let study_rows = plan.iter().filter(|change| change.table == study_state::TABLE).count();
    let expected_study_rows = if entry.kind == EntryKind::Layout { 1 } else { 0 };
    anyhow::ensure!(study_rows == expected_study_rows, StudyHistoryError::ScopeMismatch);

    // Validate the entire participating row set before the first write. Native edits
    // need not increment the workbook revision, so the revision guard alone is insufficient.
    let mut live_study = None;
    for change in &plan {
        let expected = match direction {
            HistoryDirection::Undo => change.after.as_deref(),
            HistoryDirection::Redo => change.before.as_deref(),
        };
        if change.table == study_state::TABLE {
            anyhow::ensure!(live_study.is_none(), StudyHistoryError::ScopeMismatch);
            live_study = Some(study_state::guard(conn, &study, &change.key, expected)?);
        } else if !rows::guard(conn, &change.table, &change.key, expected, RowEncoding::Exact)? {
            return Err(StudyHistoryError::RowConflict {
                table: change.table.clone(), key: change.key.clone(),
            }.into());
        }
        if change.table == WORKBOOK_TABLE && change.key != key {
            return Err(StudyHistoryError::ScopeMismatch.into());
        }
    }

    let revision = next_revision(revision)?;
    let cli_context = history::capture::pause_cli(conn)?;
    let mut studies = BTreeSet::new();
    let mut workbook_target = None;
    let mut rebased_notes: Vec<(String, String)> = Vec::new();
    for change in plan {
        let (expected, target) = match direction {
            HistoryDirection::Undo => (change.after.as_deref(), change.before.as_deref()),
            HistoryDirection::Redo => (change.before.as_deref(), change.after.as_deref()),
        };
        if change.table == study_state::TABLE {
            study_state::restore(
                conn, &study, target, live_study.as_deref().context("缺少学习集恢复前像")?,
            )?;
            continue;
        }
        let mut restored: Option<Value> = target.map(serde_json::from_str).transpose()?;
        if change.table == WORKBOOK_TABLE {
            let record = restored.as_mut().context("历史工作簿基线不存在")?;
            let payload = record.get("payload_json").and_then(Value::as_str)
                .context("历史工作簿内容格式无效")?;
            let payload = edit::preserve_active_sheet(conn, payload, &current)?;
            let object = record.as_object_mut().context("历史工作簿行格式无效")?;
            object.insert("revision".into(), json!(revision));
            object.insert("payload_json".into(), Value::String(payload));
            workbook_target = target.map(str::to_owned);
        } else if change.table == EXTENDED_NOTES_TABLE {
            if let (Some(dest), Some(previous)) = (restored.as_mut(), expected) {
                advance_note_revision(dest, previous)?;
                if let Some(old_target) = target {
                    rebased_notes.push((change.key.clone(), old_target.to_owned()));
                }
            }
        }
        rows::restore(conn, &change.table, &change.key, restored.as_ref())?;
        history::index::update(
            conn, &change.table, &change.key, restored.as_ref(), expected, &mut studies,
        )?;
    }
    history::index::rebuild_studies(conn, &studies)?;
    let target = workbook_target.context("缺少历史工作簿前像")?;
    let actual = rows::read(conn, WORKBOOK_TABLE, &key, RowEncoding::Exact)?
        .context("恢复后的工作簿不存在")?;
    store::rebase_row(conn, scope, WORKBOOK_TABLE, &key, &target, &actual)?;
    for (note_key, note_target) in rebased_notes {
        let actual = rows::read(conn, EXTENDED_NOTES_TABLE, &note_key, RowEncoding::Exact)?
            .context("恢复后的扩展笔记不存在")?;
        store::rebase_row(conn, scope, EXTENDED_NOTES_TABLE, &note_key, &note_target, &actual)?;
    }
    if let Some(current) = &live_study {
        let actual = rows::read(conn, study_state::TABLE, &study_state::key(&study), RowEncoding::Exact)?
            .context("恢复后的学习集不存在")?;
        store::replace_study_endpoints(conn, scope, &entry, direction, current, &actual)?;
    }
    let mut receipt = canonical_receipt(conn, &study, revision, None)?;
    if entry.kind == EntryKind::Layout { receipt.study = Some(study_state::read(conn, &study)?); }
    let token = store::restored(conn, scope, &entry, direction)?;
    receipt.history = Some(StudyHistoryCommit { token, coalesced: false });
    history::capture::resume_cli(conn, cli_context)?;
    Ok(receipt)
}
