use super::{item, stored};
use super::super::reset_toc;
use crate::models::{AexusDocument, DocumentFormat};
use crate::AexusDatabase;
use anyhow::{Context, Result};
use lopdf::{content::Content, content::Operation, dictionary, Document, Object, Stream};
use serde_json::{json, Value};
use std::path::Path;

fn write_heading_pdf(path: &Path) -> Result<()> {
    let mut document = Document::with_version("1.5");
    let pages = document.new_object_id();
    let font = document.add_object(dictionary! {
        "Type" => "Font", "Subtype" => "Type1", "BaseFont" => "Helvetica",
    });
    let content = Content {
        operations: vec![
            Operation::new("BT", vec![]),
            Operation::new("Tf", vec![Object::Name(b"F1".to_vec()), 24.into()]),
            Operation::new("Td", vec![50.into(), 700.into()]),
            Operation::new("Tj", vec![Object::string_literal("Chapter 1 Heuristic heading")]),
            Operation::new("ET", vec![]),
        ],
    };
    let contents = document.add_object(Stream::new(dictionary! {}, content.encode()?));
    let page = document.add_object(dictionary! {
        "Type" => "Page", "Parent" => pages, "Contents" => contents,
        "MediaBox" => vec![0.into(), 0.into(), 600.into(), 800.into()],
        "Resources" => dictionary! { "Font" => dictionary! { "F1" => font } },
    });
    document.objects.insert(pages, dictionary! {
        "Type" => "Pages", "Kids" => vec![Object::Reference(page)], "Count" => 1,
    }.into());
    let catalog = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
    document.trailer.set("Root", catalog);
    document.save(path)?;
    Ok(())
}

#[test]
fn reset_publishes_native_empty_outline_without_reviving_heuristic_or_legacy_items() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("outline-free.pdf");
    write_heading_pdf(&path)?;
    let db = AexusDatabase::open_in_memory()?;
    let mut document = AexusDocument::new(
        "Reset", path.to_string_lossy(), DocumentFormat::Pdf, 1, 0,
    );
    document.updated_at = 1_000.0;
    document.custom_toc = Some(vec![item("payload", 0)]);
    db.upsert_document(&document)?;
    let legacy = serde_json::to_string(&[item("legacy", 0)])?;
    db.set_kv(&format!("custom_toc.{}", document.id), &legacy)?;
    db.set_kv(
        &format!("virtual_toc.v1.{}", document.id),
        &json!({"version": 1, "items": [item("virtual", 0)], "nativeEnvelope": true}).to_string(),
    )?;
    let source = crate::toc::load_source_toc(&db, &document)?;
    assert!(source.iter().any(|item| item.title == "Chapter 1 Heuristic heading"));

    let result = reset_toc(&db, &document.id, document.updated_at)?;
    assert!(result.items.is_empty());
    assert_eq!(result.document.custom_toc, Some(Vec::new()));
    assert!(crate::toc::effective_toc(&db, &result.document)?.is_empty());
    let state = stored(&db, &document.id)?;
    assert_eq!(state.custom_json.as_deref(), Some(legacy.as_str()));
    let envelope: Value = serde_json::from_str(state.virtual_json.as_deref().context("missing override")?)?;
    assert_eq!(envelope["version"], 1);
    assert_eq!(envelope["items"], json!([]));
    assert_eq!(envelope["nativeEnvelope"], true);
    Ok(())
}
