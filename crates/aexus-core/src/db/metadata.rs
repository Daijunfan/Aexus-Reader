use super::*;
use serde_json::{json, Value};
use std::collections::BTreeSet;

/// Native shelf counts use excerpts first, otherwise all persisted nodes minus the study root.
pub(super) fn document_card_counts(conn: &Connection) -> Result<HashMap<String, usize>> {
    let mut query = conn.prepare_cached("WITH live AS (
        SELECT id, coalesce(json_extract(payload_json,'$.activeDocumentID'),
            json_extract(payload_json,'$.documentIDs[0]')) AS document_id
        FROM study_sets WHERE is_trashed=0
    ), captures AS (
        SELECT e.study_set_id, json_extract(e.payload_json,'$.documentID') AS document_id, count(*) AS total
        FROM excerpts e JOIN live s ON s.id=e.study_set_id
        GROUP BY e.study_set_id, json_extract(e.payload_json,'$.documentID')
    ), counts AS (
        SELECT document_id, total FROM captures
        UNION ALL
        SELECT s.document_id, count(*)-1 FROM live s JOIN mindmap_nodes n ON n.study_set_id=s.id
        WHERE s.document_id IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM captures e WHERE e.study_set_id=s.id)
        GROUP BY s.id, s.document_id HAVING count(*)>1
    )
    SELECT document_id, sum(total) FROM counts GROUP BY document_id")?;
    let rows = query.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
    Ok(rows.collect::<rusqlite::Result<HashMap<_,_>>>()?)
}

fn document(conn: &Connection, id: &str) -> Result<AexusDocument> {
    single_payload(conn, "SELECT payload_json FROM documents WHERE id=?1", id)?.context("document not found")
}

pub(super) use super::page_titles::retitle_pages;

fn patch_tags(existing: &[String], replace: Option<&[String]>, remove: &[String], add: &[String]) -> Vec<String> {
    fn token(raw: &str) -> &str { raw.strip_prefix('#').unwrap_or(raw).trim() }
    let mut tags = Vec::new();
    if let Some(values) = replace {
        for value in values.iter().map(|s| token(s)).filter(|s| !s.is_empty()) {
            if !tags.iter().any(|tag| tag == value) { tags.push(value.to_owned()); }
        }
    } else { tags.extend_from_slice(existing); }
    let removed: BTreeSet<_> = remove.iter().map(|s| token(s)).collect();
    tags.retain(|t| !removed.contains(t.as_str()));
    for value in add.iter().map(|s| token(s)).filter(|s| !s.is_empty()) {
        if !tags.iter().any(|tag| tag == value) { tags.push(value.to_owned()); }
    }
    tags
}

use super::categories::register as register_categories;

impl AexusDatabase {
    pub fn rename_document(&self, id: &str, title: &str) -> Result<(String, AexusDocument)> {
        let title = title.trim();
        anyhow::ensure!(!title.is_empty(), "empty document title");
        self.with_transaction(|conn| {
            let mut doc = document(conn,id)?;
            let previous = doc.title.clone();
            if previous != title {
                doc.title = title.to_owned();
                doc.updated_at = now_millis();
                write_document(conn,&doc)?;
            }
            Ok((previous,doc))
        })
    }

    pub fn rename_study(&self, id: &str, title: &str) -> Result<(String, StudySet)> {
        let title = title.trim();
        anyhow::ensure!(!title.is_empty(), "empty study title");
        self.with_transaction(|conn| {
            let mut study = read_study(conn,id)?.context("study set not found")?;
            let previous = study.title.clone();
            if previous == title { return Ok((previous,study)); }
            let clock = now_millis();
            let first_root: Option<String> = conn.query_row("SELECT id FROM mindmap_nodes WHERE study_set_id=?
                AND parent_id IS NULL AND json_extract(payload_json,'$.title')=? ORDER BY sort_order,rowid LIMIT 1",
                params![id,previous], |row|row.get(0)).optional()?;
            if let Some((revision,mut book)) = read_workbook(conn,id)? {
                let mut changed = false;
                if let Some(sheet) = book.sheets.first_mut() {
                    if sheet.title == previous { sheet.title = title.to_owned(); changed = true; }
                    if sheet.root.title == previous {
                        sheet.root.title = title.to_owned();
                        if let Some(details) = sheet.root.extras.get_mut("aexus.margin.nodeDetails").filter(|v|v.is_object()) {
                            details["title"] = json!(title);
                            details["updatedAt"] = json!(clock);
                        }
                        changed = true;
                    }
                }
                if let Some(legacy) = &first_root {
                    for sheet in &mut book.sheets {
                        let mut nodes = vec![&mut sheet.root];
                        nodes.extend(&mut sheet.floating);
                        while let Some(node) = nodes.pop() {
                            if node.title == previous && (node.id.eq_ignore_ascii_case(legacy) ||
                              node.extras.get("aexus.margin.legacyNodeID").and_then(Value::as_str)==Some(legacy.as_str())) {
                                node.title = title.to_owned();
                                if let Some(details) = node.extras.get_mut("aexus.margin.nodeDetails").filter(|v|v.is_object()) {
                                    details["title"] = json!(title);
                                    details["updatedAt"] = json!(clock);
                                }
                                changed = true;
                            }
                            nodes.extend(&mut node.children);
                        }
                    }
                }
                if changed { write_workbook(conn,id,&book,Some(revision))?; }
            }
            if let Some(root) = first_root {
                conn.execute("UPDATE mindmap_nodes SET updated_at=?1,payload_json=json_set(payload_json,'$.title',?2,'$.updatedAt',?1) WHERE id=?3 AND study_set_id=?4",
                    params![clock,title,root,id])?;
            }
            study.title = title.to_owned();
            study.updated_at = clock;
            write_study(conn,&study)?;
            Ok((previous,study))
        })
    }

    pub fn patch_document_tags(&self, id: &str, replace: Option<&[String]>, remove: &[String], add: &[String]) -> Result<AexusDocument> {
        self.with_transaction(|conn| {
            let mut doc = document(conn,id)?;
            let tags = patch_tags(&doc.tags,replace,remove,add);
            if tags != doc.tags {
                register_categories(conn,&tags)?;
                doc.tags = tags;
                doc.updated_at = now_millis();
                write_document(conn,&doc)?;
            }
            Ok(doc)
        })
    }

    pub fn patch_study_tags(&self, id: &str, replace: Option<&[String]>, remove: &[String], add: &[String]) -> Result<StudySet> {
        self.with_transaction(|conn| {
            let mut study = read_study(conn,id)?.context("study set not found")?;
            let tags = patch_tags(&study.tags,replace,remove,add);
            if tags != study.tags {
                register_categories(conn,&tags)?;
                study.tags = tags;
                study.updated_at = now_millis();
                write_study(conn,&study)?;
            }
            Ok(study)
        })
    }
}
