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

#[test]
fn preview_and_autosave_compare_the_same_notebook_contents() -> Result<()> {
    use crate::models::{AexusDocument, DocumentFormat};
    use super::{current_version_digest, preview_version_restore, restore_version_if_current, save_document_version};

    let db = AexusDatabase::open_in_memory()?;
    let mut doc = AexusDocument::new("Guide", "/guide.pdf", DocumentFormat::Pdf, 2, 0);
    db.upsert_document(&doc)?;
    let study = StudySet::new("Guide", vec![doc.id.clone()]);
    db.upsert_study_set(&study)?;
    let baseline = current_version_digest(&db, "document", &doc.id)?;
    assert!(list_versions(&db, None)?.is_empty());
    let version = save_document_version(&db, &doc.id, "manual", "")?;
    assert_eq!(baseline, version.digest);
    assert_eq!(current_version_digest(&db, "study", &study.id)?,
        save_study_version(&db, &study.id, "manual", "")?.digest);
    let preview = preview_version_restore(&db, &version.id)?;
    assert_eq!(preview.current_digest, baseline);
    doc.bookmarks.push(1);
    db.upsert_document(&doc)?;
    let edited = current_version_digest(&db, "document", &doc.id)?;
    assert_ne!(edited, baseline);
    assert!(preview_version_restore(&db, &version.id)?.summary.contains("书签"));
    assert!(restore_version_if_current(&db, &version.id, Some(&baseline)).is_err());
    assert_eq!(list_versions(&db, Some(&doc.id))?.len(), 1);
    restore_version_if_current(&db, &version.id, Some(&edited))?;
    assert_eq!(current_version_digest(&db, "document", &doc.id)?, baseline);
    Ok(())
}

#[test]
fn restore_deleted_study_guards_recreation_and_skips_missing_safety_copy() -> Result<()> {
    use super::{preview_version_restore, restore_version_if_current};
    let db = AexusDatabase::open_in_memory()?;
    let study = db.create_study_set("Original".into(), vec![], None)?;
    let version = save_study_version(&db, &study.id, "manual", "before deletion")?;
    db.delete_study_set(&study.id, true)?;
    assert!(save_study_version(&db, &study.id, "manual", "").is_err());
    let missing = preview_version_restore(&db, &version.id)?;
    assert!(missing.missing_study);
    let mut recreated = study.clone();
    recreated.title = "Newer".into();
    db.upsert_study_set(&recreated)?;
    assert!(restore_version_if_current(&db, &version.id, Some(&missing.current_digest)).is_err());
    assert_eq!(db.get_study_set(&study.id)?.unwrap().title, "Newer");
    db.delete_study_set(&study.id, true)?;
    let preview = preview_version_restore(&db, &version.id)?;
    restore_version_if_current(&db, &version.id, Some(&preview.current_digest))?;
    assert_eq!(db.get_study_set(&study.id)?.unwrap().title, "Original");
    assert_eq!(list_versions(&db, Some(&study.id))?.len(), 1);
    Ok(())
}

#[test]
fn versions_keep_navigation_and_refuse_to_restore_deleted_document_links() -> Result<()> {
    use super::{current_version_digest, preview_version_restore};
    use crate::models::{AexusDocument, DocumentFormat, StudyViewMode};
    let db = AexusDatabase::open_in_memory()?;
    let a = AexusDocument::new("A", "/a.pdf", DocumentFormat::Pdf, 1, 0);
    let b = AexusDocument::new("B", "/b.pdf", DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&a)?;
    db.upsert_document(&b)?;
    let parent = db.create_folder("Parent".into(), None)?;
    let folder = db.create_folder("Folder".into(), Some(parent.id.clone()))?;
    let mut study = db.create_study_set("Original".into(), vec![a.id.clone(), b.id.clone()], Some(folder.id.clone()))?;
    let original = save_study_version(&db, &study.id, "manual", "")?;
    study.active_document_id = Some(b.id.clone());
    study.split_ratio = 0.7;
    study.view_mode = StudyViewMode::DocOnly;
    db.update_study_set(study.clone())?;
    assert_eq!(original.digest, current_version_digest(&db, "study", &study.id)?);
    db.delete_folder(&folder.id)?;
    restore_version(&db, &original.id)?;
    let restored = db.get_study_set(&study.id)?.unwrap();
    assert_eq!(restored.active_document_id, Some(b.id.clone()));
    assert_eq!(restored.split_ratio, 0.7);
    assert_eq!(restored.view_mode, StudyViewMode::DocOnly);
    assert_eq!(restored.folder_id, Some(parent.id));
    db.delete_document(&b.id, true)?;
    assert!(preview_version_restore(&db, &original.id).is_err());
    assert!(restore_version(&db, &original.id).is_err());
    assert!(!db.get_study_set(&study.id)?.unwrap().document_ids.contains(&b.id));
    Ok(())
}

#[test]
fn restore_token_distinguishes_trashed_and_deleted_owners_and_rebuilds_text() -> Result<()> {
    use super::{
        current_version_digest, preview_version_restore, restore_version_if_current, save_document_version,
    };

    let temp = tempfile::tempdir()?;
    let db = AexusDatabase::open(temp.path().join("reader.sqlite"))?;
    let input = temp.path().join("chapter.md");
    std::fs::write(&input, "# Introduction\n\nRecoverabletext")?;
    let doc = crate::import::import_local_document(&db, &input, None)?;
    let study = db.create_study_set("Finding".into(), vec![], None)?;
    for saved in [
        save_document_version(&db, &doc.id, "manual", "")?,
        save_study_version(&db, &study.id, "manual", "")?,
    ] {
        let is_doc = saved.owner_kind == "document";
        let digest = || current_version_digest(&db, &saved.owner_kind, &saved.owner_id);
        let original = digest()?;
        if is_doc {
            db.delete_document(&doc.id, false)?;
        } else {
            db.delete_study_set(&study.id, false)?;
        }
        let trash = digest()?;
        assert_ne!(original, trash);
        let preview = preview_version_restore(&db, &saved.id)?;
        assert_eq!(preview.current_digest, trash);
        assert!(preview.summary.contains("回收站"));
        assert!(restore_version_if_current(&db, &saved.id, Some(&original)).is_err());
        db.empty_trash_partial()?;
        let missing = preview_version_restore(&db, &saved.id)?;
        assert_eq!(missing.missing_document, is_doc);
        assert_eq!(missing.missing_study, !is_doc);
        assert_eq!(digest()?, missing.current_digest);
        assert_ne!(digest()?, trash);
        assert_ne!(digest()?, original);
        assert!(restore_version_if_current(&db, &saved.id, Some(&original)).is_err());
        if is_doc {
            assert!(db.search_full_text("Recoverabletext", 10)?.is_empty());
        }
        restore_version_if_current(&db, &saved.id, Some(&missing.current_digest))?;
        assert_eq!(list_versions(&db, Some(&saved.owner_id))?.len(), 1);
        assert_eq!(db.search_full_text("Recoverabletext", 10)?.len(), 1);
    }
    Ok(())
}

#[test]
fn study_restore_maps_pdf_occurrences_and_rejects_removed_pages() -> Result<()> {
    use super::{preview_version_restore, restore_version_if_current};
    use crate::models::{
        AexusDocument, DocumentFormat, Excerpt, PdfExtendedNote, VirtualPdfLayout, VirtualPdfPage,
    };
    use serde_json::json;
    let db = AexusDatabase::open_in_memory()?;
    let mut doc = AexusDocument::new("Virtual", "/mock/virtual.pdf", DocumentFormat::Pdf, 2, 0);
    doc.virtual_pdf = Some(VirtualPdfLayout {
        pages: (0..2)
            .map(|n| VirtualPdfPage {
                id: format!("page-{n}"),
                document_id: "source".into(),
                page_index: n,
                source_excerpt_ids: vec![],
            })
            .collect(),
    });
    db.upsert_document(&doc)?;
    let study = db.create_study_set("A".into(), vec![doc.id.clone()], None)?;
    let note = db.save_extended_note_checked(PdfExtendedNote {
        document_id: doc.id.clone(),
        study_set_id: study.id.clone(),
        page_index: 1,
        ..Default::default()
    })?;
    let excerpt = Excerpt::new(&study.id, &doc.id, 1, "Oldanchor", 0);
    db.with_transaction(|conn| crate::db::write_excerpt(conn, &excerpt))?;
    let (rev, mut book) = db.get_study_workbook(&study.id)?.unwrap();
    book.sheets[0]
        .root
        .extras
        .insert("aexusDocumentID".to_string(), json!(doc.id));
    book.sheets[0]
        .root
        .extras
        .insert("aexusPageIndex".to_string(), json!(1));
    db.save_study_workbook(&study.id, &book, Some(rev))?;
    let version = save_study_version(&db, &study.id, "manual", "")?;
    let edited = db.save_extended_note_checked(note)?;
    doc.virtual_pdf.as_mut().unwrap().pages.reverse();
    db.with_transaction(|conn| crate::db::write_document(conn, &doc))?;
    let preview = preview_version_restore(&db, &version.id)?;
    restore_version_if_current(&db, &version.id, Some(&preview.current_digest))?;
    let restored = db.list_extended_notes(&study.id, &doc.id)?.pop().unwrap();
    assert_eq!(restored.page_index, 0);
    assert!(restored.revision > edited.revision);
    assert!(db.save_extended_note_checked(edited).is_err());
    assert_eq!(
        db.get_study_workbook(&study.id)?.unwrap().1.sheets[0].root.extras["aexusPageIndex"],
        0
    );
    assert_eq!(db.search_full_text("Oldanchor", 10)?[0].page_index, Some(0));
    doc.virtual_pdf.as_mut().unwrap().pages.remove(0);
    doc.page_count = 1;
    db.with_transaction(|conn| crate::db::write_document(conn, &doc))?;
    assert!(preview_version_restore(&db, &version.id).is_err());
    assert!(restore_version(&db, &version.id).is_err());
    assert_eq!(db.list_extended_notes(&study.id, &doc.id)?[0], restored);
    Ok(())
}
