use super::super::history::{capture_history, HistorySnapshot};
use super::super::manifest::string;
use super::super::snapshot::{ids_in, json_rows};
use super::setting;
use anyhow::{Context, Result};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

pub(super) fn snapshot(
    c: &Connection,
    id: &str,
    with_history: bool,
) -> Result<(Value, HistorySnapshot)> {
    let doc = json_rows(
        c,
        "SELECT payload_json FROM documents WHERE id=? AND is_trashed=0",
        id,
    )?
    .pop()
    .context("文档不存在")?;
    let mut notes = BTreeMap::new();
    for p in doc["bookmarks"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_i64)
    {
        if let Some(value) = setting(c, &format!("bookmark_note.{id}.{p}"))? {
            notes.insert(p.to_string(), value);
        }
    }
    let toc = |prefix: &str| -> Result<Option<Value>> {
        Ok(setting(c, &format!("{prefix}{id}"))?
            .map(|s| serde_json::from_str(&s))
            .transpose()?)
    };
    let mut bundle = json!({"note":{"bookmarks":doc.get("bookmarks").cloned().unwrap_or_else(||json!([])),"bookmarkNotes":notes,"customTOC":toc("custom_toc.")?,"virtualTOC":toc("virtual_toc.v1.")?,"layers":doc["inkLayers"],"folds":doc["pdfReadingFolds"]}});
    let mut native = Vec::new();
    for (k, t) in [
        ("excerpts", "excerpts"),
        ("annotations", "page_annotations"),
        ("pdfExtendedNotes", "pdf_extended_notes"),
    ] {
        bundle[k]=json!(json_rows(c,&format!("SELECT payload_json FROM {t} WHERE study_set_id='' AND document_id=? AND payload_json IS NOT NULL ORDER BY id"),id)?);
        native.extend(json_rows(c,&format!("SELECT json_object('collection','{k}','rowID',r.id) FROM {t} r JOIN native_geometry g ON g.table_name='{t}' AND g.row_id=r.id WHERE r.study_set_id='' AND r.document_id=?"),id)?);
    }
    bundle["nativeGeometryPending"] = json!(native);
    let mut pages=json_rows(c,"SELECT json_object('source',source_doc,'sourcePage',source_page,'destination',destination_doc,'destinationPage',destination_page,'occurrence',occurrence_id,'scope',study_set_id,'filters',json(filters_json)) FROM virtual_excerpt_pages WHERE study_set_id='' AND destination_doc=? ORDER BY occurrence_id",id)?;
    for p in &mut pages {
        if let Some(fs) = p["filters"].as_array_mut() {
            for filter in fs {
                if let Some(value) = filter.as_object_mut().and_then(|v| v.remove("excerptIDs")) {
                    filter["ids"] = value;
                }
            }
        }
    }
    let members=json_rows(c,"SELECT json_object('excerptID',excerpt_id,'groupID',group_id,'studySetID',study_set_id,'documentID',document_id,'pageIndex',page_index,'isOrigin',json(CASE is_origin WHEN 1 THEN 'true' ELSE 'false' END),'linkedNodeID',nullif(linked_node_id,'')) FROM virtual_excerpt_members WHERE study_set_id='' AND document_id=? ORDER BY excerpt_id",id)?;
    let mut deps = BTreeSet::from([id.to_owned()]);
    ids_in(&bundle, &mut deps);
    for p in &pages {
        deps.insert(string(p, "source")?.into());
        deps.insert(string(p, "destination")?.into());
    }
    bundle["virtual-links"] = json!({"pages":pages,"members":members});
    let hist = if with_history {
        capture_history(c, id, "document")?
    } else {
        HistorySnapshot::default()
    };
    deps.extend(hist.referenced_document_ids().iter().cloned());
    let mut docs = BTreeMap::new();
    let mut pending = Vec::from_iter(deps);
    while let Some(d) = pending.pop() {
        if docs.contains_key(&d) {
            continue;
        }
        let row = json_rows(c, "SELECT payload_json FROM documents WHERE id=?", &d)?
            .pop()
            .with_context(|| format!("缺少引用文档 {d}"))?;
        let mut more = BTreeSet::new();
        if let Some(layout) = row.get("virtualPDF") {
            ids_in(layout, &mut more);
        }
        pending.extend(more);
        docs.insert(d, row);
    }
    bundle["documents"] = json!(docs.into_values().collect::<Vec<_>>());
    Ok((bundle, hist))
}
