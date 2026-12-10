//! Load and normalize study ownership, documents, layers and canvas ancestry.
use super::{array, fresh, id, IdMap, Report, TABLES};
use aexus_core::models::StudySet;
use anyhow::{bail, ensure, Context, Result};
use rusqlite::Connection;
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

pub(super) struct Source {
    pub(super) key: String,
    pub(super) study: Value,
    pub(super) rows: BTreeMap<&'static str, Vec<Value>>,
    pub(super) workbook: Value,
    pub(super) canvas: IdMap,
    pub(super) ink: HashMap<(String, String), String>,
    pub(super) embedded: IdMap,
}

impl Source {
    pub(super) fn read(c: &Connection, key: String) -> Result<Self> {
        let raw: String = c.query_row(
            "SELECT payload_json FROM study_sets WHERE id=? AND is_trashed=0",
            [&key],
            |r| r.get(0),
        )?;
        let study: Value = serde_json::from_str(&raw)?;
        ensure!(id(&study)? == key, "study ownership mismatch");
        let mut rows = BTreeMap::new();
        for table in TABLES {
            let order = if table == "mindmap_nodes" {
                "sort_order,rowid"
            } else {
                "rowid"
            };
            let sql=format!("SELECT id,payload_json FROM {table} WHERE study_set_id=? AND payload_json IS NOT NULL ORDER BY {order}");
            let mut stmt = c.prepare(&sql)?;
            let mut found = Vec::new();
            let mut cursor = stmt.query([&key])?;
            while let Some(row) = cursor.next()? {
                let record: Value = serde_json::from_str(&row.get::<_, String>(1)?)?;
                ensure!(
                    id(&record)? == row.get::<_, String>(0)?
                        && record["studySetID"] == key.as_str(),
                    "source {key}/{table} payload ownership mismatch"
                );
                found.push(record);
            }
            rows.insert(table, found);
        }
        let model: StudySet = serde_json::from_value(study.clone())?;
        let book = aexus_core::db::snapshot_study_workbook(c, &model)?;
        Ok(Self {
            key,
            study,
            rows,
            workbook: serde_json::to_value(book)?,
            canvas: HashMap::new(),
            ink: HashMap::new(),
            embedded: HashMap::new(),
        })
    }
}

pub(super) fn resolve(c: &Connection, token: &str) -> Result<String> {
    ensure!(!token.trim().is_empty(), "empty study identifier");
    let mut stmt=c.prepare("SELECT id FROM study_sets WHERE is_trashed=0 AND (id=?1 COLLATE NOCASE OR title=?1 COLLATE NOCASE OR substr(id,1,length(?1))=?1 COLLATE NOCASE)
                            ORDER BY CASE WHEN id=?1 COLLATE NOCASE THEN 0 ELSE 1 END, id")?;
    let hits = stmt
        .query_map([token], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if let Some(key) = hits.first() {
        if hits.len() == 1 || key.eq_ignore_ascii_case(token) {
            return Ok(key.clone());
        }
    }
    bail!("study {token:?} is missing, in Trash or ambiguous");
}

pub(super) fn destination(
    c: &Connection,
    sources: &mut [Source],
    title: Option<&str>,
    target: &str,
    now: f64,
) -> Result<Value> {
    let mut study = sources[0].study.clone();
    let default_title = if sources.len() == 1 {
        format!("{} 副本", study["title"].as_str().unwrap_or_default())
    } else {
        "合并学习集".into()
    };
    let title = title.unwrap_or(&default_title).trim();
    ensure!(!title.is_empty(), "study title must not be empty");
    if !sources
        .iter()
        .all(|s| s.study["folderID"] == study["folderID"])
    {
        study["folderID"] = Value::Null;
    }
    let old_active = study["activeDocumentID"].as_str().map(str::to_owned);
    let mut docs = Vec::new();
    let mut seen = HashSet::new();
    let mut tags = Vec::new();
    let mut notebooks = Vec::new();
    let mut bound = HashSet::new();
    let mut ink = Map::new();
    for source in sources.iter_mut() {
        let mut add_doc = |key: &str| -> Result<()> {
            if seen.insert(key.to_owned()) {
                let valid: bool = c.query_row(
                    "SELECT EXISTS(SELECT 1 FROM documents WHERE id=? AND is_trashed=0)",
                    [key],
                    |r| r.get(0),
                )?;
                ensure!(valid, "source document missing or in Trash: {key}");
                docs.push(key.to_owned());
            }
            Ok(())
        };
        for key in array(&source.study["documentIDs"])
            .iter()
            .filter_map(Value::as_str)
        {
            add_doc(key)?;
        }
        for rows in source.rows.values() {
            for row in rows {
                if let Some(key) = row["documentID"].as_str() {
                    add_doc(key)?;
                }
            }
        }
        for tag in array(&source.study["tags"]) {
            if !tags.contains(tag) {
                tags.push(tag.clone());
            }
        }
        for pair in array(&source.study["attachedNotebooks"]) {
            let a = pair["sourceDocumentID"]
                .as_str()
                .context("invalid attached notebook source")?;
            let b = pair["notebookDocumentID"]
                .as_str()
                .context("invalid attached notebook destination")?;
            add_doc(a)?;
            add_doc(b)?;
            if bound.contains(a) || bound.contains(b) {
                continue;
            }
            bound.insert(a.to_owned());
            bound.insert(b.to_owned());
            let mut pair = pair.clone();
            pair["id"] = json!(fresh());
            notebooks.push(pair);
        }
        for (doc, state) in source.study["inkLayersByDocument"]
            .as_object()
            .into_iter()
            .flatten()
        {
            if !seen.contains(doc) {
                continue;
            }
            let mut local = state.clone();
            let prior = ink.get(doc).cloned();
            let mut layers = prior
                .as_ref()
                .map(|v: &Value| array(&v["customLayers"]).to_vec())
                .unwrap_or_default();
            let mut names: HashSet<_> = layers
                .iter()
                .filter_map(|v| v["name"].as_str())
                .map(str::to_lowercase)
                .collect();
            for layer in array(&local["customLayers"]) {
                let key = id(layer)?;
                let new = fresh();
                source.ink.insert((doc.clone(), key.into()), new.clone());
                let mut copied = layer.clone();
                copied["id"] = json!(new);
                let original = layer["name"].as_str().unwrap_or("Layer");
                let mut title = original.to_owned();
                let mut suffix = 2;
                while !names.insert(title.to_lowercase()) {
                    title = format!("{original} ({suffix})");
                    suffix += 1;
                }
                copied["name"] = json!(title);
                layers.push(copied);
            }
            if let Some(old) = prior {
                local = old;
            } else {
                for key in ["activeID", "referenceID"] {
                    if let Some(new) = local[key]
                        .as_str()
                        .and_then(|old| source.ink.get(&(doc.clone(), old.into())))
                    {
                        local[key] = json!(new);
                    }
                }
            }
            local["customLayers"] = Value::Array(layers);
            ink.insert(doc.clone(), local);
        }
    }
    study["id"] = json!(target);
    study["title"] = json!(title);
    study["createdAt"] = json!(now);
    study["updatedAt"] = json!(now);
    study["isPinned"] = json!(false);
    study["isTrashed"] = json!(false);
    study["activeDocumentID"] = json!(old_active
        .filter(|k| seen.contains(k))
        .or_else(|| docs.first().cloned()));
    study["documentIDs"] = json!(docs);
    study["tags"] = Value::Array(tags);
    study["attachedNotebooks"] = if notebooks.is_empty() {
        Value::Null
    } else {
        Value::Array(notebooks)
    };
    study["inkLayersByDocument"] = if ink.is_empty() {
        Value::Null
    } else {
        Value::Object(ink)
    };
    Ok(study)
}

pub(super) fn parents(source: &Source, report: &mut Report) -> IdMap {
    let nodes = &source.rows["mindmap_nodes"];
    let available: HashSet<_> = nodes.iter().filter_map(|v| v["id"].as_str()).collect();
    let mut parents = IdMap::new();
    for node in nodes {
        if let (Some(key), Some(parent)) = (node["id"].as_str(), node["parentID"].as_str()) {
            if key != parent && available.contains(parent) {
                parents.insert(key.into(), parent.into());
            } else {
                report.omit(&source.key, "parentID", parent);
            }
        }
    }
    let mut done = HashSet::new();
    for node in nodes {
        let Some(key) = node["id"].as_str() else {
            continue;
        };
        let mut active = HashSet::new();
        let mut current = key.to_owned();
        while !done.contains(&current) {
            if !active.insert(current.clone()) {
                if let Some(link) = parents.remove(&current) {
                    report.omit(&source.key, "parent cycle", &link);
                }
                break;
            }
            let Some(next) = parents.get(&current) else {
                break;
            };
            current = next.clone();
        }
        done.extend(active);
    }
    parents
}

pub(super) fn vertical_extent(source: &Source) -> Option<(f64, f64)> {
    let mut lo = f64::INFINITY;
    let mut hi = f64::NEG_INFINITY;
    for table in ["mindmap_nodes", "mindmap_frames"] {
        for item in &source.rows[table] {
            if item["childMindMapOwnerID"].is_string() {
                continue;
            }
            let rect = if table == "mindmap_frames" {
                &item["rect"]
            } else {
                item
            };
            let y = rect["y"].as_f64().unwrap_or(0.);
            lo = lo.min(y);
            hi = hi.max(y + rect["height"].as_f64().unwrap_or(0.));
        }
    }
    (lo <= hi).then_some((lo, hi))
}

