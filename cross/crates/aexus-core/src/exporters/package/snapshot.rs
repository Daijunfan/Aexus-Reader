//! Capture one consistent study snapshot and its referenced documents.

use super::manifest::string;
use crate::models::APP_VERSION;
use anyhow::{anyhow, Result};
use rusqlite::{Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

pub(super) const ROWS: &[(&str, &str)] = &[
    ("excerpts", "excerpts"),
    ("annotations", "page_annotations"),
    ("nodes", "mindmap_nodes"),
    ("frames", "mindmap_frames"),
    ("crossLinks", "cross_links"),
    ("flashcards", "flashcards"),
    ("reviewLogs", "review_logs"),
    ("pdfExtendedNotes", "pdf_extended_notes"),
];

pub(super) fn json_rows(conn: &Connection, sql: &str, id: &str) -> Result<Vec<Value>> {
    let mut q = conn.prepare(sql)?;
    let mut out = Vec::new();
    for v in q.query_map([id], |r| r.get::<_, String>(0))? {
        out.push(serde_json::from_str(&v?)?);
    }
    Ok(out)
}

pub(super) fn ids_in(v: &Value, out: &mut BTreeSet<String>) {
    match v {
        Value::Array(a) => {
            for v in a {
                ids_in(v, out)
            }
        }
        Value::Object(map) => {
            for (k, v) in map {
                if matches!(
                    k.as_str(),
                    "documentID"
                        | "activeDocumentID"
                        | "sourceDocumentID"
                        | "destinationDocumentID"
                        | "notebookDocumentID"
                ) {
                    if let Some(s) = v.as_str().filter(|s| !s.is_empty()) {
                        out.insert(s.into());
                    }
                } else if k == "documentIDs" {
                    if let Some(a) = v.as_array() {
                        out.extend(a.iter().filter_map(Value::as_str).map(str::to_owned));
                    }
                }
                if v.is_object() || v.is_array() {
                    ids_in(v, out);
                }
            }
        }
        _ => (),
    }
}

pub(super) fn capture(
    conn: &Connection,
    id: &str,
    include_documents: bool,
    include_history: bool,
) -> Result<Value> {
    let study = json_rows(conn, "SELECT payload_json FROM study_sets WHERE id=?", id)?
        .pop()
        .ok_or_else(|| anyhow!("学习集不存在"))?;
    let mut bundle = json!({"formatVersion":1,"appVersion":APP_VERSION,"studySet":study,"documents":[],"documentPages":[]});
    for (key, table) in ROWS {
        bundle[*key]=json!(json_rows(conn,&format!("SELECT payload_json FROM {table} WHERE study_set_id=? AND payload_json IS NOT NULL ORDER BY id"),id)?);
    }
    let pages=json_rows(conn,"SELECT json_object('sourceDocumentID',source_doc,'sourcePageIndex',source_page,'destinationDocumentID',destination_doc,'destinationPageIndex',destination_page,'occurrenceID',occurrence_id,'studySetID',study_set_id,'filters',json(filters_json)) FROM virtual_excerpt_pages WHERE study_set_id=? ORDER BY occurrence_id",id)?;
    let members=json_rows(conn,"SELECT json_object('excerptID',excerpt_id,'groupID',group_id,'studySetID',study_set_id,'documentID',document_id,'pageIndex',page_index,'isOrigin',json(CASE WHEN is_origin THEN 'true' ELSE 'false' END),'linkedNodeID',nullif(linked_node_id,'')) FROM virtual_excerpt_members WHERE study_set_id=? ORDER BY excerpt_id",id)?;
    bundle["virtualExcerptSync"] = json!({"pages":pages,"members":members});
    let raw: Option<String> = conn
        .query_row(
            "SELECT payload_json FROM study_mind_maps WHERE study_set_id=?",
            [id],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(raw) = raw {
        bundle["workbook"] = serde_json::from_str(&raw)?;
    }
    let mut ids = BTreeSet::new();
    ids_in(&bundle, &mut ids);
    if include_history {
        let mut historical=conn.prepare("SELECT DISTINCT o.bytes FROM notebook_versions v JOIN notebook_version_refs r ON r.version_id=v.id JOIN notebook_version_objects o ON o.hash=r.hash WHERE v.owner_id=? AND v.owner_kind='study' AND r.role='record' AND r.name LIKE 'document-ref/%'")?;
        for item in historical.query_map([id], |r| r.get::<_, Vec<u8>>(0))? {
            let reference: Value = serde_json::from_slice(&item?)?;
            ids.insert(string(&reference, "id")?.into());
        }
    }
    let mut pending: Vec<_> = ids.iter().cloned().collect();
    let mut docs = BTreeMap::new();
    let mut text = Vec::new();
    while let Some(d) = pending.pop() {
        let document = json_rows(conn, "SELECT payload_json FROM documents WHERE id=?", &d)?
            .pop()
            .ok_or_else(|| anyhow!("学习包需要缺失的文档 {d}"))?;
        let mut deps = BTreeSet::new();
        ids_in(&document, &mut deps);
        for dep in deps {
            if ids.insert(dep.clone()) {
                pending.push(dep);
            }
        }
        if include_documents {
            text.extend(json_rows(conn,"SELECT json_object('documentID',document_id,'pageIndex',page_index,'rawText',raw_text,'ocrText',ocr_text) FROM document_pages WHERE document_id=? ORDER BY page_index",&d)?);
        }
        docs.insert(d, document);
    }
    bundle["documents"] = json!(docs.into_values().collect::<Vec<_>>());
    bundle["documentPages"] = json!(text);
    let mut native = Vec::new();
    for (key, table) in [
        ("excerpts", "excerpts"),
        ("annotations", "page_annotations"),
        ("nodes", "mindmap_nodes"),
        ("flashcards", "flashcards"),
    ] {
        native.extend(json_rows(conn,&format!("SELECT json_object('collection','{key}','rowID',r.id) FROM {table} r JOIN native_geometry g ON g.row_id=r.id AND g.table_name='{table}' WHERE r.study_set_id=? ORDER BY r.id"),id)?);
    }
    if !native.is_empty() {
        bundle["nativeGeometryPending"] = json!(native);
    }
    Ok(bundle)
}
