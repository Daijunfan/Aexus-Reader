use super::excerpt_comments::{path_to, project_node, row_id};
use super::{
    read_study, read_workbook, rows::write_recorded_workbook, snapshot_study_workbook,
    write_excerpt, write_graph_workbook, AexusDatabase,
};
use crate::models::{now_millis, Excerpt};
use aexus_mind::{Topic, Workbook};
use anyhow::{anyhow, ensure, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::HashSet;

const DETAILS: &str = "aexus.margin.nodeDetails";
const MERGED_SOURCES: &str = "aexusMergedExcerptIDs";
const SOURCE_LISTS: [&str; 4] = [
    "aexus.margin.excerptIDs",
    MERGED_SOURCES,
    "mergedExcerptIDs",
    "aexusSources",
];
const SEEN_CAPTURES: &str = "aexus.margin.seenCaptures";

#[derive(Clone, PartialEq, Eq)]
struct TopicLocation {
    sheet: usize,
    id: String,
}

impl TopicLocation {
    fn topic<'a>(&self, book: &'a Workbook) -> Result<&'a Topic> {
        book.sheets
            .get(self.sheet)
            .and_then(|sheet| sheet.find(&self.id))
            .context("脑图卡片已移除，请重新载入")
    }

    fn topic_mut<'a>(&self, book: &'a mut Workbook) -> Result<&'a mut Topic> {
        book.sheets
            .get_mut(self.sheet)
            .and_then(|sheet| sheet.find_mut(&self.id))
            .context("脑图卡片已移除，请重新载入")
    }
}

fn same_id(left: &str, right: &str) -> bool {
    left == right
        || (left.eq_ignore_ascii_case(right) && uuid::Uuid::parse_str(left).is_ok())
}

fn locate(book: &Workbook, id: &str) -> Result<Option<TopicLocation>> {
    let mut found = None;
    for (sheet_index, sheet) in book.sheets.iter().enumerate() {
        let mut pending = vec![&sheet.root];
        pending.extend(&sheet.floating);
        while let Some(topic) = pending.pop() {
            if same_id(&topic.id, id)
                || same_id(row_id(topic), id)
                || topic.foreign_id.as_deref().is_some_and(|alias| same_id(alias, id))
            {
                ensure!(found.is_none(), "脑图卡片标识不唯一，请重新载入");
                found = Some(TopicLocation { sheet: sheet_index, id: topic.id.clone() });
            }
            pending.extend(&topic.children);
        }
    }
    Ok(found)
}

fn read_excerpt(conn: &Connection, id: &str) -> Result<Excerpt> {
    let (study, document, page, raw): (String, String, i32, String) = conn
        .query_row(
            "SELECT study_set_id,document_id,page_index,payload_json FROM excerpts WHERE id=?",
            [id],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
        )
        .optional()?
        .context("摘录已不存在，请重新选择")?;
    let excerpt: Excerpt = serde_json::from_str(&raw)?;
    ensure!(
        excerpt.id == id
            && excerpt.study_set_id == study
            && excerpt.document_id == document
            && excerpt.page_index == page,
        "摘录归属发生变化，请重新载入"
    );
    Ok(excerpt)
}

struct MergeSource {
    selected: Excerpt,
    origin: Excerpt,
    members: HashSet<String>,
}

impl MergeSource {
    fn read(conn: &Connection, selected: Excerpt) -> Result<Self> {
        let member: Option<(String, String, String, i32)> = conn
            .query_row(
                "SELECT group_id,study_set_id,document_id,page_index
                 FROM virtual_excerpt_members WHERE excerpt_id=?",
                [&selected.id],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
            )
            .optional()?;
        let Some((group, study, document, page)) = member else {
            return Ok(Self {
                members: HashSet::from([selected.id.clone()]),
                origin: selected.clone(),
                selected,
            });
        };
        ensure!(
            study == selected.study_set_id
                && document == selected.document_id
                && page == selected.page_index,
            "虚拟摘录归属发生变化，请重新载入"
        );
        let mut query = conn.prepare(
            "SELECT excerpt_id,is_origin FROM virtual_excerpt_members
             WHERE group_id=? AND study_set_id=?",
        )?;
        let rows = query.query_map(params![group, study], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, bool>(1)?))
        })?;
        let mut members = HashSet::new();
        let mut origin_id = None;
        for row in rows {
            let (id, origin) = row?;
            if origin {
                ensure!(origin_id.is_none(), "虚拟摘录存在多个原始来源");
                origin_id = Some(id.clone());
            }
            members.insert(id);
        }
        let origin = read_excerpt(conn, &origin_id.context("虚拟摘录的原始来源已移除")?)?;
        ensure!(origin.study_set_id == study, "虚拟摘录原始来源不属于当前学习集");
        Ok(Self { selected, origin, members })
    }
}

struct NativeCard {
    location: Option<TopicLocation>,
    id: String,
    data: Value,
}

impl NativeCard {
    fn project(
        conn: &Connection,
        study: &str,
        book: &Workbook,
        location: TopicLocation,
    ) -> Result<Self> {
        let sheet = book.sheets.get(location.sheet).context("脑图工作表已移除")?;
        let owner = sheet.extras.get("aexus.margin.childMapID").and_then(Value::as_str);
        let mut parent = None;
        let mut data = Value::Null;
        for (topic, order) in path_to(sheet, &location.id)? {
            data = project_node(conn, study, topic, parent, owner, order, now_millis())?;
            parent = Some(row_id(topic));
        }
        let topic = location.topic(book)?;
        let id = row_id(topic).to_owned();
        ensure!(
            data.is_object() && data["id"] == id && data["studySetID"] == study,
            "目标卡片不属于当前学习集"
        );
        if !topic.extras.contains_key(DETAILS) {
            // A regular cross-platform topic owns its visible notes even if a
            // previous color edit materialized a native row for it.
            data["bodyText"] = json!(topic.notes);
        }
        Ok(Self { location: Some(location), id, data })
    }

    fn detached(conn: &Connection, study: &str, id: &str) -> Result<Option<Self>> {
        let raw: Option<String> = conn
            .query_row(
                "SELECT payload_json FROM mindmap_nodes WHERE id=? AND study_set_id=?",
                params![id, study],
                |row| row.get(0),
            )
            .optional()?;
        raw.map(|raw| {
            let data: Value = serde_json::from_str(&raw)?;
            ensure!(
                data.is_object() && data["id"] == id && data["studySetID"] == study,
                "原卡片归属发生变化，请重新载入"
            );
            Ok(Self { location: None, id: id.to_owned(), data })
        })
        .transpose()
    }

    fn save(&self, conn: &Connection, study: &str, book: &mut Workbook, body_changed: bool) -> Result<()> {
        let time = self.data["updatedAt"].as_f64().context("卡片修改时间无效")?;
        ensure!(
            conn.execute(
                "UPDATE mindmap_nodes SET payload_json=?,updated_at=? WHERE id=? AND study_set_id=?",
                params![serde_json::to_string(&self.data)?, time, self.id, study],
            )? == 1,
            "卡片已移除，合并未保存"
        );
        if let Some(location) = &self.location {
            let topic = location.topic_mut(book)?;
            let mut details = self.data.clone();
            if !topic.extras.contains_key(DETAILS) {
                details["title"] = json!(topic.title);
                details["tags"] = json!(topic.labels);
                details["colorIndex"] = json!(topic.color_index().unwrap_or(0));
            }
            if body_changed {
                topic.notes = super::node_notes(
                    self.data["bodyText"].as_str().unwrap_or(""),
                    self.data["comments"].as_array().into_iter().flatten().filter_map(|comment| {
                        Some((comment["content"].as_str()?, comment["kind"] == "latex"))
                    }),
                );
            }
            topic.extras.insert(DETAILS.into(), details);
        }
        Ok(())
    }
}

fn merged_ids(data: &mut Value) -> Result<&mut Vec<Value>> {
    data.as_object_mut()
        .context("卡片数据格式无效")?
        .entry("mergedExcerptIDs")
        .or_insert_with(|| json!([]))
        .as_array_mut()
        .context("卡片合并来源格式无效")
}

fn add_topic_source(topic: &mut Topic, id: &str) -> Result<()> {
    if topic.excerpt_id() != Some(id) {
        let sources = topic.extras.entry(MERGED_SOURCES.into()).or_insert_with(|| json!([]));
        let sources = sources.as_array_mut().context("脑图合并来源格式无效")?;
        if !sources.iter().any(|value| value.as_str() == Some(id)) {
            sources.push(json!(id));
        }
    }
    Ok(())
}

fn remove_topic_sources(topic: &mut Topic, members: &HashSet<String>) {
    for key in ["aexusExcerptID", "excerptID"] {
        if topic.extras.get(key).and_then(Value::as_str).is_some_and(|id| members.contains(id)) {
            topic.extras.remove(key);
        }
    }
    for key in SOURCE_LISTS {
        if let Some(items) = topic.extras.get_mut(key).and_then(Value::as_array_mut) {
            items.retain(|value| {
                value.as_str().or_else(|| value.get("excerptID").and_then(Value::as_str))
                    .is_none_or(|id| !members.contains(id))
            });
        }
    }
}

fn next_time(stamps: impl IntoIterator<Item = f64>) -> Result<f64> {
    let mut time = now_millis();
    for stamp in stamps {
        let next = stamp + 1.0;
        ensure!(stamp.is_finite() && next.is_finite() && next > stamp, "修改时间无效，请重新载入");
        time = time.max(next);
    }
    Ok(time)
}

pub(super) struct MergeTxRequest<'a> {
    pub(super) study_id: &'a str,
    pub(super) excerpt_id: &'a str,
    pub(super) expected_updated_at: f64,
    pub(super) target_topic_id: &'a str,
    pub(super) current_revision: i64,
    pub(super) first_snapshot: Option<&'a Workbook>,
    pub(super) recorded: bool,
}

pub(super) fn merge_in_tx(
    conn: &Connection,
    book: &mut Workbook,
    req: MergeTxRequest<'_>,
) -> Result<(Excerpt, String, i64)> {
    ensure!(req.expected_updated_at.is_finite(), "摘录修改时间无效");
    let selected = read_excerpt(conn, req.excerpt_id)?;
    ensure!(
        selected.updated_at == req.expected_updated_at,
        "摘录已更新，请重新选择后重试"
    );
    ensure!(!selected.study_set_id.is_empty(), "请在学习集中合并摘录");
    ensure!(
        selected.study_set_id == req.study_id,
        "摘录不属于当前学习集"
    );
    let source = MergeSource::read(conn, selected)?;
    let target_location = locate(book, req.target_topic_id)?.context("目标卡片已不存在")?;
    let old_location = source
        .origin
        .linked_node_id
        .as_deref()
        .map(|id| locate(book, id))
        .transpose()?
        .flatten();
    ensure!(
        old_location.as_ref() != Some(&target_location),
        "请选择与原关联不同的目标卡片"
    );

    let mut target = NativeCard::project(conn, req.study_id, book, target_location.clone())?;
    let mut old = if let Some(location) = old_location {
        Some(NativeCard::project(conn, req.study_id, book, location)?)
    } else if let Some(id) = source.origin.linked_node_id.as_deref() {
        NativeCard::detached(conn, req.study_id, id)?
    } else {
        None
    };
    ensure!(
        old.as_ref().is_none_or(|old| !same_id(&old.id, &target.id)),
        "请选择与原关联不同的目标卡片"
    );
    let time = next_time(
        [source.selected.updated_at, source.origin.updated_at]
            .into_iter()
            .chain(std::iter::once(target.data["updatedAt"].as_f64().unwrap_or(0.0)))
            .chain(old.as_ref().map(|card| card.data["updatedAt"].as_f64().unwrap_or(0.0))),
    )?;
    let already_attached =
        super::review_sync::node_source_ids(target_location.topic(book)?)
            .any(|id| source.members.contains(id))
            || target.data["excerptID"].as_str().is_some_and(|id| source.members.contains(id))
            || merged_ids(&mut target.data)?.iter()
                .filter_map(Value::as_str).any(|id| source.members.contains(id));
    let text = source.selected.ocr_text.as_deref().map(str::trim)
        .filter(|text| !text.is_empty()).unwrap_or_else(|| source.selected.text.trim());
    let body_changed = !already_attached && !text.is_empty();
    if body_changed {
        let body = match target.data.get("bodyText") {
            None => "",
            Some(Value::String(body)) => body,
            _ => return Err(anyhow!("目标卡片正文格式无效")),
        };
        target.data["bodyText"] = json!(if body.is_empty() {
            text.to_owned()
        } else {
            format!("{body}\n\n{text}")
        });
    }
    if target.data["excerptID"].as_str() != Some(source.origin.id.as_str()) {
        let merged = merged_ids(&mut target.data)?;
        if !merged.iter().any(|value| value.as_str() == Some(source.origin.id.as_str())) {
            merged.push(json!(source.origin.id));
        }
    }
    if target.data["imagePath"].is_null() {
        target.data["imagePath"] = json!(source.selected.image_path);
    }
    target.data["updatedAt"] = json!(time);
    add_topic_source(target_location.topic_mut(book)?, &source.origin.id)?;

    if let Some(old) = &mut old {
        if old.data["excerptID"].as_str().is_some_and(|id| source.members.contains(id)) {
            old.data["excerptID"] = Value::Null;
        }
        merged_ids(&mut old.data)?.retain(|value| {
            value.as_str().is_none_or(|id| !source.members.contains(id))
        });
        old.data["updatedAt"] = json!(time);
        if let Some(location) = &old.location {
            remove_topic_sources(location.topic_mut(book)?, &source.members);
        }
        old.save(conn, req.study_id, book, false)?;
    }
    target.save(conn, req.study_id, book, body_changed)?;
    let seen = book.metadata.entry(SEEN_CAPTURES.into()).or_insert_with(|| json!([]));
    let seen = seen.as_array_mut().context("脑图摘录索引格式无效")?;
    if !seen.iter().any(|value| value.as_str() == Some(source.origin.id.as_str())) {
        seen.push(json!(source.origin.id));
    }
    let next_revision = if req.recorded {
        write_recorded_workbook(conn, req.study_id, book, req.current_revision)?
    } else {
        write_graph_workbook(
            conn,
            req.study_id,
            book,
            Some(req.current_revision),
            req.first_snapshot,
            None,
        )?
    };

    // The workbook writer may advance link timestamps; preserve that
    // generation before applying the existing virtual-source propagation.
    let current = read_excerpt(conn, req.excerpt_id)?;
    let mut updated = source.selected;
    updated.linked_node_id = Some(target_location.id.clone());
    updated.updated_at = next_time([time, current.updated_at])?;
    write_excerpt(conn, &updated)?;
    let origin = read_excerpt(conn, &source.origin.id)?;
    ensure!(
        origin.linked_node_id.as_deref() == Some(target_location.id.as_str()),
        "摘录关联未能保存，合并已回滚"
    );
    Ok((read_excerpt(conn, req.excerpt_id)?, target_location.id, next_revision))
}

impl AexusDatabase {
    /// Merge one persisted source into another card under one IMMEDIATE writer
    /// reservation. Virtual mirrors keep their existing origin-owned link semantics.
    pub fn merge_excerpt_into_topic(
        &self,
        excerpt_id: &str,
        expected_updated_at: f64,
        target_topic_id: &str,
        expected_workbook_revision: i64,
    ) -> Result<Excerpt> {
        ensure!(expected_updated_at.is_finite(), "摘录修改时间无效");
        ensure!(
            (0..i64::MAX).contains(&expected_workbook_revision),
            "脑图版本号无效，请重新载入"
        );
        self.with_transaction(|conn| {
            let selected = read_excerpt(conn, excerpt_id)?;
            ensure!(selected.updated_at == expected_updated_at, "摘录已更新，请重新选择后重试");
            ensure!(!selected.study_set_id.is_empty(), "请在学习集中合并摘录");
            let study = read_study(conn, &selected.study_set_id)?
                .filter(|study| !study.is_trashed)
                .context("学习集已移除")?;
            ensure!(study.id == selected.study_set_id, "学习集归属发生变化，请重新载入");
            let stored = read_workbook(conn, &study.id)?;
            let current_revision = stored.as_ref().map_or(0, |(revision, _)| *revision);
            ensure!(
                current_revision == expected_workbook_revision,
                "revision conflict: expected {expected_workbook_revision}, actual {current_revision}"
            );
            let (mut book, first_snapshot) = if let Some((_, book)) = stored {
                (book, None)
            } else {
                let book = snapshot_study_workbook(conn, &study)?;
                (book.clone(), Some(book))
            };
            let (saved, _, _) = merge_in_tx(
                conn,
                &mut book,
                MergeTxRequest {
                    study_id: &study.id,
                    excerpt_id,
                    expected_updated_at,
                    target_topic_id,
                    current_revision,
                    first_snapshot: first_snapshot.as_ref(),
                    recorded: false,
                },
            )?;
            Ok(saved)
        })
    }
}

#[cfg(test)]
mod tests;
