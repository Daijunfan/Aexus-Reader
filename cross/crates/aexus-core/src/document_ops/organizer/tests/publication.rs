use super::*;
use rusqlite::types::Value as SqlValue;
use std::collections::BTreeMap;
use std::path::PathBuf;

#[derive(Debug, PartialEq)]
struct State {
    rows: Vec<Vec<SqlValue>>,
    files: BTreeMap<PathBuf, Vec<u8>>,
}

fn state(lib: &Library) -> Result<State> {
    let rows = lib.db.with_conn(|conn| {
        let mut rows = Vec::new();
        for table in [
            "documents", "document_pages", "excerpts", "virtual_excerpt_members",
            "virtual_excerpt_pages", "aexus_fts",
        ] {
            let mut stmt = conn.prepare(&format!("SELECT rowid,* FROM {table} ORDER BY rowid"))?;
            let columns = stmt.column_count();
            let mut cursor = stmt.query([])?;
            while let Some(row) = cursor.next()? {
                let mut values = vec![SqlValue::Text(table.into())];
                for column in 0..columns {
                    values.push(row.get(column)?);
                }
                rows.push(values);
            }
        }
        Ok(rows)
    })?;
    let mut files = BTreeMap::new();
    for path in [&lib.source.file_path, &lib.target.file_path] {
        files.insert(PathBuf::from(path), std::fs::read(path)?);
    }
    for entry in lib.db.managed_documents_dir().read_dir()? {
        let path = entry?.path();
        files.insert(path.clone(), std::fs::read(path)?);
    }
    Ok(State { rows, files })
}

#[test]
#[ignore = "requires the product PDFium library"]
fn late_page_failure_rolls_back_files_members_fts_and_guard_consumption() -> Result<()> {
    let lib = Library::new()?;
    let db = &lib.db;
    let item = Excerpt::new("", &lib.source.id, 0, "linked by ID", 1);
    db.upsert_excerpt(&item)?;
    let source = lib.guard(&lib.source)?;
    let target = lib.guard(&lib.target)?;
    let request = serde_json::from_value(json!({
        "ownerStudySetID":"", "sources":[source], "destination":{"kind":"append","target":target},
        "selections":[region(&lib.source, json!({"kind":"excerpt","expected":item}))]
    }))?;
    let before = state(&lib)?;
    db.with_conn(|conn| {
        conn.execute_batch(
            "CREATE TEMP TRIGGER reject_last_page AFTER INSERT ON main.document_pages
             WHEN NEW.page_index=1
             BEGIN SELECT RAISE(ABORT,'last page rejected'); END;",
        )?;
        Ok(())
    })?;
    let err = apply_organizer_batch(db, &request).expect_err("late injected abort");
    assert_eq!(err.code, OrganizerErrorCode::Storage);
    assert_eq!(state(&lib)?, before);
    db.with_conn(|conn| {
        conn.execute_batch("DROP TRIGGER temp.reject_last_page")?;
        Ok(())
    })?;
    let result = apply_organizer_batch(db, &request)?;
    assert_eq!(result.id, lib.target.id);
    assert_eq!(result.page_count, 2);
    let copies = db.list_excerpts(Some(""), Some(&result.id))?;
    assert_eq!(copies.len(), 1);
    assert_eq!(copies[0].text, item.text);
    let replay = apply_organizer_batch(db, &request).expect_err("consumed append");
    assert_eq!(replay.code, OrganizerErrorCode::Expired);
    Ok(())
}

#[test]
#[ignore = "requires the product PDFium library"]
fn same_document_append_reuses_one_guard_and_checks_virtual_target_order() -> Result<()> {
    let lib = Library::new()?;
    let (db, doc) = (&lib.db, &lib.source);
    let guard = lib.guard(doc)?;
    let mut request: OrganizerBatch = serde_json::from_value(json!({
        "ownerStudySetID":"", "sources":[guard],
        "destination":{"kind":"append", "target":guard},
        "selections":[page(doc, 1, "pages")]
    }))?;
    let updated = apply_organizer_batch(db, &request)?;
    assert_eq!(updated.id, doc.id);
    assert_eq!(updated.page_count, 3);
    let raw = raw_document(db, doc)?;
    let layout = &raw["virtualPDF"];
    assert_eq!(layout["basePDFPath"], doc.file_path);
    let pages = layout["pages"].as_array().context("virtual pages")?;
    assert_ne!(pages[1]["id"], pages[2]["id"]);
    assert_eq!(pages[2]["pageIndex"], 1);
    let guard = lib.guard(&updated)?;
    let mut wire = serde_json::to_value(&request)?;
    wire["sources"] = json!([guard]);
    wire["destination"]["target"] = json!(guard);
    request = serde_json::from_value(wire.clone())?;
    let err = apply_organizer_batch(db, &request).expect_err("missing order");
    assert_eq!(err.code, OrganizerErrorCode::InvalidRequest);
    wire["destination"]["ifOrder"] = json!([pages[1]["id"], pages[0]["id"], pages[2]["id"]]);
    let wrong_order = serde_json::from_value(wire.clone())?;
    let err = apply_organizer_batch(db, &wrong_order).expect_err("stale order");
    assert_eq!(err.code, OrganizerErrorCode::Conflict);
    assert_eq!(raw_document(db, doc)?, raw);

    // Keep all occurrence IDs in order. Only a field omitted by VirtualPdfPage changes.
    wire["destination"]["ifOrder"] = json!([pages[0]["id"], pages[1]["id"], pages[2]["id"]]);
    db.with_conn(|conn| {
        conn.execute(
            "UPDATE documents SET payload_json=json_set(payload_json,
             '$.virtualPDF.pages[2].sourceSelection.kind','contents') WHERE id=?1", [&doc.id],
        )?;
        Ok(())
    })?;
    let current = raw_document(db, doc)?;
    assert_ne!(current, raw);
    let request = serde_json::from_value(wire)?;
    let err = apply_organizer_batch(db, &request).expect_err("raw layout changed");
    assert_eq!(err.code, OrganizerErrorCode::Conflict);
    assert_eq!(raw_document(db, doc)?, current);
    Ok(())
}
