use super::topic_id;
use crate::db::excerpt_comments::row_id;
use crate::db::node_projection::NodeProjection;
use crate::models::{now_millis, CrossLinkStyle};
use aexus_mind::{Relationship, Sheet, Topic, Workbook};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::borrow::Cow;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

const ROW: &str = "aexus.margin.legacyLinkID";
const RECORD: &str = "aexus.margin.linkRecord";
const COLOR: &str = "aexus.margin.colorIndex";
const DETAILS: &str = "aexus.margin.nodeDetails";
const VERSION: &str = "aexus.margin.linkProjectionVersion";
type Pairs = BTreeSet<(String, String)>;

fn owner(sheet: &Sheet) -> Option<&str> {
    sheet.extras.get("aexus.margin.childMapID").and_then(Value::as_str)
}

fn row_key(rel: &Relationship) -> &str {
    rel.native_fields.get(ROW).and_then(Value::as_str).unwrap_or(&rel.id)
}

pub(super) fn remember(rel: &mut Relationship, raw: &Value) {
    rel.native_fields.insert(ROW.into(), raw["id"].clone());
    rel.native_fields.insert(RECORD.into(), raw.clone());
}

pub(super) fn mark(book: &mut Workbook) {
    book.metadata.insert(VERSION.into(), json!(1));
}

// Older projections hashed non-UUID IDs without retaining the reverse mapping.
// Recognize both the original record and its endpoints within the projected sheet.
pub(in crate::db) fn hydrate(conn: &Connection, study: &str, book: &mut Workbook) -> Result<()> {
    let has_links = book.sheets.iter().any(|s| s.relationships.iter().any(tagged));
    if book.metadata.contains_key(VERSION) || !has_links && !book.metadata.contains_key("aexus.margin.seenCaptures") {
        return Ok(());
    }
    if book.sheets.iter().any(|s| !s.relationships.is_empty()) {
        let rows = super::load_links(conn, study)?;
        let mut lookup = HashMap::new();
        for (row, raw) in &rows {
            lookup.insert(row.id.clone(), (row, raw));
            lookup.entry(topic_id(&row.id)).or_insert((row, raw));
        }
        for sheet in &mut book.sheets {
            for i in 0..sheet.relationships.len() {
                let rel = &sheet.relationships[i];
                let Some((row, raw)) = lookup.get(row_key(rel)) else { continue };
                let endpoints = sheet.find(&rel.source).zip(sheet.find(&rel.target));
                if endpoints.is_some_and(|(a, b)| row_id(a) == row.source_node_id && row_id(b) == row.target_node_id) {
                    remember(&mut sheet.relationships[i], raw);
                }
            }
        }
    }
    mark(book);
    Ok(())
}

fn tagged(rel: &Relationship) -> bool {
    rel.native_fields.contains_key(ROW) || rel.native_fields.contains_key(COLOR)
}

fn requests_native(study: &str, sheet: &Sheet, rel: &Relationship) -> bool {
    if rel.native_fields.contains_key(ROW) {
        return true;
    }
    let Some((a, b)) = sheet.find(&rel.source).zip(sheet.find(&rel.target)) else { return false };
    [(a, b), (b, a)].iter().all(|(node, peer)| {
        node.extras.get(DETAILS).is_some_and(|detail| {
            detail["studySetID"].as_str() == Some(study)
                && detail["linkedNodeIDs"].as_array().is_some_and(|ids| {
                    ids.iter().any(|id| id.as_str() == Some(row_id(peer)))
                })
        })
    })
}

fn endpoint(projection: &mut NodeProjection<'_>, sheet: &Sheet, topic: &Topic) -> Result<String> {
    let (conn, study) = (projection.conn, projection.study);
    let key = row_id(topic);
    let existing: Option<(String, Option<String>)> = conn.query_row(
        "SELECT study_set_id,json_extract(payload_json,'$.childMindMapOwnerID') FROM mindmap_nodes WHERE id=?",
        [key], |r| Ok((r.get(0)?, r.get(1)?)),
    ).optional()?;
    if let Some((scope, native_owner)) = existing {
        ensure!(scope == study && native_owner.as_deref() == owner(sheet), "Cross-link endpoint belongs to another study or sheet");
    } else {
        projection.path(sheet, topic)?;
    }
    Ok(key.to_owned())
}

fn touch(pairs: &mut Pairs, a: &str, b: &str) {
    let pair = if a < b { (a, b) } else { (b, a) };
    pairs.insert((pair.0.to_owned(), pair.1.to_owned()));
}

fn store(
    projection: &mut NodeProjection<'_>, sheet: &Sheet, rel: &Relationship,
    old: Option<&Relationship>, pairs: &mut Pairs,
) -> Result<Option<Value>> {
    let (conn, study) = (projection.conn, projection.study);
    let key = old.map_or_else(|| row_key(rel), row_key);
    let existing: Option<(String, String, String, String)> = conn.query_row(
        "SELECT study_set_id,source_node_id,target_node_id,payload_json FROM cross_links WHERE id=?",
        [key], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
    ).optional()?;
    // Imported workbooks can carry a legacy ID without an associated library row.
    if old.is_some() && existing.is_none() { return Ok(None); }
    ensure!(rel.source != rel.target, "Cross-link endpoints must be distinct");
    let src = endpoint(projection, sheet, sheet.find(&rel.source).context("Missing cross-link source on sheet")?)?;
    let dst = endpoint(projection, sheet, sheet.find(&rel.target).context("Missing cross-link target on sheet")?)?;
    ensure!(src != dst, "Cross-link endpoints resolve to the same native node");
    let mut raw = if let Some((scope, a, b, payload)) = existing {
        ensure!(scope == study && old.is_some(), "Cross-link ID already belongs to a different relationship");
        touch(pairs, &a, &b);
        serde_json::from_str(&payload)?
    } else if let Some(record) = rel.native_fields.get(RECORD) {
        ensure!(record["id"].as_str() == Some(key) && record["studySetID"].as_str() == Some(study), "Cross-link record belongs to a different ID or study");
        record.clone()
    } else {
        json!({"createdAt":now_millis(),"controlOffset":{"x":0.0,"y":0.0}})
    };
    ensure!(raw.is_object(), "Invalid native cross-link record");
    let color = rel.native_fields.get(COLOR).and_then(Value::as_i64)
        .or_else(|| raw["colorIndex"].as_i64()).unwrap_or(8);
    ensure!((0..16).contains(&color), "Invalid cross-link color");
    let style = if rel.line_style.as_deref() == Some("dashed") {
        CrossLinkStyle::Dashed
    } else if rel.start_arrow.as_deref().is_some_and(|v| v != "none" && !v.is_empty()) {
        CrossLinkStyle::Bidirectional
    } else {
        CrossLinkStyle::CurvedArrow
    };
    raw["id"] = json!(key);
    raw["studySetID"] = json!(study);
    raw["sourceNodeID"] = json!(src);
    raw["targetNodeID"] = json!(dst);
    raw["label"] = json!(rel.title);
    raw["colorIndex"] = json!(color);
    if raw.get("style").is_none() || old.is_none_or(|r| r.line_style != rel.line_style || r.start_arrow != rel.start_arrow) {
        raw["style"] = json!(style);
    }
    for (key, value) in [
        ("lineStyle", json!(rel.line_style)), ("lineShape", json!(rel.line_shape)),
        ("lineWidth", json!(rel.line_width)), ("lineColor", json!(rel.line_color)),
        ("startArrow", json!(rel.start_arrow)), ("endArrow", json!(rel.end_arrow)),
    ] {
        if !value.is_null() || raw.get(key).is_some() { raw[key] = value; }
    }
    conn.execute(
        "INSERT INTO cross_links(id,study_set_id,source_node_id,target_node_id,payload_json) VALUES(?1,?2,?3,?4,?5)
         ON CONFLICT(id) DO UPDATE SET source_node_id=excluded.source_node_id,target_node_id=excluded.target_node_id,
         payload_json=excluded.payload_json WHERE cross_links.study_set_id=excluded.study_set_id",
        params![key, study, src, dst, raw.to_string()],
    )?;
    touch(pairs, &src, &dst);
    Ok(Some(raw))
}

fn erase(conn: &Connection, study: &str, key: &str, pairs: &mut Pairs) -> Result<()> {
    let pair: Option<(String, String)> = conn.query_row(
        "SELECT source_node_id,target_node_id FROM cross_links WHERE id=? AND study_set_id=?",
        params![key, study], |r| Ok((r.get(0)?, r.get(1)?)),
    ).optional()?;
    if let Some((a, b)) = pair {
        conn.execute("DELETE FROM cross_links WHERE id=? AND study_set_id=?", params![key, study])?;
        touch(pairs, &a, &b);
    }
    Ok(())
}

fn edit_neighbors(payload: &mut Value, changes: &[(&str, bool)]) -> Result<bool> {
    ensure!(payload.is_object(), "Invalid cross-link endpoint details");
    if payload.get("linkedNodeIDs").is_none() { payload["linkedNodeIDs"] = json!([]); }
    let ids = payload["linkedNodeIDs"].as_array_mut().context("Invalid native neighbor list")?;
    let mut changed = false;
    for &(id, connected) in changes {
        let had = ids.iter().any(|v| v.as_str() == Some(id));
        if connected != had {
            if connected { ids.push(json!(id)); } else { ids.retain(|v| v.as_str() != Some(id)); }
            changed = true;
        }
    }
    Ok(changed)
}

fn neighbors(conn: &Connection, study: &str, book: &mut Cow<'_, Workbook>, pairs: &Pairs) -> Result<()> {
    if pairs.is_empty() { return Ok(()); }
    let mut changes: BTreeMap<&str, Vec<(&str, bool)>> = BTreeMap::new();
    for (a, b) in pairs {
        let linked: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM cross_links WHERE study_set_id=?1 AND
             ((source_node_id=?2 AND target_node_id=?3) OR (source_node_id=?3 AND target_node_id=?2)))",
            params![study, a, b], |r| r.get(0),
        )?;
        changes.entry(a).or_default().push((b, linked));
        changes.entry(b).or_default().push((a, linked));
    }
    let mut places = HashMap::new();
    for (i, sheet) in book.sheets.iter().enumerate() {
        let mut stack = vec![&sheet.root];
        stack.extend(&sheet.floating);
        while let Some(topic) = stack.pop() {
            let key = row_id(topic);
            if changes.contains_key(key) {
                ensure!(places.insert(key.to_owned(), (i, topic.id.clone())).is_none(), "Ambiguous native cross-link endpoint");
            }
            stack.extend(&topic.children);
        }
    }
    for (key, edits) in changes {
        let current: Option<String> = conn.query_row(
            "SELECT payload_json FROM mindmap_nodes WHERE id=? AND study_set_id=?",
            params![key, study], |r| r.get(0),
        ).optional()?;
        let Some(current) = current else { continue };
        let mut raw: Value = serde_json::from_str(&current)?;
        if edit_neighbors(&mut raw, &edits)? {
            let time = now_millis().max(raw["updatedAt"].as_f64().unwrap_or(0.) + 1.);
            raw["updatedAt"] = json!(time);
            conn.execute("UPDATE mindmap_nodes SET updated_at=?,payload_json=? WHERE id=? AND study_set_id=?",
                params![time, raw.to_string(), key, study])?;
        }
        if let Some((i, id)) = places.get(key) {
            let topic = book.to_mut().sheets[*i].find_mut(id).context("Missing cross-link endpoint")?;
            let details = topic.extras.entry(DETAILS.into()).or_insert(raw);
            edit_neighbors(details, &edits)?;
        }
    }
    Ok(())
}

pub(in crate::db) fn mirror(
    projection: &mut NodeProjection<'_>, before: Option<&Workbook>,
    after: &mut Cow<'_, Workbook>, detached: Option<&str>,
) -> Result<()> {
    let (conn, study) = (projection.conn, projection.study);
    // Portable imports own their initial graph. Only an edit with a known prior
    // snapshot may create native rows; native package rows are restored separately.
    let Some(before) = before else { return Ok(()) };
    let mut previous = HashMap::new();
    for sheet in &before.sheets {
        for rel in sheet.relationships.iter().filter(|rel| tagged(rel)) {
            ensure!(previous.insert(rel.id.as_str(), (sheet, rel)).is_none(), "Duplicate managed relationship ID");
        }
    }
    let mut retained = HashSet::new();
    let mut pairs = Pairs::new();
    let mut remembered = Vec::new();
    for (i, sheet) in after.sheets.iter().enumerate() {
        for (j, rel) in sheet.relationships.iter().enumerate() {
            let prior = previous.get(rel.id.as_str()).copied();
            if !tagged(rel) && prior.is_none() { continue; }
            ensure!(retained.insert(rel.id.as_str()), "Duplicate managed relationship ID");
            if prior.is_some_and(|(s, r)| s.id == sheet.id && owner(s) == owner(sheet) && r == rel) { continue; }
            if prior.is_some_and(|(_, r)| !r.native_fields.contains_key(ROW)) {
                // A pre-existing portable edge has no matched native row. Editing
                // its label or color must not turn it into a new library record.
                continue;
            }
            if prior.is_none() && (!before.sheets.iter().any(|s| s.id == sheet.id) || !requests_native(study, sheet, rel)) {
                continue;
            }
            if let Some(raw) = store(projection, sheet, rel, prior.map(|(_, r)| r), &mut pairs)? {
                remembered.push((i, j, raw));
            }
        }
    }
    for (id, (_, rel)) in previous {
        if !retained.contains(id) && rel.native_fields.contains_key(ROW) {
            erase(conn, study, row_key(rel), &mut pairs)?;
        }
    }
    if let Some(key) = detached { erase(conn, study, key, &mut pairs)?; }
    for (i, j, raw) in remembered { remember(&mut after.to_mut().sheets[i].relationships[j], &raw); }
    neighbors(conn, study, after, &pairs)
}

#[cfg(test)]
mod tests;
