//! Keep view state out of version identity and carry the current layout across a restore.
use super::{Cell, DatabaseImage, TableImage};
use anyhow::{ensure, Context, Result};
use rusqlite::{Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

fn normalize(data: &mut Value) {
    data["activeDocumentID"] = Value::Null;
    data["updatedAt"] = data["createdAt"].clone();
    data["splitOrientation"] = json!("leftMapRightDoc");
    data["splitRatio"] = json!(0.54);
    data["viewMode"] = json!("splitDocAndMindMap");
    data["isTrashed"] = json!(false);
}

pub(super) fn resolve(conn: &Connection, id: &str, saved: &mut Value) -> Result<()> {
    ensure!(saved["id"] == id, "版本学习集标识不一致");
    let raw: Option<String> = conn
        .query_row(
            "SELECT payload_json FROM study_sets WHERE id=?",
            [id],
            |r| r.get(0),
        )
        .optional()?;
    let live: Value = raw
        .map(|s| serde_json::from_str(&s))
        .transpose()?
        .unwrap_or_default();
    crate::db::prune_unmounted_pairs(saved);
    let set: crate::models::StudySet = serde_json::from_value(saved.clone())?;
    let mut exists = conn.prepare_cached("SELECT EXISTS(SELECT 1 FROM documents WHERE id=?)")?;
    let attached = set
        .attached_notebooks
        .iter()
        .flatten()
        .flat_map(|pair| [&pair.source_document_id, &pair.notebook_document_id]);
    for doc in set.document_ids.iter().chain(attached) {
        ensure!(
            exists.query_row([doc], |r| r.get::<_, bool>(0))?,
            "请先恢复该学习集引用的源文档 {doc}"
        );
    }
    normalize(saved);
    for key in ["splitRatio", "splitOrientation", "viewMode", "updatedAt"] {
        if let Some(value) = live.get(key) {
            saved[key] = value.clone();
        }
    }
    saved["activeDocumentID"] = live["activeDocumentID"]
        .as_str()
        .filter(|active| set.document_ids.iter().any(|id| id == active))
        .or_else(|| set.document_ids.first().map(String::as_str))
        .into();
    if let Some(folder) = set.folder_id {
        let valid = |id: &str| {
            conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM folders WHERE id=?)",
                [id],
                |r| r.get::<_, bool>(0),
            )
        };
        if !valid(&folder)? {
            saved["folderID"] = match live["folderID"].as_str() {
                Some(id) if valid(id)? => json!(id),
                _ => Value::Null,
            };
        }
    }
    Ok(())
}

// Keep the indexed columns and opaque JSON fields in agreement for both paths.
pub(super) fn project(table: &mut TableImage, restore: Option<(&Connection, &str)>) -> Result<()> {
    let Some(row) = table.rows.first_mut() else {
        return Ok(());
    };
    ensure!(row.len() == table.columns.len(), "学习集快照字段数量不符");
    let payload = table
        .columns
        .iter()
        .position(|name| name == "payload_json")
        .context("快照缺少学习集字段")?;
    let Cell::Text(raw) = &row[payload] else {
        anyhow::bail!("学习集内容无效");
    };
    let mut data: Value = serde_json::from_str(raw)?;
    ensure!(data.is_object(), "学习集内容无效");
    if let Some((conn, id)) = restore {
        resolve(conn, id, &mut data)?;
    } else {
        normalize(&mut data);
    }
    for (name, cell) in table.columns.iter().zip(row) {
        match name.as_str() {
            "folder_id" => {
                *cell = data["folderID"]
                    .as_str()
                    .map_or(Cell::Null, |f| Cell::Text(f.into()))
            }
            "updated_at" => {
                *cell = Cell::Real(data["updatedAt"].as_f64().context("缺少学习集时间")?)
            }
            "is_trashed" => *cell = Cell::Integer(0),
            "payload_json" => *cell = Cell::Text(serde_json::to_string(&data)?),
            _ => {}
        }
    }
    Ok(())
}

// A study can retain annotations after a document has been removed from its
// tabs. Include those sources as well as the document list and graph anchors.
fn source_ids(tables: &BTreeMap<String, TableImage>) -> Result<BTreeSet<String>> {
    fn collect(v: &Value, ids: &mut BTreeSet<String>) {
        match v {
            Value::Array(items) => {
                for x in items {
                    collect(x, ids);
                }
            }
            Value::Object(map) => {
                for (key, x) in map {
                    match key.as_str() {
                        "documentID"
                        | "sourceDocumentID"
                        | "notebookDocumentID"
                        | "aexusDocumentID"
                        | "aexus.margin.documentID" => {
                            if let Some(id) = x.as_str() {
                                ids.insert(id.to_owned());
                            }
                        }
                        "documentIDs" => {
                            if let Some(list) = x.as_array() {
                                ids.extend(list.iter().filter_map(Value::as_str).map(str::to_owned));
                            }
                        }
                        _ => collect(x, ids),
                    }
                }
            }
            _ => {}
        }
    }
    let mut ids = BTreeSet::new();
    for (name, table) in tables {
        for row in &table.rows {
            for (key, cell) in table.columns.iter().zip(row) {
                let Cell::Text(raw) = cell else { continue };
                match key.as_str() {
                    "document_id" | "source_doc" | "destination_doc" => {
                        ids.insert(raw.clone());
                    }
                    "payload_json"
                        if name == "study_sets"
                            || raw.contains("sourceDocumentID")
                            || matches!(
                                name.as_str(),
                                "study_mind_maps" | "flashcards" | "mindmap_nodes"
                            ) && (raw.contains("documentID") || raw.contains("aexusDocumentID")) =>
                    {
                        collect(&serde_json::from_str(raw)?, &mut ids)
                    }
                    _ => {}
                }
            }
        }
    }
    ids.remove("");
    Ok(ids)
}

pub(super) fn capture_sources(
    conn: &Connection,
    tables: &BTreeMap<String, TableImage>,
) -> Result<Vec<Value>> {
    let ids = source_ids(tables)?;
    let mut query = conn.prepare_cached(
        "SELECT payload_json FROM documents WHERE id IN (SELECT value FROM json_each(?)) AND format='pdf' ORDER BY id"
    )?;
    let mut sources = Vec::new();
    for row in query.query_map([serde_json::to_string(&ids)?], |r| r.get::<_, String>(0))? {
        let doc: Value = serde_json::from_str(&row?)?;
        let mut source = json!({"id":doc["id"],"format":doc["format"],"pageCount":doc["pageCount"]});
        if let Some(pages) = doc.pointer("/virtualPDF/pages").and_then(Value::as_array) {
            source["occurrences"] = Value::Array(
                pages
                    .iter()
                    .map(|p| json!({"id":p["id"],"documentID":p["documentID"],"pageIndex":p["pageIndex"]}))
                    .collect(),
            );
        }
        sources.push(source);
    }
    Ok(sources)
}

pub(super) fn check_legacy_sources(conn: &Connection, ids: &[String]) -> Result<()> {
    let virtual_source: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM documents WHERE id IN (SELECT value FROM json_each(?))
        AND json_type(payload_json,'$.virtualPDF.pages')='array')",
        [serde_json::to_string(ids)?],
        |r| r.get(0),
    )?;
    ensure!(
        !virtual_source,
        "早期学习集版本缺少重组书页标识，无法确认笔记位置"
    );
    Ok(())
}

pub(super) fn remap_sources(conn: &Connection, image: &mut DatabaseImage) -> Result<()> {
    use crate::document_ops::remap::{mapped, move_references};
    if image.study_sources.is_empty() {
        let ids = source_ids(&image.tables)?.into_iter().collect::<Vec<_>>();
        return check_legacy_sources(conn, &ids);
    }
    for source in &image.study_sources {
        let id = source["id"].as_str().context("版本缺少文档标识")?;
        let Some(inverse) = super::native::document::study_positions(conn, source)? else {
            continue;
        };
        let unavailable = "历史笔记引用的书页已被移除或替换，无法还原";
        for (name, table) in &mut image.tables {
            let column = |key: &str| table.columns.iter().position(|k| k == key);
            let payload = column("payload_json");
            for row in &mut table.rows {
                ensure!(row.len() == table.columns.len(), "学习集快照字段数量不符");
                if name == "pdf_extended_notes" && payload.is_some_and(|i| row[i] == Cell::Null) {
                    continue;
                }
                for (document, page) in [
                    ("document_id", "page_index"),
                    ("source_doc", "source_page"),
                    ("destination_doc", "destination_page"),
                ] {
                    let (Some(d), Some(p)) = (column(document), column(page)) else {
                        continue;
                    };
                    if !matches!(&row[d], Cell::Text(s) if s==id) {
                        continue;
                    }
                    match &mut row[p] {
                        Cell::Integer(n) => *n = mapped(*n, &inverse).context(unavailable)? as i64,
                        Cell::Text(s) => *s = mapped(s.parse()?, &inverse).context(unavailable)?.to_string(),
                        Cell::Null => (),
                        _ => anyhow::bail!("历史页码无效"),
                    }
                }
                if let Some(Cell::Text(raw)) = payload.map(|i| &mut row[i]) {
                    if !raw.contains(id) {
                        continue;
                    }
                    let mut value: Value = serde_json::from_str(raw)?;
                    if name == "study_sets"
                        && value["attachedNotebooks"].as_array().is_some_and(|pairs| {
                            pairs
                                .iter()
                                .any(|v| v["sourceDocumentID"] == id || v["notebookDocumentID"] == id)
                        })
                    {
                        anyhow::bail!("附属笔记本的书页顺序已变，无法确认对应页");
                    }
                    move_references(&mut value, Some(id), &inverse).context(unavailable)?;
                    if value["documentID"] == id && value["textGeometryAnchor"].is_object() {
                        value["textGeometryAnchor"]["sectionIndex"] = value["pageIndex"].clone();
                    }
                    *raw = serde_json::to_string(&value)?;
                }
            }
        }
    }
    Ok(())
}
