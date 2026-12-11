use super::structures::{skeleton_to_structure_class, structure_class_to_skeleton};
use crate::model::{Boundary, Relationship, Sheet, Summary, Topic};
use anyhow::{anyhow, ensure, Result};
use serde::de::DeserializeOwned;
use serde_json::{json, Map, Value};
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

type Object = Map<String, Value>;

fn string(v: &Value) -> String { v.as_str().unwrap_or_default().to_owned() }
fn read_as<T: DeserializeOwned>(v: &Value) -> Option<T> { serde_json::from_value(v.clone()).ok() }
fn merge_native(current: &mut Value, edited: Value) {
    match (current, edited) {
        (Value::Object(prior), Value::Object(next)) => {
            for (k,v) in next { merge_native(prior.entry(k).or_insert(Value::Null),v); }
        }
        (out,v) => *out = v,
    }
}

fn object(v: &Value) -> Object { v.as_object().cloned().unwrap_or_default() }
fn items(v: &Value) -> &[Value] { v.as_array().map_or(&[], Vec::as_slice) }
fn object_from(fields: &HashMap<String, Value>) -> Object { fields.clone().into_iter().collect() }
fn store_object(obj: &mut Object, key: &str, value: Object) {
    if !value.is_empty() || obj.get(key).is_some_and(Value::is_object) { obj.insert(key.into(), Value::Object(value)); }
}
fn optional(obj: &mut Object, key: &str, value: Value) {
    if !value.is_null() { obj.insert(key.into(), value); } else { obj.remove(key); }
}
fn with_list(obj: &mut Object, key: &str, values: Vec<Value>) {
    if !values.is_empty() || obj.get(key).is_some_and(Value::is_array) { obj.insert(key.into(), Value::Array(values)); }
}
fn id_of(v: &Value) -> String {
    v["id"].as_str().map(str::to_owned).unwrap_or_else(|| Uuid::new_v4().to_string())
}
fn marker(v: &Value) -> Option<&str> {
    v.as_str().or_else(|| v["markerId"].as_str()).or_else(|| v["id"].as_str())
}
fn note_text(v:&Value) -> String {
    if let Some(text) = v["plain"]["content"].as_str().or_else(|| v.as_str()) { return text.to_owned(); }
    let mut text = String::new();
    let mut in_tag = false;
    if let Some(html) = v["html"]["content"].as_str() {
        for c in html.chars() {
            match c { '<' => in_tag = true, '>' if in_tag => in_tag = false, _ if !in_tag => text.push(c), _ => {} }
        }
    }
    text.replace("&lt;","<").replace("&gt;",">").replace("&quot;","\"").replace("&nbsp;"," ").replace("&amp;","&")
}

fn remove_legacy_callout_style(app: &mut Object) {
    let empty = if let Some(fields) = app.get_mut("nativeFields").and_then(Value::as_object_mut) {
        fields.remove("calloutStyle");
        fields.is_empty()
    } else {
        false
    };
    if empty { app.remove("nativeFields"); }
}

fn decode_topic(v: &Value, root: bool) -> Result<Topic> {
    ensure!(v.is_object(), "topic is not an object");
    let mut t = Topic::new(string(&v["title"]));
    t.id = id_of(v);
    let app = &v["aexus"];
    if let Some(local) = app["localTopicId"].as_str() {
        t.foreign_id = Some(t.id.clone());
        t.id = local.to_owned();
    }
    t.native_fields = read_as(&app["nativeFields"]).unwrap_or_default();
    t.children = items(&v["children"]["attached"]).iter().map(|c| decode_topic(c, false)).collect::<Result<_>>()?;
    t.skeleton = read_as(&app["skeleton"]).or_else(|| v["structureClass"].as_str().map(structure_class_to_skeleton));
    t.collapsed = v["branch"] == "folded";
    t.position = read_as(&v["position"]);
    t.link = read_as(&v["href"]);
    t.markers = items(&v["markers"]).iter().filter_map(marker).map(str::to_owned).collect();
    t.labels = v["labels"].as_str().map(|s| vec![s.to_owned()]).unwrap_or_else(||
        items(&v["labels"]).iter().filter_map(Value::as_str).map(str::to_owned).collect());
    t.notes = note_text(&v["notes"]);
    t.style = read_as(&app["style"]).unwrap_or_default();
    let props = &v["style"]["properties"];
    if let Some(val) = props["svg:fill"].as_str() { t.style.fill = Some(val.into()); }
    if let Some(val) = props["border-line-color"].as_str() { t.style.border = Some(val.into()); }
    if let Some(val) = props["fo:color"].as_str() { t.style.text_color = Some(val.into()); }
    if let Some(val) = props["fo:font-family"].as_str() { t.style.font_name = Some(val.into()); }
    if let Some(size) = props["fo:font-size"].as_str().and_then(|s| s.trim_end_matches("pt").parse().ok()).or(props["fo:font-size"].as_f64()) { t.style.font_size = Some(size); }
    if let Some(v) = props["fo:font-weight"].as_str() {
        match v { "bold" | "700" => t.style.bold = Some(true), "normal" | "400" => t.style.bold = Some(false), _ => {} }
    }
    if let Some(v) = props["fo:font-style"].as_str() {
        match v { "italic" => t.style.italic = Some(true), "normal" => t.style.italic = Some(false), _ => {} }
    }
    if let Some(v) = props["fo:text-decoration"].as_str() {
        if v.split_whitespace().any(|s| s == "underline") { t.style.underline = Some(true); }
        if v.split_whitespace().any(|s| matches!(s,"line-through"|"strikethrough")) { t.style.strikethrough = Some(true); }
    }
    for (k,target) in [("fo:text-align",&mut t.style.text_alignment),("line-color",&mut t.style.branch_color),("fo:text-transform",&mut t.style.text_case)] {
        if let Some(v) = props[k].as_str() { *target = Some(v.into()); }
    }
    for (k,target) in [("svg:width",&mut t.style.fixed_width),("border-line-width",&mut t.style.border_width),("svg:fill-opacity",&mut t.style.fill_opacity)] {
        if let Some(v) = props[k].as_f64().or_else(|| props[k].as_str()?.trim_end_matches("pt").parse().ok()) { *target = Some(v); }
    }
    if let Some(s) = props["shape-class"].as_str().and_then(|s| s.strip_prefix("org.xmind.topicShape.")) {
        t.style.shape = match s { "roundedRect" => "rounded", "rect" => "rectangle", other => other }.into();
    }
    t.equation = read_as(&app["equation"]);
    t.task = read_as(&app["task"]);
    t.callout = if app.get("callout").is_some() { read_as(&app["callout"]) } else { read_as(&v["children"]["callout"][0]["title"]) };
    t.sticker = read_as(&app["sticker"]);
    t.callout_offset = read_as(&app["calloutOffset"]);
    let legacy_callout_style = t.native_fields.remove("calloutStyle");
    // Presence wins, including an explicit null that clears a legacy style.
    t.callout_style = app.get("calloutStyle")
        .or(legacy_callout_style.as_ref()).and_then(read_as);
    // Keep native payloads at their original level, including unsupported child groups,
    // extensions, vendor notes, and embedded image locators. Children have their own copies.
    let mut raw = object(v);
    if let Some(app) = raw.get_mut("aexus").and_then(Value::as_object_mut) {
        remove_legacy_callout_style(app);
    }
    if let Some(children) = raw.get_mut("children").and_then(Value::as_object_mut) {
        if let Some(saved) = children.get_mut("attached").and_then(Value::as_array_mut) {
            for child in saved { *child = json!({"id":child["id"]}); }
        }
        if root { children.remove("detached"); }
    }
    for key in ["boundaries", "summaries"] {
        if let Some(records) = raw.get_mut(key).and_then(Value::as_array_mut) {
            for record in records {
                if !record["id"].is_string() && topic_range(&record["range"], &t).is_some() { record["id"] = json!(id_of(record)); }
            }
        }
    }
    t.extras = raw.into_iter().collect();
    Ok(t)
}

fn relationship_width(value: &Value) -> Option<f64> {
    value.as_f64().or_else(|| value.as_str()?.trim().trim_end_matches("pt").parse().ok())
        .filter(|width| (0.0..=12.0).contains(width))
}

fn relationship_property(key: &str, value: &Value) -> Option<String> {
    let raw = value.as_str()?.trim();
    if raw.is_empty() { return None; }
    if key == "line-color" { return Some(raw.to_owned()); }
    let suffix = raw.rsplit('.').next()?.to_ascii_lowercase();
    let name = match (key, suffix.as_str()) {
        ("line-pattern", "dash" | "dashed") => "dashed",
        ("line-pattern", "dot" | "dotted") => "dotted",
        ("line-pattern", "solid") => "solid",
        ("line-pattern", _) => return None,
        ("shape-class", "curved" | "curve") => "curve",
        ("shape-class", "straight" | "line") => "straight",
        ("shape-class", "angled" | "elbow" | "zigzag") => "elbow",
        ("arrow-begin-class" | "arrow-end-class", "normal" | "arrow" | "triangle") => "arrow",
        ("arrow-begin-class" | "arrow-end-class", "open" | "spearhead") => "open",
        ("arrow-begin-class" | "arrow-end-class", "dot" | "circle") => "dot",
        _ => suffix.as_str(),
    };
    Some(name.to_owned())
}

fn write_relationship_style(record: &mut Value, r: &Relationship) {
    let mut style = object(&record["style"]);
    let mut props = object(&record["style"]["properties"]);
    for (key, edited) in [
        ("line-pattern", r.line_style.as_deref()), ("line-color", r.line_color.as_deref()),
        ("shape-class", r.line_shape.as_deref()), ("arrow-begin-class", r.start_arrow.as_deref()),
        ("arrow-end-class", r.end_arrow.as_deref()),
    ] {
        let original = props.get(key).and_then(|v| relationship_property(key,v));
        if let Some(value) = edited.filter(|v| !v.is_empty()) {
            let encoded = match (key, value) {
                ("line-pattern", "dashed") => "dash".to_owned(),
                ("line-pattern", "dotted") => "dot".to_owned(),
                ("shape-class", name) => format!("org.xmind.relationshipShape.{}", match name {
                    "curve" => "curved", "elbow" => "angled", n => n,
                }),
                ("arrow-begin-class" | "arrow-end-class", name) => format!("org.xmind.arrowShape.{name}"),
                _ => value.to_owned(),
            };
            let next = Value::String(encoded);
            if !props.contains_key(key) || original.is_none() || original != relationship_property(key,&next) {
                props.insert(key.into(), next);
            }
        } else if original.is_some() { props.remove(key); }
    }
    let original = props.get("line-width").and_then(relationship_width);
    if let Some(width) = r.line_width.filter(|v| v.is_finite()) {
        if original != Some(width) { props.insert("line-width".into(), json!(format!("{width}pt"))); }
    } else if original.is_some() { props.remove("line-width"); }
    if props.is_empty() {
        if style.get("properties").is_some_and(Value::is_object) { style.remove("properties"); }
    } else { style.insert("properties".into(),Value::Object(props)); }
    if !style.is_empty() {
        style.entry("id").or_insert_with(|| json!(format!("{}-style",r.id)));
        record["style"] = Value::Object(style);
    } else if record.get("style").is_some_and(Value::is_object) {
        if let Some(raw) = record.as_object_mut() { raw.remove("style"); }
    }
}

pub(super) fn decode_sheet(v: &Value) -> Result<Sheet> {
    let root = v.get("rootTopic").ok_or_else(|| anyhow!("sheet missing rootTopic"))?;
    let topic = decode_topic(root, true)?;
    let mut sheet = Sheet::new(v["title"].as_str().or_else(|| v["sheetTitle"].as_str()).unwrap_or_default(), topic);
    sheet.id = id_of(v);
    let app = &v["aexus"];
    if let Some(local) = app["localSheetId"].as_str() { sheet.foreign_id = Some(sheet.id.clone()); sheet.id = local.to_owned(); }
    sheet.native_fields = read_as(&app["nativeFields"]).unwrap_or_default();
    sheet.skeleton = read_as(&app["skeleton"]).or(sheet.root.skeleton).unwrap_or_default();
    if app.get("skeleton").is_some() && root["aexus"].get("skeleton").is_some_and(Value::is_null) { sheet.root.skeleton = None; }
    sheet.theme = app["theme"].as_str().or_else(|| v["theme"]["id"].as_str()).unwrap_or("classic").into();
    sheet.options = read_as(&app["options"]).unwrap_or_default();
    if let Some(background) = v["style"]["properties"]["svg:fill"].as_str() { sheet.options.background = Some(background.into()); }
    sheet.allow_overlap = app["allowOverlap"].as_bool().unwrap_or(v["topicOverlapping"] == "overlap");
    sheet.global_font = read_as(&app["globalFont"]);
    sheet.numbering_style = read_as(&app["numberingStyle"]);
    sheet.show_legend = app["showLegend"].as_bool().unwrap_or(false);
    sheet.tapered_default = app["taperedDefault"].as_bool().unwrap_or(true);
    sheet.floating = items(&root["children"]["detached"]).iter().map(|f| decode_topic(f, false)).collect::<Result<_>>()?;
    let mut raw = object(v);
    raw.remove("rootTopic");
    sheet.extras = raw.into_iter().collect();
    for rec in items(&v["relationships"]) {
        if let (Some(source), Some(target)) = (rec["end1Id"].as_str(), rec["end2Id"].as_str()) {
            let mut r = Relationship::new(source, target, string(&rec["title"]));
            if let Some(node) = sheet.find(source) { r.source = node.id.clone(); }
            if let Some(node) = sheet.find(target) { r.target = node.id.clone(); }
            r.id = id_of(rec);
            r.control1 = read_as(&rec["controlPoints"]["0"]).or_else(|| read_as(&rec["control1"]));
            r.control2 = read_as(&rec["controlPoints"]["1"]).or_else(|| read_as(&rec["control2"]));
            let ext = &rec["aexus"];
            let p = &rec["style"]["properties"];
            r.line_style = read_as(&ext["lineStyle"]).or_else(|| relationship_property("line-pattern",&p["line-pattern"]));
            r.line_color = read_as(&ext["lineColor"]).or_else(|| relationship_property("line-color",&p["line-color"]));
            r.line_width = read_as(&ext["lineWidth"]).or_else(|| relationship_width(&p["line-width"]));
            r.line_shape = read_as(&ext["lineShape"]).or_else(|| relationship_property("shape-class",&p["shape-class"]));
            r.start_arrow = read_as(&ext["startArrow"]).or_else(|| relationship_property("arrow-begin-class",&p["arrow-begin-class"]));
            r.end_arrow = read_as(&ext["endArrow"]).or_else(|| relationship_property("arrow-end-class",&p["arrow-end-class"]));
            r.native_fields = read_as(&ext["nativeFields"]).unwrap_or_default();
            sheet.relationships.push(r);
        }
    }
    sheet.boundaries = read_as(&app["boundaries"]).unwrap_or_default();
    sheet.summaries = read_as(&app["summaries"]).unwrap_or_default();
    for b in items(&v["boundaries"]) {
        if let Ok(boundary) = serde_json::from_value::<Boundary>(b.clone()) {
            if !sheet.boundaries.iter().any(|v| v.id == boundary.id) { sheet.boundaries.push(boundary); }
        }
    }
    for s in items(&v["summaries"]) {
        if let Ok(summary) = serde_json::from_value::<Summary>(s.clone()) {
            if !sheet.summaries.iter().any(|v| v.id == summary.id) { sheet.summaries.push(summary); }
        }
    }
    decode_groups(&sheet.root, &mut sheet.boundaries, &mut sheet.summaries);
    for t in &sheet.floating { decode_groups(t, &mut sheet.boundaries, &mut sheet.summaries); }
    crate::clipboard::native::archive_import(&mut sheet);
    Ok(sheet)
}

fn indices(v: &Value) -> Option<(usize,usize)> {
    if let Some(pair) = v.as_array() {
        if pair.len() != 2 { return None; }
        return Some((pair[0].as_u64()?.try_into().ok()?, pair[1].as_u64()?.try_into().ok()?));
    }
    let value = v.as_str()?.trim();
    let pair = value.strip_prefix('(').and_then(|s| s.strip_suffix(')'))
        .or_else(|| value.strip_prefix('[')?.strip_suffix(']'))?;
    let (a,b) = pair.split_once(',')?;
    Some((a.trim().parse().ok()?, b.trim().parse().ok()?))
}

fn topic_range<'a>(range: &Value, topic: &'a Topic) -> Option<&'a [Topic]> {
    let (start,end) = indices(range)?;
    topic.children.get(start..=end).filter(|s| !s.is_empty())
}

fn decode_groups(t: &Topic, bounds: &mut Vec<Boundary>, summaries: &mut Vec<Summary>) {
    let group = |k: &str| t.extras.get(k).and_then(Value::as_array).into_iter().flatten();
    for record in group("boundaries") {
        if let Some(children) = topic_range(&record["range"], t) {
            let mut b = Boundary::new(children.iter().map(|c| c.id.clone()).collect(), string(&record["title"]));
            b.id = id_of(record);
            let p = &record["style"]["properties"];
            b.fill_color = read_as(&p["svg:fill"]);
            b.border_color = read_as(&p["line-color"]).or_else(|| read_as(&p["border-line-color"]));
            b.border_width = p["line-width"].as_str().and_then(|v| v.trim_end_matches("pt").parse().ok());
            if let Some(v) = p["line-pattern"].as_str() { b.line_style = Some(match v { "dash" => "dashed", "dot" => "dotted", s => s }.into()); }
            if !bounds.iter().any(|v| v.id == b.id) { bounds.push(b); }
        }
    }
    let summary_children = t.extras.get("children").and_then(|v| v.get("summary")).and_then(Value::as_array);
    for record in group("summaries") {
        if let Some(children) = topic_range(&record["range"], t) {
            let title = summary_children.and_then(|c| c.iter().find(|v| v["id"] == record["topicId"]))
                .and_then(|c| c["title"].as_str()).or_else(|| record["title"].as_str()).unwrap_or_default();
            let mut s = Summary::new(children.iter().map(|c| c.id.clone()).collect(), title);
            s.id = id_of(record);
            if !summaries.iter().any(|v| v.id == s.id) { summaries.push(s); }
        }
    }
    for c in &t.children { decode_groups(c, bounds, summaries); }
}

fn range_for(t: &Topic, ids: &[String]) -> Option<String> {
    let selected: HashSet<_> = ids.iter().map(String::as_str).collect();
    if selected.is_empty() { return None; }
    let mut positions = t.children.iter().enumerate().filter(|(_, c)| selected.contains(c.id.as_str())).map(|(i, _)| i);
    let start = positions.next()?;
    let end = positions.next_back().unwrap_or(start);
    ((end + 1 - start == selected.len()) && t.children[start..=end].iter().all(|c| selected.contains(c.id.as_str())))
        .then(|| format!("({start},{end})"))
}

// Preserve unmodeled native entries. Track which range records were actually imported
// so removing a modeled group cannot resurrect it from the original JSON.
#[derive(Default)]
struct GroupOrigins<'a> {
    records: HashMap<(&'static str, &'a str), &'a Object>,
    children: HashMap<&'a str, &'a Object>,
}

impl<'a> GroupOrigins<'a> {
    fn collect(&mut self,t:&'a Topic) {
        for key in ["boundaries","summaries"] {
            for r in t.extras.get(key).map_or(&[][..],items) {
                if let Some(record) = r.as_object() {
                    if let Some(id) = record.get("id").and_then(Value::as_str) {
                        self.records.insert((key, id), record);
                    }
                }
            }
        }
        if let Some(children) = t.extras.get("children") {
            for c in items(&children["summary"]) {
                if let Some(child) = c.as_object() {
                    if let Some(id) = child.get("id").and_then(Value::as_str) {
                        self.children.insert(id, child);
                    }
                }
            }
        }
        for c in &t.children { self.collect(c); }
    }
}

fn encode_groups(raw: &mut Object, children: &mut Object, t: &Topic, sheet: &Sheet, origins:&GroupOrigins<'_>) {
    for summary in [false, true] {
        let key = if summary { "summaries" } else { "boundaries" };
        let old = raw.get(key).and_then(Value::as_array).cloned().unwrap_or_default();
        let original_count = t.extras.get("children").and_then(|v| v["attached"].as_array()).map_or(0,Vec::len);
        let modeled = |v: &Value| {
            indices(&v["range"]).is_some_and(|(a,b)| a <= b && b < original_count) && v["id"].is_string()
        };
        let mut records: Vec<_> = old.iter().filter(|v| !modeled(v)).cloned().collect();
        let mut child_records = children.get("summary").and_then(Value::as_array).cloned().unwrap_or_default();
        let mut kept_children = HashSet::new();
        let groups: Vec<_> = if summary { sheet.summaries.iter().map(|s| (&s.id, &s.title, &s.topics)).collect() }
            else { sheet.boundaries.iter().map(|b| (&b.id, &b.title, &b.topics)).collect() };
        for (id, title, targets) in groups {
            let Some(range) = range_for(t, targets) else { continue; };
            let mut rec = origins.records.get(&(key,id.as_str())).copied().cloned().map(Value::Object).unwrap_or_else(|| json!({}));
            rec["id"] = json!(id);
            rec["range"] = json!(range);
            if summary {
                let sid = rec["topicId"].as_str().map(str::to_owned).unwrap_or_else(|| format!("{id}-topic"));
                if let Some(child) = child_records.iter_mut().find(|v| v["id"] == sid.as_str()) { child["title"] = json!(title); }
                else {
                    let mut child = origins.children.get(sid.as_str()).copied().cloned().map(Value::Object).unwrap_or_else(|| json!({"id":sid,"class":"topic"}));
                    child["id"] = json!(sid);
                    child["title"] = json!(title);
                    child_records.push(child);
                }
                kept_children.insert(sid.clone());
                rec["topicId"] = json!(sid);
            } else { rec["title"] = json!(title); }
            records.push(rec);
        }
        if summary {
            child_records.retain(|v| {
                let id = v["id"].as_str().unwrap_or("");
                kept_children.contains(id) || !old.iter().any(|r| r["topicId"] == id && modeled(r))
            });
            with_list(children, "summary", child_records);
        }
        with_list(raw, key, records);
    }
}

fn encode_topic(t: &Topic, sheet: &Sheet, root: bool, origins:&GroupOrigins<'_>) -> Value {
    let mut raw = object_from(&t.extras);
    raw.insert("id".into(), json!(t.foreign_id.as_ref().unwrap_or(&t.id)));
    raw.entry("class").or_insert(json!("topic"));
    raw.insert("title".into(), json!(t.title));
    if let Some(s) = t.skeleton.or(root.then_some(sheet.skeleton)) {
        if !raw.get("structureClass").and_then(Value::as_str).is_some_and(|c| structure_class_to_skeleton(c) == s) {
            raw.insert("structureClass".into(), json!(skeleton_to_structure_class(s)));
        }
    } else { raw.remove("structureClass"); }
    if t.collapsed { raw.insert("branch".into(), json!("folded")); }
    else if raw.get("branch") == Some(&json!("folded")) { raw.remove("branch"); }
    optional(&mut raw, "href", json!(t.link));
    if let Some(p) = &t.position {
        let mut position = raw.get("position").map(object).unwrap_or_default();
        position.insert("x".into(), json!(p.x));
        position.insert("y".into(), json!(p.y));
        raw.insert("position".into(), Value::Object(position));
    } else if raw.get("position").is_some_and(|v| v["x"].is_number() && v["y"].is_number()) { raw.remove("position"); }
    if !t.labels.is_empty() || raw.contains_key("labels") {
        let same_single = t.labels.len() == 1 && raw.get("labels").and_then(Value::as_str) == Some(t.labels[0].as_str());
        if !same_single { raw.insert("labels".into(), json!(t.labels)); }
    }
    let orig_markers = raw.get("markers").cloned().unwrap_or_default();
    if !items(&orig_markers).iter().filter_map(marker).eq(t.markers.iter().map(String::as_str)) {
        let mut remaining: Vec<_> = items(&orig_markers).to_vec();
        let mut markers = Vec::new();
        for id in &t.markers {
            let entry = remaining.iter().position(|v| marker(v) == Some(id.as_str()))
                .map(|i| remaining.remove(i)).unwrap_or_else(|| json!({"markerId": id}));
            markers.push(entry);
        }
        markers.extend(remaining.into_iter().filter(|v| marker(v).is_none()));
        with_list(&mut raw, "markers", markers);
    }
    let old = raw.get("notes").cloned().unwrap_or_default();
    if note_text(&old) != t.notes {
        let mut notes = object(&old);
        let mut plain = object(&old["plain"]);
        plain.insert("content".into(), json!(t.notes));
        notes.insert("plain".into(), Value::Object(plain));
        notes.remove("html");
        raw.insert("notes".into(), Value::Object(notes));
    }
    let mut style = raw.get("style").map(object).unwrap_or_default();
    let mut props = style.get("properties").map(object).unwrap_or_default();
    for (key, val) in [("svg:fill", &t.style.fill), ("border-line-color", &t.style.border), ("fo:color", &t.style.text_color), ("fo:font-family", &t.style.font_name)] {
        if val.is_some() || props.get(key).is_some_and(Value::is_string) { optional(&mut props,key,json!(val)); }
    }
    if let Some(value) = t.style.font_size {
        if props.get("fo:font-size").and_then(|v| v.as_f64().or_else(|| v.as_str()?.trim_end_matches("pt").parse().ok())) != Some(value) {
            props.insert("fo:font-size".into(), json!(format!("{value}pt")));
        }
    } else if props.get("fo:font-size").and_then(|v| v.as_str()?.trim_end_matches("pt").parse::<f64>().ok()).is_some(){
        props.remove("fo:font-size");
    }
    for (key, value) in [("fo:text-align",&t.style.text_alignment),("line-color",&t.style.branch_color),("fo:text-transform",&t.style.text_case)] {
        if value.is_some() || props.get(key).is_some_and(Value::is_string) { optional(&mut props,key,json!(value)); }
    }
    for (key, value, unit) in [("svg:width",t.style.fixed_width,""),("border-line-width",t.style.border_width,"pt"),("svg:fill-opacity",t.style.fill_opacity,"")] {
        let prev = props.get(key).and_then(|v| v.as_f64().or_else(|| v.as_str()?.trim_end_matches("pt").parse().ok()));
        if prev != value {
            optional(&mut props,key, value.map_or(Value::Null,|v| if unit.is_empty() { json!(v) } else { json!(format!("{v}{unit}")) }));
        }
    }
    if let Some(bold) = t.style.bold { props.insert("fo:font-weight".into(),json!(if bold { "bold" } else { "normal" })); }
    if let Some(italic) = t.style.italic { props.insert("fo:font-style".into(),json!(if italic { "italic" } else { "normal" })); }
    if t.style.underline.is_some() || t.style.strikethrough.is_some() {
        let mut tokens: Vec<_> = props.get("fo:text-decoration").and_then(Value::as_str).unwrap_or("")
            .split_whitespace().filter(|s| !matches!(*s,"underline"|"line-through"|"strikethrough"|"none")).map(str::to_owned).collect();
        if t.style.underline == Some(true) { tokens.push("underline".into()); }
        if t.style.strikethrough == Some(true) { tokens.push("line-through".into()); }
        props.insert("fo:text-decoration".into(),json!(if tokens.is_empty() { "none".into() } else { tokens.join(" ") }));
    }
    if t.style.shape != "rounded" || props.get("shape-class").and_then(Value::as_str).is_some_and(|s| s.starts_with("org.xmind.topicShape.")) {
        let shape = match t.style.shape.as_str() { "rectangle" => "rect", "rounded" => "roundedRect", s => s };
        props.insert("shape-class".into(), json!(format!("org.xmind.topicShape.{shape}")));
    }
    store_object(&mut style, "properties", props);
    if !style.is_empty() { style.entry("id").or_insert_with(|| json!(format!("{}-style", t.id))); }
    store_object(&mut raw, "style", style);
    let mut children = raw.get("children").map(object).unwrap_or_default();
    with_list(&mut children, "attached", t.children.iter().map(|t| encode_topic(t,sheet,false,origins)).collect());
    if root { with_list(&mut children,"detached",sheet.floating.iter().map(|t| encode_topic(t,sheet,false,origins)).collect()); }
    let mut callouts = children.get("callout").and_then(Value::as_array).cloned().unwrap_or_default();
    if let Some(value) = &t.callout {
        if let Some(first) = callouts.iter_mut().find(|c| c.get("title").is_some_and(Value::is_string)) { first["title"] = json!(value); }
        else { callouts.insert(0, json!({"id":format!("{}-callout",t.id),"class":"topic","title":value})); }
    } else if raw.get("aexus").and_then(|v| v.get("callout")).is_none_or(|v| !v.is_null()) {
        if let Some(i) = callouts.iter().position(|c| c.get("title").is_some_and(Value::is_string)) { callouts.remove(i); }
    }
    with_list(&mut children,"callout",callouts);
    encode_groups(&mut raw,&mut children,t,sheet,origins);
    store_object(&mut raw,"children",children);
    let mut app = raw.get("aexus").map(object).unwrap_or_default();
    for (k,v) in [
        ("localTopicId", if t.foreign_id.is_some() { json!(t.id) } else { Value::Null }),
        ("style",json!(t.style)),("styleSchema",json!(2)),("skeleton",json!(t.skeleton)),
        ("callout",json!(t.callout)),("calloutOffset",json!(t.callout_offset)),
        ("calloutStyle",json!(t.callout_style)),
        ("equation",json!(t.equation)),("sticker",json!(t.sticker)),
        ("task",t.task.as_ref().map(crate::native_task_value).unwrap_or(Value::Null)),
    ] { merge_native(app.entry(k).or_insert(Value::Null),v); }
    if !t.native_fields.is_empty() { app.insert("nativeFields".into(),json!(t.native_fields)); }
    remove_legacy_callout_style(&mut app);
    store_object(&mut raw,"aexus",app);
    Value::Object(raw)
}

pub(super) fn encode_sheet(source: &Sheet) -> Result<Value> {
    let prepared = crate::clipboard::native::archive_export(source)?;
    let sheet = prepared.as_ref();
    let mut raw = object_from(&sheet.extras);
    raw.insert("id".into(), json!(sheet.foreign_id.as_ref().unwrap_or(&sheet.id)));
    raw.entry("class").or_insert(json!("sheet"));
    raw.insert("title".into(), json!(sheet.title));
    if raw.contains_key("sheetTitle") { raw.insert("sheetTitle".into(), json!(sheet.title)); }
    let mut origins = GroupOrigins::default();
    // Foreign range/summary records can carry vendor metadata even when an edit
    // moves their nodes to discontiguous parents, which XMind ranges cannot name.
    let archived = sheet.extras.get("aexus").and_then(|a| a.get("crossAnnotationOrigins"));
    if let Some(archived) = archived {
        for key in ["boundaries","summaries"] {
            if let Some(records) = archived[key].as_object() {
                for (id, data) in records {
                    if let Some(record) = data.as_object() {
                        origins.records.insert((key, id.as_str()), record);
                    }
                }
            }
        }
        if let Some(records) = archived["summaryChildren"].as_object() {
            for (id, data) in records {
                if let Some(child) = data.as_object() {
                    origins.children.insert(id, child);
                }
            }
        }
    }
    origins.collect(&sheet.root);
    for t in &sheet.floating { origins.collect(t); }
    raw.insert("rootTopic".into(), encode_topic(&sheet.root,sheet,true,&origins));
    if sheet.allow_overlap { raw.insert("topicOverlapping".into(), json!("overlap")); }
    else if raw.get("topicOverlapping").and_then(Value::as_str) == Some("overlap") { raw.remove("topicOverlapping"); }
    let mut sheet_style = raw.get("style").map(object).unwrap_or_default();
    let mut sheet_props = sheet_style.get("properties").map(object).unwrap_or_default();
    if sheet.options.background.is_some() || sheet_props.get("svg:fill").is_some_and(Value::is_string) {
        optional(&mut sheet_props,"svg:fill",json!(sheet.options.background));
    }
    store_object(&mut sheet_style,"properties",sheet_props);
    store_object(&mut raw,"style",sheet_style);
    let mut app = raw.get("aexus").map(object).unwrap_or_default();
    for (k,v) in [
        ("localSheetId", if sheet.foreign_id.is_some() { json!(sheet.id) } else { Value::Null }),
        ("theme",json!(sheet.theme)),("skeleton",json!(sheet.skeleton)),("options",json!(sheet.options)),
        ("allowOverlap",json!(sheet.allow_overlap)),("globalFont",json!(sheet.global_font)),
        ("numberingStyle",json!(sheet.numbering_style)),("showLegend",json!(sheet.show_legend)),
        ("taperedDefault",json!(sheet.tapered_default)),("boundaries",json!(sheet.boundaries)),
        ("summaries",json!(sheet.summaries)),
    ] { merge_native(app.entry(k).or_insert(Value::Null),v); }
    let mut archive = object(&app.get("crossAnnotationOrigins").cloned().unwrap_or_default());
    let mut summary_children = Object::new();
    for (key, ids) in [
        ("boundaries",sheet.boundaries.iter().map(|b| b.id.as_str()).collect::<Vec<_>>()),
        ("summaries",sheet.summaries.iter().map(|s| s.id.as_str()).collect::<Vec<_>>()),
    ] {
        let mut records = Object::new();
        for id in ids {
            if let Some(&data) = origins.records.get(&(key,id)) {
                records.insert(id.to_owned(), Value::Object(data.clone()));
                if let Some(child_id) = data.get("topicId").and_then(Value::as_str) {
                    if let Some(&child) = origins.children.get(child_id) {
                        summary_children.insert(child_id.into(), Value::Object(child.clone()));
                    }
                }
            }
        }
        if !records.is_empty() { archive.insert(key.into(),Value::Object(records)); }
        else { archive.remove(key); }
    }
    if !summary_children.is_empty() { archive.insert("summaryChildren".into(),Value::Object(summary_children)); }
    else { archive.remove("summaryChildren"); }
    if archive.is_empty() { app.remove("crossAnnotationOrigins"); }
    else { app.insert("crossAnnotationOrigins".into(),Value::Object(archive)); }
    if !sheet.native_fields.is_empty() { app.insert("nativeFields".into(),json!(sheet.native_fields)); }
    store_object(&mut raw,"aexus",app);
    let old = raw.get("relationships").and_then(Value::as_array).cloned().unwrap_or_default();
    let mut rels: Vec<_> = old.iter().filter(|r| !r["end1Id"].is_string() || !r["end2Id"].is_string()).cloned().collect();
    for r in &sheet.relationships {
        let external_id = |id: &str| sheet.find(id).and_then(|t| t.foreign_id.clone()).unwrap_or_else(|| id.to_owned());
        let mut rec = old.iter().find(|v| v["id"] == r.id.as_str()).cloned().unwrap_or_else(|| json!({}));
        rec["id"] = json!(r.id);
        rec["end1Id"] = json!(external_id(&r.source));
        rec["end2Id"] = json!(external_id(&r.target));
        rec["title"] = json!(r.title);
        let mut ctrl = object(&rec["controlPoints"]);
        for (k,p) in [("0",r.control1),("1",r.control2)] {
            if let Some(point) = p {
                let mut v = ctrl.get(k).map(object).unwrap_or_default();
                v.insert("x".into(), json!(point.x)); v.insert("y".into(), json!(point.y));
                ctrl.insert(k.into(),Value::Object(v));
            } else if ctrl.get(k).is_some_and(|v| v["x"].is_number() && v["y"].is_number()) { ctrl.remove(k); }
        }
        if !ctrl.is_empty() || rec.get("controlPoints").is_some() { rec["controlPoints"] = Value::Object(ctrl); }
        write_relationship_style(&mut rec, r);
        let mut ext = object(&rec["aexus"]);
        for (k,v) in [("lineStyle",json!(r.line_style)),("lineWidth",json!(r.line_width)),
            ("lineColor",json!(r.line_color)),("lineShape",json!(r.line_shape)),
            ("startArrow",json!(r.start_arrow)),("endArrow",json!(r.end_arrow))] { optional(&mut ext,k,v); }
        if !r.native_fields.is_empty() { ext.insert("nativeFields".into(),json!(r.native_fields)); }
        rec["aexus"] = Value::Object(ext);
        rels.push(rec);
    }
    with_list(&mut raw, "relationships", rels);
    // Leave unsupported legacy records in place while publishing edits to recognized groups.
    for (key, edited) in [("boundaries",json!(sheet.boundaries)),("summaries",json!(sheet.summaries))] {
        if let Some(prior) = raw.get(key).and_then(Value::as_array) {
            let mut result: Vec<_> = prior.iter().filter(|v| !v["id"].is_string() || !v["topics"].is_array()).cloned().collect();
            result.extend(items(&edited).iter().cloned());
            raw.insert(key.into(),Value::Array(result));
        }
    }
    Ok(Value::Object(raw))
}

#[cfg(test)]
#[path = "task_progress_export_tests.rs"]
mod task_progress_export_tests;
