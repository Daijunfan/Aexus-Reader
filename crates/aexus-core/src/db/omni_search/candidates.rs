use super::graph::{GraphComment, GraphNode};
use super::results::stable_id;
use super::sources::{Document, Sources};
use super::types::{OmniCandidate, OmniCandidateKind, OmniPrimaryPresentation};
use crate::models::{CommentBlockKind, SearchHit, SearchHitKind};
use anyhow::Result;
use rusqlite::Connection;

pub(super) fn body(node: &GraphNode) -> &str {
    if node.body.is_empty() { &node.title } else { &node.body }
}

pub(super) fn clean_tag(tag: &str) -> &str {
    tag.strip_prefix('#').unwrap_or(tag)
}

fn title<'a>(node: &'a GraphNode, fallback: &'a str) -> &'a str {
    if node.title.is_empty() { fallback } else { &node.title }
}

fn trail(node: &GraphNode) -> String {
    std::iter::once(node.study_title.as_str())
        .chain(node.ancestor_titles.iter().map(String::as_str))
        .filter(|title| !title.is_empty()).collect::<Vec<_>>().join(" › ")
}

pub(super) fn outline(
    conn: &Connection, sources: &mut Sources, node: &GraphNode, snippet: String, idle: bool,
) -> Result<OmniCandidate> {
    let (document_id, page_index) = sources.for_node(conn, node)?;
    Ok(OmniCandidate {
        id: stable_id("outline", &[&node.study_set_id, &node.node_id]),
        kind: OmniCandidateKind::Outline,
        node_id: Some(node.node_id.clone()), study_set_id: Some(node.study_set_id.clone()),
        document_id, page_index,
        title: title(node, "大纲节点").to_owned(), snippet, tags: node.tags.clone(),
        breadcrumb: format!("{} › {}", trail(node), if idle { "结构大纲" } else { "大纲视图" }),
        color_index: node.color_index, tag: None,
    })
}

pub(super) fn node_tag(
    conn: &Connection, sources: &mut Sources, node: &GraphNode, tag: &str,
    snippet: String, idle: bool,
) -> Result<OmniCandidate> {
    let (document_id, page_index) = sources.for_node(conn, node)?;
    Ok(OmniCandidate {
        id: stable_id("nodeTag", &[&node.study_set_id, &node.node_id, tag]),
        kind: OmniCandidateKind::NodeTag,
        node_id: Some(node.node_id.clone()), study_set_id: Some(node.study_set_id.clone()),
        document_id, page_index,
        title: if idle { format!("#{tag}") } else {
            format!("#{tag} · {}", title(node, "脑图大纲节点"))
        },
        snippet, tags: if idle { vec![tag.to_owned()] } else { node.tags.clone() },
        breadcrumb: trail(node), color_index: node.color_index, tag: Some(tag.to_owned()),
    })
}

pub(super) fn document_tag(document: &Document, tag: &str) -> OmniCandidate {
    OmniCandidate {
        id: stable_id("documentTag", &[&document.id, tag]),
        kind: OmniCandidateKind::DocumentTag,
        node_id: None, study_set_id: None, document_id: Some(document.id.clone()),
        page_index: None, title: format!("#{tag} · {}", document.title),
        snippet: format!("文档标签匹配 · 共 {} {}", document.page_count,
            if document.is_epub { "章" } else { "页" }),
        tags: document.tags.clone(), breadcrumb: format!("文档库 › #{tag}"),
        color_index: None, tag: Some(tag.to_owned()),
    }
}

fn presentation(node: &GraphNode, document_title: Option<&str>, idle: bool) -> OmniPrimaryPresentation {
    let breadcrumb = if idle {
        document_title.unwrap_or(&node.study_title).to_owned()
    } else {
        let mut parts = vec![node.study_title.as_str()];
        parts.extend(document_title);
        parts.push(&node.title);
        parts.into_iter().filter(|part| !part.is_empty()).collect::<Vec<_>>().join(" › ")
    };
    OmniPrimaryPresentation { breadcrumb, color_index: node.color_index }
}

pub(super) fn idle_hit(
    conn: &Connection, sources: &mut Sources, node: &GraphNode,
) -> Result<(SearchHit, OmniPrimaryPresentation)> {
    let (document_id, page_index) = sources.for_node(conn, node)?;
    let snippet = if node.body.is_empty() {
        node.comments.first().map_or("脑图知识节点", |comment| comment.content.as_str())
    } else {
        &node.body
    };
    let presentation = presentation(node, sources.title(document_id.as_deref()), true);
    Ok((SearchHit {
        id: stable_id("idleNode", &[&node.study_set_id, &node.node_id]),
        kind: SearchHitKind::MindMapNode, entity_id: node.node_id.clone(),
        study_set_id: Some(node.study_set_id.clone()), document_id, page_index,
        title: title(node, "无标题卡片").to_owned(), snippet: snippet.to_owned(),
        tags: node.tags.clone(), score: 0.0,
    }, presentation))
}

pub(super) fn comment(
    conn: &Connection, sources: &mut Sources, node: &GraphNode,
    comment: &GraphComment, snippet: String,
) -> Result<(SearchHit, OmniPrimaryPresentation)> {
    let (document_id, page_index) = sources.for_node(conn, node)?;
    let kind = match comment.kind {
        CommentBlockKind::PlainText => "文本", CommentBlockKind::Markdown => "Markdown",
        CommentBlockKind::Latex => "公式", CommentBlockKind::Image => "图片",
        CommentBlockKind::Drawing => "手绘",
    };
    let presentation = presentation(node, sources.title(document_id.as_deref()), false);
    Ok((SearchHit {
        id: stable_id("comment", &[&node.study_set_id, &node.node_id, &comment.id]),
        kind: SearchHitKind::Comment, entity_id: node.node_id.clone(),
        study_set_id: Some(node.study_set_id.clone()), document_id, page_index,
        title: format!("{} · {kind}", title(node, "卡片评论")), snippet,
        tags: node.tags.clone(), score: 0.0,
    }, presentation))
}
