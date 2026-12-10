//! Allocate copy-local identities and rewrite workbook references and resources.
use super::{array, fresh, id, IdMap, Report, Source, TABLES};
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::collections::HashMap;

fn collect_canvas(v: &Value, out: &mut IdMap, nodes: &IdMap) -> Result<()> {
    let key = id(v)?;
    ensure!(!out.contains_key(key), "duplicate workbook topic {key}");
    let legacy = v["extras"]["aexus.margin.legacyNodeID"].as_str();
    let next = nodes
        .get(key)
        .or_else(|| legacy.and_then(|k| nodes.get(k)))
        .cloned()
        .unwrap_or_else(fresh);
    out.insert(key.to_owned(), next.clone());
    if let Some(ext) = v["foreignID"].as_str().filter(|s| *s != key) {
        if let Some(prior) = out.insert(ext.to_owned(), next.clone()) {
            ensure!(prior == next, "ambiguous foreign topic ID {ext}");
        }
    }
    for child in array(&v["children"]) {
        collect_canvas(child, out, nodes)?;
    }
    for stored in array(&v["extras"]["aexusMergedTopics"]) {
        // Merged topic snapshots remain addressable for source navigation and undo.
        if let Some(k) = stored["id"].as_str() {
            if !out.contains_key(k) {
                collect_canvas(stored, out, nodes)?;
            }
        }
    }
    Ok(())
}

pub(super) fn source_maps(sources: &mut [Source]) -> Result<HashMap<&'static str, IdMap>> {
    let mut maps = HashMap::new();
    for table in TABLES {
        let mut ids = IdMap::new();
        for source in sources.iter() {
            for row in &source.rows[table] {
                let old = id(row)?;
                ensure!(
                    ids.insert(old.into(), fresh()).is_none(),
                    "duplicate {table} ID {old}"
                );
            }
        }
        maps.insert(table, ids);
    }
    for source in sources {
        for row in source.rows.values().flatten() {
            for group in ["comments", "blocks", "strokes", "clozeSpans"] {
                for item in array(&row[group]) {
                    if let Some(id) = item["id"].as_str() {
                        source.embedded.entry(id.into()).or_insert_with(fresh);
                    }
                }
            }
        }
        for sheet in array(&source.workbook["sheets"]) {
            collect_canvas(&sheet["root"], &mut source.canvas, &maps["mindmap_nodes"])?;
            for t in array(&sheet["floating"]) {
                collect_canvas(t, &mut source.canvas, &maps["mindmap_nodes"])?;
            }
        }
    }
    Ok(maps)
}

pub(super) struct Rewrite<'a> {
    pub(super) source: &'a Source,
    pub(super) maps: &'a HashMap<&'static str, IdMap>,
    pub(super) target: &'a str,
    pub(super) report: &'a mut Report,
}
impl Rewrite<'_> {
    pub(super) fn lookup(&mut self, key: &str, group: &str, field: &str) -> Option<String> {
        if key.is_empty() {
            return None;
        }
        let value = match group {
            "node" => self
                .source
                .canvas
                .get(key)
                .or_else(|| self.maps["mindmap_nodes"].get(key)),
            "legacy" => self.maps["mindmap_nodes"].get(key),
            _ => self.maps.get(group).and_then(|m| m.get(key)),
        };
        if value.is_none() {
            self.report.omit(&self.source.key, field, key);
        }
        value.cloned()
    }
    fn field(&mut self, row: &mut Value, field: &str, group: &str) {
        let Some(value) = row.get_mut(field) else {
            return;
        };
        if let Some(key) = value.as_str() {
            *value = json!(self.lookup(key, group, field));
        } else if let Some(arr) = value.as_array_mut() {
            arr.retain_mut(|v| {
                if let Some(k) = v.as_str() {
                    if let Some(new) = self.lookup(k, group, field) {
                        *v = Value::String(new);
                        true
                    } else {
                        false
                    }
                } else {
                    true
                }
            });
        }
    }
    pub(super) fn entity_refs(&mut self, v: &mut Value) {
        for k in [
            "linkedNodeID",
            "linkedNodeIDs",
            "sourceNodeID",
            "targetNodeID",
            "nodeIDs",
        ] {
            self.field(v, k, "node");
        }
        for k in ["parentID", "childMindMapOwnerID"] {
            self.field(v, k, "legacy");
        }
        for k in ["excerptID", "mergedExcerptIDs", "sourceExcerptID"] {
            self.field(v, k, "excerpts");
        }
        self.field(v, "cardID", "flashcards");
        if let Some(old) = v["inkLayerID"].as_str() {
            if let Some(key) = self
                .source
                .ink
                .get(&(v["documentID"].as_str().unwrap_or("").into(), old.into()))
            {
                v["inkLayerID"] = json!(key);
            }
        }
    }
    fn topic(&mut self, topic: &mut Value) -> Result<()> {
        let original = id(topic)?.to_owned();
        let next = self
            .source
            .canvas
            .get(&original)
            .context("unindexed workbook topic")?;
        topic["id"] = json!(next);
        if topic.get("foreignID").is_some() {
            topic["foreignID"] = Value::Null;
        }
        if let Some(extras) = topic.get_mut("extras") {
            if extras.get("id").is_some() {
                extras["id"] = json!(next);
            }
            for k in [
                "aexusExcerptID",
                "excerptID",
                "aexusMergedExcerptIDs",
                "mergedExcerptIDs",
                "aexus.margin.excerptIDs",
            ] {
                self.field(extras, k, "excerpts");
            }
            self.field(extras, "aexus.margin.legacyNodeID", "legacy");
            if let Some(v) = extras.get_mut("aexus.margin.nodeDetails") {
                self.field(v, "id", "legacy");
                v["studySetID"] = json!(self.target);
                self.entity_refs(v);
                new_nested(v, "comments", &self.source.embedded);
            }
            if let Some(a) = extras.get_mut("aexusSources").and_then(Value::as_array_mut) {
                a.retain_mut(|v| {
                    if v.is_object() {
                        self.field(v, "topicID", "node");
                        self.field(v, "excerptID", "excerpts");
                        self.field(v, "aexusExcerptID", "excerpts");
                        v["excerptID"].is_string()
                            || v["aexusExcerptID"].is_string()
                            || (v["documentID"].is_string() && v["pageIndex"].is_number())
                    } else if let Some(k) = v.as_str() {
                        if let Some(n) = self.lookup(k, "excerpts", "aexusSources") {
                            *v = json!(n);
                            true
                        } else {
                            false
                        }
                    } else {
                        true
                    }
                });
            }
            if let Some(archive) = extras
                .get_mut("aexusMergedTopics")
                .and_then(Value::as_array_mut)
            {
                for stored in archive {
                    if stored["id"].is_string() {
                        self.topic(stored)?;
                    }
                }
            }
        }
        if let Some(children) = topic.get_mut("children").and_then(Value::as_array_mut) {
            for child in children {
                self.topic(child)?;
            }
        }
        Ok(())
    }
}

pub(super) fn new_nested(row: &mut Value, key: &str, ids: &IdMap) {
    if let Some(items) = row.get_mut(key).and_then(Value::as_array_mut) {
        for item in items {
            if let Some(old) = item["id"].as_str() {
                item["id"] = json!(ids.get(old).cloned().unwrap_or_else(fresh));
            }
        }
    }
}

fn resource_path(value: &mut Value, changes: &IdMap, field: &str) {
    match value {
        Value::Object(obj) => {
            for (k, v) in obj {
                resource_path(v, changes, k);
            }
        }
        Value::Array(list) => {
            for v in list {
                resource_path(v, changes, field);
            }
        }
        Value::String(s)
            if matches!(
                field,
                "href"
                    | "src"
                    | "link"
                    | "attachmentResource"
                    | "resource"
                    | "path"
                    | "resourcePath"
            ) =>
        {
            let (prefix, path) = s
                .strip_prefix("xap:")
                .map_or(("", s.as_str()), |p| ("xap:", p));
            if let Some(new) = changes.get(path) {
                *s = format!("{prefix}{new}");
            }
        }
        _ => {}
    }
}

fn map_raw_ids(v: &mut Value, ids: &IdMap, field: &str) {
    match v {
        Value::Object(obj) => {
            for (k, v) in obj {
                map_raw_ids(v, ids, k);
            }
        }
        Value::Array(items) => {
            for v in items {
                map_raw_ids(v, ids, field);
            }
        }
        Value::String(key)
            if matches!(
                field,
                "id" | "topicId"
                    | "topicID"
                    | "localTopicId"
                    | "localSheetId"
                    | "sheetId"
                    | "activeSheetID"
                    | "end1Id"
                    | "end2Id"
                    | "source"
                    | "target"
                    | "topics"
                    | "activeSheetId"
            ) =>
        {
            if let Some(new) = ids.get(key) {
                *key = new.clone();
            }
        }
        _ => {}
    }
}

pub(super) fn add_workbook(combined: &mut Value, r: &mut Rewrite<'_>) -> Result<()> {
    let mut book = r.source.workbook.clone();
    let mut resource_changes = IdMap::new();
    let mut assets = combined["resources"]
        .as_object()
        .cloned()
        .unwrap_or_default();
    let mut manifest = combined["manifest"]
        .as_object()
        .cloned()
        .unwrap_or_default();
    for (key, value) in book["resources"].as_object().into_iter().flatten() {
        let name = if assets.get(key).is_some_and(|existing| existing != value) {
            let suffix = key.rsplit('/').next().unwrap_or("asset");
            format!("resources/{}-{suffix}", fresh())
        } else {
            key.clone()
        };
        assets.insert(name.clone(), value.clone());
        if &name != key {
            resource_changes.insert(key.clone(), name);
        }
    }
    let mut file_entries = manifest
        .get("file-entries")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    for (k, v) in book["manifest"]["file-entries"]
        .as_object()
        .into_iter()
        .flatten()
    {
        file_entries
            .entry(resource_changes.get(k).unwrap_or(k).clone())
            .or_insert_with(|| v.clone());
    }
    for (k, v) in book["manifest"].as_object().into_iter().flatten() {
        manifest.entry(k.clone()).or_insert_with(|| v.clone());
    }
    if !file_entries.is_empty() {
        manifest.insert("file-entries".into(), Value::Object(file_entries));
    }
    combined["manifest"] = Value::Object(manifest);
    combined["resources"] = Value::Object(assets);

    let mut archive_ids = r.source.canvas.clone();
    let first = combined["sheets"].as_array().is_some_and(Vec::is_empty);
    for sheet in book["sheets"]
        .as_array_mut()
        .context("invalid source workbook")?
    {
        let key = id(sheet)?.to_owned();
        let next = fresh();
        archive_ids.insert(key, next.clone());
        if let Some(ext) = sheet["foreignID"].as_str() {
            archive_ids.insert(ext.into(), next.clone());
        }
        sheet["id"] = json!(next);
        if sheet.get("foreignID").is_some() {
            sheet["foreignID"] = Value::Null;
        }
        if let Some(extras) = sheet.get_mut("extras") {
            r.field(extras, "aexus.margin.childMapID", "legacy");
        }
        r.topic(&mut sheet["root"])?;
        if let Some(floating) = sheet.get_mut("floating").and_then(Value::as_array_mut) {
            for t in floating {
                r.topic(t)?;
            }
        }
        for group in ["relationships", "boundaries", "summaries"] {
            if let Some(items) = sheet.get_mut(group).and_then(Value::as_array_mut) {
                items.retain_mut(|v| {
                    if let Some(old) = v["id"].as_str() {
                        let next = fresh();
                        archive_ids.insert(old.into(), next.clone());
                        v["id"] = json!(next);
                    }
                    if group == "relationships" {
                        r.field(v, "source", "node");
                        r.field(v, "target", "node");
                        v["source"].is_string()
                            && v["target"].is_string()
                            && v["source"] != v["target"]
                    } else {
                        r.field(v, "topics", "node");
                        !array(&v["topics"]).is_empty()
                    }
                });
            }
        }
        resource_path(sheet, &resource_changes, "");
        map_raw_ids(sheet, &archive_ids, "");
        combined["sheets"]
            .as_array_mut()
            .context("missing destination sheets")?
            .push(sheet.clone());
    }
    let mut meta = book["metadata"].clone();
    if !meta.is_object() {
        meta = json!({});
    }
    r.field(&mut meta, "aexus.margin.seenCaptures", "excerpts");
    map_raw_ids(&mut meta, &archive_ids, "");
    if first {
        combined["metadata"] = meta;
    } else {
        let mut ids = array(&combined["metadata"]["aexus.margin.seenCaptures"]).to_vec();
        for v in array(&meta["aexus.margin.seenCaptures"]) {
            if !ids.contains(v) {
                ids.push(v.clone());
            }
        }
        combined["metadata"]["aexus.margin.seenCaptures"] = Value::Array(ids);
    }
    Ok(())
}

