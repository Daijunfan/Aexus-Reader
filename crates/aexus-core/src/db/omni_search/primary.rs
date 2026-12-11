mod presentation;

use super::candidates;
use super::graph::{self, GraphNode, GraphSnapshot};
use super::results::{Results, PRIMARY_KINDS};
use super::scope::{live_study, Scope};
use super::sources::Sources;
use crate::db::search_index;
use crate::models::{SearchHit, SearchHitKind};
use crate::search::SearchPlan;
use anyhow::Result;
use rusqlite::Connection;
use std::collections::VecDeque;

// Retain only a few text projections when adjacent ranked hits change owner.
const CACHED_STUDIES: usize = 4;

#[derive(Default)]
pub(super) struct GraphCache(VecDeque<(String, Option<GraphSnapshot>)>);

impl GraphCache {
    fn find<'a>(
        &'a mut self, conn: &Connection, study_id: &str, node_id: &str,
    ) -> Result<Option<&'a GraphNode>> {
        let index = if let Some(index) = self.0.iter().position(|(id, _)| id == study_id) {
            index
        } else {
            let graph = live_study(conn, study_id)?.map(|study| graph::load(conn, &study)).transpose()?;
            if self.0.len() == CACHED_STUDIES { self.0.pop_front(); }
            self.0.push_back((study_id.to_owned(), graph));
            self.0.len() - 1
        };
        Ok(self.0[index].1.as_ref().and_then(|graph| graph.find(node_id)))
    }
}

pub(super) fn collect(
    conn: &Connection, plan: &SearchPlan, scope: &Scope<'_>,
    active: Option<&str>, results: &mut Results,
) -> Result<GraphCache> {
    let mut cache = GraphCache::default();
    if results.budgets.primary_per_kind == 0 { return Ok(cache); }
    collect_indexed(results, |kinds, limit| {
        search_index::indexed_hits(conn, plan, scope.indexed(), kinds, limit)
    })?;
    presentation::append(conn, scope, active, &mut cache, results)?;
    Ok(cache)
}

pub(super) fn collect_indexed(
    results: &mut Results,
    mut fetch: impl FnMut(&[SearchHitKind], usize) -> Result<Vec<SearchHit>>,
) -> Result<()> {
    let limit = results.budgets.primary_per_kind;
    let first = fetch(&[], limit)?;
    // indexed_hits exhausts ranked and permitted substring matches before
    // returning a short batch. Each kind query would only repeat those hits.
    let exhausted = first.len() < limit;
    for hit in first {
        results.primary(hit);
    }
    if exhausted { return Ok(()); }
    for kind in PRIMARY_KINDS {
        if !results.primary_room(kind) { continue; }
        for hit in fetch(&[kind], limit)? {
            results.primary(hit);
        }
    }
    Ok(())
}

fn outline(
    conn: &Connection, scope: &Scope<'_>, sources: &mut Sources, cache: &mut GraphCache,
    hit: &SearchHit, results: &mut Results,
) -> Result<()> {
    if !results.outline_room() || hit.kind != SearchHitKind::MindMapNode { return Ok(()); }
    let Some(study_id) = hit.study_set_id.as_deref() else { return Ok(()); };
    let Some(node) = cache.find(conn, study_id, &hit.entity_id)? else { return Ok(()); };
    if scope.permits_node(node) {
        results.candidate(candidates::outline(conn, sources, node, hit.snippet.clone(), false)?);
    }
    Ok(())
}

pub(super) fn structured(
    conn: &Connection, plan: &SearchPlan, scope: &Scope<'_>,
    sources: &mut Sources, mut cache: GraphCache, results: &mut Results,
) -> Result<()> {
    for index in 0..results.value.primary_hits.len() {
        results.show_primary(index);
        // The bounded primary list is stable; supplements append to another bucket.
        let hit = results.value.primary_hits[index].clone();
        outline(conn, scope, sources, &mut cache, &hit, results)?;
    }
    if results.outline_room() {
        search_index::visit_indexed_hits(
            conn, plan, scope.indexed(), &[SearchHitKind::MindMapNode],
            |hit| {
                outline(conn, scope, sources, &mut cache, &hit, results)?;
                Ok(results.outline_room())
            },
        )?;
    }
    Ok(())
}
