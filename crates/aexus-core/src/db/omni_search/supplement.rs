use super::{candidates, graph};
use super::results::Results;
use super::scope::{live_study, Scope};
use super::sources::{decode_document, document_row, Sources, LIVE_DOCUMENT};
use super::text::Highlighter;
use super::types::OmniQueryMode;
use crate::models::SearchHitKind;
use crate::search::SearchPlan;
use anyhow::Result;
use rusqlite::Connection;
use std::collections::HashSet;
use unicode_normalization::UnicodeNormalization;

pub(super) fn idle(
    conn: &Connection, scope: &Scope<'_>, sources: &mut Sources,
    active: Option<&str>, results: &mut Results,
) -> Result<()> {
    let Some(active) = active.filter(|id| scope.permits_active(id)) else { return Ok(()); };
    if !results.primary_room(SearchHitKind::MindMapNode)
        && !results.outline_room() && !results.node_tag_room()
    {
        return Ok(());
    }
    let Some(study) = live_study(conn, active)? else { return Ok(()); };
    let graph = graph::load(conn, &study)?;
    for node in graph.nodes.iter().filter(|node| scope.permits_node(node)) {
        if !results.primary_room(SearchHitKind::MindMapNode) { break; }
        let (hit, presentation) = candidates::idle_hit(conn, sources, node)?;
        if let Some(index) = results.primary(hit) {
            results.present_primary(index, presentation);
        }
    }
    results.show_primary_prefix();
    let mut seen_tags = HashSet::new();
    for node in graph.nodes.iter().filter(|node| scope.permits_node(node)) {
        if !results.outline_room() && !results.node_tag_room() { break; }
        if results.outline_room() && !node.title.is_empty() {
            let snippet = if node.body.is_empty() { "大纲结构节点" } else { &node.body };
            results.candidate(candidates::outline(conn, sources, node, snippet.to_owned(), true)?);
        }
        for tag in node.tags.iter().map(|tag| candidates::clean_tag(tag)) {
            if !results.node_tag_room() { break; }
            if tag.is_empty() || !seen_tags.insert(tag.to_owned()) { continue; }
            let title = if node.title.is_empty() { "知识节点" } else { &node.title };
            results.candidate(candidates::node_tag(
                conn, sources, node, tag, format!("关联卡片：{title}"), true,
            )?);
        }
    }
    Ok(())
}

pub(super) struct Supplement<'a> {
    mode: OmniQueryMode,
    plan: Option<&'a SearchPlan>,
    folded_tag_query: String,
    highlighter: Highlighter,
}

impl<'a> Supplement<'a> {
    pub(super) fn new(mode: OmniQueryMode, query: &str, plan: Option<&'a SearchPlan>) -> Result<Self> {
        let clean_query = query.strip_prefix('#').unwrap_or(query);
        Ok(Self {
            mode, plan,
            folded_tag_query: clean_query.to_lowercase().nfc().collect(),
            highlighter: Highlighter::new(clean_query)?,
        })
    }

    fn matches(&self, text: &str) -> bool {
        self.plan.is_some_and(|plan| plan.matches_literal_supplement(text))
    }

    fn matches_tag(&self, tag: &str) -> bool {
        if tag.is_empty() { return false; }
        if self.mode == OmniQueryMode::Tags {
            self.folded_tag_query.is_empty()
                || tag.to_lowercase().nfc().collect::<String>().contains(&self.folded_tag_query)
        } else {
            self.matches(tag)
        }
    }

    fn graph_room(&self, results: &Results) -> bool {
        results.node_tag_room() || (self.mode == OmniQueryMode::Literal
            && (results.outline_room() || results.primary_room(SearchHitKind::Comment)))
    }

    pub(super) fn append(
        &self, conn: &Connection, scope: &Scope<'_>, sources: &mut Sources,
        results: &mut Results,
    ) -> Result<()> {
        if self.graph_room(results) {
            scope.visit_studies(conn, |study| {
                let graph = graph::load(conn, study)?;
                for node in graph.nodes.iter().filter(|node| scope.permits_node(node)) {
                    if !self.graph_room(results) { break; }
                    self.node(conn, sources, node, results)?;
                }
                Ok(self.graph_room(results))
            })?;
        }
        if scope.request.study_set_id.is_none() && results.document_tag_room() {
            self.documents(conn, scope, results)?;
        }
        Ok(())
    }

    fn node(
        &self, conn: &Connection, sources: &mut Sources, node: &graph::GraphNode,
        results: &mut Results,
    ) -> Result<()> {
        if self.mode == OmniQueryMode::Literal {
            for comment in &node.comments {
                if !results.primary_room(SearchHitKind::Comment) { break; }
                if self.matches(&comment.content) {
                    let (hit, presentation) = candidates::comment(
                        conn, sources, node, comment, self.highlighter.snippet(&comment.content),
                    )?;
                    results.comment(hit, presentation);
                }
            }
        }
        if results.node_tag_room() {
            if let Some(tag) = node.tags.iter().map(|tag| candidates::clean_tag(tag))
                .find(|tag| self.matches_tag(tag))
            {
                results.candidate(candidates::node_tag(
                    conn, sources, node, tag, self.highlighter.snippet(candidates::body(node)), false,
                )?);
            }
        }
        if self.mode == OmniQueryMode::Literal && results.outline_room()
            && (self.matches(&node.title) || self.matches(&node.body))
        {
            results.candidate(candidates::outline(
                conn, sources, node, self.highlighter.snippet(candidates::body(node)), false,
            )?);
        }
        Ok(())
    }

    fn documents(&self, conn: &Connection, scope: &Scope<'_>, results: &mut Results) -> Result<()> {
        let mut statement = conn.prepare(
            &format!("SELECT d.id,d.title,COALESCE(json_extract(d.payload_json,'$.pageCount'),1),
             COALESCE(json_extract(d.payload_json,'$.tags'),'[]'),d.format
             FROM documents d WHERE {LIVE_DOCUMENT} AND (?1 IS NULL OR d.id=?1)
             ORDER BY d.updated_at DESC,d.id ASC"),
        )?;
        let mut rows = statement.query([scope.request.document_id.as_deref()])?;
        while results.document_tag_room() {
            let Some(row) = rows.next()? else { break; };
            let document = decode_document(document_row(row)?)?;
            if let Some(tag) = document.tags.iter().map(|tag| candidates::clean_tag(tag))
                .find(|tag| self.matches_tag(tag))
            {
                results.candidate(candidates::document_tag(&document, tag));
            }
        }
        Ok(())
    }
}
