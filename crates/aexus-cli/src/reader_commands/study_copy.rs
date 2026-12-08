use aexus_core::{
    models::{now_millis, StudySet},
    AexusDatabase,
};
use aexus_mind::Workbook;
use anyhow::{bail, ensure, Context, Result};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

const TABLES: [&str; 8] = [
    "excerpts",
    "mindmap_nodes",
    "page_annotations",
    "pdf_extended_notes",
    "mindmap_frames",
    "cross_links",
    "flashcards",
    "review_logs",
];
type IdMap = HashMap<String, String>;

fn fresh() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}
fn array(value: &Value) -> &[Value] {
    value.as_array().map_or(&[], Vec::as_slice)
}
fn id(value: &Value) -> Result<&str> {
    value["id"]
        .as_str()
        .filter(|s| !s.is_empty())
        .context("record lacks an ID")
}

struct Source {
    key: String,
    study: Value,
    rows: BTreeMap<&'static str, Vec<Value>>,
    workbook: Value,
    canvas: IdMap,
    ink: HashMap<(String, String), String>,
    embedded: IdMap,
}

impl Source {
    fn read(c: &Connection, key: String) -> Result<Self> {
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

#[derive(Default)]
struct Report {
    omissions: Vec<Value>,
    counts: HashMap<&'static str, usize>,
}
impl Report {
    fn omit(&mut self, source: &str, field: &str, key: &str) {
        self.omissions
            .push(json!({"sourceStudySetID":source,"field":field,"targetID":key}));
    }
}

fn resolve(c: &Connection, token: &str) -> Result<String> {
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

fn source_maps(sources: &mut [Source]) -> Result<HashMap<&'static str, IdMap>> {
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

struct Rewrite<'a> {
    source: &'a Source,
    maps: &'a HashMap<&'static str, IdMap>,
    target: &'a str,
    report: &'a mut Report,
}
impl Rewrite<'_> {
    fn lookup(&mut self, key: &str, group: &str, field: &str) -> Option<String> {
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
    fn entity_refs(&mut self, v: &mut Value) {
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

fn new_nested(row: &mut Value, key: &str, ids: &IdMap) {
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

fn add_workbook(combined: &mut Value, r: &mut Rewrite<'_>) -> Result<()> {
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

fn destination(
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

fn parents(source: &Source, report: &mut Report) -> IdMap {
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

fn vertical_extent(source: &Source) -> Option<(f64, f64)> {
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

fn insert_record(c: &Connection, table: &str, old: &str, row: &Value) -> Result<()> {
    let payload = serde_json::to_string(row)?;
    let new = id(row)?;
    let study = row["studySetID"].as_str().context("missing study owner")?;
    let sql=match table {
        "excerpts"=>"INSERT INTO excerpts(id,study_set_id,document_id,page_index,color_index,created_at,payload_json)
                    SELECT ?1,?2,document_id,page_index,color_index,created_at,?4 FROM excerpts WHERE id=?3",
        "mindmap_nodes"=>"INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json)
                    SELECT ?1,?2,json_extract(?4,'$.parentID'),coalesce(json_extract(?4,'$.sortOrder'),sort_order),x,coalesce(json_extract(?4,'$.y'),y),width,height,json_extract(?4,'$.updatedAt'),?4 FROM mindmap_nodes WHERE id=?3",
        "mindmap_frames"=>"INSERT INTO mindmap_frames(id,study_set_id,payload_json) SELECT ?1,?2,?4 FROM mindmap_frames WHERE id=?3",
        "cross_links"=>"INSERT INTO cross_links(id,study_set_id,source_node_id,target_node_id,payload_json)
                    SELECT ?1,?2,json_extract(?4,'$.sourceNodeID'),json_extract(?4,'$.targetNodeID'),?4 FROM cross_links WHERE id=?3",
        "page_annotations"=>"INSERT INTO page_annotations(id,study_set_id,document_id,page_index,created_at,payload_json)
                    SELECT ?1,?2,document_id,page_index,created_at,?4 FROM page_annotations WHERE id=?3",
        "pdf_extended_notes"=>"INSERT INTO pdf_extended_notes(id,study_set_id,document_id,page_index,revision,payload_json)
                    SELECT ?1,?2,document_id,page_index,1,?4 FROM pdf_extended_notes WHERE id=?3",
        "flashcards"=>"INSERT INTO flashcards(id,study_set_id,deck_name,due_at,state,payload_json)
                    SELECT ?1,?2,deck_name,due_at,state,?4 FROM flashcards WHERE id=?3",
        "review_logs"=>"INSERT INTO review_logs(id,study_set_id,card_id,reviewed_at,payload_json)
                    SELECT ?1,?2,json_extract(?4,'$.cardID'),reviewed_at,?4 FROM review_logs WHERE id=?3",
        _=>bail!("unknown study record table"),
    };
    ensure!(
        c.execute(sql, params![new, study, old, payload])? == 1,
        "source changed during copy"
    );
    if matches!(table, "excerpts" | "mindmap_nodes" | "flashcards") {
        c.execute("INSERT INTO native_geometry(table_name,row_id) SELECT table_name,?2 FROM native_geometry WHERE table_name=?1 AND row_id=?3",params![table,new,old])?;
    }
    if matches!(table, "excerpts" | "flashcards") {
        let kind = if table == "excerpts" {
            "excerpt"
        } else {
            "flashcard"
        };
        let title = if table == "excerpts" {
            row["text"]
                .as_str()
                .unwrap_or_default()
                .chars()
                .take(60)
                .collect::<String>()
        } else {
            row["frontTitle"].as_str().unwrap_or_default().to_owned()
        };
        let body = if table == "excerpts" {
            ["text", "ocrText", "commentText"]
        } else {
            ["frontPrompt", "backContent", "clozeMarkup"]
        };
        let body = body
            .iter()
            .filter_map(|k| row[*k].as_str())
            .collect::<Vec<_>>()
            .join(" ");
        let tags = array(&row["tags"])
            .iter()
            .filter_map(Value::as_str)
            .collect::<Vec<_>>()
            .join(" ");
        c.execute("INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags) VALUES(?,?,?,?,?,?,?,?)",
            params![kind,new,study,row["documentID"].as_str().unwrap_or(""),row["pageIndex"].as_i64().unwrap_or(0),title,body,tags])?;
    }
    Ok(())
}

fn copy_records(
    c: &Connection,
    r: &mut Rewrite<'_>,
    offset: f64,
    root_order: &mut usize,
    now: f64,
) -> Result<()> {
    let source = r.source;
    let valid_parents = parents(source, r.report);
    for table in TABLES {
        for original in &source.rows[table] {
            let old = id(original)?;
            let mut row = original.clone();
            row["studySetID"] = json!(r.target);
            row["id"] = json!(r.maps[table][old]);
            if table == "mindmap_nodes" {
                row["parentID"] = json!(valid_parents.get(old));
            }
            r.entity_refs(&mut row);
            match table {
                "mindmap_nodes" => {
                    new_nested(&mut row, "comments", &source.embedded);
                    if row["childMindMapOwnerID"].is_null() {
                        row["y"] = json!(row["y"].as_f64().unwrap_or(0.) + offset);
                        if row["parentID"].is_null() {
                            row["sortOrder"] = json!(*root_order);
                            *root_order += 1;
                        }
                    }
                    row["updatedAt"] = json!(now);
                }
                "excerpts" => {
                    new_nested(&mut row, "clozeSpans", &source.embedded);
                    row["updatedAt"] = json!(now);
                }
                "pdf_extended_notes" => {
                    new_nested(&mut row, "blocks", &source.embedded);
                    new_nested(&mut row, "strokes", &source.embedded);
                    row["revision"] = json!(1);
                }
                "mindmap_frames" if row["childMindMapOwnerID"].is_null() => {
                    row["rect"]["y"] = json!(row["rect"]["y"].as_f64().unwrap_or(0.) + offset);
                }
                "cross_links"
                    if !row["sourceNodeID"].is_string()
                        || !row["targetNodeID"].is_string()
                        || row["sourceNodeID"] == row["targetNodeID"] =>
                {
                    r.report.omit(&r.source.key, "cross link", old);
                    continue;
                }
                "review_logs" if !row["cardID"].is_string() => {
                    continue;
                }
                _ => {}
            }
            insert_record(c, table, old, &row)?;
            if table == "flashcards" {
                let prior:Option<String>=c.query_row("SELECT original_node_id FROM card_link_origins WHERE card_id=? AND study_set_id=?",
                    params![old,r.source.key],|row|row.get(0)).optional()?;
                if let Some(key) = prior.and_then(|k| r.lookup(&k, "node", "originalNodeID")) {
                    c.execute("INSERT INTO card_link_origins(card_id,study_set_id,original_node_id) VALUES(?,?,?)",params![id(&row)?,r.target,key])?;
                }
            }
            *r.report.counts.entry(table).or_default() += 1;
        }
    }
    Ok(())
}

fn copy_review_undo(c: &Connection, r: &mut Rewrite<'_>) -> Result<()> {
    let mut q=c.prepare("SELECT u.log_id,u.card_id,u.before_json,u.after_json
        FROM review_undo u JOIN review_logs l ON l.id=u.log_id AND l.card_id=u.card_id WHERE l.study_set_id=?")?;
    let mut rows = q.query([&r.source.key])?;
    while let Some(row) = rows.next()? {
        let log = row.get::<_, String>(0)?;
        let card = row.get::<_, String>(1)?;
        let (Some(log_id), Some(card_id)) = (
            r.lookup(&log, "review_logs", "undo log"),
            r.lookup(&card, "flashcards", "undo card"),
        ) else {
            continue;
        };
        let mut snapshots = Vec::with_capacity(2);
        for column in [2, 3] {
            let mut data: Value = serde_json::from_str(&row.get::<_, String>(column)?)?;
            ensure!(
                id(&data)? == card && data["studySetID"] == r.source.key.as_str(),
                "review snapshot ownership mismatch"
            );
            data["id"] = json!(card_id);
            data["studySetID"] = json!(r.target);
            r.entity_refs(&mut data);
            snapshots.push(data.to_string());
        }
        c.execute(
            "INSERT INTO review_undo(log_id,card_id,before_json,after_json)
            SELECT id,card_id,?3,?4 FROM review_logs WHERE id=?1 AND card_id=?2",
            params![log_id, card_id, snapshots[0], snapshots[1]],
        )?;
    }
    Ok(())
}

fn copy_virtual(c: &Connection, r: &mut Rewrite<'_>) -> Result<()> {
    let mut groups = IdMap::new();
    let mut q=c.prepare("SELECT group_id,excerpt_id FROM virtual_excerpt_members WHERE study_set_id=? AND is_origin=1")?;
    let groups_read = q.query_map([&r.source.key], |v| {
        Ok((v.get::<_, String>(0)?, v.get::<_, String>(1)?))
    })?;
    for row in groups_read {
        let (group, old) = row?;
        if let Some(new) = r.lookup(&old, "excerpts", "virtual group origin") {
            ensure!(
                groups.insert(group, new).is_none(),
                "duplicate virtual excerpt origins"
            );
        }
    }
    let mut q=c.prepare("SELECT excerpt_id,group_id,document_id,page_index,is_origin,linked_node_id FROM virtual_excerpt_members WHERE study_set_id=?")?;
    let mut cursor = q.query([&r.source.key])?;
    let mut used_sites = HashSet::new();
    while let Some(row) = cursor.next()? {
        let old = row.get::<_, String>(0)?;
        let gid = row.get::<_, String>(1)?;
        let Some(member) = r.lookup(&old, "excerpts", "virtual member") else {
            continue;
        };
        let Some(group) = groups.get(&gid) else {
            r.report.omit(&r.source.key, "virtual group", &gid);
            continue;
        };
        let origin: bool = row.get(4)?;
        let doc = row.get::<_, String>(2)?;
        let page = row.get::<_, i64>(3)?;
        let active:Option<Option<String>>=c.query_row("SELECT json_extract(payload_json,'$.linkedNodeID') FROM excerpts WHERE id=? AND study_set_id=? AND document_id=? AND page_index=?",
            params![member,r.target,doc,page],|v|v.get(0)).optional()?;
        ensure!(
            active.is_some() && used_sites.insert((group.clone(), doc.clone(), page)),
            "virtual excerpt coordinates or group ownership mismatch"
        );
        let link = if origin { active.flatten() } else { None };
        c.execute("INSERT INTO virtual_excerpt_members(excerpt_id,group_id,study_set_id,document_id,page_index,is_origin,linked_node_id) VALUES(?,?,?,?,?,?,?)",
            params![member,group,r.target,row.get::<_,String>(2)?,row.get::<_,i64>(3)?,origin,link.unwrap_or_default()])?;
        if !origin {
            c.execute("UPDATE excerpts SET payload_json=json_set(payload_json,'$.linkedNodeID',NULL) WHERE id=?",[member])?;
        }
    }
    let mut q=c.prepare("SELECT source_doc,source_page,destination_doc,destination_page,occurrence_id,filters_json FROM virtual_excerpt_pages WHERE study_set_id=?")?;
    let mut cursor = q.query([&r.source.key])?;
    while let Some(row) = cursor.next()? {
        let doc = row.get::<_, String>(2)?;
        let occurrence = row.get::<_, String>(4)?;
        let source_doc = row.get::<_, String>(0)?;
        let page = row.get::<_, i64>(1)?;
        let dest_page = row.get::<_, i64>(3)?;
        let valid:bool=c.query_row("SELECT EXISTS(SELECT 1 FROM documents d JOIN documents src ON src.id=?1
            WHERE d.id=?2 AND d.is_trashed=0 AND src.is_trashed=0 AND lower(d.format)='pdf' AND lower(src.format)='pdf'
            AND ?3>=0 AND ?3<coalesce(json_extract(src.payload_json,'$.pageCount'),1) AND ?4>=0
            AND EXISTS(SELECT 1 FROM json_each(d.payload_json,'$.virtualPDF.pages') p WHERE p.key=?4 AND json_extract(p.value,'$.id')=?5))",
            params![source_doc,doc,page,dest_page,occurrence],|v|v.get(0))?;
        ensure!(
            valid,
            "virtual page occurrence missing or source page changed: {occurrence}"
        );
        let mut filters: Value = serde_json::from_str(&row.get::<_, String>(5)?)?;
        for filter in filters
            .as_array_mut()
            .context("invalid virtual excerpt filters")?
        {
            if let Some(ids) = filter.get_mut("excerptIDs").and_then(Value::as_array_mut) {
                ids.retain_mut(|v| {
                    let Some(old) = v.as_str() else {
                        return false;
                    };
                    if let Some(new) = groups.get(old).or_else(|| r.maps["excerpts"].get(old)) {
                        *v = json!(new);
                        true
                    } else {
                        r.report.omit(&r.source.key, "virtual filter", old);
                        false
                    }
                });
            }
        }
        let previous:Option<(String,i64,i64,String)>=c.query_row("SELECT source_doc,source_page,destination_page,filters_json FROM virtual_excerpt_pages WHERE study_set_id=? AND destination_doc=? AND occurrence_id=?",
            params![r.target,doc,occurrence],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).optional()?;
        if let Some((src, p, dest, old)) = previous {
            ensure!(
                src == source_doc && p == page && dest == dest_page,
                "conflicting virtual page in merged studies"
            );
            let mut merged: Vec<Value> = serde_json::from_str(&old)?;
            for f in array(&filters) {
                if !merged.contains(f) {
                    merged.push(f.clone());
                }
            }
            c.execute("UPDATE virtual_excerpt_pages SET filters_json=? WHERE study_set_id=? AND destination_doc=? AND occurrence_id=?",
                params![serde_json::to_string(&merged)?,r.target,doc,occurrence])?;
        } else {
            c.execute("INSERT INTO virtual_excerpt_pages(study_set_id,source_doc,source_page,destination_doc,destination_page,occurrence_id,filters_json) VALUES(?,?,?,?,?,?,?)",
                params![r.target,source_doc,page,doc,dest_page,occurrence,filters.to_string()])?;
        }
    }
    Ok(())
}

pub(super) fn copy_studies(
    db: &AexusDatabase,
    source_tokens: &[String],
    title: Option<&str>,
    cloning: bool,
) -> Result<Value> {
    ensure!(
        if cloning {
            source_tokens.len() == 1
        } else {
            source_tokens.len() >= 2
        },
        "clone requires one study; merge requires at least two distinct studies"
    );
    db.with_conn(|connection|{
        let tx=connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut source_ids=Vec::new();
        for token in source_tokens{
            let id=resolve(&tx,token)?;
            if !source_ids.contains(&id){source_ids.push(id);}
        }
        ensure!(cloning || source_ids.len()>=2,"merge requires at least two distinct studies");
        let mut sources=source_ids.iter().map(|id|Source::read(&tx,id.clone())).collect::<Result<Vec<_>>>()?;
        let target=fresh();let now=now_millis();
        let study=destination(&tx,&mut sources,title,&target,now)?;
        tx.execute("INSERT INTO study_sets(id,folder_id,title,is_trashed,updated_at,payload_json) VALUES(?,?,?,0,?,?)",
            params![target,study["folderID"].as_str(),study["title"].as_str(),now,study.to_string()])?;
        if cloning {
            tx.execute("INSERT INTO app_kv(key,value) SELECT 'reader.studySet.coverPaletteIndex.'||?2,value FROM app_kv WHERE key='reader.studySet.coverPaletteIndex.'||?1",
                params![source_ids[0],target])?;
        }
        let maps=source_maps(&mut sources)?;
        let mut report=Report::default();let mut root_order=0;let mut top:Option<f64>=None;
        let mut workbook=sources[0].workbook.clone();
        workbook["sheets"]=json!([]);workbook["resources"]=json!({});workbook["manifest"]=json!({});
        for source in &sources{
            let offset=vertical_extent(source).map_or(0.,|(min,max)|{
                let delta=top.map_or(0.,|end|end-min);top=Some(max+delta+96.);delta
            });
            let mut rewrite=Rewrite{source,maps:&maps,target:&target,report:&mut report};
            copy_records(&tx,&mut rewrite,offset,&mut root_order,now)?;
            add_workbook(&mut workbook,&mut rewrite)?;
            copy_review_undo(&tx,&mut rewrite)?;
        }
        let workbook:Workbook=serde_json::from_value(workbook)?;
        aexus_core::db::write_workbook(&tx,&target,&workbook,Some(0))?;
        for source in &sources {
            copy_virtual(&tx,&mut Rewrite{source,maps:&maps,target:&target,report:&mut report})?;
        }
        let count=|table:&str|report.counts.get(table).copied().unwrap_or(0);
        let result=json!({"studySet":study,"sourceStudySetIDs":source_ids,"nodeCount":count("mindmap_nodes"),
            "excerptCount":count("excerpts"),"annotationCount":count("page_annotations"),"frameCount":count("mindmap_frames"),
            "crossLinkCount":count("cross_links"),"flashcardCount":count("flashcards"),"reviewLogCount":count("review_logs"),
            "omittedInvalidReferenceCount":report.omissions.len(),"omittedReferences":report.omissions});
        tx.commit()?;
        Ok(result)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use aexus_core::models::{AexusDocument, DocumentFormat, Excerpt};
    use aexus_mind::{Sheet, Topic};

    #[test]
    fn clone_retains_shared_documents_and_remaps_live_sources() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let doc = AexusDocument::new("PDF", "shared.pdf", DocumentFormat::Pdf, 1, 17);
        db.upsert_document(&doc)?;
        let source = StudySet::new("Study", vec![doc.id.clone()]);
        let mut root = Topic::new("Source");
        let old_topic = root.id.clone();
        let old_excerpt = fresh();
        root.set_source_metadata(Some(&old_excerpt), Some(&doc.id), Some(0), None);
        let sheet = Sheet::new("Map", root);
        db.create_study_with_workbook(&source, &Workbook::single_sheet(sheet))?;
        let excerpt: Excerpt = serde_json::from_value(
            json!({"id":old_excerpt,"studySetID":source.id,
            "documentID":doc.id,"pageIndex":0,"linkedNodeID":old_topic,"createdAt":1.0,"updatedAt":1.0,"text":"quote",
            "imagePath":"Media/shared-image.png"}),
        )?;
        db.upsert_excerpt(&excerpt)?;
        let result = copy_studies(&db, &[source.id.clone()], None, true)?;
        let study = result["studySet"]["id"].as_str().unwrap();
        let (_, book) = db.get_study_workbook(study)?.unwrap();
        let root = &book.sheets[0].root;
        assert_ne!(root.id, old_topic);
        let new_excerpt = root.excerpt_id().unwrap();
        assert_ne!(new_excerpt, old_excerpt.as_str());
        assert_eq!(result["studySet"]["documentIDs"], json!([doc.id]));
        assert_eq!(result["excerptCount"], 1);
        db.with_conn(|c| {
            let raw: String = c.query_row(
                "SELECT payload_json FROM excerpts WHERE id=? AND study_set_id=?",
                params![new_excerpt, study],
                |r| r.get(0),
            )?;
            let copied: Value = serde_json::from_str(&raw)?;
            assert_eq!(copied["linkedNodeID"], root.id.as_str());
            assert_eq!(copied["imagePath"], "Media/shared-image.png");
            let docs: i64 = c.query_row("SELECT count(*) FROM documents", [], |r| r.get(0))?;
            assert_eq!(docs, 1);
            Ok(())
        })?;
        let (_, original) = db.get_study_workbook(&source.id)?.unwrap();
        assert_eq!(original.sheets[0].root.id, old_topic);
        assert_eq!(
            original.sheets[0].root.excerpt_id(),
            Some(old_excerpt.as_str())
        );
        Ok(())
    }

    #[test]
    fn failed_merge_rolls_back_partially_copied_rows() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let a = StudySet::new("First", vec![]);
        let b = StudySet::new("Second", vec![]);
        for s in [&a, &b] {
            db.create_study_with_workbook(
                s,
                &Workbook::single_sheet(Sheet::new("Map", Topic::new("Topic"))),
            )?;
        }
        // Fail at the final workbook insertion, after the copy has created the target study.
        db.with_conn(|c| {
            c.execute_batch(
                "CREATE TRIGGER force_failure BEFORE INSERT ON study_mind_maps
            BEGIN SELECT RAISE(ABORT,'cannot persist workbook'); END",
            )?;
            Ok(())
        })?;
        assert!(copy_studies(&db, &[a.id.clone(), b.id.clone()], Some("Merged"), false).is_err());
        assert_eq!(db.list_study_sets(false)?.len(), 2);
        assert!(db.get_study_workbook(&a.id)?.is_some());
        assert!(db.get_study_workbook(&b.id)?.is_some());
        Ok(())
    }
}
