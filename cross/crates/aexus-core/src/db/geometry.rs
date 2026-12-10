use super::AexusDatabase;
use crate::models::CodableRect;
use crate::pdf_engine::normalize_native_pdf_rects;
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::Path;

struct Pending {
    table: &'static str,
    id: String,
    original: String,
    json: Value,
    rects: Vec<(String, CodableRect)>,
}

fn locations(table: &str, json: &Value) -> Option<Vec<(String, CodableRect)>> {
    let mut rects = Vec::new();
    let mut add = |pointer: String, v: &Value| -> Option<()> {
        if v.get("isTopLeftNormalized").and_then(Value::as_bool) == Some(true) {
            return Some(());
        }
        let rect: CodableRect = serde_json::from_value(v.clone()).ok()?;
        rects.push((pointer, rect));
        Some(())
    };
    if table == "excerpts" {
        for (i, v) in json.get("rects")?.as_array()?.iter().enumerate() {
            add(format!("/rects/{i}"), v)?;
        }
    } else if table == "page_annotations" {
        let v = json.get("rect")?;
        add("/rect".into(), v)?;
        let normalized = v
            .get("isNormalized")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        for (i, p) in json
            .get("points")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .enumerate()
        {
            rects.push((
                format!("/points/{i}"),
                CodableRect {
                    x: p.get("x")?.as_f64()?,
                    y: p.get("y")?.as_f64()?,
                    width: 0.,
                    height: 0.,
                    is_normalized: normalized,
                },
            ));
        }
    } else if let Some(v) = json.get("highlightRect").filter(|v| !v.is_null()) {
        add("/highlightRect".to_owned(), v)?;
    }
    Some(rects)
}

type Pages = BTreeMap<(String, String, i32), Vec<Pending>>;

fn pending(conn: &Connection) -> Result<Pages> {
    let mut pages = Pages::new();
    for table in [
        "excerpts",
        "mindmap_nodes",
        "flashcards",
        "page_annotations",
    ] {
        let sql=format!("SELECT r.id,r.payload_json,d.id,d.file_path FROM native_geometry g
            JOIN {table} r ON r.id=g.row_id
            JOIN documents d ON d.id=json_extract(CASE WHEN json_valid(r.payload_json) THEN r.payload_json END,'$.documentID')
            WHERE g.table_name=? AND lower(d.format)='pdf' ORDER BY d.id,r.id");
        let mut stmt = conn.prepare(&sql)?;
        let mut cursor = stmt.query([table])?;
        while let Some(r) = cursor.next()? {
            let id = r.get(0)?;
            let original: String = r.get(1)?;
            let doc = r.get(2)?;
            let path = r.get(3)?;
            let Ok(json) = serde_json::from_str::<Value>(&original) else {
                continue;
            };
            let Some(page) = json
                .get("pageIndex")
                .and_then(Value::as_i64)
                .and_then(|i| i32::try_from(i).ok())
                .filter(|i| *i >= 0)
            else {
                continue;
            };
            let Some(rects) = locations(table, &json) else {
                continue;
            };
            pages.entry((doc, path, page)).or_default().push(Pending {
                table,
                id,
                original,
                json,
                rects,
            });
        }
    }
    Ok(pages)
}

fn set_rect(value: &mut Value, rect: CodableRect) {
    // Keep extension metadata, including fields introduced by newer native builds.
    value["x"] = Value::from(rect.x);
    value["y"] = Value::from(rect.y);
    value["width"] = Value::from(rect.width);
    value["height"] = Value::from(rect.height);
    value["isNormalized"] = Value::Bool(true);
}

fn patch_topic(topic: &mut Value, id: &str, old: &Value, new: &Value) -> bool {
    let mut changed = false;
    if topic
        .get("id")
        .and_then(Value::as_str)
        .is_some_and(|s| s.eq_ignore_ascii_case(id))
        || topic
            .pointer("/extras/aexus.margin.legacyNodeID")
            .and_then(Value::as_str)
            == Some(id)
    {
        if let Some(details)=topic.pointer_mut("/extras/aexus.margin.nodeDetails") {
            if details.get("highlightRect")==Some(old) {
                details["highlightRect"]=new.clone();
                details["aexusNativeGeometry"]=serde_json::json!({
                    "documentID":details["documentID"],"pageIndex":details["pageIndex"],
                    "values":{"/highlightRect":{"source":old,"raster":new}}
                });
                changed=true;
            }
        }
    }
    if let Some(children) = topic.get_mut("children").and_then(Value::as_array_mut) {
        for child in children {
            changed |= patch_topic(child, id, old, new);
        }
    }
    changed
}

fn update_workbook(conn: &Connection, row: &Pending) -> Result<()> {
    let Some(study) = row.json.get("studySetID").and_then(Value::as_str) else {
        return Ok(());
    };
    let Some(new) = row.json.get("highlightRect") else {
        return Ok(());
    };
    let original: Value = serde_json::from_str(&row.original)?;
    let Some(old) = original.get("highlightRect") else {
        return Ok(());
    };
    let raw: Option<String> = conn
        .query_row(
            "SELECT payload_json FROM study_mind_maps WHERE study_set_id=?",
            [study],
            |r| r.get(0),
        )
        .optional()?;
    let Some(raw) = raw else {
        return Ok(());
    };
    let mut book: Value = serde_json::from_str(&raw)?;
    let mut changed = false;
    if let Some(sheets) = book.get_mut("sheets").and_then(Value::as_array_mut) {
        for sheet in sheets {
            if let Some(root) = sheet.get_mut("root") {
                changed |= patch_topic(root, &row.id, old, new);
            }
            for name in ["floating", "floatingTopics"] {
                if let Some(topics) = sheet.get_mut(name).and_then(Value::as_array_mut) {
                    for topic in topics {
                        changed |= patch_topic(topic, &row.id, old, new);
                    }
                }
            }
        }
    }
    if changed {
        conn.execute("UPDATE study_mind_maps SET revision=revision+1,payload_json=? WHERE study_set_id=? AND payload_json=?",
            params![serde_json::to_string(&book)?,study,raw])?;
    }
    Ok(())
}

pub(super) fn prepare_native_geometry(db: &AexusDatabase) -> Result<()> {
    let pages = db.with_conn(|conn| pending(conn))?;
    for ((doc, path, page), mut rows) in pages {
        // PDF loading runs outside SQLite transactions. Unavailable documents keep their work item.
        let input: Vec<CodableRect> = rows
            .iter()
            .flat_map(|r| r.rects.iter().map(|(_, v)| *v))
            .collect();
        let Ok(converted) = normalize_native_pdf_rects(Path::new(&path), page, &input) else {
            continue;
        };
        if input.len() != converted.len() {
            continue;
        }
        let mut iter = converted.into_iter();
        for row in &mut rows {
            let mut originals = serde_json::Map::new();
            for (pointer, _) in &row.rects {
                if let (Some(slot), Some(rect)) = (row.json.pointer_mut(pointer), iter.next()) {
                    let before = slot.clone();
                    if pointer.starts_with("/points/") {
                        slot["x"] = Value::from(rect.x);
                        slot["y"] = Value::from(rect.y);
                    } else {
                        set_rect(slot, rect);
                    }
                    originals.insert(
                        pointer.clone(),
                        serde_json::json!({"source":before,"raster":slot}),
                    );
                }
            }
            if !originals.is_empty() {
                row.json["aexusNativeGeometry"] =
                    serde_json::json!({"documentID":doc,"pageIndex":page,"values":originals});
            }
        }
        db.with_transaction(|conn|{
            let active:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM documents WHERE id=? AND file_path=? AND lower(format)='pdf')",
                params![doc,path],|r|r.get(0))?;
            if !active {return Ok(());}
            for row in &rows{
                let sql=format!("UPDATE {} SET payload_json=? WHERE id=? AND payload_json=?
                    AND EXISTS(SELECT 1 FROM native_geometry WHERE table_name=? AND row_id=?)",row.table);
                let changed=conn.execute(&sql,params![serde_json::to_string(&row.json)?,row.id,row.original,row.table,row.id])?;
                if changed==1{
                    if row.table=="mindmap_nodes"{update_workbook(conn,row)?;}
                    conn.execute("DELETE FROM native_geometry WHERE table_name=? AND row_id=?",params![row.table,row.id])?;
                }
            }
            Ok(())
        })?;
    }
    Ok(())
}
