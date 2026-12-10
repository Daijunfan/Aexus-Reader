use super::*;
use std::collections::HashSet;

fn excerpt(doc: &AexusDocument, text: &str, area: CodableRect) -> Excerpt {
    let mut item = Excerpt::new("", &doc.id, 0, text, 2);
    item.rects.push(area);
    item
}

#[test]
#[ignore = "requires the product PDFium library"]
fn mixed_repeated_pages_keep_full_rotated_crop_and_distinct_inheritance() -> Result<()> {
    let lib = Library::new()?;
    let (db, doc) = (&lib.db, &lib.source);
    let note = annotation(doc)?;
    db.upsert_annotation(&note)?;
    db.upsert_excerpt(&excerpt(doc, "inside", rect(0.2, 0.3, 0.05, 0.1)))?;
    db.upsert_excerpt(&excerpt(doc, "outside", rect(0.8, 0.1, 0.05, 0.1)))?;
    let id_only = Excerpt::new("", &doc.id, 0, "id only", 3);
    db.upsert_excerpt(&id_only)?;
    let guard = lib.guard(doc)?;
    let picked = region(doc, json!({"kind":"annotation", "expected":note}));
    let request = create(&guard, vec![
        page(doc, 1, "pages"),
        picked.clone(),
        page(doc, 0, "contents"),
        region(doc, json!({"kind":"excerpt", "expected":id_only})),
        picked,
    ])?;
    db.patch_document_progress(&doc.id, 1, 0.5, None)?;
    let result = apply_organizer_batch(db, &request)?;
    assert_eq!(result.page_count, 5);
    assert_eq!(Document::load(&result.file_path)?.get_pages().len(), 5);
    let size = crate::pdf_engine::viewport_size(Path::new(&result.file_path), 1)?;
    assert!((size.0 - 180.0).abs() < 0.001 && (size.1 - 120.0).abs() < 0.001);
    let raw = raw_document(db, &result)?;
    let pages = raw["virtualPDF"]["pages"].as_array().context("ordered pages")?;
    let ids: HashSet<_> = pages.iter().filter_map(|p| p["id"].as_str()).collect();
    assert_eq!(ids.len(), 5);
    let order: Vec<_> = pages.iter().filter_map(|p| p["pageIndex"].as_i64()).collect();
    assert_eq!(order, [1, 0, 0, 0, 0]);
    let selections = |i: usize| &pages[i]["sourceSelection"];
    assert_eq!(selections(1), selections(4));
    assert_eq!(selections(2)["kind"], "contents");
    assert_eq!(selections(3)["excerptIDs"], json!([id_only.id]));
    let area: CodableRect = serde_json::from_value(selections(1)["rects"][0].clone())?;
    // Crop [20,60,140,240] at 90° maps this viewport to PDF [50,78,110,132].
    // Express it relative to the full, unrotated MediaBox [-40,-70,200,260].
    assert!(area.is_normalized);
    assert!((area.x - 0.375).abs() < 0.0001);
    assert!((area.y - 148.0 / 330.0).abs() < 0.0001);
    assert!((area.width - 0.25).abs() < 0.0001);
    assert!((area.height - 54.0 / 330.0).abs() < 0.0001);
    let inherited = db.list_excerpts(Some(""), Some(&result.id))?;
    let copies: Vec<_> = inherited.iter().map(|e| (e.page_index, e.text.as_str())).collect();
    assert_eq!(copies, [(1, "inside"), (3, "id only"), (4, "inside")]);
    let err = apply_organizer_batch(db, &request).expect_err("replayed create");
    assert_eq!(err.code, OrganizerErrorCode::Expired);
    close_organizer_source(db, &guard)?;
    Ok(())
}

#[test]
#[ignore = "requires the product PDFium library"]
fn pending_tracks_new_intersections_and_keeps_empty_regions_selective() -> Result<()> {
    let lib = Library::new()?;
    let (db, doc) = (&lib.db, &lib.source);
    let pending = [
        OrganizerPendingRegion {
            logical_page_index: 0, viewport_rects: vec![rect(0.1, 0.1, 0.2, 0.2)],
        },
        OrganizerPendingRegion {
            logical_page_index: 0, viewport_rects: vec![rect(0.7, 0.7, 0.2, 0.2)],
        },
    ];
    let study = crate::models::StudySet::new("Mounted", vec![doc.id.clone()]);
    db.upsert_study_set(&study)?;
    let area = rect(0.15, 0.15, 0.05, 0.05);
    db.upsert_excerpt(&excerpt(doc, "standalone", area))?;
    let request = || -> Result<OrganizerBatch> {
        let snapshot = prepare_organizer_source(db, &doc.id, &study.id, &pending)?;
        let selections = [1, 0].map(|index| {
            region(doc, json!({"kind":"pending", "pendingIndex":index}))
        });
        let mut batch = create(&snapshot.guard, selections.into())?;
        batch.owner_study_set_id.clone_from(&study.id);
        Ok(batch)
    };
    let stale = request()?;
    let mut hit = excerpt(doc, "added later", area);
    hit.study_set_id.clone_from(&study.id);
    db.upsert_excerpt(&hit)?;
    let err = apply_organizer_batch(db, &stale).expect_err("new intersecting record");
    assert_eq!(err.code, OrganizerErrorCode::Conflict);
    let result = apply_organizer_batch(db, &request()?)?;
    let raw = raw_document(db, &result)?;
    let empty = &raw["virtualPDF"]["pages"][0]["sourceSelection"];
    assert_eq!(empty["kind"], "selection");
    assert_eq!(empty["rects"].as_array().context("pending geometry")?.len(), 1);
    assert_eq!(empty["excerptIDs"], json!([]));
    let selected = &raw["virtualPDF"]["pages"][1]["sourceSelection"];
    assert_eq!(selected["excerptIDs"], json!([hit.id]));
    let standalone = db.list_excerpts(Some(""), Some(&result.id))?;
    assert_eq!(standalone.len(), 1);
    assert_eq!(standalone[0].page_index, 1);
    let inherited = db.list_excerpts(Some(&study.id), Some(&result.id))?;
    assert_eq!(inherited.len(), 1);
    assert_eq!(inherited[0].page_index, 1);
    assert_eq!(inherited[0].text, hit.text);
    Ok(())
}
