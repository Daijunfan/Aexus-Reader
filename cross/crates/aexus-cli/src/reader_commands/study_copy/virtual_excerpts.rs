//! Reconcile virtual excerpt groups and page occurrences within the copy transaction.
use super::{array, remap::Rewrite, IdMap};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::HashSet;

pub(super) fn copy_virtual(c: &Connection, r: &mut Rewrite<'_>) -> Result<()> {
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
