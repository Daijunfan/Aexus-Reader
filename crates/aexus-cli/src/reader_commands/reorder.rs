use super::*;
use rusqlite::{params, Connection, TransactionBehavior};
use serde_json::Value;
use std::collections::HashMap;
use std::path::Path;

#[derive(clap::Args)]
pub(super) struct Args {
    document: String,
    /// Existing occurrence UUIDs or one-based display pages, in the desired order.
    #[arg(long, value_delimiter = ',', required = true)]
    order: Vec<String>,
    /// Compare the complete ordered list of existing occurrence UUIDs before publishing.
    #[arg(long, value_delimiter = ',')]
    if_order: Vec<String>,
}

fn positions(ids: &[uuid::Uuid], args: &Args) -> Result<Vec<usize>> {
    let indices: HashMap<_, _> = ids.iter().enumerate().map(|(i, id)| (*id, i)).collect();
    anyhow::ensure!(
        indices.len() == ids.len(),
        "stored occurrence UUIDs must be unique"
    );
    if !args.if_order.is_empty() {
        let expected: Vec<_> = args
            .if_order
            .iter()
            .map(|s| uuid::Uuid::parse_str(s.trim()))
            .collect::<Result<_, _>>()?;
        anyhow::ensure!(
            ids == expected.as_slice(),
            "virtual page order changed; reload the occurrences"
        );
    }
    anyhow::ensure!(
        args.order.len() == ids.len(),
        "--order must include every occurrence exactly once"
    );
    let mut seen = HashSet::new();
    args.order
        .iter()
        .map(|token| {
            let token = token.trim();
            let page = uuid::Uuid::parse_str(token)
                .ok()
                .and_then(|id| indices.get(&id).copied())
                .or_else(|| token.parse::<usize>().ok()?.checked_sub(1))
                .filter(|i| *i < ids.len())
                .ok_or_else(|| anyhow!("unknown occurrence or display page: {token}"))?;
            anyhow::ensure!(seen.insert(page), "duplicate occurrence: {token}");
            Ok(page)
        })
        .collect()
}

fn mapped(page: i64, inverse: &[usize]) -> Result<usize> {
    usize::try_from(page)
        .ok()
        .and_then(|i| inverse.get(i).copied())
        .ok_or_else(|| anyhow!("stored anchor points outside the old page order: {page}"))
}

fn map_page(value: &mut Value, inverse: &[usize]) -> Result<()> {
    if !value.is_null() {
        *value = json!(mapped(
            value
                .as_i64()
                .ok_or_else(|| anyhow!("invalid stored page index"))?,
            inverse
        )?);
    }
    Ok(())
}

// The workbook stores both old documentID/pageIndex keys and v4 aexus-prefixed keys.
// Merged topics retain individual source objects. Only change anchors owned by this document.
fn move_references(value: &mut Value, doc: Option<&str>, inverse: &[usize]) -> Result<()> {
    match value {
        Value::Object(obj) => {
            let applies = |key: &str| {
                doc.map_or(true, |id| {
                    obj.get(key)
                        .and_then(Value::as_str)
                        .is_some_and(|s| s.eq_ignore_ascii_case(id))
                })
            };
            let regular = applies("documentID");
            let prefixed = applies("aexusDocumentID");
            let source = doc.is_some() && applies("sourceDocumentID");
            let margin = doc.is_some() && applies("aexus.margin.documentID");
            for (key, change) in [
                ("pageIndex", regular),
                ("aexusPageIndex", prefixed),
                ("sourcePageIndex", source),
                ("aexus.margin.pageIndex", margin),
            ] {
                if change {
                    if let Some(page) = obj.get_mut(key) {
                        map_page(page, inverse)?;
                    }
                }
            }
            for child in obj.values_mut() {
                move_references(child, doc, inverse)?;
            }
        }
        Value::Array(items) => {
            for child in items {
                move_references(child, doc, inverse)?;
            }
        }
        _ => {}
    }
    Ok(())
}

fn move_preferences(conn: &Connection, id: &str, inverse: &[usize]) -> Result<()> {
    let prefix = format!("bookmark_note.{id}.");
    let mut query = conn.prepare(
        "SELECT key,value FROM app_kv WHERE substr(key,1,length(?1))=?1 OR key IN (?2,?3)",
    )?;
    let rows = query
        .query_map(
            params![
                prefix,
                format!("custom_toc.{id}"),
                format!("virtual_toc.v1.{id}")
            ],
            |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)),
        )?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut notes = Vec::new();
    for (key, payload) in rows {
        if let Some(index) = key.strip_prefix(&prefix) {
            let previous = index.parse::<i64>()?;
            let next = mapped(previous, inverse)?;
            if next as i64 != previous {
                conn.execute("DELETE FROM app_kv WHERE key=?1", [&key])?;
                notes.push((format!("{prefix}{next}"), payload));
            }
        } else {
            let mut items: Value = serde_json::from_str(&payload)?;
            move_references(&mut items, None, inverse)?;
            if serde_json::from_str::<Value>(&payload)? != items {
                conn.execute(
                    "UPDATE app_kv SET value=?2 WHERE key=?1",
                    params![key, items.to_string()],
                )?;
            }
        }
    }
    for (key, text) in notes {
        conn.execute(
            "INSERT INTO app_kv(key,value) VALUES(?1,?2)",
            params![key, text],
        )?;
    }
    Ok(())
}

fn move_graph(conn: &Connection, id: &str, inverse: &[usize]) -> Result<()> {
    for (table, key) in [
        ("study_mind_maps", "study_set_id"),
        ("mindmap_nodes", "id"),
        ("flashcards", "id"),
    ] {
        // instr filters candidates without interpreting user text as a SQL pattern.
        let mut query = conn.prepare(&format!(
            "SELECT {key},payload_json FROM {table} WHERE instr(lower(payload_json),lower(?1))>0"
        ))?;
        let rows = query.query_map([id], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?;
        let mut updates = Vec::new();
        for row in rows {
            let (key, payload) = row?;
            let before: Value = serde_json::from_str(&payload)?;
            let mut after = before.clone();
            move_references(&mut after, Some(id), inverse)?;
            if before != after {
                updates.push((key, after));
            }
        }
        drop(query);
        let revision = if table == "study_mind_maps" {
            ", revision=revision+1"
        } else {
            ""
        };
        for (row, after) in updates {
            conn.execute(
                &format!("UPDATE {table} SET payload_json=?2{revision} WHERE {key}=?1"),
                params![row, after.to_string()],
            )?;
        }
    }
    Ok(())
}

fn move_rows(conn: &Connection, id: &str, inverse: &[usize]) -> Result<()> {
    // This equally handles repeated occurrences of the same original PDF page.
    // Old display ordinals map bijectively to their new display positions.
    conn.execute_batch(
        "CREATE TEMP TABLE reorg_positions(old INTEGER PRIMARY KEY, new INTEGER NOT NULL)",
    )?;
    for (old, new) in inverse.iter().enumerate() {
        conn.execute(
            "INSERT INTO reorg_positions VALUES(?1,?2)",
            params![old as i64, *new as i64],
        )?;
    }
    for (table, owner, column) in [
        ("document_pages", "document_id", "page_index"),
        ("excerpts", "document_id", "page_index"),
        ("page_annotations", "document_id", "page_index"),
        ("pdf_extended_notes", "document_id", "page_index"),
        ("virtual_excerpt_members", "document_id", "page_index"),
        ("virtual_excerpt_pages", "source_doc", "source_page"),
        (
            "virtual_excerpt_pages",
            "destination_doc",
            "destination_page",
        ),
    ] {
        let invalid:bool=conn.query_row(&format!("SELECT EXISTS(SELECT 1 FROM {table} WHERE {owner}=?1 AND {column} NOT IN (SELECT old FROM reorg_positions))"),[id],|r|r.get(0))?;
        anyhow::ensure!(
            !invalid,
            "existing {table} anchor is outside the virtual page layout"
        );
    }
    for table in ["excerpts", "page_annotations", "pdf_extended_notes"] {
        let (fields, extra) = if table == "pdf_extended_notes" {
            ("json_set(payload_json,'$.pageIndex',n.new,'$.revision',revision+1,'$.updatedAt',?2)",",revision=revision+1")
        } else {
            ("json_set(payload_json,'$.pageIndex',n.new)", "")
        };
        let sql=format!("UPDATE {table} SET page_index=n.new,payload_json={fields}{extra} FROM reorg_positions n WHERE document_id=?1 AND page_index=n.old AND n.old!=n.new");
        if table == "pdf_extended_notes" {
            conn.execute(&sql, params![id, now_millis()])?;
        } else {
            conn.execute(&sql, [id])?;
        }
    }
    for (table, owner, col) in [
        ("virtual_excerpt_members", "document_id", "page_index"),
        ("virtual_excerpt_pages", "source_doc", "source_page"),
        (
            "virtual_excerpt_pages",
            "destination_doc",
            "destination_page",
        ),
    ] {
        conn.execute(&format!("UPDATE {table} SET {col}=n.new FROM reorg_positions n WHERE {owner}=?1 AND {col}=n.old AND n.old!=n.new"),[id])?;
    }
    // The composite primary key prevents an in-place swap. Delete before reinserting,
    // so the ordinary offline history triggers also capture each page-key image.
    conn.execute("CREATE TEMP TABLE reorg_text AS SELECT n.new AS page_index,raw_text,ocr_text FROM document_pages p JOIN reorg_positions n ON n.old=p.page_index WHERE document_id=?1 AND n.old!=n.new",[id])?;
    conn.execute("DELETE FROM document_pages WHERE document_id=?1 AND page_index IN (SELECT old FROM reorg_positions WHERE old!=new)",[id])?;
    conn.execute("INSERT INTO document_pages(document_id,page_index,raw_text,ocr_text) SELECT ?1,page_index,raw_text,ocr_text FROM reorg_text",[id])?;
    // FTS is a derived index. Update by original rowid to avoid double-moving a swapped row.
    let mut q=conn.prepare("SELECT aexus_fts.rowid,entity_kind,n.new FROM aexus_fts JOIN reorg_positions n ON n.old=CAST(page_index AS INTEGER) WHERE document_id=?1 AND page_index IS NOT NULL AND n.old!=n.new")?;
    let hits = q
        .query_map([id], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, i64>(2)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(q);
    for (row, kind, page) in hits {
        if kind == "documentPage" {
            conn.execute(
                "UPDATE aexus_fts SET page_index=?2,entity_id=?3 WHERE rowid=?1",
                params![row, page, format!("{id}:p{page}")],
            )?;
        } else {
            conn.execute(
                "UPDATE aexus_fts SET page_index=?2 WHERE rowid=?1",
                params![row, page],
            )?;
        }
    }
    conn.execute_batch("DROP TABLE reorg_text; DROP TABLE reorg_positions")?;
    move_graph(conn, id, inverse)?;
    move_preferences(conn, id, inverse)
}

pub(super) fn run(db: &AexusDatabase, output: &Output, args: Args) -> Result<()> {
    let doc = document(db, &args.document, false)?;
    anyhow::ensure!(
        doc.format == DocumentFormat::Pdf,
        "select an available virtual PDF document"
    );
    let original: String = db.with_conn(|conn| {
        Ok(conn.query_row(
            "SELECT payload_json FROM documents WHERE id=?1",
            [&doc.id],
            |r| r.get(0),
        )?)
    })?;
    let mut payload: Value = serde_json::from_str(&original)?;
    let pages = payload
        .pointer("/virtualPDF/pages")
        .and_then(Value::as_array)
        .ok_or_else(|| anyhow!("document has no virtual page layout"))?;
    anyhow::ensure!(
        !pages.is_empty()
            && pages.len() == doc.page_count as usize
            && payload["filePath"].as_str() == Some(doc.file_path.as_str()),
        "virtual PDF changed; reload the document"
    );
    let ids: Vec<_> = pages
        .iter()
        .map(|p| uuid::Uuid::parse_str(p["id"].as_str().unwrap_or("")))
        .collect::<Result<_, _>>()?;
    let order = positions(&ids, &args)?;
    let mut inverse = vec![0; order.len()];
    for (new, old) in order.iter().enumerate() {
        inverse[*old] = new;
    }
    if order.iter().enumerate().all(|(i, &old)| i == old) {
        return output.emit(&payload, || format!("{}  {}", doc.id, doc.title));
    }
    let layout = VirtualPdfLayout {
        pages: order
            .iter()
            .map(|&old| VirtualPdfPage {
                id: ids[old].to_string(),
                document_id: doc.id.clone(),
                page_index: old as i32,
                source_excerpt_ids: vec![],
            })
            .collect(),
    };
    let reordered = order
        .iter()
        .map(|&old| pages[old].clone())
        .collect::<Vec<_>>();
    // Copy visible pages from the last committed materialization. This keeps rectangles,
    // rotations and inherited content identical even if a separately mounted source changed.
    let current = Path::new(&doc.file_path);
    let identity = std::fs::metadata(current)?;
    let managed = db.managed_documents_dir();
    std::fs::create_dir_all(&managed)?;
    let staged = tempfile::Builder::new()
        .prefix("virtual-")
        .suffix(".pdf")
        .tempfile_in(managed)?
        .into_temp_path();
    let visible = HashMap::from([(doc.id.clone(), current.to_path_buf())]);
    let written = aexus_core::pdf_engine::materialize_virtual_pdf(&layout, &visible, &staged)?;
    anyhow::ensure!(
        written as usize == order.len(),
        "materialized page count mismatch"
    );
    let bytes = std::fs::metadata(&staged)?.len();
    anyhow::ensure!(bytes > 0, "materialized PDF is empty");
    let new_path = staged
        .to_str()
        .ok_or_else(|| anyhow!("managed path must be Unicode"))?
        .to_owned();
    payload["virtualPDF"]["pages"] = Value::Array(reordered);
    for key in ["customToc", "pdfReadingFolds"] {
        if let Some(items) = payload.get_mut(key) {
            move_references(items, None, &inverse)?;
        }
    }
    if let Some(items) = payload["bookmarks"].as_array_mut() {
        for item in items.iter_mut() {
            map_page(item, &inverse)?;
        }
        items.sort_by_key(Value::as_u64);
    }
    let cursor = mapped(payload["currentPage"].as_i64().unwrap_or(0), &inverse)?;
    payload["currentPage"] = json!(cursor);
    payload["readingProgress"] = json!((cursor + 1) as f64 / order.len() as f64);
    payload["filePath"] = json!(new_path);
    payload["fileSize"] = json!(bytes);
    payload["coverImagePath"] = Value::Null;
    let now = now_millis();
    payload["updatedAt"] = json!(now);
    // Keep both generations reachable for undo/redo. Before publication any SQLite
    // error releases the staged file; a committed file is never removed on output failure.
    db.with_conn(|conn|{
        let tx=conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let latest=std::fs::metadata(current)?;
        anyhow::ensure!(identity.len()==latest.len() && identity.modified()?==latest.modified()?,"PDF source changed during reorder");
        let count=tx.execute("UPDATE documents SET file_path=?2,updated_at=?3,payload_json=?4 WHERE id=?1 AND is_trashed=0 AND file_path=?5 AND payload_json=?6",params![doc.id,new_path,now,payload.to_string(),doc.file_path,original])?;
        anyhow::ensure!(count==1,"document changed before publish; reload the occurrences");
        move_rows(&tx,&doc.id,&inverse)?;
        tx.commit()?;Ok(())
    })?;
    // The successfully published file is already stored at its final unique path.
    // disable_cleanup avoids a second filesystem operation after the durable commit.
    let mut staged = staged;
    staged.disable_cleanup(true);
    output.emit(&payload, || format!("{}  {} pages", doc.id, order.len()))
}
