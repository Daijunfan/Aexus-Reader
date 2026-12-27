use super::outline::PreparedEdit;
use super::storage::{Snapshot, StoredToc};
use super::{capture_toc_snapshot, insert_toc_item, replace_toc_items, TocConflict, CONFLICT};
use crate::models::{AexusDocument, DocumentFormat, TocItem};
use crate::AexusDatabase;
use anyhow::{Context, Result};
use rusqlite::params;
use serde_json::{json, Value};

mod availability;
mod reset;
mod snapshots;

fn item(id: &str, page_index: i32) -> TocItem {
    TocItem {
        id: id.into(),
        title: id.into(),
        page_index,
        level: 0,
        anchor: None,
        children: Vec::new(),
    }
}

fn fixture(format: DocumentFormat) -> Result<(AexusDatabase, AexusDocument)> {
    let db = AexusDatabase::open_in_memory()?;
    let mut document = AexusDocument::new("Outline", "not-opened.pdf", format, 3, 0);
    document.updated_at = 1_000.0;
    document.custom_toc = Some(vec![item("payload", 0)]);
    db.upsert_document(&document)?;
    Ok((db, document))
}

fn stored(db: &AexusDatabase, id: &str) -> Result<StoredToc> {
    db.with_conn(|conn| StoredToc::read(conn, id))?.context("missing stored document")
}

#[test]
fn pdf_insertion_respects_empty_and_populated_overrides_and_extensions() -> Result<()> {
    for populated in [false, true] {
        let (db, document) = fixture(DocumentFormat::Pdf)?;
        let legacy = serde_json::to_string(&[item("legacy", 0)])?;
        db.set_kv(&format!("custom_toc.{}", document.id), &legacy)?;
        let items = if populated {
            json!([{
                "id": "retained", "title": "Retained", "pageIndex": 2, "level": 8,
                "nativeItem": {"keep": true},
                "children": [{
                    "id": "child", "title": "Child", "pageIndex": 2, "level": 9,
                    "children": [], "nativeChild": "keep"
                }]
            }])
        } else {
            json!([])
        };
        db.set_kv(
            &format!("virtual_toc.v1.{}", document.id),
            &json!({"version": 1, "items": items, "nativeEnvelope": {"keep": true}}).to_string(),
        )?;
        db.with_conn(|conn| {
            conn.execute(
                "UPDATE documents SET payload_json=json_set(payload_json,
                 '$.nativeDocument',json(?2)) WHERE id=?1",
                params![document.id, json!({"keep": [1, 2, 3]}).to_string()],
            )?;
            Ok(())
        })?;

        let result = insert_toc_item(
            &db, &document.id, document.updated_at, "  New section  ".into(), 1,
        )?;
        assert_eq!(result.items.len(), if populated { 2 } else { 1 });
        let added = result.items.iter().find(|item| item.title == "New section")
            .context("missing inserted item")?;
        let uuid = uuid::Uuid::parse_str(&added.id)?;
        assert_eq!(uuid.get_version_num(), 4);
        assert_eq!(uuid.to_string(), added.id);
        assert_eq!((added.page_index, added.level), (1, 0));
        assert!(added.children.is_empty());
        assert_eq!(result.document.custom_toc.as_deref(), Some(result.items.as_slice()));
        assert!(result.document.updated_at > document.updated_at);
        assert_eq!(crate::toc::effective_toc(&db, &result.document)?, result.items);

        let state = stored(&db, &document.id)?;
        assert_eq!(state.custom_json.as_deref(), Some(legacy.as_str()));
        let envelope: Value = serde_json::from_str(state.virtual_json.as_deref().context("missing override")?)?;
        assert_eq!(envelope["version"], 1);
        assert_eq!(envelope["nativeEnvelope"], json!({"keep": true}));
        if populated {
            let retained = envelope["items"].as_array().context("missing items")?.iter()
                .find(|item| item["id"] == "retained").context("missing retained item")?;
            assert_eq!(retained["nativeItem"], json!({"keep": true}));
            assert_eq!(retained["level"], 0);
            assert_eq!(retained["children"][0]["nativeChild"], "keep");
            assert_eq!(retained["children"][0]["level"], 1);
        }
        let payload: Value = serde_json::from_str(&state.document_json)?;
        assert_eq!(payload["nativeDocument"], json!({"keep": [1, 2, 3]}));
        assert_eq!(payload["customToc"], envelope["items"]);
        let wire = serde_json::to_value(&result)?;
        assert!(wire.get("document").is_some() && wire.get("items").is_some());
    }
    Ok(())
}

#[test]
fn repeated_insertions_keep_legacy_entries_once_and_leave_legacy_settings_intact() -> Result<()> {
    for format in [DocumentFormat::Pdf, DocumentFormat::Image] {
        let (db, mut document) = fixture(format)?;
        document.custom_toc = if format == DocumentFormat::Pdf {
            Some(vec![item("payload", 0), item("legacy", 1)])
        } else {
            None
        };
        db.upsert_document(&document)?;
        let legacy = serde_json::to_string(&[item("legacy", 1)])?;
        db.set_kv(&format!("custom_toc.{}", document.id), &legacy)?;
        let untouched_virtual = (format != DocumentFormat::Pdf)
            .then(|| json!({"version": 1, "items": [], "nativeEnvelope": true}).to_string());
        if let Some(value) = &untouched_virtual {
            db.set_kv(&format!("virtual_toc.v1.{}", document.id), value)?;
        }
        let first = insert_toc_item(&db, &document.id, document.updated_at, "First".into(), 1)?;
        let second = insert_toc_item(
            &db, &document.id, first.document.updated_at, "Second".into(), 1,
        )?;
        assert_eq!(second.items.len(), if format == DocumentFormat::Pdf { 4 } else { 3 });
        assert_eq!(second.items.iter().filter(|item| item.id == "legacy").count(), 1);
        let saved = second.document.custom_toc.as_ref().context("missing payload outline")?;
        assert_eq!(
            saved.iter().filter(|item| item.id == "legacy").count(),
            1,
        );
        let state = stored(&db, &document.id)?;
        assert_eq!(state.custom_json.as_deref(), Some(legacy.as_str()));
        if format != DocumentFormat::Pdf {
            assert_eq!(state.virtual_json, untouched_virtual);
        }
        assert_eq!(crate::toc::effective_toc(&db, &second.document)?, second.items);
    }
    Ok(())
}

#[test]
fn interleaved_document_and_workspace_writes_reject_the_whole_edit() -> Result<()> {
    for change in ["path", "layout", "virtual", "legacy", "deleted"] {
        let (db, document) = fixture(DocumentFormat::Pdf)?;
        let snapshot = Snapshot::capture(&db, &document.id, document.updated_at)?;
        let mut items = super::outline::effective_items(&db, &snapshot)?;
        items.push(item("pending", 1));
        let prepared = PreparedEdit::replace(&snapshot, items)?;
        // Commit another writer after capture, without changing updatedAt.
        db.with_conn(|conn| {
            match change {
                "path" => {
                    conn.execute(
                        "UPDATE documents SET file_path='changed.pdf',
                         payload_json=json_set(payload_json,'$.filePath','changed.pdf') WHERE id=?1",
                        [&document.id],
                    )?;
                }
                "layout" => {
                    let layout = json!({"pages": [{
                        "id": "occurrence", "documentID": "source", "pageIndex": 2,
                        "sourceExcerptIDs": []
                    }]});
                    conn.execute(
                        "UPDATE documents SET payload_json=json_set(payload_json,'$.virtualPDF',json(?1))
                         WHERE id=?2",
                        params![layout.to_string(), document.id],
                    )?;
                }
                "virtual" => {
                    conn.execute(
                        "INSERT INTO app_kv(key,value) VALUES(?1,?2)",
                        params![format!("virtual_toc.v1.{}", document.id), r#"{"version":1,"items":[]}"#],
                    )?;
                }
                "legacy" => {
                    conn.execute(
                        "INSERT INTO app_kv(key,value) VALUES(?1,?2)",
                        params![format!("custom_toc.{}", document.id), serde_json::to_string(&[item("concurrent", 0)])?],
                    )?;
                }
                "deleted" => {
                    conn.execute("DELETE FROM documents WHERE id=?1", [&document.id])?;
                }
                _ => unreachable!(),
            }
            Ok(())
        })?;
        let concurrent = db.with_conn(|conn| StoredToc::read(conn, &document.id))?;
        let error = super::storage::publish(&db, &snapshot, prepared)
            .expect_err("stale captured state");
        assert_eq!(error.to_string(), CONFLICT);
        assert!(error.downcast_ref::<TocConflict>().is_some());
        assert_eq!(db.with_conn(|conn| StoredToc::read(conn, &document.id))?, concurrent);
    }
    Ok(())
}

#[test]
fn failed_override_publication_rolls_back_document_time_and_outline() -> Result<()> {
    let (db, document) = fixture(DocumentFormat::Pdf)?;
    let before = stored(&db, &document.id)?;
    db.with_conn(|conn| {
        conn.execute_batch(
            "CREATE TRIGGER reject_outline BEFORE INSERT ON app_kv
             WHEN NEW.key LIKE 'virtual_toc.v1.%'
             BEGIN SELECT RAISE(ABORT,'injected outline failure'); END;",
        )?;
        Ok(())
    })?;
    let error = insert_toc_item(&db, &document.id, document.updated_at, "New".into(), 1)
        .expect_err("override publication must fail");
    assert!(error.to_string().contains("injected outline failure"));
    assert!(error.downcast_ref::<TocConflict>().is_none());
    assert_eq!(stored(&db, &document.id)?, before);
    Ok(())
}

#[test]
fn missing_documents_and_invalid_insertions_do_not_publish_changes() -> Result<()> {
    let (db, document) = fixture(DocumentFormat::Pdf)?;
    let before = stored(&db, &document.id)?;
    for (title, expected, page, message) in [
        (" \n\t ", document.updated_at, 0, "目录标题不能为空"),
        ("New", f64::NAN, 0, "文档修改时间无效"),
        ("New", f64::INFINITY, 0, "文档修改时间无效"),
        ("New", document.updated_at, -1, "页码超出范围"),
        ("New", document.updated_at, document.page_count, "页码超出范围"),
        ("New", document.updated_at - 1.0, 0, CONFLICT),
    ] {
        let error = insert_toc_item(&db, &document.id, expected, title.into(), page)
            .expect_err("invalid insertion");
        assert_eq!(error.to_string(), message);
        assert_eq!(error.downcast_ref::<TocConflict>().is_some(), message == CONFLICT);
        assert_eq!(stored(&db, &document.id)?, before);
    }
    let error = insert_toc_item(&db, "missing", document.updated_at, "New".into(), 0)
        .expect_err("missing document");
    assert_eq!(error.to_string(), "document not found");
    assert!(error.downcast_ref::<TocConflict>().is_none());
    assert_eq!(stored(&db, &document.id)?, before);
    Ok(())
}

#[test]
fn complete_replacement_preserves_moved_fields_and_authoritative_empty_trees() -> Result<()> {
    for format in [DocumentFormat::Pdf, DocumentFormat::Image] {
        let (db, document) = fixture(format)?;
        let tree = json!([{
            "id": "parent", "title": "Parent", "pageIndex": 0, "level": 0,
            "children": [{
                "id": "moved", "title": "Moved", "pageIndex": 1, "level": 1,
                "nativeMoved": {"keep": true},
                "children": [{
                    "id": "grandchild", "title": "Grandchild", "pageIndex": 1, "level": 2,
                    "children": [], "nativeGrandchild": {"keep": true}
                }]
            }]
        }]);
        db.with_conn(|conn| {
            conn.execute(
                "UPDATE documents SET payload_json=json_set(payload_json,'$.customToc',json(?1))
                 WHERE id=?2",
                params![tree.to_string(), document.id],
            )?;
            Ok(())
        })?;
        let legacy = serde_json::to_string(&[item("legacy", 1)])?;
        let virtual_json = json!({"version": 1, "items": tree}).to_string();
        db.set_kv(&format!("custom_toc.{}", document.id), &legacy)?;
        db.set_kv(&format!("virtual_toc.v1.{}", document.id), &virtual_json)?;
        let snapshot = capture_toc_snapshot(&db, &document.id)?;
        let mut parent = snapshot.items().first().context("missing parent")?.clone();
        let mut moved = parent.children.pop().context("missing movable child")?;
        moved.level = 0;
        moved.children.first_mut().context("missing grandchild")?.level = 1;
        replace_toc_items(&db, snapshot, vec![parent, moved])?;
        let moved_state = stored(&db, &document.id)?;
        let moved_payload: Value = serde_json::from_str(&moved_state.document_json)?;
        assert_eq!(moved_payload["customToc"][1]["id"], "moved");
        assert_eq!(moved_payload["customToc"][1]["nativeMoved"], json!({"keep": true}));
        assert_eq!(moved_payload["customToc"][1]["children"][0]["nativeGrandchild"], json!({"keep": true}));

        let snapshot = capture_toc_snapshot(&db, &document.id)?;
        let mut tree = snapshot.items().to_vec();
        let mut moved = tree.pop().context("missing moved root")?;
        moved.level = 1;
        moved.children.first_mut().context("missing grandchild")?.level = 2;
        tree.first_mut().context("missing original parent")?.children.push(moved);
        replace_toc_items(&db, snapshot, tree)?;
        let nested_state = stored(&db, &document.id)?;
        let nested_payload: Value = serde_json::from_str(&nested_state.document_json)?;
        let nested = &nested_payload["customToc"][0]["children"][0];
        assert_eq!(nested["id"], "moved");
        assert_eq!(nested["nativeMoved"], json!({"keep": true}));
        assert_eq!(nested["children"][0]["nativeGrandchild"], json!({"keep": true}));

        let snapshot = capture_toc_snapshot(&db, &document.id)?;
        let result = replace_toc_items(&db, snapshot, Vec::new())?;
        assert!(result.items.is_empty());
        assert_eq!(result.document.custom_toc, Some(Vec::new()));
        assert!(crate::toc::effective_toc(&db, &result.document)?.is_empty());
        let state = stored(&db, &document.id)?;
        assert_eq!(state.custom_json.as_deref(), Some(legacy.as_str()));
        if format == DocumentFormat::Pdf {
            let envelope: Value = serde_json::from_str(state.virtual_json.as_deref().context("missing override")?)?;
            assert_eq!(envelope["version"], 1);
            assert_eq!(envelope["items"], json!([]));
        } else {
            assert_eq!(state.virtual_json.as_deref(), Some(virtual_json.as_str()));
        }
    }
    Ok(())
}

#[test]
fn epub_anchor_survives_effective_toc_and_replace_and_omits_none() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let mut document = AexusDocument::new("EPUB", "book.epub", DocumentFormat::Epub, 2, 0);
    document.updated_at = 1_000.0;
    let mut anchored = item("ch1-sec", 1);
    anchored.anchor = Some("sec-2".into());
    let plain = item("ch1", 0);
    document.custom_toc = Some(vec![plain, anchored]);
    db.upsert_document(&document)?;

    let effective = crate::toc::effective_toc(&db, &document)?;
    assert_eq!(effective[0].anchor, None);
    assert_eq!(effective[1].anchor.as_deref(), Some("sec-2"));

    let snapshot = capture_toc_snapshot(&db, &document.id)?;
    let mut edited = snapshot.items().to_vec();
    edited[1].title = "Renamed Section".into();
    let result = replace_toc_items(&db, snapshot, edited)?;
    assert_eq!(result.items[0].anchor, None);
    assert_eq!(result.items[1].anchor.as_deref(), Some("sec-2"));

    let state = stored(&db, &document.id)?;
    let payload: Value = serde_json::from_str(&state.document_json)?;
    assert!(payload["customToc"][0].get("anchor").is_none());
    assert_eq!(payload["customToc"][1]["anchor"], "sec-2");
    assert_eq!(crate::toc::effective_toc(&db, &result.document)?, result.items);
    Ok(())
}
