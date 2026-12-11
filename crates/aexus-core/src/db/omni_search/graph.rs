//! Read-only text graph projection for Omni candidates and canonical navigation.
mod index;
#[cfg(test)]
mod tests;

use crate::db::native;
use crate::models::{CommentBlockKind, StudySet};
use aexus_mind::{Topic, Workbook};
use anyhow::Result;
use rusqlite::Connection;
use serde_json::Value;
use std::collections::HashSet;

const DETAILS: &str = "aexus.margin.nodeDetails";
const LEGACY_ID: &str = "aexus.margin.legacyNodeID";

#[derive(Debug, Clone)]
pub(super) struct GraphComment {
    pub id: String,
    pub kind: CommentBlockKind,
    pub content: String,
}

#[derive(Debug, Clone)]
pub(super) struct GraphNode {
    pub node_id: String,
    pub study_set_id: String,
    pub study_title: String,
    pub document_id: Option<String>,
    pub page_index: Option<i32>,
    pub title: String,
    pub body: String,
    pub tags: Vec<String>,
    pub ancestor_titles: Vec<String>,
    pub color_index: Option<i32>,
    pub comments: Vec<GraphComment>,
}

#[derive(Debug)]
pub(super) struct GraphSnapshot {
    pub nodes: Vec<GraphNode>,
    aliases: index::Index,
}

impl GraphSnapshot {
    pub(super) fn find(&self, id: &str) -> Option<&GraphNode> {
        index::find(&self.aliases, id).and_then(|position| self.nodes.get(position))
    }
}

/// The caller supplies its read transaction; do not acquire another DB lock or
/// materialize a workbook while obtaining search candidates.
pub(super) fn load(conn: &Connection, study: &StudySet) -> Result<GraphSnapshot> {
    let stored: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM study_mind_maps WHERE study_set_id=?1)",
        [&study.id], |row| row.get(0),
    )?;
    let mut query = conn.prepare(
        "SELECT id FROM mindmap_nodes WHERE study_set_id=?1
         ORDER BY sort_order ASC,updated_at ASC,rowid ASC",
    )?;
    let rows = query.query_map([&study.id], |row| row.get::<_, String>(0))?;
    let mut native_order = index::Index::new();
    for (position, id) in rows.enumerate() {
        index::insert(&mut native_order, &id?, position);
    }
    drop(query);
    let book = native::snapshot_study_workbook_text(conn, study)?;
    project(conn, &book, study, stored, &native_order)
}

struct Candidate<'a> {
    topic: &'a Topic,
    parent: Option<&'a str>,
    legacy: Option<&'a str>,
    rank: usize,
}

fn details(topic: &Topic) -> Option<&Value> {
    topic.extras.get(DETAILS).filter(|value| value.is_object())
}

fn project(
    conn: &Connection,
    book: &Workbook,
    study: &StudySet,
    stored: bool,
    native_order: &index::Index,
) -> Result<GraphSnapshot> {
    let mut candidates = Vec::new();
    for sheet in &book.sheets {
        let mut pending: Vec<_> = sheet.floating.iter().rev().map(|topic| (topic, None)).collect();
        if stored && crate::db::projected_root::hidden(conn, &study.id, sheet)? {
            // The first real generation has no searchable parent. Do not let an
            // alias accidentally turn the synthetic root into a breadcrumb.
            pending.extend(sheet.root.children.iter().rev().map(|child| (child, None)));
        } else {
            pending.push((&sheet.root, None));
        }
        while let Some((topic, tree_parent)) = pending.pop() {
            pending.extend(topic.children.iter().rev().map(|child| (child, Some(topic.id.as_str()))));
            if topic.id.trim().is_empty() {
                continue;
            }
            let legacy = topic.extras.get(LEGACY_ID).and_then(Value::as_str)
                .filter(|id| index::find(native_order, id).is_some());
            let rank = if stored {
                candidates.len()
            } else if let Some(rank) = legacy.and_then(|id| index::find(native_order, id)) {
                rank
            } else {
                // The native projector may synthesize a random sheet root or a
                // capture-only topic. Neither proves a navigable legacy node.
                continue;
            };
            let parent = if stored {
                tree_parent
            } else {
                details(topic).and_then(|value| value.get("parentID")).and_then(Value::as_str)
            };
            candidates.push(Candidate { topic, parent, legacy, rank });
        }
    }

    // A duplicate canonical ID cannot identify a unique current workbook node.
    let mut seen = HashSet::new();
    let mut ambiguous = HashSet::new();
    for candidate in &candidates {
        let key = index::key(&candidate.topic.id);
        if !seen.insert(key.clone()) {
            ambiguous.insert(key);
        }
    }
    candidates.retain(|candidate| !ambiguous.contains(&index::key(&candidate.topic.id)));
    if !stored {
        candidates.sort_by_key(|candidate| candidate.rank);
    }

    let mut aliases = index::Index::new();
    let mut parents = Vec::with_capacity(candidates.len());
    let mut nodes = Vec::with_capacity(candidates.len());
    for candidate in candidates {
        let position = nodes.len();
        index::insert(&mut aliases, &candidate.topic.id, position);
        if let Some(legacy) = candidate.legacy {
            index::insert(&mut aliases, legacy, position);
        }
        parents.push(candidate.parent.map(str::to_owned));
        nodes.push(node(candidate.topic, study));
    }
    for position in 0..nodes.len() {
        let titles = index::ancestor_titles(&nodes, &parents, &aliases, position);
        nodes[position].ancestor_titles = titles;
    }
    Ok(GraphSnapshot { nodes, aliases })
}

fn metadata<'a>(
    topic: &'a Topic,
    detail: Option<&'a Value>,
    canonical: &str,
    legacy: &str,
) -> Option<&'a Value> {
    // An explicit canonical null clears the field; it must not revive an older
    // native detail or alternate metadata key.
    topic.extras.get(canonical).or_else(|| topic.extras.get(legacy))
        .or_else(|| detail.and_then(|value| value.get(legacy)))
}

fn integer(value: Option<&Value>) -> Option<i32> {
    value.and_then(Value::as_i64).and_then(|number| i32::try_from(number).ok())
}

fn node(topic: &Topic, study: &StudySet) -> GraphNode {
    let detail = details(topic);
    let body = match detail {
        Some(value) => value.get("bodyText").and_then(Value::as_str).unwrap_or_default(),
        None => &topic.notes,
    };
    let comments = detail.and_then(|value| value.get("comments")).and_then(Value::as_array)
        .into_iter().flatten().filter_map(|comment| {
            let id = comment.get("id")?.as_str()?;
            if id.trim().is_empty() { return None; }
            let kind = serde_json::from_value(comment.get("kind")?.clone()).ok()?;
            Some(GraphComment {
                id: id.to_owned(),
                kind,
                content: comment.get("content").and_then(Value::as_str).unwrap_or_default().to_owned(),
            })
        }).collect();
    GraphNode {
        node_id: topic.id.clone(),
        study_set_id: study.id.clone(),
        study_title: study.title.clone(),
        document_id: metadata(topic, detail, "aexusDocumentID", "documentID")
            .and_then(Value::as_str).filter(|id| !id.trim().is_empty()).map(str::to_owned),
        page_index: integer(metadata(topic, detail, "aexusPageIndex", "pageIndex")).filter(|page| *page >= 0),
        title: topic.title.clone(),
        body: body.to_owned(),
        tags: topic.labels.clone(),
        ancestor_titles: Vec::new(),
        color_index: integer(metadata(topic, detail, "aexusColorIndex", "colorIndex")),
        comments,
    }
}
