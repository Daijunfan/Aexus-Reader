//! Copy owned SQL records, native geometry, full-text entries and review undo.
use super::{array, id, normalize::parents, remap::{new_nested, Rewrite}, TABLES};
use anyhow::{bail, ensure, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};

fn insert_record(c: &Connection, table: &str, old: &str, row: &Value) -> Result<()> {
    let payload = serde_json::to_string(row)?;
    let new = id(row)?;
    let study = row["studySetID"].as_str().context("missing study owner")?;
    let sql=match table {
        "excerpts"=>"INSERT INTO excerpts(id,study_set_id,document_id,page_index,color_index,created_at,payload_json)
                    SELECT ?1,?2,document_id,page_index,color_index,created_at,?4 FROM excerpts WHERE id=?3",
        "mindmap_nodes"=>"INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json)
                    SELECT ?1,?2,json_extract(?4,'$.parentID'),coalesce(json_extract(?4,'$.sortOrder'),sort_order),x,coalesce(json_extract(?4,'$.y'),y),width,height,json_extract(?4,'$.updatedAt'),?4 FROM mindmap_nodes WHERE id=?3",
        "mindmap_frames"=>"INSERT INTO mindmap_frames(id,study_set_id,payload_json) SELECT ?1,?2,?4 FROM mindmap_frames WHERE id=?3",
        "cross_links"=>"INSERT INTO cross_links(id,study_set_id,source_node_id,target_node_id,payload_json)
                    SELECT ?1,?2,json_extract(?4,'$.sourceNodeID'),json_extract(?4,'$.targetNodeID'),?4 FROM cross_links WHERE id=?3",
        "page_annotations"=>"INSERT INTO page_annotations(id,study_set_id,document_id,page_index,created_at,payload_json)
                    SELECT ?1,?2,document_id,page_index,created_at,?4 FROM page_annotations WHERE id=?3",
        "pdf_extended_notes"=>"INSERT INTO pdf_extended_notes(id,study_set_id,document_id,page_index,revision,payload_json)
                    SELECT ?1,?2,document_id,page_index,1,?4 FROM pdf_extended_notes WHERE id=?3",
        "flashcards"=>"INSERT INTO flashcards(id,study_set_id,deck_name,due_at,state,payload_json)
                    SELECT ?1,?2,deck_name,due_at,state,?4 FROM flashcards WHERE id=?3",
        "review_logs"=>"INSERT INTO review_logs(id,study_set_id,card_id,reviewed_at,payload_json)
                    SELECT ?1,?2,json_extract(?4,'$.cardID'),reviewed_at,?4 FROM review_logs WHERE id=?3",
        _=>bail!("unknown study record table"),
    };
    ensure!(
        c.execute(sql, params![new, study, old, payload])? == 1,
        "source changed during copy"
    );
    if matches!(table, "excerpts" | "mindmap_nodes" | "flashcards") {
        c.execute("INSERT INTO native_geometry(table_name,row_id) SELECT table_name,?2 FROM native_geometry WHERE table_name=?1 AND row_id=?3",params![table,new,old])?;
    }
    if matches!(table, "excerpts" | "flashcards") {
        let kind = if table == "excerpts" {
            "excerpt"
        } else {
            "flashcard"
        };
        let title = if table == "excerpts" {
            row["text"]
                .as_str()
                .unwrap_or_default()
                .chars()
                .take(60)
                .collect::<String>()
        } else {
            row["frontTitle"].as_str().unwrap_or_default().to_owned()
        };
        let body = if table == "excerpts" {
            ["text", "ocrText", "commentText"]
        } else {
            ["frontPrompt", "backContent", "clozeMarkup"]
        };
        let body = body
            .iter()
            .filter_map(|k| row[*k].as_str())
            .collect::<Vec<_>>()
            .join(" ");
        let tags = array(&row["tags"])
            .iter()
            .filter_map(Value::as_str)
            .collect::<Vec<_>>()
            .join(" ");
        c.execute("INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags) VALUES(?,?,?,?,?,?,?,?)",
            params![kind,new,study,row["documentID"].as_str().unwrap_or(""),row["pageIndex"].as_i64().unwrap_or(0),title,body,tags])?;
    }
    Ok(())
}

pub(super) fn copy_records(
    c: &Connection,
    r: &mut Rewrite<'_>,
    offset: f64,
    root_order: &mut usize,
    now: f64,
) -> Result<()> {
    let source = r.source;
    let valid_parents = parents(source, r.report);
    for table in TABLES {
        for original in &source.rows[table] {
            let old = id(original)?;
            let mut row = original.clone();
            row["studySetID"] = json!(r.target);
            row["id"] = json!(r.maps[table][old]);
            if table == "mindmap_nodes" {
                row["parentID"] = json!(valid_parents.get(old));
            }
            r.entity_refs(&mut row);
            match table {
                "mindmap_nodes" => {
                    new_nested(&mut row, "comments", &source.embedded);
                    if row["childMindMapOwnerID"].is_null() {
                        row["y"] = json!(row["y"].as_f64().unwrap_or(0.) + offset);
                        if row["parentID"].is_null() {
                            row["sortOrder"] = json!(*root_order);
                            *root_order += 1;
                        }
                    }
                    row["updatedAt"] = json!(now);
                }
                "excerpts" => {
                    new_nested(&mut row, "clozeSpans", &source.embedded);
                    row["updatedAt"] = json!(now);
                }
                "pdf_extended_notes" => {
                    new_nested(&mut row, "blocks", &source.embedded);
                    new_nested(&mut row, "strokes", &source.embedded);
                    row["revision"] = json!(1);
                }
                "mindmap_frames" if row["childMindMapOwnerID"].is_null() => {
                    row["rect"]["y"] = json!(row["rect"]["y"].as_f64().unwrap_or(0.) + offset);
                }
                "cross_links"
                    if !row["sourceNodeID"].is_string()
                        || !row["targetNodeID"].is_string()
                        || row["sourceNodeID"] == row["targetNodeID"] =>
                {
                    r.report.omit(&r.source.key, "cross link", old);
                    continue;
                }
                "review_logs" if !row["cardID"].is_string() => {
                    continue;
                }
                _ => {}
            }
            insert_record(c, table, old, &row)?;
            if table == "flashcards" {
                let prior:Option<String>=c.query_row("SELECT original_node_id FROM card_link_origins WHERE card_id=? AND study_set_id=?",
                    params![old,r.source.key],|row|row.get(0)).optional()?;
                if let Some(key) = prior.and_then(|k| r.lookup(&k, "node", "originalNodeID")) {
                    c.execute("INSERT INTO card_link_origins(card_id,study_set_id,original_node_id) VALUES(?,?,?)",params![id(&row)?,r.target,key])?;
                }
            }
            *r.report.counts.entry(table).or_default() += 1;
        }
    }
    Ok(())
}

pub(super) fn copy_review_undo(c: &Connection, r: &mut Rewrite<'_>) -> Result<()> {
    let mut q=c.prepare("SELECT u.log_id,u.card_id,u.before_json,u.after_json
        FROM review_undo u JOIN review_logs l ON l.id=u.log_id AND l.card_id=u.card_id WHERE l.study_set_id=?")?;
    let mut rows = q.query([&r.source.key])?;
    while let Some(row) = rows.next()? {
        let log = row.get::<_, String>(0)?;
        let card = row.get::<_, String>(1)?;
        let (Some(log_id), Some(card_id)) = (
            r.lookup(&log, "review_logs", "undo log"),
            r.lookup(&card, "flashcards", "undo card"),
        ) else {
            continue;
        };
        let mut snapshots = Vec::with_capacity(2);
        for column in [2, 3] {
            let mut data: Value = serde_json::from_str(&row.get::<_, String>(column)?)?;
            ensure!(
                id(&data)? == card && data["studySetID"] == r.source.key.as_str(),
                "review snapshot ownership mismatch"
            );
            data["id"] = json!(card_id);
            data["studySetID"] = json!(r.target);
            r.entity_refs(&mut data);
            snapshots.push(data.to_string());
        }
        c.execute(
            "INSERT INTO review_undo(log_id,card_id,before_json,after_json)
            SELECT id,card_id,?3,?4 FROM review_logs WHERE id=?1 AND card_id=?2",
            params![log_id, card_id, snapshots[0], snapshots[1]],
        )?;
    }
    Ok(())
}

