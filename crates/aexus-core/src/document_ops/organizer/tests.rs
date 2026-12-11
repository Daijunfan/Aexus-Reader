//! Real file-backed libraries isolate managed output and exercise connection-local guards.
use super::{
    apply_organizer_batch, close_organizer_source, prepare_organizer_source, OrganizerBatch,
    OrganizerErrorCode, OrganizerPendingRegion, OrganizerSourceGuard,
};
use crate::models::{AexusDocument, CodableRect, DocumentFormat, Excerpt, PageAnnotation};
use crate::AexusDatabase;
use anyhow::{Context, Result};
use lopdf::{dictionary, Document, Object};
use serde_json::{json, Value};
use std::path::Path;

mod bindings;
mod guards;
mod publication;
mod regions;

struct Library {
    db: AexusDatabase,
    source: AexusDocument,
    target: AexusDocument,
    _root: tempfile::TempDir,
}

impl Library {
    fn new() -> Result<Self> {
        let root = tempfile::tempdir()?;
        let db = AexusDatabase::open(root.path().join("reader.sqlite"))?;
        let source = rotated_pdf(&db, "Source", 2)?;
        let target = rotated_pdf(&db, "Target", 1)?;
        Ok(Self { db, source, target, _root: root })
    }

    fn guard(&self, doc: &AexusDocument) -> Result<OrganizerSourceGuard> {
        let snapshot = prepare_organizer_source(&self.db, &doc.id, "", &[])?;
        assert_eq!(snapshot.document.id, doc.id);
        Ok(snapshot.guard)
    }
}

fn rotated_pdf(db: &AexusDatabase, title: &str, count: i32) -> Result<AexusDocument> {
    let path = db.storage_root().join(format!("{title}.pdf"));
    let mut pdf = Document::with_version("1.5");
    let pages = pdf.new_object_id();
    let mut kids = Vec::new();
    for _ in 0..count {
        let page = pdf.add_object(dictionary! {
            "Type" => "Page", "Parent" => pages, "Resources" => dictionary! {},
            "MediaBox" => vec![(-40).into(), (-70).into(), 200.into(), 260.into()],
            "CropBox" => vec![20.into(), 60.into(), 140.into(), 240.into()],
            "Rotate" => 90
        });
        kids.push(Object::Reference(page));
    }
    pdf.objects.insert(pages, dictionary! {
        "Type" => "Pages", "Count" => count, "Kids" => kids
    }.into());
    let root = pdf.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
    pdf.trailer.set("Root", root);
    pdf.save(&path)?;
    let doc = AexusDocument::new(
        title, path.to_string_lossy(), DocumentFormat::Pdf, count,
        i64::try_from(path.metadata()?.len())?,
    );
    db.upsert_document(&doc)?;
    Ok(doc)
}

fn rect(x: f64, y: f64, width: f64, height: f64) -> CodableRect {
    CodableRect { x, y, width, height, is_normalized: true }
}

fn annotation(doc: &AexusDocument) -> Result<PageAnnotation> {
    Ok(serde_json::from_value(json!({
        "id": uuid::Uuid::new_v4().to_string(), "studySetID": "", "documentID": doc.id,
        "pageIndex": 0, "kind": "rect", "rect": rect(0.1, 0.25, 0.3, 0.5), "createdAt": 4.0
    }))?)
}

fn page(doc: &AexusDocument, index: i32, kind: &str) -> Value {
    json!({"documentID":doc.id, "firstPage":index, "lastPage":index, "kind":kind})
}

fn region(doc: &AexusDocument, source: Value) -> Value {
    let mut selection = page(doc, 0, "selection");
    selection["regionSource"] = source;
    selection
}

fn create(guard: &OrganizerSourceGuard, selections: Vec<Value>) -> Result<OrganizerBatch> {
    Ok(serde_json::from_value(json!({
        "ownerStudySetID": "", "sources": [guard], "selections": selections,
        "destination": {"kind":"create", "title":"Organized"}
    }))?)
}

fn raw_document(db: &AexusDatabase, doc: &AexusDocument) -> Result<Value> {
    db.with_conn(|conn| {
        let raw: String = conn.query_row(
            "SELECT payload_json FROM documents WHERE id=?1", [&doc.id], |row| row.get(0),
        )?;
        Ok(serde_json::from_str(&raw)?)
    })
}
