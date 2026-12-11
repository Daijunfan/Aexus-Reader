use super::{list_versions, restore_version, save_study_version, AexusDatabase, Flashcard, StudySet};
use aexus_review::ReviewRating;
use anyhow::Result;

#[test]
fn legacy_restore_removes_omitted_native_ocr_only_in_the_restored_study() -> Result<()> {
    use super::{restore_legacy, StudyVersionSnapshot};
    use crate::models::{AexusDocument, DocumentFormat, Excerpt};
    use rusqlite::params;

    let db = AexusDatabase::open_in_memory()?;
    let doc = AexusDocument::new("Guide", "/guide.pdf", DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&doc)?;
    let study = StudySet::new("restore", vec![doc.id.clone()]);
    let other = StudySet::new("untouched", vec![doc.id.clone()]);
    db.upsert_study_set(&study)?;
    db.upsert_study_set(&other)?;
    let old = Excerpt::new(&study.id, &doc.id, 0, "retiredocr", 0);
    let restored = Excerpt::new(&study.id, &doc.id, 0, "restoredtext", 0);
    db.with_transaction(|conn| {
        crate::db::write_excerpt(conn, &old)?;
        conn.execute("UPDATE aexus_fts SET entity_kind='ocrText' WHERE entity_id=?1", [&old.id])?;
        for (id, owner, body) in [
            ("other-note".to_owned(), Some(other.id.as_str()), "siblingocr"),
            ("loose-note".to_owned(), Some(""), "looseocr"),
            (format!("{}#ocr0", doc.id), None, "pageocr"),
        ] {
            conn.execute(
                "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,body)
                 VALUES('ocrText',?1,?2,?3,0,?4)",
                params![id, owner, doc.id, body],
            )?;
        }
        Ok(())
    })?;
    assert_eq!(db.search_full_text("retiredocr", 10)?.len(), 1);
    let snapshot = StudyVersionSnapshot {
        study_set: study, workbook: None, excerpts: vec![restored], annotations: vec![],
        extended_notes: vec![], flashcards: vec![],
    };
    db.with_transaction(|conn| restore_legacy(conn, &snapshot))?;
    assert!(db.search_full_text("retiredocr", 10)?.is_empty());
    for term in ["restoredtext", "siblingocr", "looseocr", "pageocr"] {
        assert_eq!(db.search_full_text(term, 10)?.len(), 1, "{term}");
    }
    Ok(())
}

#[test]
fn study_restore_invalidates_only_its_review_undo_and_rolls_back_on_failure() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("restore", vec![]);
    let other = StudySet::new("untouched", vec![]);
    db.upsert_study_set(&study)?;
    db.upsert_study_set(&other)?;
    let card = Flashcard::new(&study.id, "deck", "first", "q", "a");
    let sibling = Flashcard::new(&other.id, "deck", "second", "q", "a");
    db.upsert_flashcard(&card)?;
    db.upsert_flashcard(&sibling)?;

    let saved = db.rate_flashcard(&card.id, ReviewRating::Good, 100)?;
    let version = save_study_version(&db, &study.id, "manual", "")?;
    let later = db.rate_flashcard(&card.id, ReviewRating::Easy, 100)?;
    let outside = db.rate_flashcard(&sibling.id, ReviewRating::Good, 100)?;

    // Fail after undo invalidation and before the replacement card is installed.
    db.with_conn(|conn| {
        conn.execute_batch(
            "CREATE TEMP TRIGGER reject_restore BEFORE DELETE ON flashcards
             BEGIN SELECT RAISE(ABORT, 'reject restore'); END;",
        )?;
        Ok(())
    })?;
    assert!(restore_version(&db, &version.id).is_err());
    assert_eq!(list_versions(&db, Some(&study.id))?.len(), 1);
    db.with_conn(|conn| {
        conn.execute_batch("DROP TRIGGER reject_restore")?;
        let exists: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM review_undo WHERE log_id=?)",
            [&later.review_log.id],
            |row| row.get(0),
        )?;
        assert!(exists);
        Ok(())
    })?;

    restore_version(&db, &version.id)?;
    let logs = db.list_review_logs(Some(&study.id))?;
    assert_eq!(logs.len(), 1);
    assert_eq!(logs[0].id, saved.review_log.id);
    assert_eq!(db.get_flashcard(&card.id)?.unwrap().reps, saved.updated_card.reps);
    db.with_conn(|conn| {
        let remaining: i64 = conn.query_row(
            "SELECT COUNT(*) FROM review_undo WHERE card_id=?",
            [&card.id],
            |row| row.get(0),
        )?;
        assert_eq!(remaining, 0);
        Ok(())
    })?;
    assert!(db.undo_flashcard_rating(&saved.review_log.id).is_err());
    assert_eq!(db.undo_flashcard_rating(&outside.review_log.id)?.reps, 0);
    Ok(())
}
