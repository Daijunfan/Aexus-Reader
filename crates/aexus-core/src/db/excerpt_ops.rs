use super::*;
use aexus_mind::Topic;
use serde_json::Value;

fn remove_sources(topic: &mut Topic, doomed: &std::collections::HashSet<String>) -> bool {
    let primary = topic.excerpt_id().is_some_and(|cur| doomed.contains(cur));
    let mut changed = primary;
    if primary {
        topic.extras.remove("aexusExcerptID");
        topic.extras.remove("excerptID");
    }
    for key in ["aexus.margin.excerptIDs", "aexusMergedExcerptIDs", "aexusSources"] {
        if let Some(items) = topic.extras.get_mut(key).and_then(Value::as_array_mut) {
            let old_len = items.len();
            items.retain(|v| {
                v.as_str().is_none_or(|s| !doomed.contains(s))
                    && v.get("excerptID").and_then(Value::as_str).is_none_or(|s| !doomed.contains(s))
            });
            changed |= items.len() != old_len;
        }
    }
    if primary {
        let replacement = topic.extras.get("aexus.margin.excerptIDs").and_then(Value::as_array)
            .and_then(|v| v.iter().filter_map(Value::as_str).find(|s| !doomed.contains(*s))).map(str::to_owned)
            .or_else(|| topic.extras.get("aexusMergedExcerptIDs").and_then(Value::as_array)
                .and_then(|v| v.iter().filter_map(Value::as_str).find(|s| !doomed.contains(*s))).map(str::to_owned))
            .or_else(|| topic.extras.get("aexusSources").and_then(Value::as_array)
                .and_then(|v| v.iter().filter_map(|s| s.get("excerptID").and_then(Value::as_str)).find(|s| !doomed.contains(*s))).map(str::to_owned));
        if let Some(replacement) = replacement {
            topic.set_source_metadata(Some(&replacement), None, None, None);
            for key in ["aexus.margin.excerptIDs", "aexusMergedExcerptIDs"] {
                if let Some(items) = topic.extras.get_mut(key).and_then(Value::as_array_mut) {
                    items.retain(|v| v.as_str() != Some(replacement.as_str()));
                }
            }
        }
    }
    changed
}

pub(super) fn virtual_excerpt_group_members(
    conn: &Connection,
    id: &str,
    study_scope: Option<&str>,
) -> Result<Vec<String>> {
    let mut ids = Vec::new();
    let mut seen = std::collections::HashSet::new();
    if let Some(study) = study_scope {
        let mut q = conn.prepare(
            "SELECT m.excerpt_id FROM virtual_excerpt_members m
             JOIN virtual_excerpt_members origin
               ON m.group_id = origin.group_id AND m.study_set_id = origin.study_set_id
             WHERE origin.excerpt_id = ?1 AND origin.study_set_id = ?2",
        )?;
        for r in q.query_map(params![id, study], |r| r.get::<_, String>(0))? {
            let eid = r?;
            if seen.insert(eid.clone()) {
                ids.push(eid);
            }
        }
    } else {
        let mut q = conn.prepare(
            "SELECT m.excerpt_id FROM virtual_excerpt_members m
             JOIN virtual_excerpt_members origin
               ON m.group_id = origin.group_id AND m.study_set_id = origin.study_set_id
             WHERE origin.excerpt_id = ?1",
        )?;
        for r in q.query_map([id], |r| r.get::<_, String>(0))? {
            let eid = r?;
            if seen.insert(eid.clone()) {
                ids.push(eid);
            }
        }
    }
    if seen.insert(id.to_owned()) {
        ids.push(id.to_owned());
    }
    Ok(ids)
}

pub(super) fn delete_single_excerpt_row(
    conn: &Connection,
    eid: &str,
    study_scope: Option<&str>,
) -> Result<()> {
    let removed_origin: Option<(String, String)> = if let Some(study) = study_scope {
        conn.query_row(
            "SELECT group_id, study_set_id FROM virtual_excerpt_members
             WHERE excerpt_id=?1 AND study_set_id=?2 AND is_origin=1",
            params![eid, study],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?
    } else {
        conn.query_row(
            "SELECT group_id, study_set_id FROM virtual_excerpt_members
             WHERE excerpt_id=?1 AND is_origin=1",
            [eid],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?
    };
    if let Some(study) = study_scope {
        conn.execute(
            "UPDATE pdf_extended_notes SET revision=revision+1,
                payload_json=json_set(payload_json,'$.sourceExcerptID',NULL,'$.revision',revision+1)
             WHERE study_set_id=?1 AND json_extract(payload_json,'$.sourceExcerptID')=?2",
            params![study, eid],
        )?;
        conn.execute(
            "UPDATE flashcards SET payload_json=json_set(payload_json,'$.sourceExcerptID',NULL)
             WHERE study_set_id=?1 AND json_extract(payload_json,'$.sourceExcerptID')=?2",
            params![study, eid],
        )?;
        conn.execute(
            "DELETE FROM virtual_excerpt_members WHERE excerpt_id=?1 AND study_set_id=?2",
            params![eid, study],
        )?;
        conn.execute(
            "DELETE FROM excerpts WHERE id=?1 AND study_set_id=?2",
            params![eid, study],
        )?;
    } else {
        conn.execute(
            "UPDATE pdf_extended_notes SET revision=revision+1,
                payload_json=json_set(payload_json,'$.sourceExcerptID',NULL,'$.revision',revision+1)
             WHERE json_extract(payload_json,'$.sourceExcerptID')=?1",
            [eid],
        )?;
        conn.execute(
            "UPDATE flashcards SET payload_json=json_set(payload_json,'$.sourceExcerptID',NULL)
             WHERE json_extract(payload_json,'$.sourceExcerptID')=?1",
            [eid],
        )?;
        conn.execute("DELETE FROM virtual_excerpt_members WHERE excerpt_id=?1", [eid])?;
        conn.execute("DELETE FROM excerpts WHERE id=?1", [eid])?;
    }
    if let Some((group_id, group_study)) = removed_origin {
        let survivor: Option<(String, String)> = conn
            .query_row(
                "SELECT m.excerpt_id,
                        COALESCE(NULLIF(m.linked_node_id,''), COALESCE(json_extract(e.payload_json,'$.linkedNodeID'),''))
                 FROM virtual_excerpt_members m
                 LEFT JOIN excerpts e ON e.id=m.excerpt_id AND e.study_set_id=m.study_set_id
                 WHERE m.group_id=?1 AND m.study_set_id=?2
                 ORDER BY CASE WHEN COALESCE(NULLIF(m.linked_node_id,''), COALESCE(json_extract(e.payload_json,'$.linkedNodeID'),''))<>'' THEN 0 ELSE 1 END,
                          m.excerpt_id
                 LIMIT 1",
                params![group_id, group_study],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        if let Some((new_origin, link)) = survivor {
            conn.execute(
                "UPDATE virtual_excerpt_members SET is_origin=1, linked_node_id=?1
                 WHERE excerpt_id=?2 AND study_set_id=?3",
                params![link, new_origin, group_study],
            )?;
        }
    }
    conn.execute(
        "DELETE FROM native_geometry WHERE table_name='excerpts' AND row_id=?1",
        [eid],
    )?;
    rows::clear_excerpt(conn, eid)?;
    Ok(())
}

pub(super) fn delete_excerpt_rows(
    conn: &Connection,
    id: &str,
    study_scope: Option<&str>,
) -> Result<Vec<String>> {
    let ids = virtual_excerpt_group_members(conn, id, study_scope)?;
    for eid in &ids {
        delete_single_excerpt_row(conn, eid, study_scope)?;
    }
    Ok(ids)
}

pub(super) fn delete(conn: &Connection, id: &str) -> Result<()> {
    let ids = virtual_excerpt_group_members(conn, id, None)?;
    let doomed: std::collections::HashSet<String> = ids.iter().cloned().collect();
    let mut studies = std::collections::BTreeSet::new();
    for eid in &ids {
        let study: Option<String> = conn
            .query_row("SELECT study_set_id FROM excerpts WHERE id=?1", [eid], |r| r.get(0))
            .optional()?;
        if let Some(study) = study {
            studies.insert(study);
        }
    }
    for study in &studies {
        unlink_excerpt_group_in_study(conn, study, &doomed)?;
    }
    for eid in &ids {
        delete_single_excerpt_row(conn, eid, None)?;
    }
    Ok(())
}

fn unlink_excerpt_group_in_study(
    conn: &Connection,
    study_set_id: &str,
    doomed: &std::collections::HashSet<String>,
) -> Result<()> {
    if let Some((rev, mut wb)) = read_workbook(conn, study_set_id)? {
        let mut changed = false;
        for sheet in &mut wb.sheets {
            let mut nodes = Vec::new();
            {
                let mut stack = vec![&sheet.root];
                stack.extend(&sheet.floating);
                while let Some(topic) = stack.pop() {
                    nodes.push(topic.id.clone());
                    stack.extend(&topic.children);
                }
            }
            let root_id = sheet.root.id.clone();
            for tid in nodes {
                let Some(topic) = sheet.find_mut(&tid) else { continue; };
                let primary = topic.excerpt_id().is_some_and(|cur| doomed.contains(cur));
                if remove_sources(topic, doomed) {
                    changed = true;
                    if primary && tid != root_id && topic.children.is_empty() && topic.excerpt_id().is_none() {
                        sheet.remove_topic(&tid);
                    } else {
                        let mut promoted: Option<Excerpt> = None;
                        if primary {
                            if let Some(next_id) = topic
                                .excerpt_id()
                                .filter(|next| !doomed.contains(*next))
                                .map(str::to_owned)
                            {
                                let raw: Option<String> = conn.query_row("SELECT payload_json FROM excerpts WHERE id=?1 AND study_set_id=?2",
                                    params![next_id, study_set_id], |r| r.get(0)).optional()?;
                                if let Some(raw) = raw {
                                    let next: Excerpt = serde_json::from_str(&raw)?;
                                    topic.set_source_metadata(Some(&next.id),Some(&next.document_id),Some(next.page_index),Some(next.color_index));
                                    promoted = Some(next);
                                }
                            }
                        }
                        // Keep rich nodeDetails synchronized with mindmap_nodes so later
                        // card edits/deletions never hit RowConflict on stale source fields.
                        if let Some(details) = topic.extras.get_mut("aexus.margin.nodeDetails").and_then(Value::as_object_mut) {
                            let mut merged = details.get("mergedExcerptIDs")
                                .and_then(Value::as_array)
                                .cloned()
                                .unwrap_or_default();
                            merged.retain(|v| v.as_str().is_none_or(|s| !doomed.contains(s)));
                            if primary {
                                if let Some(next) = promoted.as_ref() {
                                    merged.retain(|v| v.as_str() != Some(next.id.as_str()));
                                    details.insert("excerptID".into(), Value::String(next.id.clone()));
                                    details.insert("documentID".into(), Value::String(next.document_id.clone()));
                                    details.insert("pageIndex".into(), Value::from(next.page_index));
                                    details.insert(
                                        "highlightRect".into(),
                                        next.rects.first().and_then(|r| serde_json::to_value(r).ok()).unwrap_or(Value::Null),
                                    );
                                } else {
                                    details.insert("excerptID".into(), Value::Null);
                                }
                            }
                            details.insert("mergedExcerptIDs".into(), Value::Array(merged));
                        }
                    }
                }
            }
        }
        if changed { write_workbook(conn, study_set_id, &wb, Some(rev))?; }
    }
    // Keep the legacy projection readable for native consumers after removing merged sources.
    let doomed_json = serde_json::to_string(&doomed.iter().collect::<Vec<_>>())?;
    let mut q = conn.prepare(
        "SELECT id,payload_json FROM mindmap_nodes WHERE study_set_id=?1 AND
         (json_extract(payload_json,'$.excerptID') IN (SELECT value FROM json_each(?2))
          OR EXISTS (SELECT 1 FROM json_each(payload_json,'$.mergedExcerptIDs')
                     WHERE value IN (SELECT value FROM json_each(?2))))",
    )?;
    let nodes = q.query_map(params![study_set_id, doomed_json], |r| Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
    drop(q);
    for (node_id,raw) in nodes {
        let mut node: Value = serde_json::from_str(&raw)?;
        let was_primary = node["excerptID"].as_str().is_some_and(|cur| doomed.contains(cur));
        let mut merged = node["mergedExcerptIDs"].as_array().cloned().unwrap_or_default();
        merged.retain(|v| v.as_str().is_none_or(|s| !doomed.contains(s)));
        if was_primary {
            node["excerptID"] = Value::Null;
            for i in 0..merged.len() {
                let Some(eid) = merged[i].as_str() else { continue; };
                let data: Option<String> = conn.query_row("SELECT payload_json FROM excerpts WHERE id=?1 AND study_set_id=?2",params![eid,study_set_id],|r|r.get(0)).optional()?;
                if let Some(data) = data {
                    let other: Value = serde_json::from_str(&data)?;
                    node["documentID"] = other["documentID"].clone();
                    node["pageIndex"] = other["pageIndex"].clone();
                    node["highlightRect"] = other["rects"].get(0).cloned().unwrap_or(Value::Null);
                    conn.execute("UPDATE excerpts SET payload_json=json_set(payload_json,'$.linkedNodeID',?1) WHERE id=?2",params![node_id,eid])?;
                    node["excerptID"] = merged.remove(i);
                    break;
                }
            }
        }
        node["mergedExcerptIDs"] = Value::Array(merged);
        conn.execute("UPDATE mindmap_nodes SET payload_json=?1 WHERE id=?2",params![node.to_string(),node_id])?;
    }
    Ok(())
}

fn resolve_group_linked_node_id(
    conn: &Connection,
    old: &Excerpt,
    group_ids: &[String],
) -> Result<Option<String>> {
    if let Some(tid) = old.linked_node_id.as_deref().filter(|s| !s.is_empty()) {
        return Ok(Some(tid.to_owned()));
    }
    let member_link: Option<String> = conn
        .query_row(
            "SELECT m.linked_node_id FROM virtual_excerpt_members m
             JOIN virtual_excerpt_members origin
               ON m.group_id = origin.group_id AND m.study_set_id = origin.study_set_id
             WHERE origin.excerpt_id = ?1 AND origin.study_set_id = ?2 AND m.linked_node_id <> ''
             ORDER BY m.is_origin DESC, m.excerpt_id LIMIT 1",
            params![old.id, old.study_set_id],
            |r| r.get(0),
        )
        .optional()?;
    if member_link.is_some() {
        return Ok(member_link);
    }
    for eid in group_ids {
        if eid == &old.id {
            continue;
        }
        let link: Option<String> = conn
            .query_row(
                "SELECT json_extract(payload_json,'$.linkedNodeID') FROM excerpts WHERE id=?1 AND study_set_id=?2",
                params![eid, old.study_set_id],
                |r| r.get::<_, Option<String>>(0),
            )
            .optional()?
            .flatten();
        if let Some(tid) = link.filter(|s| !s.is_empty()) {
            return Ok(Some(tid));
        }
    }
    Ok(None)
}

pub(super) fn edit(conn: &Connection, next: &Excerpt, expected: Option<&Excerpt>, stamp: Option<f64>) -> Result<Excerpt> {
    edit_with_book(conn, next, expected, stamp, None)
}

pub(super) fn edit_with_book(
    conn: &Connection,
    next: &Excerpt,
    expected: Option<&Excerpt>,
    stamp: Option<f64>,
    recorded_book: Option<&mut aexus_mind::Workbook>,
) -> Result<Excerpt> {
    let raw: String = conn.query_row("SELECT payload_json FROM excerpts WHERE id=?1", [&next.id], |r| r.get(0))?;
    let old: Excerpt = serde_json::from_str(&raw)?;
    anyhow::ensure!(expected.is_none_or(|prior| prior == &old) && stamp.is_none_or(|time| time == old.updated_at), "摘录已被其他操作修改，请刷新后重试");
    let mut next = next.clone();
    next.updated_at = now_millis().max(old.updated_at + 1.0);
    anyhow::ensure!(old.document_id == next.document_id && old.study_set_id == next.study_set_id, "摘录归属发生变化");
    anyhow::ensure!((0..16).contains(&next.color_index), "摘录颜色超出范围");
    let group_ids = virtual_excerpt_group_members(conn, &next.id, Some(&next.study_set_id))?;
    let linked_node_id = resolve_group_linked_node_id(conn, &old, &group_ids)?;
    if old.color_index != next.color_index {
        let group_json = serde_json::to_string(&group_ids)?;
        conn.execute(
            "UPDATE review_undo SET before_json=json_set(before_json,'$.colorIndex',?1),
                after_json=json_set(after_json,'$.colorIndex',?1)
             WHERE card_id IN (
                SELECT id FROM flashcards
                WHERE study_set_id=?2
                  AND (json_extract(payload_json,'$.sourceExcerptID') IN (SELECT value FROM json_each(?3))
                       OR (?4 IS NOT NULL AND json_extract(payload_json,'$.sourceNodeID')=?4))
             )",
            params![next.color_index, next.study_set_id, group_json, linked_node_id],
        )?;
        conn.execute(
            "UPDATE flashcards SET payload_json=json_set(payload_json,'$.colorIndex',?1)
             WHERE study_set_id=?2
               AND (json_extract(payload_json,'$.sourceExcerptID') IN (SELECT value FROM json_each(?3))
                    OR (?4 IS NOT NULL AND json_extract(payload_json,'$.sourceNodeID')=?4))",
            params![next.color_index, next.study_set_id, group_json, linked_node_id],
        )?;
    }
    if let Some(tid) = linked_node_id.as_deref() {
        let mut standalone = if recorded_book.is_none() {
            read_workbook(conn, &next.study_set_id)?
        } else {
            None
        };
        let target = if let Some(wb) = recorded_book {
            wb.sheets.iter_mut().find_map(|sheet| sheet.find_mut(tid))
        } else if let Some((_, wb)) = standalone.as_mut() {
            wb.sheets.iter_mut().find_map(|sheet| sheet.find_mut(tid))
        } else {
            None
        };
        if let Some(topic) = target {
            let mut changed = false;
            if old.color_index != next.color_index {
                let colors = crate::tokens::highlight_palette();
                let palette = &colors[next.color_index as usize];
                topic.style.fill = Some(palette.card_header.into());
                topic.style.border = Some(palette.branch_wire.into());
                topic.set_source_metadata(None,None,None,Some(next.color_index));
                if let Some(details) = topic.extras.get_mut("aexus.margin.nodeDetails").and_then(Value::as_object_mut) {
                    details.insert("colorIndex".into(), serde_json::json!(next.color_index));
                }
                changed = true;
            }
            if old.text != next.text || old.cloze_spans != next.cloze_spans {
                let former = old.effective_cloze_markup();
                let updated = next.effective_cloze_markup();
                let mut body_synced = false;
                if let Some(details) = topic.extras.get_mut("aexus.margin.nodeDetails").and_then(Value::as_object_mut) {
                    let existing_body = details.get("bodyText").and_then(Value::as_str).map(str::to_owned);
                    if let Some(old_body) = existing_body.filter(|b| b == &old.text || b == &former) {
                        let comments = details.get("comments").and_then(Value::as_array)
                            .map(|items| {
                                items.iter()
                                    .filter_map(|c| Some((c.get("content")?.as_str()?.to_owned(), c.get("kind").and_then(Value::as_str) == Some("latex"))))
                                    .collect::<Vec<_>>()
                            })
                            .unwrap_or_default();
                        let expected_notes = crate::db::node_notes(
                            &old_body,
                            comments.iter().map(|(c, l)| (c.as_str(), *l)),
                        );
                        details.insert("bodyText".into(), Value::String(updated.clone()));
                        if topic.notes == old.text || topic.notes == former || topic.notes == expected_notes {
                            topic.notes = crate::db::node_notes(
                                &updated,
                                comments.iter().map(|(c, l)| (c.as_str(), *l)),
                            );
                        }
                        changed = true;
                        body_synced = true;
                    }
                }
                // Handwritten topic notes must survive edits to an attached excerpt.
                if !body_synced && (topic.notes == old.text || topic.notes == former) {
                    topic.notes = updated;
                    changed = true;
                }
            }
            if changed {
                if let Some((rev, wb)) = standalone {
                    write_workbook(conn, &next.study_set_id, &wb, Some(rev))?;
                }
            }
        }
    }
    write_excerpt(conn,&next)?;
    Ok(next)
}

pub(super) fn batch_update_color(
    conn: &Connection,
    excerpt_ids: &[String],
    color_index: i32,
) -> Result<usize> {
    anyhow::ensure!((0..16).contains(&color_index), "摘录颜色超出范围");
    let mut seen = std::collections::HashSet::new();
    let mut updated = 0usize;
    for id in excerpt_ids {
        let trimmed = id.trim();
        if trimmed.is_empty() || !seen.insert(trimmed.to_owned()) {
            continue;
        }
        let raw: Option<String> = conn
            .query_row("SELECT payload_json FROM excerpts WHERE id=?1", [trimmed], |r| r.get(0))
            .optional()?;
        let Some(raw) = raw else { continue; };
        let old: Excerpt = serde_json::from_str(&raw)?;
        if old.color_index == color_index {
            continue;
        }
        let mut next = old.clone();
        next.color_index = color_index;
        edit(conn, &next, Some(&old), None)?;
        updated += 1;
    }
    Ok(updated)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::{AexusDocument, DocumentFormat, PdfExtendedNote, StudySet};
    use aexus_mind::{Sheet, Workbook};
    use aexus_review::Flashcard;
    use serde_json::json;

    #[test]
    fn sync_excerpt_links_cleans_virtual_members_and_restores_via_graph_history() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let doc1 = AexusDocument::new("Doc1", "d1.pdf", DocumentFormat::Pdf, 2, 0);
        let doc2 = AexusDocument::new("Doc2", "d2.pdf", DocumentFormat::Pdf, 2, 0);
        db.upsert_document(&doc1)?;
        db.upsert_document(&doc2)?;
        let study = StudySet::new("Study", vec![doc1.id.clone(), doc2.id.clone()]);
        let other_study = StudySet::new("Other", vec![doc1.id.clone()]);
        let seed = Workbook::single_sheet(Sheet::new("Main", Topic::new("Root")));
        db.create_study_with_workbook(&study, &seed)?;
        db.create_study_with_workbook(&other_study, &seed)?;

        db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO virtual_excerpt_pages VALUES (?1,?2,0,?3,0,'occ','[]')",
                params![study.id, doc1.id, doc2.id],
            )?;
            Ok(())
        })?;
        let scope = db.open_study_history(&study.id)?;
        let (_, rev) = db.get_study_workbook(&study.id)?.context("missing study workbook")
            .map(|(r, wb)| (wb, r))?;
        let captured = db.capture_excerpt_recorded(
            &scope,
            rev,
            "capture",
            Excerpt::new(&study.id, &doc1.id, 0, "virtual quote", 1),
            crate::excerpt::ExcerptPlacement::default(),
        )?;
        let commit1 = captured.commit.context("missing capture commit")?;
        let origin_id = captured.excerpt.id.clone();

        let all_excerpts = db.list_excerpts(Some(&study.id), None)?;
        assert_eq!(all_excerpts.len(), 2);
        let mirror_id = all_excerpts.iter().find(|e| e.id != origin_id).context("missing mirror")?.id.clone();

        let mut card = Flashcard::new(&study.id, "Deck", "Front", "Q", "A");
        card.source_excerpt_id = Some(origin_id.clone());
        db.upsert_flashcard(&card)?;

        let note = PdfExtendedNote {
            document_id: doc1.id.clone(),
            study_set_id: study.id.clone(),
            page_index: 0,
            source_excerpt_id: Some(origin_id.clone()),
            revision: 1,
            ..Default::default()
        };
        db.upsert_extended_note(&note)?;

        let other_note = PdfExtendedNote {
            document_id: doc1.id.clone(),
            study_set_id: other_study.id.clone(),
            page_index: 0,
            source_excerpt_id: Some(origin_id.clone()),
            ..Default::default()
        };
        db.upsert_extended_note(&other_note)?;

        db.with_conn(|conn| {
            for eid in [&origin_id, &mirror_id] {
                conn.execute(
                    "INSERT INTO native_geometry(table_name,row_id) VALUES ('excerpts',?1)",
                    [eid],
                )?;
            }
            Ok(())
        })?;

        let mut deleted_wb = commit1.workbook.clone();
        let linked_tid = captured.linked_topic_id.context("missing linked topic")?;
        deleted_wb.sheets[0].remove_topic(&linked_tid);
        let saved = db.save_study_workbook_recorded(
            &scope,
            &StudyHistoryEdit::Workbook {
                source: Box::new(commit1.workbook.clone()),
                workbook: Box::new(deleted_wb),
                history_group_id: "delete-node".into(),
            },
            commit1.revision,
            None,
        )?;

        assert!(db.list_excerpts(Some(&study.id), None)?.is_empty());
        db.with_conn(|conn| {
            let member_count: i64 = conn.query_row(
                "SELECT COUNT(*) FROM virtual_excerpt_members WHERE study_set_id=?1",
                [&study.id],
                |r| r.get(0),
            )?;
            assert_eq!(member_count, 0);
            let geom_count: i64 = conn.query_row(
                "SELECT COUNT(*) FROM native_geometry WHERE table_name='excerpts' AND row_id IN (?1,?2)",
                params![origin_id, mirror_id],
                |r| r.get(0),
            )?;
            assert_eq!(geom_count, 0);
            let fts_count: i64 = conn.query_row(
                "SELECT COUNT(*) FROM aexus_fts WHERE entity_kind='excerpt' AND entity_id IN (?1,?2)",
                params![origin_id, mirror_id],
                |r| r.get(0),
            )?;
            assert_eq!(fts_count, 0);
            let (note_rev, payload_rev, note_src): (i32, i32, Option<String>) = conn.query_row(
                "SELECT revision, json_extract(payload_json,'$.revision'), json_extract(payload_json,'$.sourceExcerptID')
                 FROM pdf_extended_notes WHERE id=?1",
                [&note.id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )?;
            assert_eq!((note_rev, payload_rev), (2, 2));
            assert_eq!(note_src, None);
            let other_src: Option<String> = conn.query_row(
                "SELECT json_extract(payload_json,'$.sourceExcerptID') FROM pdf_extended_notes WHERE id=?1",
                [&other_note.id],
                |r| r.get(0),
            )?;
            assert_eq!(other_src.as_deref(), Some(origin_id.as_str()));
            Ok(())
        })?;
        assert_eq!(db.get_flashcard(&card.id)?.context("missing card")?.source_excerpt_id, None);

        let token = saved.history.context("missing history token")?.token;
        let undo = db.restore_study_history(&scope, &token, HistoryDirection::Undo, saved.revision)?;
        assert_eq!(db.list_excerpts(Some(&study.id), None)?.len(), 2);
        db.with_conn(|conn| {
            let member_count: i64 = conn.query_row(
                "SELECT COUNT(*) FROM virtual_excerpt_members WHERE study_set_id=?1",
                [&study.id],
                |r| r.get(0),
            )?;
            assert_eq!(member_count, 2);
            let geom_count: i64 = conn.query_row(
                "SELECT COUNT(*) FROM native_geometry WHERE table_name='excerpts' AND row_id IN (?1,?2)",
                params![origin_id, mirror_id],
                |r| r.get(0),
            )?;
            assert_eq!(geom_count, 2);
            let (note_rev, payload_rev, note_src): (i32, i32, Option<String>) = conn.query_row(
                "SELECT revision, json_extract(payload_json,'$.revision'), json_extract(payload_json,'$.sourceExcerptID')
                 FROM pdf_extended_notes WHERE id=?1",
                [&note.id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )?;
            assert_eq!((note_rev, payload_rev), (3, 3));
            assert_eq!(note_src.as_deref(), Some(origin_id.as_str()));
            Ok(())
        })?;
        let stale_err = db.save_extended_note_checked(note.clone()).unwrap_err();
        assert!(stale_err.to_string().contains("revision conflict"));
        assert_eq!(
            db.get_flashcard(&card.id)?.context("missing card")?.source_excerpt_id.as_deref(),
            Some(origin_id.as_str())
        );

        let redo_token = undo.history.context("missing undo history token")?.token;
        db.restore_study_history(&scope, &redo_token, HistoryDirection::Redo, undo.revision)?;
        assert!(db.list_excerpts(Some(&study.id), None)?.is_empty());
        db.with_conn(|conn| {
            let geom_count: i64 = conn.query_row(
                "SELECT COUNT(*) FROM native_geometry WHERE table_name='excerpts' AND row_id IN (?1,?2)",
                params![origin_id, mirror_id],
                |r| r.get(0),
            )?;
            assert_eq!(geom_count, 0);
            let (note_rev, payload_rev, note_src): (i32, i32, Option<String>) = conn.query_row(
                "SELECT revision, json_extract(payload_json,'$.revision'), json_extract(payload_json,'$.sourceExcerptID')
                 FROM pdf_extended_notes WHERE id=?1",
                [&note.id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )?;
            assert_eq!((note_rev, payload_rev), (4, 4));
            assert_eq!(note_src, None);
            Ok(())
        })?;
        Ok(())
    }

    #[test]
    fn sync_excerpt_links_keeps_virtual_sibling_referenced_by_surviving_topic() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("Study", vec!["doc1".into(), "doc2".into()]);
        let mut ex_a = Excerpt::new(&study.id, "doc1", 0, "A", 1);
        let mut ex_b = Excerpt::new(&study.id, "doc2", 0, "B", 1);
        let mut topic_a = Topic::new("Topic A");
        topic_a.set_source_metadata(Some(&ex_a.id), Some("doc1"), Some(0), Some(1));
        ex_a.linked_node_id = Some(topic_a.id.clone());
        let mut topic_b = Topic::new("Topic B");
        topic_b.set_source_metadata(Some(&ex_b.id), Some("doc2"), Some(0), Some(1));
        ex_b.linked_node_id = Some(topic_b.id.clone());
        let topic_b_id = topic_b.id.clone();

        let mut root = Topic::new("Root");
        let topic_a_id = topic_a.id.clone();
        root.children.push(topic_a);
        root.children.push(topic_b);
        let wb = Workbook::single_sheet(Sheet::new("Main", root));
        db.create_study_with_workbook(&study, &wb)?;
        db.upsert_excerpt(&ex_a)?;
        db.upsert_excerpt(&ex_b)?;
        db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp',?2,'doc1',0,1,?3)",
                params![ex_a.id, study.id, topic_a_id],
            )?;
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp',?2,'doc2',0,0,'')",
                params![ex_b.id, study.id],
            )?;
            Ok(())
        })?;

        let (rev, mut next_wb) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        next_wb.sheets[0].remove_topic(&topic_a_id);
        db.save_study_workbook(&study.id, &next_wb, Some(rev))?;

        assert!(db.get_excerpt(&ex_a.id)?.is_none());
        let surviving_b = db.get_excerpt(&ex_b.id)?.context("missing ex_b")?;
        assert_eq!(surviving_b.linked_node_id.as_deref(), Some(topic_b_id.as_str()));
        db.with_conn(|conn| {
            let (origin_count, promoted_origin, promoted_link): (i64, i64, String) = conn.query_row(
                "SELECT (SELECT COUNT(*) FROM virtual_excerpt_members WHERE group_id='grp' AND is_origin=1),
                        is_origin, linked_node_id
                 FROM virtual_excerpt_members WHERE excerpt_id=?1",
                [&ex_b.id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )?;
            assert_eq!(origin_count, 1);
            assert_eq!(promoted_origin, 1);
            assert_eq!(promoted_link, topic_b_id);
            Ok(())
        })?;

        // Editing the promoted survivor must keep its linkedNodeID intact via sync_virtual_excerpt_in.
        let mut edited_b = surviving_b.clone();
        edited_b.text = "B edited".into();
        let saved_b = db.save_excerpt_changes(&edited_b, Some(&surviving_b))?;
        assert_eq!(saved_b.linked_node_id.as_deref(), Some(topic_b_id.as_str()));
        assert_eq!(
            db.get_excerpt(&ex_b.id)?.context("missing ex_b")?.linked_node_id.as_deref(),
            Some(topic_b_id.as_str())
        );

        // Merging the promoted survivor into another topic must succeed because a valid origin exists.
        let (rev2, mut wb2) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        let merge_target = Topic::new("Target");
        let target_id = merge_target.id.clone();
        wb2.sheets[0].root.children.push(merge_target);
        let rev3 = db.save_study_workbook(&study.id, &wb2, Some(rev2))?;
        let merged = db.merge_excerpt_into_topic(&ex_b.id, saved_b.updated_at, &target_id, rev3)?;
        assert_eq!(merged.linked_node_id.as_deref(), Some(target_id.as_str()));
        Ok(())
    }

    #[test]
    fn edit_syncs_rich_card_color_border_body_comments_and_review_undo() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("Study", vec!["doc1".into()]);
        let mut topic = Topic::new("Card");
        let mut ex = Excerpt::new(&study.id, "doc1", 0, "old body", 1);
        ex.linked_node_id = Some(topic.id.clone());
        topic.set_source_metadata(Some(&ex.id), Some("doc1"), Some(0), Some(1));
        topic.notes = crate::db::node_notes("old body", [("keep me", false)]);
        topic.extras.insert(
            "aexus.margin.nodeDetails".into(),
            json!({
                "title": "Card",
                "bodyText": "old body",
                "colorIndex": 1,
                "comments": [{"content": "keep me", "kind": "text"}],
                "tags": [],
                "excerptID": ex.id,
            }),
        );
        let tid = topic.id.clone();
        let wb = Workbook::single_sheet(Sheet::new("Main", topic));
        db.create_study_with_workbook(&study, &wb)?;
        db.upsert_excerpt(&ex)?;

        let mut card = Flashcard::new(&study.id, "Deck", "Front", "Q", "A");
        card.source_node_id = Some(tid.clone());
        card.source_excerpt_id = Some(ex.id.clone());
        card.color_index = 1;
        db.upsert_flashcard(&card)?;
        db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO review_undo(log_id,card_id,before_json,after_json)
                 VALUES ('u1',?1,'{\"colorIndex\":1}','{\"colorIndex\":1}')",
                [&card.id],
            )?;
            Ok(())
        })?;

        let mut edited = ex.clone();
        edited.color_index = 3;
        edited.text = "new body".into();
        let saved_ex = db.save_excerpt_changes(&edited, Some(&ex))?;
        assert_eq!(saved_ex.color_index, 3);

        let palette = crate::tokens::highlight_palette();
        let (rev, wb_after) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        let updated_topic = wb_after.sheets[0].find(&tid).context("missing topic")?;
        assert_eq!(updated_topic.style.fill.as_deref(), Some(palette[3].card_header));
        assert_eq!(updated_topic.style.border.as_deref(), Some(palette[3].branch_wire));
        assert_eq!(updated_topic.extras["aexus.margin.nodeDetails"]["colorIndex"], 3);
        assert_eq!(updated_topic.extras["aexus.margin.nodeDetails"]["bodyText"], "new body");
        assert_eq!(updated_topic.notes, "new body\n\nkeep me");
        assert_eq!(db.get_flashcard(&card.id)?.context("missing card")?.color_index, 3);
        db.with_conn(|conn| {
            let (before, after): (i32, i32) = conn.query_row(
                "SELECT json_extract(before_json,'$.colorIndex'), json_extract(after_json,'$.colorIndex')
                 FROM review_undo WHERE log_id='u1'",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            assert_eq!((before, after), (3, 3));
            let (node_color, node_body): (i32, String) = conn.query_row(
                "SELECT json_extract(payload_json,'$.colorIndex'), json_extract(payload_json,'$.bodyText')
                 FROM mindmap_nodes WHERE id=?1",
                [&tid],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            assert_eq!(node_color, 3);
            assert_eq!(node_body, "new body");
            Ok(())
        })?;

        let mut recolor = wb_after.clone();
        let recolor_topic = recolor.sheets[0].find_mut(&tid).context("missing topic")?;
        recolor_topic.set_source_metadata(None, None, None, Some(1));
        if let Some(details) = recolor_topic.extras.get_mut("aexus.margin.nodeDetails").and_then(Value::as_object_mut) {
            details.insert("colorIndex".into(), json!(1));
        }
        recolor_topic.style.fill = Some(palette[1].card_header.into());
        db.save_study_workbook(&study.id, &recolor, Some(rev))?;

        assert_eq!(db.get_excerpt(&ex.id)?.context("missing excerpt")?.color_index, 1);
        assert_eq!(db.get_flashcard(&card.id)?.context("missing card")?.color_index, 1);
        Ok(())
    }

    #[test]
    fn delete_virtual_excerpt_unlinks_all_members_promotes_survivor_and_handles_doc_trash() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let doc1 = AexusDocument::new("Doc1", "d1.pdf", DocumentFormat::Pdf, 2, 0);
        let doc2 = AexusDocument::new("Doc2", "d2.pdf", DocumentFormat::Pdf, 2, 0);
        let doc3 = AexusDocument::new("Doc3", "d3.pdf", DocumentFormat::Pdf, 2, 0);
        for doc in [&doc1, &doc2, &doc3] {
            db.upsert_document(doc)?;
        }
        let study = StudySet::new("Study", vec![doc1.id.clone(), doc2.id.clone(), doc3.id.clone()]);
        let seed = Workbook::single_sheet(Sheet::new("Main", Topic::new("Root")));
        db.create_study_with_workbook(&study, &seed)?;

        // Case 1: 2-member virtual group; deleting mirror cleans origin's MindMap topic and bumps note revision once.
        let mut origin_1 = Excerpt::new(&study.id, &doc1.id, 0, "origin 1", 1);
        let mirror_1 = Excerpt::new(&study.id, &doc2.id, 0, "origin 1", 1);
        let mut topic_1 = Topic::new("Topic 1");
        topic_1.set_source_metadata(Some(&origin_1.id), Some(&doc1.id), Some(0), Some(1));
        origin_1.linked_node_id = Some(topic_1.id.clone());
        let tid_1 = topic_1.id.clone();

        let (rev, mut wb) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        wb.sheets[0].root.children.push(topic_1);
        db.save_study_workbook(&study.id, &wb, Some(rev))?;
        db.upsert_excerpt(&origin_1)?;
        db.upsert_excerpt(&mirror_1)?;
        db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp1',?2,?3,0,1,?4)",
                params![origin_1.id, study.id, doc1.id, tid_1],
            )?;
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp1',?2,?3,0,0,'')",
                params![mirror_1.id, study.id, doc2.id],
            )?;
            Ok(())
        })?;
        let note_1 = PdfExtendedNote {
            document_id: doc1.id.clone(),
            study_set_id: study.id.clone(),
            page_index: 0,
            source_excerpt_id: Some(origin_1.id.clone()),
            revision: 1,
            ..Default::default()
        };
        db.upsert_extended_note(&note_1)?;

        db.delete_excerpt(&mirror_1.id)?;
        let (_, wb_after_1) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        assert!(wb_after_1.sheets[0].find(&tid_1).is_none());
        assert!(db.get_excerpt(&origin_1.id)?.is_none());
        assert!(db.get_excerpt(&mirror_1.id)?.is_none());
        db.with_conn(|conn| {
            let member_count: i64 = conn.query_row(
                "SELECT COUNT(*) FROM virtual_excerpt_members WHERE group_id='grp1'",
                [],
                |r| r.get(0),
            )?;
            assert_eq!(member_count, 0);
            let (note_rev, note_src): (i64, Option<String>) = conn.query_row(
                "SELECT revision, json_extract(payload_json,'$.sourceExcerptID') FROM pdf_extended_notes WHERE id=?1",
                [&note_1.id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            assert_eq!(note_rev, 2);
            assert_eq!(note_src, None);
            Ok(())
        })?;

        // Case 2: 3-member virtual group merged with a surviving excerpt; deleting any doomed member promotes the survivor.
        let mut origin_2 = Excerpt::new(&study.id, &doc1.id, 0, "origin 2", 2);
        let mirror_2a = Excerpt::new(&study.id, &doc2.id, 0, "origin 2", 2);
        let mirror_2b = Excerpt::new(&study.id, &doc3.id, 0, "origin 2", 2);
        let survivor = Excerpt::new(&study.id, &doc3.id, 1, "survivor quote", 4);
        let mut topic_2 = Topic::new("Merged Topic");
        topic_2.set_source_metadata(Some(&origin_2.id), Some(&doc1.id), Some(0), Some(2));
        topic_2.extras.insert(
            "aexusMergedExcerptIDs".into(),
            json!([mirror_2a.id, survivor.id]),
        );
        topic_2.extras.insert(
            "aexus.margin.nodeDetails".into(),
            json!({
                "title": "Merged Topic",
                "bodyText": "origin 2",
                "colorIndex": 2,
                "comments": [],
                "tags": [],
                "excerptID": origin_2.id,
                "documentID": doc1.id,
                "pageIndex": 0,
                "mergedExcerptIDs": [mirror_2a.id, survivor.id]
            }),
        );
        origin_2.linked_node_id = Some(topic_2.id.clone());
        let tid_2 = topic_2.id.clone();

        let (rev, mut wb) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        wb.sheets[0].root.children.push(topic_2);
        db.save_study_workbook(&study.id, &wb, Some(rev))?;
        for ex in [&origin_2, &mirror_2a, &mirror_2b, &survivor] {
            db.upsert_excerpt(ex)?;
        }
        db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp2',?2,?3,0,1,?4)",
                params![origin_2.id, study.id, doc1.id, tid_2],
            )?;
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp2',?2,?3,0,0,'')",
                params![mirror_2a.id, study.id, doc2.id],
            )?;
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp2',?2,?3,0,0,'')",
                params![mirror_2b.id, study.id, doc3.id],
            )?;
            Ok(())
        })?;

        let (rev_before_delete_2, _) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        db.delete_excerpt(&mirror_2b.id)?;
        let (rev_after_delete_2, wb_after_2) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        assert_eq!(rev_after_delete_2, rev_before_delete_2 + 1);
        let promoted_topic = wb_after_2.sheets[0].find(&tid_2).context("topic must survive with survivor excerpt")?;
        assert_eq!(promoted_topic.excerpt_id(), Some(survivor.id.as_str()));
        assert_eq!(promoted_topic.extras["aexusMergedExcerptIDs"], json!([]));
        assert_eq!(promoted_topic.extras["aexus.margin.nodeDetails"]["excerptID"], survivor.id);
        assert_eq!(promoted_topic.extras["aexus.margin.nodeDetails"]["documentID"], doc3.id);
        assert_eq!(promoted_topic.extras["aexus.margin.nodeDetails"]["pageIndex"], 1);
        assert_eq!(promoted_topic.extras["aexus.margin.nodeDetails"]["mergedExcerptIDs"], json!([]));
        assert!(db.get_excerpt(&origin_2.id)?.is_none());
        assert!(db.get_excerpt(&mirror_2a.id)?.is_none());
        assert!(db.get_excerpt(&mirror_2b.id)?.is_none());
        assert_eq!(
            db.get_excerpt(&survivor.id)?.context("missing survivor")?.linked_node_id.as_deref(),
            Some(tid_2.as_str())
        );
        db.with_conn(|conn| {
            let raw: String = conn.query_row(
                "SELECT payload_json FROM mindmap_nodes WHERE id=?1",
                [&tid_2],
                |r| r.get(0),
            )?;
            let node: Value = serde_json::from_str(&raw)?;
            assert_eq!(node["excerptID"], survivor.id);
            assert_eq!(node["mergedExcerptIDs"], json!([]));
            Ok(())
        })?;

        // Case 3: Deleting document holding a virtual mirror permanently removes the origin's ghost topic.
        let mut origin_3 = Excerpt::new(&study.id, &doc1.id, 1, "origin 3", 3);
        let mirror_3 = Excerpt::new(&study.id, &doc2.id, 1, "origin 3", 3);
        let mut topic_3 = Topic::new("Doc Trash Topic");
        topic_3.set_source_metadata(Some(&origin_3.id), Some(&doc1.id), Some(1), Some(3));
        origin_3.linked_node_id = Some(topic_3.id.clone());
        let tid_3 = topic_3.id.clone();

        let (rev, mut wb) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        wb.sheets[0].root.children.push(topic_3);
        db.save_study_workbook(&study.id, &wb, Some(rev))?;
        db.upsert_excerpt(&origin_3)?;
        db.upsert_excerpt(&mirror_3)?;
        db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp3',?2,?3,1,1,?4)",
                params![origin_3.id, study.id, doc1.id, tid_3],
            )?;
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp3',?2,?3,1,0,'')",
                params![mirror_3.id, study.id, doc2.id],
            )?;
            Ok(())
        })?;

        db.delete_document_permanently(&doc2.id)?;
        let (_, wb_after_3) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        assert!(wb_after_3.sheets[0].find(&tid_3).is_none());
        assert!(db.get_excerpt(&origin_3.id)?.is_none());
        assert!(db.get_excerpt(&mirror_3.id)?.is_none());
        Ok(())
    }

    #[test]
    fn edit_virtual_mirror_syncs_origin_topic_flashcards_and_review_undo() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let doc1 = AexusDocument::new("Doc1", "d1.pdf", DocumentFormat::Pdf, 2, 0);
        let doc2 = AexusDocument::new("Doc2", "d2.pdf", DocumentFormat::Pdf, 2, 0);
        db.upsert_document(&doc1)?;
        db.upsert_document(&doc2)?;
        let study = StudySet::new("Study", vec![doc1.id.clone(), doc2.id.clone()]);
        let mut topic = Topic::new("Virtual Card");
        let mut origin = Excerpt::new(&study.id, &doc1.id, 0, "before mirror edit", 1);
        let mirror = Excerpt::new(&study.id, &doc2.id, 0, "before mirror edit", 1);
        origin.linked_node_id = Some(topic.id.clone());
        topic.set_source_metadata(Some(&origin.id), Some(&doc1.id), Some(0), Some(1));
        topic.notes = "before mirror edit".into();
        topic.extras.insert(
            "aexus.margin.nodeDetails".into(),
            json!({
                "title": "Virtual Card",
                "bodyText": "before mirror edit",
                "colorIndex": 1,
                "comments": [],
                "tags": [],
                "excerptID": origin.id
            }),
        );
        let tid = topic.id.clone();
        let wb = Workbook::single_sheet(Sheet::new("Main", topic));
        db.create_study_with_workbook(&study, &wb)?;
        db.upsert_excerpt(&origin)?;
        db.upsert_excerpt(&mirror)?;
        db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp_edit',?2,?3,0,1,?4)",
                params![origin.id, study.id, doc1.id, tid],
            )?;
            conn.execute(
                "INSERT INTO virtual_excerpt_members VALUES (?1,'grp_edit',?2,?3,0,0,'')",
                params![mirror.id, study.id, doc2.id],
            )?;
            Ok(())
        })?;

        let mut origin_card = Flashcard::new(&study.id, "Deck", "Front", "Q", "A");
        origin_card.source_excerpt_id = Some(origin.id.clone());
        origin_card.color_index = 1;
        db.upsert_flashcard(&origin_card)?;
        let mut mirror_card = Flashcard::new(&study.id, "Deck", "Front 2", "Q2", "A2");
        mirror_card.source_excerpt_id = Some(mirror.id.clone());
        mirror_card.color_index = 1;
        db.upsert_flashcard(&mirror_card)?;
        db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO review_undo(log_id,card_id,before_json,after_json)
                 VALUES ('u_origin',?1,'{\"colorIndex\":1}','{\"colorIndex\":1}')",
                [&origin_card.id],
            )?;
            Ok(())
        })?;

        let mut edited_mirror = mirror.clone();
        edited_mirror.color_index = 5;
        edited_mirror.text = "after mirror edit".into();
        db.save_excerpt_changes(&edited_mirror, Some(&mirror))?;

        let palette = crate::tokens::highlight_palette();
        let (_, wb_after) = db.get_study_workbook(&study.id)?.context("missing wb")?;
        let updated_topic = wb_after.sheets[0].find(&tid).context("missing topic")?;
        assert_eq!(updated_topic.style.fill.as_deref(), Some(palette[5].card_header));
        assert_eq!(updated_topic.style.border.as_deref(), Some(palette[5].branch_wire));
        assert_eq!(updated_topic.extras["aexus.margin.nodeDetails"]["colorIndex"], 5);
        assert_eq!(updated_topic.extras["aexus.margin.nodeDetails"]["bodyText"], "after mirror edit");
        assert_eq!(updated_topic.notes, "after mirror edit");
        assert_eq!(db.get_excerpt(&origin.id)?.context("missing origin")?.color_index, 5);
        assert_eq!(db.get_excerpt(&origin.id)?.context("missing origin")?.text, "after mirror edit");
        assert_eq!(db.get_flashcard(&origin_card.id)?.context("missing origin card")?.color_index, 5);
        assert_eq!(db.get_flashcard(&mirror_card.id)?.context("missing mirror card")?.color_index, 5);
        db.with_conn(|conn| {
            let (before, after): (i32, i32) = conn.query_row(
                "SELECT json_extract(before_json,'$.colorIndex'), json_extract(after_json,'$.colorIndex')
                 FROM review_undo WHERE log_id='u_origin'",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            assert_eq!((before, after), (5, 5));
            Ok(())
        })?;
        Ok(())
    }

    #[test]
    fn batch_update_excerpts_color_syncs_multiple_excerpts_topics_and_flashcards_atomically() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("BatchColor", vec!["doc1".into()]);
        let mut root = Topic::new("Root");
        let mut t1 = Topic::new("T1");
        let mut t2 = Topic::new("T2");
        let mut ex1 = Excerpt::new(&study.id, "doc1", 0, "first", 1);
        let mut ex2 = Excerpt::new(&study.id, "doc1", 1, "second", 2);
        ex1.linked_node_id = Some(t1.id.clone());
        ex2.linked_node_id = Some(t2.id.clone());
        t1.set_source_metadata(Some(&ex1.id), Some("doc1"), Some(0), Some(1));
        t2.set_source_metadata(Some(&ex2.id), Some("doc1"), Some(1), Some(2));
        let t1_id = t1.id.clone();
        let t2_id = t2.id.clone();
        root.children.extend([t1, t2]);
        db.create_study_with_workbook(&study, &Workbook::single_sheet(Sheet::new("Main", root)))?;
        db.upsert_excerpt(&ex1)?;
        db.upsert_excerpt(&ex2)?;

        let mut card = Flashcard::new(&study.id, "Deck", "F", "Q", "A");
        card.source_excerpt_id = Some(ex2.id.clone());
        card.color_index = 2;
        db.upsert_flashcard(&card)?;

        let count = db.batch_update_excerpts_color(
            &[ex1.id.clone(), ex2.id.clone(), ex1.id.clone(), "missing".into()],
            7,
        )?;
        assert_eq!(count, 2);
        assert_eq!(db.get_excerpt(&ex1.id)?.context("ex1")?.color_index, 7);
        assert_eq!(db.get_excerpt(&ex2.id)?.context("ex2")?.color_index, 7);
        assert_eq!(db.get_flashcard(&card.id)?.context("card")?.color_index, 7);
        let palette = crate::tokens::highlight_palette();
        let (_, wb) = db.get_study_workbook(&study.id)?.context("wb")?;
        for tid in [&t1_id, &t2_id] {
            let topic = wb.sheets[0].find(tid).context("topic")?;
            assert_eq!(topic.style.fill.as_deref(), Some(palette[7].card_header));
            assert_eq!(topic.style.border.as_deref(), Some(palette[7].branch_wire));
        }
        assert!(db.batch_update_excerpts_color(&[ex1.id.clone()], 99).is_err());
        Ok(())
    }
}
