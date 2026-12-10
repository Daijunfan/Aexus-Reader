use super::{snapshot_study_workbook, write_workbook, AexusDatabase, MindMapLayoutStyle, StudySet};
use crate::models::now_millis;
use aexus_mind::{layout::compute_sheet_layout_with_resources, Point2D, Skeleton, Topic};
use anyhow::{Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::HashMap;

/// Manual layout retains the sheet's current skeleton.
pub(super) fn automatic_skeleton(style: MindMapLayoutStyle) -> Option<Skeleton> {
    match style {
        MindMapLayoutStyle::TreeRight => Some(Skeleton::Tree),
        MindMapLayoutStyle::Framework => Some(Skeleton::Logic),
        MindMapLayoutStyle::TreeDown => Some(Skeleton::Organization),
        MindMapLayoutStyle::Radial => Some(Skeleton::Mindmap),
        MindMapLayoutStyle::Freeform => None,
    }
}

fn expand(topic: &mut Topic) {
    topic.collapsed = false;
    for child in &mut topic.children {
        expand(child);
    }
}

fn place(
    topic: &mut Topic,
    frames: &HashMap<String, Point2D>,
    freeform: bool,
    conn: &Connection,
    study: &StudySet,
    now: f64,
) -> Result<usize> {
    let mut count = 0;
    if let Some(p) = frames.get(&topic.id) {
        if freeform {
            topic.position = Some(*p);
        }
        if let Some(legacy) = topic
            .extras
            .get("aexus.margin.legacyNodeID")
            .and_then(Value::as_str)
            .map(str::to_owned)
        {
            conn.execute("UPDATE mindmap_nodes SET x=?1,y=?2,updated_at=?3,payload_json=json_set(payload_json,'$.x',?1,'$.y',?2,'$.updatedAt',?3) WHERE id=?4 AND study_set_id=?5",params![p.x,p.y,now,legacy,study.id])?;
            if let Some(Value::Object(details)) = topic.extras.get_mut("aexus.margin.nodeDetails") {
                details.insert("x".into(), json!(p.x));
                details.insert("y".into(), json!(p.y));
            }
        }
        count += 1;
    }
    for child in &mut topic.children {
        count += place(child, frames, freeform, conn, study, now)?;
    }
    Ok(count)
}

pub fn restyle(
    conn: &Connection,
    study: &StudySet,
    new: MindMapLayoutStyle,
    now: f64,
    expected_revision: Option<i64>,
) -> Result<(usize, i64)> {
    let current: i64 = conn.query_row(
        "SELECT COALESCE((SELECT revision FROM study_mind_maps WHERE study_set_id=?),0)",
        [&study.id],
        |r| r.get(0),
    )?;
    if let Some(expected) = expected_revision {
        anyhow::ensure!(
            current == expected,
            "工作簿已更改：期望 {expected}，当前 {current}"
        );
    }
    let mut book = snapshot_study_workbook(conn, study)?;
    let mut count = 0;
    for sheet in &mut book.sheets {
        let freeform = new == MindMapLayoutStyle::Freeform;
        if let Some(skeleton) = automatic_skeleton(new) {
            sheet.skeleton = skeleton;
            sheet.root.skeleton = None;
            sheet.options.free_position = false;
        }
        // Measure collapsed descendants too, without changing their persisted visibility.
        let mut measured = sheet.clone();
        // Explicit auto-arrange recomputes child positions even in an already-manual sheet.
        // Keep the root's canvas origin and lay out detached trees afresh.
        if expected_revision.is_some() && study.layout_style == new {
            measured.options.free_position = false;
            for floating in &mut measured.floating {
                floating.position = None;
            }
        }
        expand(&mut measured.root);
        for topic in &mut measured.floating {
            expand(topic);
        }
        let layout = compute_sheet_layout_with_resources(&measured, false, &book.resources);
        let frames = layout
            .nodes
            .into_iter()
            .map(|n| {
                (
                    n.id,
                    Point2D::new(n.x + n.width / 2.0, n.y + n.height / 2.0),
                )
            })
            .collect();
        count += place(&mut sheet.root, &frames, freeform, conn, study, now)?;
        for topic in &mut sheet.floating {
            if expected_revision.is_some() && study.layout_style == new {
                if let Some(p) = frames.get(&topic.id) {
                    topic.position = Some(*p);
                }
            }
            count += place(topic, &frames, freeform, conn, study, now)?;
        }
        sheet.options.free_position = freeform;
    }
    let revision = write_workbook(conn, &study.id, &book, expected_revision)?;
    Ok((count, revision))
}

/// Apply a guarded layout in the caller's transaction; history owns capture and canonical readback.
pub(super) fn set_study_graph_layout_in(
    conn: &Connection,
    id: &str,
    expected_revision: i64,
    expected_style: MindMapLayoutStyle,
    style: MindMapLayoutStyle,
) -> Result<(StudySet, i64)> {
    anyhow::ensure!(expected_revision >= 0, "工作簿版本号无效");
    let raw: String = conn.query_row(
        "SELECT payload_json FROM study_sets WHERE id=? AND is_trashed=0",
        [id], |row| row.get(0),
    ).optional()?.context("学习集不存在或已移至回收站")?;
    let mut current: StudySet = serde_json::from_str(&raw)?;
    anyhow::ensure!(
        current.id == id && !current.is_trashed && current.layout_style == expected_style,
        "学习集布局已更改，请刷新"
    );
    let now = now_millis().max(current.updated_at + 1.);
    let (_, revision) = restyle(conn, &current, style, now, Some(expected_revision))?;
    current.layout_style = style;
    current.updated_at = now;
    // Change only the requested metadata. Imported Swift and newer client keys stay intact.
    let style = serde_json::to_value(style)?;
    let key = style.as_str().context("无效的排布样式")?;
    // SQLite's JSON REAL formatter keeps only 15 digits. Bind JSON text so a future
    // fractional clock stays identical to the indexed REAL and exact history guard.
    let clock = serde_json::to_string(&now)?;
    let changed = conn.execute(
        "UPDATE study_sets SET updated_at=?1,payload_json=json_set(payload_json,'$.layoutStyle',?2,'$.updatedAt',json(?4))
         WHERE id=?3 AND is_trashed=0",
        params![now, key, id, clock],
    )?;
    anyhow::ensure!(changed == 1, "学习集已失效");
    Ok((current, revision))
}

impl AexusDatabase {
    pub fn set_study_graph_layout(
        &self,
        id: &str,
        expected_revision: i64,
        expected_style: MindMapLayoutStyle,
        style: MindMapLayoutStyle,
    ) -> Result<(StudySet, i64)> {
        self.with_transaction(|conn| {
            set_study_graph_layout_in(conn, id, expected_revision, expected_style, style)
        })
    }
}
