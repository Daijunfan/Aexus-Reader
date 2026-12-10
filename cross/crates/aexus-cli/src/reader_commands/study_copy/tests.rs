use super::*;
use aexus_core::models::{AexusDocument, DocumentFormat, Excerpt, StudySet};
use aexus_mind::{Sheet, Topic};

#[test]
fn clone_retains_shared_documents_and_remaps_live_sources() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = AexusDocument::new("PDF", "shared.pdf", DocumentFormat::Pdf, 1, 17);
    db.upsert_document(&doc)?;
    let source = StudySet::new("Study", vec![doc.id.clone()]);
    let mut root = Topic::new("Source");
    let old_topic = root.id.clone();
    let old_excerpt = fresh();
    root.set_source_metadata(Some(&old_excerpt), Some(&doc.id), Some(0), None);
    let sheet = Sheet::new("Map", root);
    db.create_study_with_workbook(&source, &Workbook::single_sheet(sheet))?;
    let excerpt: Excerpt = serde_json::from_value(
        json!({"id":old_excerpt,"studySetID":source.id,
        "documentID":doc.id,"pageIndex":0,"linkedNodeID":old_topic,"createdAt":1.0,"updatedAt":1.0,"text":"quote",
        "imagePath":"Media/shared-image.png"}),
    )?;
    db.upsert_excerpt(&excerpt)?;
    let result = copy_studies(&db, std::slice::from_ref(&source.id), None, true)?;
    let study = result["studySet"]["id"].as_str().unwrap();
    let (_, book) = db.get_study_workbook(study)?.unwrap();
    let root = &book.sheets[0].root;
    assert_ne!(root.id, old_topic);
    let new_excerpt = root.excerpt_id().unwrap();
    assert_ne!(new_excerpt, old_excerpt.as_str());
    assert_eq!(result["studySet"]["documentIDs"], json!([doc.id]));
    assert_eq!(result["excerptCount"], 1);
    db.with_conn(|c| {
        let raw: String = c.query_row(
            "SELECT payload_json FROM excerpts WHERE id=? AND study_set_id=?",
            params![new_excerpt, study],
            |r| r.get(0),
        )?;
        let copied: Value = serde_json::from_str(&raw)?;
        assert_eq!(copied["linkedNodeID"], root.id.as_str());
        assert_eq!(copied["imagePath"], "Media/shared-image.png");
        let docs: i64 = c.query_row("SELECT count(*) FROM documents", [], |r| r.get(0))?;
        assert_eq!(docs, 1);
        Ok(())
    })?;
    let (_, original) = db.get_study_workbook(&source.id)?.unwrap();
    assert_eq!(original.sheets[0].root.id, old_topic);
    assert_eq!(
        original.sheets[0].root.excerpt_id(),
        Some(old_excerpt.as_str())
    );
    Ok(())
}

#[test]
fn failed_merge_rolls_back_partially_copied_rows() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let a = StudySet::new("First", vec![]);
    let b = StudySet::new("Second", vec![]);
    for s in [&a, &b] {
        db.create_study_with_workbook(
            s,
            &Workbook::single_sheet(Sheet::new("Map", Topic::new("Topic"))),
        )?;
    }
    // Fail at the final workbook insertion, after the copy has created the target study.
    db.with_conn(|c| {
        c.execute_batch(
            "CREATE TRIGGER force_failure BEFORE INSERT ON study_mind_maps
        BEGIN SELECT RAISE(ABORT,'cannot persist workbook'); END",
        )?;
        Ok(())
    })?;
    assert!(copy_studies(&db, &[a.id.clone(), b.id.clone()], Some("Merged"), false).is_err());
    assert_eq!(db.list_study_sets(false)?.len(), 2);
    assert!(db.get_study_workbook(&a.id)?.is_some());
    assert!(db.get_study_workbook(&b.id)?.is_some());
    Ok(())
}
