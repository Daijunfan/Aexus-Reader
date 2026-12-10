//! Translate portable geometry while preserving native source provenance.

use super::manifest::{array, string};
use crate::db;
use crate::models::CodableRect;
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

type PageTransforms = BTreeMap<(String, i32), Vec<(String, CodableRect, bool)>>;

fn collect_geometry(
    row: &mut Value,
    prefix: &str,
    kind: &str,
    docs: &BTreeMap<String, String>,
    groups: &mut PageTransforms,
) -> Result<()> {
    let Some(doc) = row["documentID"].as_str() else {
        return Ok(());
    };
    let Some(path) = docs.get(doc) else {
        return Ok(());
    };
    let Some(page) = row["pageIndex"]
        .as_i64()
        .and_then(|n| i32::try_from(n).ok())
    else {
        return Ok(());
    };
    let mut fields = Vec::new();
    match kind {
        "excerpts" => {
            for (i, _) in array(row, "rects")?.iter().enumerate() {
                fields.push((format!("/rects/{i}"), false));
            }
        }
        "annotations" => {
            if row["rect"].is_object() {
                fields.push(("/rect".to_string(), false));
                for (i, _) in array(row, "points")?.iter().enumerate() {
                    fields.push((format!("/points/{i}"), true));
                }
            }
        }
        _ => {
            if row["highlightRect"].is_object() {
                fields.push(("/highlightRect".to_string(), false));
            }
        }
    }
    if fields.is_empty() {
        return Ok(());
    }
    let provenance = row
        .get_mut("aexusNativeGeometry")
        .map(Value::take)
        .unwrap_or_default();
    if let Some(m) = row.as_object_mut() {
        m.remove("aexusNativeGeometry");
    }
    if provenance["documentID"] == row["documentID"]
        && provenance["pageIndex"] == page
        && fields.iter().all(|(key, _)| {
            provenance["values"]
                .get(key)
                .is_some_and(|p| row.pointer(key) == p.get("raster") && p.get("source").is_some())
        })
    {
        for (key, _) in fields {
            if let Some(v) = row.pointer_mut(&key) {
                *v = provenance["values"][&key]["source"].clone();
            }
        }
        return Ok(());
    }
    let normalized_points = row["rect"]["isNormalized"].as_bool().unwrap_or(false);
    for (key, point) in fields {
        let v = row.pointer(&key).context("源定位缺失")?;
        let rect = if point {
            if !normalized_points {
                continue;
            }
            CodableRect {
                x: v["x"].as_f64().context("笔迹 X 坐标无效")?,
                y: v["y"].as_f64().context("笔迹 Y 坐标无效")?,
                width: 0.,
                height: 0.,
                is_normalized: true,
            }
        } else {
            let r: CodableRect = serde_json::from_value(v.clone())?;
            if !r.is_normalized {
                continue;
            }
            r
        };
        groups.entry((path.clone(), page)).or_default().push((
            format!("{prefix}{key}"),
            rect,
            point,
        ));
    }
    Ok(())
}

fn topic_geometry(
    v: &mut Value,
    prefix: &str,
    docs: &BTreeMap<String, String>,
    groups: &mut PageTransforms,
) -> Result<()> {
    if let Some(info) = v.pointer_mut("/extras/aexus.margin.nodeDetails") {
        collect_geometry(
            info,
            &format!("{prefix}/extras/aexus.margin.nodeDetails"),
            "nodes",
            docs,
            groups,
        )?;
    }
    if let Some(children) = v["children"].as_array_mut() {
        for (i, x) in children.iter_mut().enumerate() {
            topic_geometry(x, &format!("{prefix}/children/{i}"), docs, groups)?;
        }
    }
    Ok(())
}

pub(super) fn native_geometry(bundle: &mut Value, original: &Value) -> Result<()> {
    let mut docs = BTreeMap::new();
    for d in array(original, "documents")? {
        if d["format"] == "pdf" {
            docs.insert(string(d, "id")?.into(), string(d, "filePath")?.into());
        }
    }
    crate::models::native_reader_fields(bundle);
    if let Some(notes) = bundle
        .get_mut("pdfExtendedNotes")
        .and_then(Value::as_array_mut)
    {
        for note in notes {
            let path = note["documentID"]
                .as_str()
                .and_then(|id| docs.get(id))
                .map(String::as_str);
            db::native_note_payload(note, path.map(Path::new))?;
        }
    }
    let pending: BTreeSet<(&str, &str)> = array(original, "nativeGeometryPending")?
        .iter()
        .filter_map(|v| Some((v["collection"].as_str()?, v["rowID"].as_str()?)))
        .collect();
    let mut groups = PageTransforms::new();
    for key in ["excerpts", "annotations", "nodes", "flashcards"] {
        if let Some(rows) = bundle[key].as_array_mut() {
            for (i, row) in rows.iter_mut().enumerate() {
                if !pending.contains(&(key, row["id"].as_str().unwrap_or(""))) {
                    collect_geometry(row, &format!("/{key}/{i}"), key, &docs, &mut groups)?;
                }
            }
        }
    }
    if let Some(sheets) = bundle
        .pointer_mut("/workbook/sheets")
        .and_then(Value::as_array_mut)
    {
        for (i, s) in sheets.iter_mut().enumerate() {
            if let Some(root) = s.get_mut("root") {
                topic_geometry(
                    root,
                    &format!("/workbook/sheets/{i}/root"),
                    &docs,
                    &mut groups,
                )?;
            }
            for key in ["floating", "floatingTopics"] {
                if let Some(topics) = s.get_mut(key).and_then(Value::as_array_mut) {
                    for (j, t) in topics.iter_mut().enumerate() {
                        topic_geometry(
                            t,
                            &format!("/workbook/sheets/{i}/{key}/{j}"),
                            &docs,
                            &mut groups,
                        )?;
                    }
                }
            }
        }
    }
    for ((path, page), entries) in groups {
        let rects: Vec<_> = entries.iter().map(|(_, r, _)| *r).collect();
        let converted =
            crate::pdf_engine::denormalize_native_pdf_rects(Path::new(&path), page, &rects)?;
        ensure!(entries.len() == converted.len(), "PDF 坐标逆转换数量错误");
        for ((ptr, _, point), r) in entries.into_iter().zip(converted) {
            let v = bundle.pointer_mut(&ptr).context("学习包坐标引用已改变")?;
            v["x"] = json!(r.x);
            v["y"] = json!(r.y);
            if !point {
                v["width"] = json!(r.width);
                v["height"] = json!(r.height);
                v["isNormalized"] = json!(r.is_normalized);
            }
        }
    }
    Ok(())
}
