use super::*;
use crate::fold_export::{fixtures, plan};
use crate::models::{AexusDocument, DocumentFormat, PdfReadingFold, PdfReadingFoldBand};
use lopdf::{dictionary, Document};
use serde_json::json;

#[test]
fn inherited_page_geometry_keeps_folded_note_anchors_top_down() -> Result<()> {
    let mut doc = Document::new();
    let parent = doc.add_object(dictionary! {
        "Type"=>"Pages", "MediaBox"=>vec![10.into(),20.into(),610.into(),820.into()],
        "CropBox"=>vec![110.into(),120.into(),510.into(),720.into()],
    });
    let page = doc.add_object(dictionary! { "Type"=>"Page", "Parent"=>parent });
    for (rotation, width, height, top) in [
        (0,400.,600.,500.), (90,600.,400.,50.),
        (180,400.,600.,100.), (270,600.,400.,350.),
    ] {
        doc.get_dictionary_mut(parent)?.set("Rotate", rotation);
        let geometry = PdfPageGeometry::read(&doc, page)?;
        assert_eq!((geometry.w, geometry.h), (width, height));
        assert_eq!(note_y(&geometry, &json!({"anchor":{"x":0.25,"y":0.25}})), top);
        assert_eq!(note_y(&geometry, &json!({"anchorY":0.25})), height / 4.);
    }
    Ok(())
}

#[test]
fn retained_notes_reindex_only_included_bands_and_keep_unknown_fields() -> Result<()> {
    let original = AexusDatabase::open_in_memory()?;
    let document = AexusDocument::new("book", "source.pdf", DocumentFormat::Pdf, 2, 0);
    original.upsert_document(&document)?;
    let stage = AexusDatabase::open_in_memory()?;
    stage.upsert_document(&document)?;
    let work = PdfExportWork::default();
    let snapshot = Snapshot::capture(&original, &fixtures::request(&document.id, "out.pdf"), &work)?;
    let fold = PdfReadingFold {
        id: "fold".into(), title: "selected".into(), chapter_id: None, collapsed: false,
        bands: vec![PdfReadingFoldBand { page_index: 1, from: 0.5, to: 1. }],
    };
    let pages = plan::build(&fixtures::pdf(100, 200, 2), &[fold], true, &work)?;
    let notes = vec![
        json!({"id":"kept","pageIndex":1,"anchorY":0.75,"revision":4,"blocks":[],"future":{"flag":true}}),
        json!({"id":"outside-band","pageIndex":1,"anchorY":0.25,"blocks":[]}),
        json!({"id":"outside-page","pageIndex":0,"anchorY":0.75,"blocks":[]}),
    ];
    let count = retain(&snapshot, &stage, &pages, notes, &mut SourceFiles::default(), &work)?;
    assert_eq!(count, 1);
    let (page, revision, raw): (i64, i64, String) = stage.with_conn(|conn| Ok(conn.query_row(
        "SELECT page_index,revision,payload_json FROM pdf_extended_notes WHERE id='kept'", [],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
    )?))?;
    let note: Value = serde_json::from_str(&raw)?;
    assert_eq!((page, revision), (0, 4));
    assert_eq!(note["anchorY"], json!(0.5));
    assert_eq!(note["future"], json!({"flag":true}));
    Ok(())
}
