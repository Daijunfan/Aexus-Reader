use super::{active_study, readable_document, CreateStudySetInput};
use crate::db::{
    library_actions::initial_workbook, rows::{read_setting, write_study, write_workbook},
    single_payload, study_layout::automatic_skeleton,
};
use crate::models::{CategoryFolder, MindMapLayoutStyle, StudySet, StudyViewMode};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Connection};
use std::collections::HashSet;

const COVER_KEY_PREFIX: &str = "reader.studySet.coverPaletteIndex.";
const COVER_PALETTE_COUNT: i32 = 5;

pub(super) fn create(conn: &Connection, input: CreateStudySetInput) -> Result<StudySet> {
    ensure!(
        (0..COVER_PALETTE_COUNT).contains(&input.cover_palette_index),
        "封面索引超出范围",
    );
    if let Some(id) = input.folder_id.as_deref() {
        single_payload::<CategoryFolder>(
            conn,
            "SELECT payload_json FROM folders WHERE id=?1",
            id,
        )?
        .context("目标文件夹已不存在，请关闭后重新选择分类")?;
    }

    let title = title(conn, &input.title)?;
    let mut document_ids = Vec::new();
    let mut seen = HashSet::new();
    for id in input.document_ids {
        if seen.insert(id.clone()) && readable_document(conn, &id)? {
            document_ids.push(id);
        }
    }
    let mut study = StudySet::new(title, document_ids);
    study.folder_id = input.folder_id;
    study.layout_style = input.layout_style;
    study.view_mode = if study.document_ids.is_empty() {
        StudyViewMode::MindMapOnly
    } else {
        StudyViewMode::SplitDocAndMindMap
    };
    let mut workbook = initial_workbook(&study.title);
    for sheet in &mut workbook.sheets {
        if let Some(skeleton) = automatic_skeleton(input.layout_style) {
            sheet.skeleton = skeleton;
        }
        sheet.root.skeleton = None;
        sheet.options.free_position = input.layout_style == MindMapLayoutStyle::Freeform;
    }

    write_study(conn, &study)?;
    write_workbook(conn, &study.id, &workbook, Some(0))?;
    let cover_key = format!("{COVER_KEY_PREFIX}{}", study.id);
    let cover = input.cover_palette_index.to_string();
    conn.execute(
        "INSERT INTO app_kv(key,value) VALUES(?1,?2)
         ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        params![cover_key, cover],
    )?;
    ensure!(
        read_setting(conn, &cover_key)?.as_deref() == Some(cover.as_str()),
        "封面设置未能保存，请重试",
    );
    active_study(conn, &study.id)?.context("学习集未能保存，请重试")
}

fn title(conn: &Connection, requested: &str) -> Result<String> {
    let trimmed = requested.trim();
    if !trimmed.is_empty() {
        return Ok(trimmed.to_owned());
    }
    let count: i64 = conn.query_row(
        "SELECT COUNT(*) FROM study_sets
         WHERE is_trashed=0 AND COALESCE(json_extract(payload_json,'$.isTrashed'),0)=0",
        [],
        |row| row.get(0),
    )?;
    let next = count.checked_add(1).context("学习集数量超出范围")?;
    Ok(format!("未命名学习集 {next}"))
}
