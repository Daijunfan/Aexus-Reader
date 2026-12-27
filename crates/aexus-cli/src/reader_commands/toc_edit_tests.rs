use super::{edit_toc, TocEdit};
use aexus_core::{
    models::{AexusDocument, DocumentFormat, TocItem},
    toc::capture_toc_snapshot,
    AexusDatabase,
};
use anyhow::{Context, Result};
use serde_json::{json, Value};

fn item(id: &str, title: &str, page: i32) -> Value {
    json!({"id":id,"title":title,"pageIndex":page,"level":0,"children":[]})
}

fn fixture() -> Result<(AexusDatabase, AexusDocument)> {
    let db = AexusDatabase::open_in_memory()?;
    let mut doc = AexusDocument::new("Outline", "not-opened.pdf", DocumentFormat::Pdf, 3, 0);
    doc.custom_toc = Some(vec![TocItem {
        id: "PAYLOAD".into(),
        title: "Payload".into(),
        page_index: 0,
        level: 0,
        anchor: None,
        children: Vec::new(),
    }]);
    db.upsert_document(&doc)?;
    db.set_kv(
        &format!("custom_toc.{}", doc.id),
        &json!([item("LEGACY", "Legacy", 0)]).to_string(),
    )?;
    Ok((db, doc))
}

fn override_items(db: &AexusDatabase, document: &str, items: Value) -> Result<()> {
    db.set_kv(
        &format!("virtual_toc.v1.{document}"),
        &json!({"version":1,"items":items,"nativeEnvelope":{"keep":true}}).to_string(),
    )
}

fn saved_override(db: &AexusDatabase, document: &str) -> Result<Value> {
    let raw = db
        .get_kv(&format!("virtual_toc.v1.{document}"))?
        .context("missing outline override")?;
    Ok(serde_json::from_str(&raw)?)
}

#[test]
fn add_uses_effective_parent_and_preserves_cli_values() -> Result<()> {
    let (db, doc) = fixture()?;
    override_items(&db, &doc.id, json!([item("ROOT-PARENT", "Parent", 2)]))?;
    let items = edit_toc(
        &db,
        "oUtLiNe",
        TocEdit::Add { title: "  First page  ".into(), page: 0, parent: None },
    )?;
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].id, "ROOT-PARENT");
    assert_eq!(items[1].title, "  First page  ");
    assert_eq!(items[1].page_index, 0);
    let id = uuid::Uuid::parse_str(&items[1].id)?;
    assert_eq!(items[1].id, id.to_string().to_uppercase());

    let items = edit_toc(
        &db,
        &doc.id,
        TocEdit::Add {
            title: "  Child  ".into(),
            page: 1,
            parent: Some("root-p".into()),
        },
    )?;
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].children.len(), 1);
    assert_eq!(items[0].children[0].title, "  Child  ");
    assert_eq!(items[0].children[0].page_index, 1);
    assert_eq!(items[0].children[0].level, 1);
    assert_eq!(items[1].id, id.to_string().to_uppercase());
    Ok(())
}

#[test]
fn rename_and_delete_keep_selectors_and_an_authoritative_empty_tree() -> Result<()> {
    let (db, doc) = fixture()?;
    override_items(&db, &doc.id, json!([item("TARGET-ITEM", "Original", 1)]))?;
    let legacy_key = format!("custom_toc.{}", doc.id);
    let legacy = db.get_kv(&legacy_key)?;
    let items = edit_toc(
        &db,
        &doc.id,
        TocEdit::Rename { item: "target".into(), title: "  Revised  ".into() },
    )?;
    assert_eq!(items[0].id, "TARGET-ITEM");
    assert_eq!(items[0].title, "  Revised  ");
    let items = edit_toc(&db, &doc.id, TocEdit::Delete("target-item".into()))?;
    assert!(items.is_empty());
    assert!(capture_toc_snapshot(&db, &doc.id)?.items().is_empty());
    assert_eq!(saved_override(&db, &doc.id)?["items"], json!([]));
    assert_eq!(db.get_document(&doc.id)?.context("missing document")?.custom_toc, Some(Vec::new()));
    assert_eq!(db.get_kv(&legacy_key)?, legacy);
    Ok(())
}

#[test]
fn indent_and_outdent_keep_moved_subtree_extensions() -> Result<()> {
    let (db, doc) = fixture()?;
    let mut moved = item("MOVED", "Moved", 1);
    moved["nativeItem"] = json!({"keep":"item"});
    let mut child = item("CHILD", "Child", 1);
    child["nativeChild"] = json!({"keep":"child"});
    moved["children"] = json!([child]);
    override_items(&db, &doc.id, json!([item("PARENT", "Parent", 0), moved]))?;

    let items = edit_toc(&db, &doc.id, TocEdit::Indent("moved".into()))?;
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].children[0].id, "MOVED");
    assert_eq!(items[0].children[0].level, 1);
    assert_eq!(items[0].children[0].children[0].level, 2);
    let saved = saved_override(&db, &doc.id)?;
    assert_eq!(saved["items"][0]["children"][0]["nativeItem"]["keep"], "item");
    assert_eq!(saved["items"][0]["children"][0]["children"][0]["nativeChild"]["keep"], "child");
    assert_eq!(saved["nativeEnvelope"]["keep"], true);

    let items = edit_toc(&db, &doc.id, TocEdit::Outdent("moved".into()))?;
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].id, "PARENT");
    assert_eq!(items[1].id, "MOVED");
    assert_eq!(items[1].level, 0);
    assert_eq!(items[1].children[0].level, 1);
    let saved = saved_override(&db, &doc.id)?;
    assert_eq!(saved["items"][1]["nativeItem"]["keep"], "item");
    assert_eq!(saved["items"][1]["children"][0]["nativeChild"]["keep"], "child");
    assert_eq!(saved["nativeEnvelope"]["keep"], true);
    Ok(())
}

#[test]
fn reset_persists_native_empty_outline_and_keeps_legacy_masked() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("outline-free.pdf");
    aexus_core::pdf_engine::generate_blank_notebook_pdf(&path, "blank", 1)?;
    let (db, mut doc) = fixture()?;
    doc.file_path = path.to_string_lossy().into_owned();
    doc.page_count = 1;
    db.upsert_document(&doc)?;
    override_items(&db, &doc.id, json!([item("VIRTUAL", "Virtual", 0)]))?;
    let legacy_key = format!("custom_toc.{}", doc.id);
    let legacy = db.get_kv(&legacy_key)?;

    let items = edit_toc(&db, &doc.id, TocEdit::Reset)?;
    assert!(items.is_empty());
    assert!(capture_toc_snapshot(&db, &doc.id)?.items().is_empty());
    let saved = saved_override(&db, &doc.id)?;
    assert_eq!(saved["version"], 1);
    assert_eq!(saved["items"], json!([]));
    assert_eq!(saved["nativeEnvelope"]["keep"], true);
    assert_eq!(db.get_document(&doc.id)?.context("missing document")?.custom_toc, Some(Vec::new()));
    assert_eq!(db.get_kv(&legacy_key)?, legacy);
    Ok(())
}

#[test]
fn edit_rejects_a_trashed_payload_even_when_the_index_is_active() -> Result<()> {
    let (db, doc) = fixture()?;
    override_items(&db, &doc.id, json!([item("TARGET", "Original", 0)]))?;
    let before = saved_override(&db, &doc.id)?;
    db.with_conn(|connection| {
        connection.execute(
            "UPDATE documents SET payload_json=json_set(payload_json,'$.isTrashed',json('true')) WHERE id=?",
            [&doc.id],
        )?;
        Ok(())
    })?;
    let error = edit_toc(
        &db,
        &doc.id,
        TocEdit::Rename { item: "target".into(), title: "Must not publish".into() },
    ).expect_err("a captured trashed document must remain unavailable to CLI edits");
    assert_eq!(error.to_string(), "select an available PDF document");
    assert_eq!(saved_override(&db, &doc.id)?, before);
    Ok(())
}
