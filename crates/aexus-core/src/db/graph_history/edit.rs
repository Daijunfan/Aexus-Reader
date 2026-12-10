use super::{StudyHistoryEdit, StudyHistoryError, StudyNativeTitleExpectation};
use crate::{db::excerpt_comments::{exact_topic_mut, row_id}, models::MindMapLayoutStyle};
use aexus_mind::{Sheet, Topic, Workbook};
use anyhow::{Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};

const DETAILS: &str = "aexus.margin.nodeDetails";
const ACTIVE_SHEET: &str = "activeSheetId";

pub(super) enum PreparedEdit {
    Record { workbook: Box<Workbook>, group_key: String, changed: bool },
    Layout { expected_style: MindMapLayoutStyle, style: MindMapLayoutStyle },
    View { active_sheet: String, changed: bool },
}

fn invalid(message: &str) -> anyhow::Error {
    StudyHistoryError::InvalidEdit { message: message.into() }.into()
}

fn native_conflict(id: &str) -> anyhow::Error {
    StudyHistoryError::RowConflict {
        table: "mindmap_nodes".into(), key: json!({"id": id}).to_string(),
    }.into()
}

fn guard_native(
    conn: &Connection, study: &str, topic: &Topic,
    expected: Option<&StudyNativeTitleExpectation>,
) -> Result<()> {
    let detail = topic.extras.get(DETAILS);
    let Some(expected) = expected else {
        if detail.is_some() { return Err(invalid("富卡片缺少原生标题基线")); }
        return Ok(());
    };
    let detail = detail.and_then(Value::as_object)
        .ok_or_else(|| invalid("标题目标已不是原来的富卡片"))?;
    if row_id(topic) != expected.node_id
        || detail.get("title").and_then(Value::as_str).unwrap_or(&topic.title) != expected.title
    {
        return Err(native_conflict(&expected.node_id));
    }
    let native: Option<(String, String)> = conn.query_row(
        "SELECT study_set_id,payload_json FROM mindmap_nodes WHERE id=?1",
        [&expected.node_id], |row| Ok((row.get(0)?, row.get(1)?)),
    ).optional()?;
    let Some((owner, raw)) = native else { return Err(native_conflict(&expected.node_id)); };
    let native: Value = serde_json::from_str(&raw)?;
    if owner != study || native.get("title").and_then(Value::as_str) != Some(expected.title.as_str()) {
        return Err(native_conflict(&expected.node_id));
    }
    Ok(())
}

pub(super) fn prepare(
    conn: &Connection, study: &str, current: &Workbook, edit: &StudyHistoryEdit,
) -> Result<PreparedEdit> {
    match edit {
        StudyHistoryEdit::Workbook { source, workbook, history_group_id } => {
            if history_group_id.trim().is_empty() { return Err(invalid("缺少图编辑历史分组")); }
            let workbook = super::continuation::compose(conn, study, source, workbook, current)?;
            Ok(PreparedEdit::Record {
                changed: &workbook != current,
                workbook: Box::new(workbook),
                group_key: json!(["workbook", history_group_id]).to_string(),
            })
        }
        StudyHistoryEdit::Layout { expected_style, style } => {
            super::study_state::guard_layout(conn, study, *expected_style)?;
            Ok(PreparedEdit::Layout { expected_style: *expected_style, style: *style })
        }
        StudyHistoryEdit::SetActiveSheet { sheet_id } => {
            let mut matches = current.sheets.iter().filter(|sheet| sheet.id == *sheet_id);
            let sheet = matches.next().ok_or_else(|| invalid("工作表不存在"))?;
            if matches.next().is_some() { return Err(invalid("工作表标识不唯一")); }
            let active_sheet = sheet_reference(sheet).to_owned();
            Ok(PreparedEdit::View {
                changed: current.metadata.get(ACTIVE_SHEET).and_then(Value::as_str)
                    != Some(active_sheet.as_str()),
                active_sheet,
            })
        }
        StudyHistoryEdit::CardTitle {
            sheet_id, topic_id, expected_title, expected_native, next_title,
        } => {
            let positions: Vec<_> = current.sheets.iter().enumerate()
                .filter_map(|(index, sheet)| (sheet.id == *sheet_id).then_some(index)).collect();
            let [sheet_index] = positions.as_slice() else { return Err(invalid("工作表目标不存在或不唯一")); };
            let mut matches = current.topics().filter(|(index, topic)| *index == *sheet_index && topic.id == *topic_id);
            let (_, topic) = matches.next().ok_or_else(|| invalid("标题目标已被移除"))?;
            if matches.next().is_some() { return Err(invalid("标题目标标识不唯一")); }
            if topic.title != *expected_title {
                return Err(StudyHistoryError::RowConflict {
                    table: "study_mind_maps".into(), key: json!({"study_set_id": study}).to_string(),
                }.into());
            }
            if let Some(native) = expected_native {
                if current.topics().filter(|(_, topic)| row_id(topic) == native.node_id).count() != 1 {
                    return Err(invalid("原生卡片映射不唯一"));
                }
            }
            guard_native(conn, study, topic, expected_native.as_ref())?;
            let mut workbook = Box::new(current.clone());
            let topic = exact_topic_mut(&mut workbook.sheets[*sheet_index], topic_id)
                .context("validated title target disappeared")?;
            topic.title.clone_from(next_title);
            if let Some(detail) = topic.extras.get_mut(DETAILS) {
                detail.as_object_mut().ok_or_else(|| invalid("富卡片内容格式无效"))?
                    .insert("title".into(), Value::String(next_title.clone()));
            }
            Ok(PreparedEdit::Record {
                changed: workbook.as_ref() != current,
                workbook,
                group_key: json!(["cardTitle", sheet_id, topic_id,
                    expected_native.as_ref().map(|value| value.node_id.as_str())]).to_string(),
            })
        }
    }
}

fn sheet_reference(sheet: &Sheet) -> &str {
    sheet.foreign_id.as_deref().unwrap_or(&sheet.id)
}

fn selected_sheet(book: &Workbook) -> Option<&Sheet> {
    book.metadata.get(ACTIVE_SHEET).and_then(Value::as_str)
        .and_then(|active| book.sheets.iter().find(|sheet| sheet.id == active || sheet.foreign_id.as_deref() == Some(active)))
        .or_else(|| book.sheets.first())
}

/// Preserve the current tab when it survives the restored graph. Keep the target's
/// exact payload when its existing (including implicit first-sheet) selection already agrees.
pub(super) fn preserve_active_sheet(
    conn: &Connection, payload: &str, current: &Workbook,
) -> Result<String> {
    let target: Workbook = serde_json::from_str(payload)?;
    if target.sheets.is_empty() { return Err(invalid("历史目标没有有效工作表")); }
    let current_sheet = selected_sheet(current);
    let preferred = current_sheet.and_then(|selected| target.sheets.iter().find(|sheet| {
        sheet.id == selected.id || sheet.foreign_id.as_deref().is_some_and(|id| {
            selected.id == id || selected.foreign_id.as_deref() == Some(id)
        })
    })).or_else(|| selected_sheet(&target)).ok_or_else(|| invalid("历史工作表不可用"))?;
    let target_selected = selected_sheet(&target);
    let valid_selection = target.metadata.get(ACTIVE_SHEET).is_none_or(|value| {
        value.as_str().is_some_and(|active| target.sheets.iter().any(|sheet| {
            sheet.id == active || sheet.foreign_id.as_deref() == Some(active)
        }))
    });
    if valid_selection && target_selected.is_some_and(|sheet| sheet.id == preferred.id) {
        return Ok(payload.to_owned());
    }
    // Patch the one view field in the original JSON; unknown numeric tokens must not
    // round-trip through serde's floating-point parser during otherwise exact replay.
    Ok(conn.query_row(
        "SELECT json_set(?1,'$.metadata.activeSheetId',?2)",
        params![payload, sheet_reference(preferred)], |row| row.get(0),
    )?)
}

pub(super) fn update_active_sheet(conn: &Connection, study: &str, active: &str, revision: i64) -> Result<()> {
    let updated = conn.execute(
        "UPDATE study_mind_maps SET revision=?2,payload_json=json_set(payload_json,'$.metadata.activeSheetId',?3)
         WHERE study_set_id=?1",
        params![study, revision, active],
    )?;
    if updated != 1 { return Err(invalid("工作簿已被移除")); }
    Ok(())
}
