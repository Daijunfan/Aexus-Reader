use super::{
    choice, document, input, publication_counts, set_trash, study_row, AexusDatabase,
};
use crate::models::{StudySet, StudyViewMode};
use anyhow::Result;
use rusqlite::params;
use serde_json::{json, Value};

#[test]
fn selection_delta_merges_external_changes_and_preserves_unknown_metadata() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let a = document(&db, "A")?;
    let b = document(&db, "B")?;
    let c = document(&db, "C")?;
    let d = document(&db, "D")?;
    let external = document(&db, "External")?;
    let study = db.create_study_set("Draft".into(), vec![a.id.clone(), b.id.clone()], None)?;
    let changes = [
        choice(&a.id, false), choice(&c.id, true), choice(&d.id, true),
        choice(&c.id, false), choice(&c.id, true),
    ];
    // Another window removes B, adds External, and changes unrelated metadata.
    db.with_transaction(|conn| {
        conn.execute(
            "UPDATE study_sets SET title='External title',updated_at=?1,
             payload_json=json_set(payload_json,'$.title','External title',
             '$.documentIDs',json(?2),'$.viewMode','docOnly','$.updatedAt',json(?3),
             '$.vendor',json(?4)) WHERE id=?5",
            params![
                4_000_000_000_000.0_f64,
                serde_json::to_string(&[a.id.as_str(), external.id.as_str(), "missing", external.id.as_str()])?,
                "4000000000000.0",
                json!({"nested": {"keep": [1, "value", null]}}).to_string(),
                study.id,
            ],
        )?;
        Ok(())
    })?;
    let before = study_row(&db, &study.id)?;
    let saved = db.apply_study_document_selection(&study.id, &changes)?;
    assert_eq!(
        saved.document_ids,
        vec![external.id.clone(), "missing".into(), c.id.clone(), d.id.clone()],
    );
    assert_eq!(saved.active_document_id.as_deref(), Some(external.id.as_str()));
    assert_eq!(saved.view_mode, StudyViewMode::DocOnly);
    assert!(saved.updated_at > before.1);
    assert_eq!(db.get_study_set(&study.id)?, Some(saved.clone()));
    let after = study_row(&db, &study.id)?;
    assert_eq!(after.1, saved.updated_at);
    let mut before: Value = serde_json::from_str(&before.0)?;
    let mut after: Value = serde_json::from_str(&after.0)?;
    for value in [&mut before, &mut after] {
        if let Value::Object(object) = value {
            for key in ["documentIDs", "activeDocumentID", "updatedAt"] {
                object.remove(key);
            }
        }
    }
    assert_eq!(after, before);
    Ok(())
}

#[test]
fn selection_preserves_untouched_unreadable_ids_and_does_not_write_noop() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let a = document(&db, "A")?;
    let b = document(&db, "B")?;
    let indexed_trash = document(&db, "Indexed trash")?;
    let payload_trash = document(&db, "Payload trash")?;
    set_trash(&db, "documents", &indexed_trash.id, true, false)?;
    set_trash(&db, "documents", &payload_trash.id, false, true)?;
    let mut study = StudySet::new("Unchanged", vec!["missing".into(), a.id.clone(), b.id.clone()]);
    study.active_document_id = Some(b.id.clone());
    study.view_mode = StudyViewMode::DocOnly;
    db.upsert_study_set(&study)?;
    let before = study_row(&db, &study.id)?;
    let saved = db.apply_study_document_selection(&study.id, &[
        choice(&a.id, false), choice(&a.id, true), choice("missing", true),
        choice(&indexed_trash.id, true), choice(&payload_trash.id, true),
        choice("absent", true), choice("absent", false),
    ])?;
    assert_eq!(saved, study);
    assert_eq!(study_row(&db, &study.id)?, before);

    set_trash(&db, "documents", &b.id, true, false)?;
    let saved = db.apply_study_document_selection(&study.id, &[])?;
    assert_eq!(saved.document_ids, study.document_ids);
    assert_eq!(saved.active_document_id.as_deref(), Some(a.id.as_str()));
    set_trash(&db, "documents", &a.id, false, true)?;
    let saved = db.apply_study_document_selection(&study.id, &[])?;
    assert_eq!(saved.document_ids, study.document_ids);
    assert_eq!(saved.active_document_id, None);
    assert_eq!(saved.view_mode, StudyViewMode::DocOnly);
    let before = study_row(&db, &study.id)?;
    db.apply_study_document_selection(&study.id, &[])?;
    assert_eq!(study_row(&db, &study.id)?, before);
    Ok(())
}

#[test]
fn missing_or_trashed_parent_rejects_selection_without_writes() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = document(&db, "Document")?;
    for (indexed, payload) in [(true, false), (false, true)] {
        let study = StudySet::new("Unavailable", Vec::new());
        db.upsert_study_set(&study)?;
        set_trash(&db, "study_sets", &study.id, indexed, payload)?;
        let before = study_row(&db, &study.id)?;
        let error = db.apply_study_document_selection(&study.id, &[choice(&doc.id, true)])
            .expect_err("trashed study");
        assert_eq!(error.to_string(), "学习集已删除或移入回收站，无法保存关联文档");
        assert_eq!(study_row(&db, &study.id)?, before);
    }
    assert!(db.apply_study_document_selection("missing", &[]).is_err());
    Ok(())
}

#[test]
fn failed_final_read_rolls_back_the_selection_and_scalar_timestamp() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = document(&db, "Document")?;
    let study = db.create_study_set("Before".into(), Vec::new(), None)?;
    let before = study_row(&db, &study.id)?;
    let counts = publication_counts(&db)?;
    db.with_conn(|conn| {
        conn.execute_batch(
            "CREATE TRIGGER lose_changed_study AFTER UPDATE OF payload_json ON study_sets
             BEGIN DELETE FROM study_sets WHERE id=NEW.id; END;",
        )?;
        Ok(())
    })?;
    let error = db.apply_study_document_selection(&study.id, &[choice(&doc.id, true)])
        .expect_err("post-update read must fail");
    assert_eq!(error.to_string(), "学习集已删除或移入回收站，无法保存关联文档");
    assert_eq!(study_row(&db, &study.id)?, before);
    assert_eq!(publication_counts(&db)?, counts);
    Ok(())
}

#[test]
fn unadvanceable_timestamp_and_mismatched_record_ids_cannot_publish() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = document(&db, "Document")?;
    let mut study = StudySet::new("Time limit", Vec::new());
    study.updated_at = f64::MAX;
    db.upsert_study_set(&study)?;
    let before = study_row(&db, &study.id)?;
    assert!(db.apply_study_document_selection(&study.id, &[choice(&doc.id, true)]).is_err());
    assert_eq!(study_row(&db, &study.id)?, before);

    db.with_transaction(|conn| {
        conn.execute(
            "UPDATE documents SET payload_json=json_set(payload_json,'$.id','other') WHERE id=?1",
            [&doc.id],
        )?;
        Ok(())
    })?;
    let mut request = input("Wrong document identity");
    request.document_ids.push(doc.id.clone());
    let counts = publication_counts(&db)?;
    assert_eq!(
        db.create_study_set_configured(request).expect_err("mismatched document").to_string(),
        "文档记录标识不一致",
    );
    assert_eq!(publication_counts(&db)?, counts);
    db.with_transaction(|conn| {
        conn.execute(
            "UPDATE study_sets SET payload_json=json_set(payload_json,'$.id','other') WHERE id=?1",
            [&study.id],
        )?;
        Ok(())
    })?;
    let before = study_row(&db, &study.id)?;
    assert_eq!(
        db.apply_study_document_selection(&study.id, &[]).expect_err("mismatched study").to_string(),
        "学习集记录标识不一致",
    );
    assert_eq!(study_row(&db, &study.id)?, before);
    Ok(())
}
