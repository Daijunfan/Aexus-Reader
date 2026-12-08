use crate::model::{Boundary, Relationship, Sheet, Skeleton, Summary, Topic, Workbook};
use anyhow::{anyhow, Context, Result};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::fs::File;
use std::io::{Cursor, Read, Write};
use std::path::Path;
use uuid::Uuid;
use zip::write::SimpleFileOptions;
use zip::{ZipArchive, ZipWriter};

/// Reads a `.xmind` workbook (standard JSON archive or legacy XML archive) from a file path.
pub fn read_xmind_file(path: &Path) -> Result<Workbook> {
    let bytes = std::fs::read(path).with_context(|| format!("read {}", path.display()))?;
    read_xmind_bytes(&bytes)
}

/// Reads a `.xmind` workbook from raw ZIP bytes.
pub fn read_xmind_bytes(bytes: &[u8]) -> Result<Workbook> {
    let mut archive = ZipArchive::new(Cursor::new(bytes)).context("open .xmind zip archive")?;

    // Prefer modern `content.json`
    let content_opt = {
        if let Ok(mut entry) = archive.by_name("content.json") {
            let mut s = String::new();
            entry.read_to_string(&mut s)?;
            Some(s)
        } else {
            None
        }
    };
    if let Some(s) = content_opt {
        let val: Value = serde_json::from_str(&s).context("parse content.json")?;
        let arr = val
            .as_array()
            .ok_or_else(|| anyhow!("content.json root must be an array of sheets"))?;
        let mut sheets = Vec::new();
        for item in arr {
            sheets.push(decode_xmind_sheet(item)?);
        }
        let mut wb = Workbook::new(sheets);
        if let Ok(mut meta_entry) = archive.by_name("metadata.json") {
            let mut ms = String::new();
            if meta_entry.read_to_string(&mut ms).is_ok() {
                if let Ok(Value::Object(map)) = serde_json::from_str::<Value>(&ms) {
                    wb.metadata = map.into_iter().collect();
                }
            }
        }
        return Ok(wb);
    }

    // Legacy XML fallback (`content.xml`)
    if let Ok(mut entry) = archive.by_name("content.xml") {
        let mut xml = String::new();
        entry.read_to_string(&mut xml)?;
        return decode_legacy_xml(&xml);
    }

    Err(anyhow!(
        "archive does not contain content.json or content.xml"
    ))
}

/// Writes a `Workbook` to a standards-compliant `.xmind` ZIP file.
pub fn write_xmind_file(workbook: &Workbook, path: &Path) -> Result<()> {
    let bytes = write_xmind_bytes(workbook)?;
    let mut f = File::create(path).with_context(|| format!("create {}", path.display()))?;
    f.write_all(&bytes)?;
    Ok(())
}

/// Serializes a `Workbook` into `.xmind` ZIP bytes.
pub fn write_xmind_bytes(workbook: &Workbook) -> Result<Vec<u8>> {
    let mut buf = Cursor::new(Vec::new());
    {
        let mut zip = ZipWriter::new(&mut buf);
        let opts =
            SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);

        let content_sheets: Vec<Value> = workbook.sheets.iter().map(encode_xmind_sheet).collect();
        let content_json = serde_json::to_string_pretty(&content_sheets)?;
        zip.start_file("content.json", opts)?;
        zip.write_all(content_json.as_bytes())?;

        let active_id = workbook
            .sheets
            .first()
            .map(|s| s.id.clone())
            .unwrap_or_default();
        let metadata = json!({
            "creator": { "name": "Aexus Reader", "version": "4.0.0" },
            "activeSheetId": active_id
        });
        zip.start_file("metadata.json", opts)?;
        zip.write_all(serde_json::to_string_pretty(&metadata)?.as_bytes())?;

        let manifest = json!({
            "file-entries": {
                "content.json": {},
                "metadata.json": {}
            }
        });
        zip.start_file("manifest.json", opts)?;
        zip.write_all(serde_json::to_string_pretty(&manifest)?.as_bytes())?;

        zip.finish()?;
    }
    Ok(buf.into_inner())
}

fn encode_xmind_sheet(sheet: &Sheet) -> Value {
    let mut obj = json!({
        "id": sheet.id,
        "class": "sheet",
        "title": sheet.title,
        "rootTopic": encode_xmind_topic(&sheet.root, Some(sheet.skeleton)),
        "topicOverlapping": if sheet.allow_overlap { "overlap" } else { "none" },
        "theme": { "id": sheet.theme }
    });
    if !sheet.relationships.is_empty() {
        let rels: Vec<Value> = sheet
            .relationships
            .iter()
            .map(|r| {
                json!({
                    "id": r.id,
                    "class": "relationship",
                    "end1Id": r.source,
                    "end2Id": r.target,
                    "title": r.title
                })
            })
            .collect();
        obj["relationships"] = Value::Array(rels);
    }
    if !sheet.boundaries.is_empty() {
        let bounds: Vec<Value> = sheet
            .boundaries
            .iter()
            .map(|b| {
                json!({
                    "id": b.id,
                    "title": b.title,
                    "topics": b.topics
                })
            })
            .collect();
        obj["boundaries"] = Value::Array(bounds);
    }
    obj
}

fn encode_xmind_topic(topic: &Topic, default_skel: Option<Skeleton>) -> Value {
    let mut map = serde_json::Map::new();
    map.insert("id".to_string(), json!(topic.id));
    map.insert("class".to_string(), json!("topic"));
    map.insert("title".to_string(), json!(topic.title));
    if let Some(skel) = topic.skeleton.or(default_skel) {
        map.insert("structureClass".to_string(), json!(skeleton_to_structure_class(skel)));
    }
    if !topic.labels.is_empty() {
        map.insert("labels".to_string(), json!(topic.labels));
    }
    if !topic.notes.trim().is_empty() {
        map.insert(
            "notes".to_string(),
            json!({ "plain": { "content": topic.notes } }),
        );
    }
    if !topic.children.is_empty() {
        let attached: Vec<Value> = topic
            .children
            .iter()
            .map(|c| encode_xmind_topic(c, None))
            .collect();
        map.insert("children".to_string(), json!({ "attached": attached }));
    }
    let mut style_props = serde_json::Map::new();
    if let Some(ref fill) = topic.style.fill {
        style_props.insert("svg:fill".to_string(), json!(fill));
    }
    if let Some(ref border) = topic.style.border {
        style_props.insert("border-line-color".to_string(), json!(border));
    }
    if let Some(ref tc) = topic.style.text_color {
        style_props.insert("fo:color".to_string(), json!(tc));
    }
    if !style_props.is_empty() {
        map.insert(
            "style".to_string(),
            json!({ "id": Uuid::new_v4().to_string(), "properties": style_props }),
        );
    }
    Value::Object(map)
}

fn decode_xmind_sheet(val: &Value) -> Result<Sheet> {
    let id = val
        .get("id")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string())
        .unwrap_or_else(|| Uuid::new_v4().to_string().to_uppercase());
    let title = val
        .get("title")
        .and_then(|v| v.as_str())
        .unwrap_or("画布 1")
        .to_string();
    let root_val = val
        .get("rootTopic")
        .ok_or_else(|| anyhow!("sheet missing rootTopic"))?;
    let mut id_map: HashMap<String, String> = HashMap::new();
    let root = decode_xmind_topic(root_val, &mut id_map);
    let mut sheet = Sheet::new(title, root);
    sheet.id = id;
    if let Some(sc) = root_val.get("structureClass").and_then(|v| v.as_str()) {
        sheet.skeleton = structure_class_to_skeleton(sc);
    }
    if let Some(rels) = val.get("relationships").and_then(|v| v.as_array()) {
        for r in rels {
            if let (Some(e1), Some(e2)) = (
                r.get("end1Id").and_then(|v| v.as_str()),
                r.get("end2Id").and_then(|v| v.as_str()),
            ) {
                let s_id = id_map.get(e1).cloned().unwrap_or_else(|| e1.to_string());
                let t_id = id_map.get(e2).cloned().unwrap_or_else(|| e2.to_string());
                let r_title = r
                    .get("title")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                sheet.relationships.push(Relationship::new(s_id, t_id, r_title));
            }
        }
    }
    if let Some(bounds) = val.get("boundaries").and_then(|v| v.as_array()) {
        for b in bounds {
            let b_title = b
                .get("title")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            let topics: Vec<String> = b
                .get("topics")
                .and_then(|v| v.as_array())
                .map(|arr| {
                    arr.iter()
                        .filter_map(|x| x.as_str())
                        .map(|tid| id_map.get(tid).cloned().unwrap_or_else(|| tid.to_string()))
                        .collect()
                })
                .unwrap_or_default();
            if !topics.is_empty() {
                sheet.boundaries.push(Boundary::new(topics, b_title));
            }
        }
    }
    if let Some(sums) = val.get("summaries").and_then(|v| v.as_array()) {
        for s in sums {
            let s_title = s
                .get("title")
                .and_then(|v| v.as_str())
                .unwrap_or("概要")
                .to_string();
            let topics: Vec<String> = s
                .get("topics")
                .and_then(|v| v.as_array())
                .map(|arr| {
                    arr.iter()
                        .filter_map(|x| x.as_str())
                        .map(|tid| id_map.get(tid).cloned().unwrap_or_else(|| tid.to_string()))
                        .collect()
                })
                .unwrap_or_default();
            if !topics.is_empty() {
                sheet.summaries.push(Summary::new(topics, s_title));
            }
        }
    }
    Ok(sheet)
}

fn decode_xmind_topic(val: &Value, id_map: &mut HashMap<String, String>) -> Topic {
    let raw_id = val
        .get("id")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string())
        .unwrap_or_else(|| Uuid::new_v4().to_string().to_uppercase());
    let title = val
        .get("title")
        .and_then(|v| v.as_str())
        .unwrap_or("主题")
        .to_string();
    let mut topic = Topic::new(title);
    topic.id = raw_id.clone();
    id_map.insert(raw_id, topic.id.clone());

    if let Some(sc) = val.get("structureClass").and_then(|v| v.as_str()) {
        topic.skeleton = Some(structure_class_to_skeleton(sc));
    }
    if let Some(labels) = val.get("labels").and_then(|v| v.as_array()) {
        topic.labels = labels
            .iter()
            .filter_map(|x| x.as_str().map(|s| s.to_string()))
            .collect();
    }
    if let Some(notes) = val
        .get("notes")
        .and_then(|n| n.get("plain"))
        .and_then(|p| p.get("content"))
        .and_then(|c| c.as_str())
    {
        topic.notes = notes.to_string();
    }
    if let Some(props) = val.get("style").and_then(|s| s.get("properties")) {
        if let Some(fill) = props.get("svg:fill").and_then(|v| v.as_str()) {
            topic.style.fill = Some(fill.to_string());
        }
        if let Some(border) = props.get("border-line-color").and_then(|v| v.as_str()) {
            topic.style.border = Some(border.to_string());
        }
        if let Some(tc) = props.get("fo:color").and_then(|v| v.as_str()) {
            topic.style.text_color = Some(tc.to_string());
        }
    }
    if let Some(attached) = val
        .get("children")
        .and_then(|c| c.get("attached"))
        .and_then(|a| a.as_array())
    {
        for child_val in attached {
            topic.children.push(decode_xmind_topic(child_val, id_map));
        }
    }
    topic
}

fn decode_legacy_xml(xml: &str) -> Result<Workbook> {
    use quick_xml::events::Event;
    use quick_xml::Reader;

    let mut reader = Reader::from_str(xml);
    let mut stack: Vec<Topic> = Vec::new();
    let mut in_title = false;
    let mut root: Option<Topic> = None;

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = String::from_utf8_lossy(e.name().as_ref()).to_string();
                if name == "topic" {
                    stack.push(Topic::new("主题"));
                } else if name == "title" {
                    in_title = true;
                }
            }
            Ok(Event::Text(t)) if in_title => {
                if let Ok(txt) = t.unescape() {
                    if let Some(top) = stack.last_mut() {
                        top.title = txt.trim().to_string();
                    }
                }
            }
            Ok(Event::End(e)) => {
                let name = String::from_utf8_lossy(e.name().as_ref()).to_string();
                if name == "title" {
                    in_title = false;
                } else if name == "topic" {
                    if let Some(finished) = stack.pop() {
                        if let Some(parent) = stack.last_mut() {
                            parent.children.push(finished);
                        } else {
                            root = Some(finished);
                        }
                    }
                }
            }
            Ok(Event::Eof) => break,
            Err(e) => return Err(anyhow!("legacy XML parse error: {e}")),
            _ => {}
        }
    }

    let sheet = Sheet::new("画布 1", root.unwrap_or_else(|| Topic::new("中心主题")));
    Ok(Workbook::single_sheet(sheet))
}

fn skeleton_to_structure_class(s: Skeleton) -> &'static str {
    match s {
        Skeleton::Mindmap => "org.xmind.ui.map.unbalanced",
        Skeleton::Clockwise => "org.xmind.ui.map.clockwise",
        Skeleton::Counterclockwise => "org.xmind.ui.map.anticlockwise",
        Skeleton::Left => "org.xmind.ui.logic.left",
        Skeleton::Right | Skeleton::Logic => "org.xmind.ui.logic.right",
        Skeleton::LogicLeft => "org.xmind.ui.logic.left",
        Skeleton::Bracket => "org.xmind.ui.brace.right",
        Skeleton::BracketLeft => "org.xmind.ui.brace.left",
        Skeleton::Organization => "org.xmind.ui.org-chart.down",
        Skeleton::OrganizationUp => "org.xmind.ui.org-chart.up",
        Skeleton::Tree => "org.xmind.ui.tree.right",
        Skeleton::TreeLeft => "org.xmind.ui.tree.left",
        Skeleton::TimelineHorizontal => "org.xmind.ui.timeline.horizontal",
        Skeleton::TimelineHorizontalUp => "org.xmind.ui.timeline.horizontal.up",
        Skeleton::TimelineHorizontalDown => "org.xmind.ui.timeline.horizontal.down",
        Skeleton::TimelineVertical => "org.xmind.ui.timeline.vertical",
        Skeleton::FishboneLeft => "org.xmind.ui.fishbone.leftHeaded",
        Skeleton::FishboneRight => "org.xmind.ui.fishbone.rightHeaded",
        Skeleton::Matrix => "org.xmind.ui.spreadsheet",
        Skeleton::MatrixColumn => "org.xmind.ui.spreadsheet.column",
        Skeleton::TreeTable => "org.xmind.ui.treetable",
        Skeleton::TreeTableVertical => "org.xmind.ui.treetable.toptitle",
    }
}

fn structure_class_to_skeleton(sc: &str) -> Skeleton {
    let low = sc.to_ascii_lowercase();
    if low.contains("fishbone") && low.contains("right") {
        Skeleton::FishboneRight
    } else if low.contains("fishbone") {
        Skeleton::FishboneLeft
    } else if low.contains("timeline") && low.contains("vertical") {
        Skeleton::TimelineVertical
    } else if low.contains("timeline") && low.contains("up") {
        Skeleton::TimelineHorizontalUp
    } else if low.contains("timeline") && low.contains("down") {
        Skeleton::TimelineHorizontalDown
    } else if low.contains("timeline") {
        Skeleton::TimelineHorizontal
    } else if low.contains("org-chart") && low.contains("up") {
        Skeleton::OrganizationUp
    } else if low.contains("org-chart") {
        Skeleton::Organization
    } else if low.contains("treetable") && low.contains("top") {
        Skeleton::TreeTableVertical
    } else if low.contains("treetable") {
        Skeleton::TreeTable
    } else if low.contains("tree") && low.contains("left") {
        Skeleton::TreeLeft
    } else if low.contains("tree") {
        Skeleton::Tree
    } else if low.contains("brace") && low.contains("left") {
        Skeleton::BracketLeft
    } else if low.contains("brace") {
        Skeleton::Bracket
    } else if low.contains("logic") && low.contains("left") {
        Skeleton::LogicLeft
    } else if low.contains("logic") {
        Skeleton::Logic
    } else if low.contains("spreadsheet") && low.contains("column") {
        Skeleton::MatrixColumn
    } else if low.contains("spreadsheet") {
        Skeleton::Matrix
    } else if low.contains("anticlockwise") {
        Skeleton::Counterclockwise
    } else if low.contains("clockwise") {
        Skeleton::Clockwise
    } else {
        Skeleton::Mindmap
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrips_xmind_bytes() {
        let mut sheet = Sheet::blank_mind_map("认知科学", "主动精读");
        sheet.skeleton = Skeleton::Tree;
        sheet.boundaries.push(Boundary::new(
            vec![sheet.root.children[0].id.clone()],
            "核心组",
        ));
        let wb = Workbook::single_sheet(sheet);
        let bytes = write_xmind_bytes(&wb).unwrap();
        let decoded = read_xmind_bytes(&bytes).unwrap();
        assert_eq!(decoded.sheets.len(), 1);
        assert_eq!(decoded.sheets[0].root.title, "主动精读");
        assert_eq!(decoded.sheets[0].skeleton, Skeleton::Tree);
        assert_eq!(decoded.sheets[0].boundaries.len(), 1);
    }
}
