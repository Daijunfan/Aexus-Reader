pub(super) mod frames;
pub(super) mod links;
use super::*;
use aexus_mind::{ Point2D, Relationship, Sheet, Skeleton, Topic};
use serde::de::DeserializeOwned;
use serde_json::json;
use sha2::{Digest, Sha256};
use std::collections::{BTreeSet, HashSet};

pub(super) fn source_rows<T: DeserializeOwned>(conn: &Connection, sql: &str, id: &str) -> Result<Vec<T>> {
    query_payloads(conn, sql, [id])
}

pub(crate) fn node_notes<'a>(
    body: &str,
    comments: impl IntoIterator<Item = (&'a str, bool)>,
) -> String {
    let mut notes = body.to_owned();
    for (text, latex) in comments {
        if text.is_empty() { continue; }
        if !notes.is_empty() { notes.push_str("\n\n"); }
        if latex { notes.push('$'); }
        notes.push_str(text);
        if latex { notes.push('$'); }
    }
    notes
}

fn topic_id(id: &str) -> String {
    let uuid = uuid::Uuid::parse_str(id).unwrap_or_else(|_| {
        let digest = Sha256::digest(id.as_bytes());
        let mut bytes = [0; 16];
        bytes.copy_from_slice(&digest[..16]);
        uuid::Uuid::from_bytes(bytes)
    });
    uuid.to_string().to_uppercase()
}

fn build_topic<'a>(
    node: &'a MindMapNode, children: &HashMap<&'a str, Vec<&'a MindMapNode>>,
    excerpts: &HashMap<&str, Vec<&Excerpt>>, remaining: &mut HashSet<&'a str>, free: bool, depth: usize,
) -> Result<Option<Topic>> {
    if !remaining.remove(node.id.as_str()) { return Ok(None); }
    anyhow::ensure!(depth < 512, "旧脑图的嵌套层级过深");
    let linked = excerpts.get(node.id.as_str()).into_iter().flatten().copied().collect::<Vec<_>>();
    let mut ids = Vec::new();
    for id in node.excerpt_id.iter().chain(node.merged_excerpt_ids.iter()).chain(linked.iter().map(|e| &e.id)) {
        if !ids.contains(id) { ids.push(id.clone()); }
    }
    let mut topic = Topic::new(&node.title);
    topic.id = topic_id(&node.id);
    topic.collapsed = node.is_collapsed;
    topic.labels = node.tags.clone();
    if free { topic.position = Some(Point2D::new(node.x, node.y)); }
    topic.extras.insert("aexus.margin.legacyNodeID".into(), json!(node.id));
    topic.extras.insert("aexus.margin.nodeDetails".into(), serde_json::to_value(node)?);
    topic.notes = node_notes(&node.body_text, node.comments.iter()
        .map(|c| (c.content.as_str(), c.kind == CommentBlockKind::Latex)));
    let source_doc = node.document_id.as_deref().or_else(|| linked.first().map(|e| e.document_id.as_str()));
    topic.set_source_metadata(ids.first().map(String::as_str), source_doc, node.page_index.or_else(|| linked.first().map(|e| e.page_index)), Some(node.color_index));
    if !ids.is_empty() {
        topic.extras.insert("aexus.margin.excerptIDs".into(), json!(ids));
        topic.style.fill = Some(crate::tokens::highlight_palette()[node.color_index.clamp(0,15) as usize].card_header.to_string());
    }
    if let Some(rows) = children.get(node.id.as_str()) {
        for child in rows {
            if let Some(converted) = build_topic(child, children, excerpts, remaining, free, depth + 1)? {
                topic.children.push(converted);
            }
        }
    }
    Ok(Some(topic))
}

pub(crate) fn materialize_workbook(conn: &Connection, study: &StudySet) -> Result<(i64, Workbook)> {
    if let Some(stored) = read_workbook(conn, &study.id)? { return Ok(stored); }
    let book = project_workbook(conn, study)?;
    let revision = write_workbook(conn, &study.id, &book, Some(0))?;
    Ok((revision, book))
}

/// Read the persisted cross-platform workbook or project the legacy graph without modifying its rows.
pub fn snapshot_study_workbook(conn: &Connection, study: &StudySet) -> Result<Workbook> {
    if let Some((_, book)) = read_workbook(conn, &study.id)? { return Ok(book); }
    project_workbook(conn, study)
}

/// Read the same hydrated graph while omitting the persisted resources map.
pub(super) fn snapshot_study_workbook_text(conn: &Connection, study: &StudySet) -> Result<Workbook> {
    if let Some((_, book)) = super::rows::read_text_workbook(conn, &study.id)? { return Ok(book); }
    project_workbook(conn, study)
}

fn load_links(conn: &Connection, study: &str) -> Result<Vec<(CrossLink, serde_json::Value)>> {
    let rows: Vec<serde_json::Value> = source_rows(conn,
        "SELECT payload_json FROM cross_links WHERE study_set_id=?1 ORDER BY rowid", study)?;
    rows.into_iter().map(|raw| Ok((serde_json::from_value(raw.clone())?, raw))).collect()
}

fn relationship(link: &CrossLink, raw: &serde_json::Value) -> Relationship {
    let mut result = Relationship::new(topic_id(&link.source_node_id), topic_id(&link.target_node_id), &link.label);
    result.id = topic_id(&link.id);
    links::remember(&mut result, raw);
    result.native_fields.insert("aexus.margin.colorIndex".into(), json!(link.color_index));
    let field = |name: &str| raw.get(name).and_then(serde_json::Value::as_str).map(str::to_owned);
    result.line_color = field("lineColor");
    result.line_shape = field("lineShape");
    result.line_width = raw["lineWidth"].as_f64();
    result.line_style = field("lineStyle").or_else(|| (link.style == CrossLinkStyle::Dashed).then(|| "dashed".into()));
    result.start_arrow = field("startArrow").or_else(|| (link.style == CrossLinkStyle::Bidirectional).then(|| "arrow".into()));
    result.end_arrow = field("endArrow");
    result
}

fn project_workbook(conn: &Connection, study: &StudySet) -> Result<Workbook> {
    let nodes: Vec<MindMapNode> = source_rows(conn, "SELECT payload_json FROM mindmap_nodes WHERE study_set_id=?1 ORDER BY sort_order, rowid", &study.id)?;
    let frames = frames::load(conn,&study.id)?;
    let links = load_links(conn, &study.id)?;
    let captures: Vec<Excerpt> = source_rows(conn, "SELECT payload_json FROM excerpts WHERE study_set_id=?1 ORDER BY created_at, id", &study.id)?;
    let mut by_node: HashMap<&str, Vec<&Excerpt>> = HashMap::new();
    for ex in &captures {
        if let Some(id) = ex.linked_node_id.as_deref() { by_node.entry(id).or_default().push(ex); }
    }
    let mut owners = vec![None];
    owners.extend(nodes.iter().filter(|n| n.has_child_mind_map).map(|n| Some(n.id.as_str())));
    for node in &nodes {
        if let Some(owner) = node.child_mind_map_owner_id.as_deref() {
            if !owners.contains(&Some(owner)) { owners.push(Some(owner)); }
        }
    }
    let free = study.layout_style == MindMapLayoutStyle::Freeform;
    for (frame,_) in &frames {
        if let Some(owner)=frame.child_mind_map_owner_id.as_deref(){if !owners.contains(&Some(owner)){owners.push(Some(owner));}}
    }
    let mut sheets = Vec::new();
    for owner in owners {
        let title = owner.and_then(|id| nodes.iter().find(|node| node.id == id)).map(|n| n.title.as_str()).unwrap_or(&study.title);
        let scoped: Vec<_> = nodes.iter().filter(|n| n.child_mind_map_owner_id.as_deref() == owner).collect();
        let ids: HashSet<&str> = scoped.iter().map(|n| n.id.as_str()).collect();
        let mut remaining = ids.clone();
        let mut children: HashMap<&str, Vec<&MindMapNode>> = HashMap::new();
        let mut roots = Vec::new();
        for &node in &scoped {
            if let Some(parent) = node.parent_id.as_deref().filter(|p| ids.contains(*p)) {
                children.entry(parent).or_default().push(node);
            } else { roots.push(node); }
        }
        let mut tree = Vec::new();
        for node in roots.into_iter().chain(scoped) {
            if let Some(topic) = build_topic(node, &children, &by_node, &mut remaining, free, 0)? { tree.push(topic); }
        }
        let reuse_root = !free && tree.len() == 1 && tree[0].title == title;
        let root = if reuse_root {
            tree.remove(0)
        } else {
            let mut root = Topic::new(title);
            if !free { root.children = std::mem::take(&mut tree); }
            root
        };
        let mut sheet = Sheet::new(title, root);
        sheet.theme = "aurora".into();
        sheet.floating = tree;
        sheet.skeleton = match study.layout_style {
            MindMapLayoutStyle::TreeRight => Skeleton::Tree, MindMapLayoutStyle::Framework => Skeleton::Logic,
            MindMapLayoutStyle::TreeDown => Skeleton::Organization, _ => Skeleton::Mindmap,
        };
        if let Some(owner) = owner { sheet.extras.insert("aexus.margin.childMapID".into(), json!(owner)); }
        if !reuse_root { super::projected_root::mark(&study.id, &mut sheet); }
        for (frame,raw) in frames.iter().filter(|(f,_)| f.child_mind_map_owner_id.as_deref()==owner) {
            let topics=frame.node_ids.iter().filter(|id|ids.contains(id.as_str())).map(|id|topic_id(id)).collect();
            sheet.boundaries.push(frames::boundary(frame,topics,raw));
        }
        for (link, raw) in &links {
            if ids.contains(link.source_node_id.as_str()) && ids.contains(link.target_node_id.as_str()) {
                sheet.relationships.push(relationship(link, raw));
            }
        }
        sheets.push(sheet);
    }
    let mut book = Workbook::new(sheets);
    let mut seen: BTreeSet<&str> = BTreeSet::new();
    for ex in &captures {
        if let Some(id) = ex.linked_node_id.as_deref() {
            if !nodes.iter().any(|node| node.id == id) {
                let mut topic = Topic::new(super::excerpt_capture::summarize_excerpt_title(&ex.text, 240));
                if !book.sheets.iter().any(|s| s.find(&topic_id(id)).is_some()) { topic.id = topic_id(id); }
                topic.notes = ex.text.clone();
                topic.labels = ex.tags.clone();
                topic.set_source_metadata(Some(&ex.id), Some(&ex.document_id), Some(ex.page_index), Some(ex.color_index));
                topic.extras.insert("aexus.margin.excerptIDs".into(), json!([ex.id]));
                book.sheets[0].root.children.push(topic);
            }
            seen.insert(&ex.id);
        }
    }
    frames::mark(&mut book);
    links::mark(&mut book);
    book.metadata.insert("aexus.margin.seenCaptures".into(), json!(seen));
    Ok(book)
}
