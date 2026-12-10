//! Metadata for returned FTS hits; this pass never emits or reorders results.

use super::GraphCache;
use super::super::results::Results;
use super::super::scope::{live_study, Scope};
use super::super::sources::LIVE_DOCUMENT;
use super::super::types::OmniPrimaryPresentation;
use crate::models::{SearchHit, SearchHitKind};
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::Value;
use std::collections::HashMap;

#[derive(Default)]
struct Titles(HashMap<String, Option<String>>);

impl Titles {
    fn document<'a>(&'a mut self, conn: &Connection, id: Option<&str>) -> Result<Option<&'a str>> {
        let Some(id) = id else { return Ok(None); };
        if !self.0.contains_key(id) {
            // Tags are irrelevant here; malformed tags cannot block a valid title.
            let title = conn.query_row(
                &format!("SELECT d.title FROM documents d WHERE d.id=?1 AND {LIVE_DOCUMENT}"),
                [id], |row| row.get(0),
            ).optional()?;
            self.0.insert(id.to_owned(), title);
        }
        Ok(self.0.get(id).and_then(Option::as_deref))
    }
}

fn excerpt_color(conn: &Connection, active: &str, hit: &SearchHit) -> Result<Option<i32>> {
    let Some(document_id) = hit.document_id.as_deref() else { return Ok(None); };
    let raw: Option<String> = conn.query_row(
        "SELECT payload_json FROM excerpts WHERE id=?1 AND study_set_id=?2 AND document_id=?3",
        params![hit.entity_id, active, document_id], |row| row.get(0),
    ).optional()?;
    let Some(raw) = raw else { return Ok(None); };
    let Ok(value) = serde_json::from_str::<Value>(&raw) else { return Ok(None); };
    if value.get("id").and_then(Value::as_str) != Some(hit.entity_id.as_str())
        || value.get("studySetID").and_then(Value::as_str) != Some(active)
        || value.get("documentID").and_then(Value::as_str) != Some(document_id)
    {
        return Ok(None);
    }
    Ok(value.get("colorIndex").and_then(Value::as_i64)
        .and_then(|color| i32::try_from(color).ok()))
}

pub(super) fn append(
    conn: &Connection, scope: &Scope<'_>, active: Option<&str>,
    cache: &mut GraphCache, results: &mut Results,
) -> Result<()> {
    let Some(active) = active.filter(|id| scope.permits_active(id)) else { return Ok(()); };
    let eligible = |hit: &SearchHit| hit.study_set_id.as_deref() == Some(active)
        && matches!(hit.kind, SearchHitKind::MindMapNode | SearchHitKind::Excerpt);
    if !results.value.primary_hits.iter().any(eligible) { return Ok(()); }
    let Some(study) = live_study(conn, active)? else { return Ok(()); };
    let mut titles = Titles::default();
    let mut skip_nodes = false;
    for index in 0..results.value.primary_hits.len() {
        let hit = &results.value.primary_hits[index];
        if !eligible(hit) { continue; }
        let color_index = match hit.kind {
            SearchHitKind::MindMapNode => {
                if skip_nodes { continue; }
                match cache.find(conn, active, &hit.entity_id) {
                    Ok(Some(node)) if scope.permits_node(node) => node.color_index,
                    Ok(_) => continue,
                    Err(error) if error.is::<serde_json::Error>() => {
                        // Do not cache this as a missing graph: structured outlines
                        // retain their existing decoding/error behavior afterwards.
                        skip_nodes = true;
                        continue;
                    }
                    Err(error) => return Err(error),
                }
            }
            SearchHitKind::Excerpt => {
                let Some(color) = excerpt_color(conn, active, hit)? else { continue; };
                Some(color)
            }
            _ => continue,
        };
        let document_title = titles.document(conn, hit.document_id.as_deref())?;
        let breadcrumb = [Some(study.title.as_str()), document_title]
            .into_iter().flatten().collect::<Vec<_>>().join(" › ");
        results.present_primary(index, OmniPrimaryPresentation { breadcrumb, color_index });
    }
    Ok(())
}
