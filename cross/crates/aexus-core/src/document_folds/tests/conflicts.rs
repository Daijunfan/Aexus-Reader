use super::*;

#[test]
fn stale_source_or_target_guards_reject_without_touching_the_current_row() -> Result<()> {
    for change in ["indexTrash", "payloadTrash", "path", "indexPath", "format", "indexFormat",
        "pageCount", "virtualPDF", "id", "fold", "unknownFold", "badType", "badJson"] {
        let Fixture { db, document, _directory } = fixture()?;
        let snapshot = capture_fold_snapshot(&db, &document.id, "first")?;
        let mut raw = payload(&db, &document.id)?;
        match change {
            "payloadTrash" => raw["isTrashed"] = json!(true),
            "path" => raw["filePath"] = json!("replaced.pdf"),
            "format" => raw["format"] = json!("markdown"),
            "pageCount" => raw["pageCount"] = json!(4),
            "virtualPDF" => raw["virtualPDF"] = json!({"pages": [], "sourceVersions": {"new": 1}}),
            "id" => raw["id"] = json!("different-document"),
            "fold" => raw["pdfReadingFolds"][0]["title"] = json!("Changed elsewhere"),
            "unknownFold" => raw["pdfReadingFolds"][0]["nativeRevision"] = json!(u64::MAX),
            "badType" => raw["pageCount"] = json!({"not": "a page count"}),
            _ => {}
        }
        replace_payload(&db, &document.id, &raw)?;
        db.with_conn(|conn| {
            let sql = match change {
                "indexTrash" => Some("UPDATE documents SET is_trashed=1 WHERE id=?1"),
                "indexPath" => Some("UPDATE documents SET file_path='elsewhere.pdf' WHERE id=?1"),
                "indexFormat" => Some("UPDATE documents SET format='markdown' WHERE id=?1"),
                "badJson" => Some("UPDATE documents SET payload_json='{' WHERE id=?1"),
                _ => None,
            };
            if let Some(sql) = sql { conn.execute(sql, [&document.id])?; }
            Ok(())
        })?;
        let before = state(&db, &document.id)?;
        conflict(upsert_fold(&db, &snapshot.expected, fold("first", 1)))?;
        conflict(remove_fold(&db, &snapshot.expected))?;
        assert_eq!(state(&db, &document.id)?, before, "{change}");
    }
    let Fixture { db, document, _directory } = fixture()?;
    let snapshot = capture_fold_snapshot(&db, &document.id, "first")?;
    db.with_conn(|conn| {
        conn.execute("DELETE FROM documents WHERE id=?1", [&document.id])?;
        Ok(())
    })?;
    conflict(upsert_fold(&db, &snapshot.expected, fold("first", 0)))?;
    assert!(db.get_document(&document.id)?.is_none());
    Ok(())
}

#[test]
fn id_and_chapter_collisions_require_explicit_targeting() -> Result<()> {
    let Fixture { db, document, _directory } = fixture()?;
    let upper = "12345678-1234-4ABC-8DEF-123456789ABC";
    let lower = upper.to_ascii_lowercase();
    let pending = capture_fold_snapshot(&db, &document.id, &lower)?;
    let racing = capture_fold_snapshot(&db, &document.id, upper)?;
    upsert_fold(&db, &racing.expected, fold(upper, 0))?;
    let before = state(&db, &document.id)?;
    conflict(upsert_fold(&db, &pending.expected, fold(&lower, 1)))?;
    assert_eq!(state(&db, &document.id)?, before);
    let existing = capture_fold_snapshot(&db, &document.id, &lower)?;
    let mut changed = fold(&lower, 1);
    changed.chapter_id = Some("chapter".into());
    assert!(upsert_fold(&db, &existing.expected, changed).is_err());
    assert_eq!(state(&db, &document.id)?, before);
    let mut changed = fold(&lower, 1);
    changed.title = "Case-preserving update".into();
    let updated = upsert_fold(&db, &existing.expected, changed)?;
    assert_eq!(updated.pdf_reading_folds.context("missing folds")?[2].id, upper);

    let chapter = capture_fold_snapshot(&db, &document.id, "chapter-fold")?;
    let mut chapter_fold = fold("chapter-fold", 0);
    chapter_fold.chapter_id = Some("chapter".into());
    upsert_fold(&db, &chapter.expected, chapter_fold)?;
    let duplicate = capture_fold_snapshot(&db, &document.id, "duplicate")?;
    let mut draft = fold("duplicate", 1);
    draft.chapter_id = Some("chapter".into());
    let before = state(&db, &document.id)?;
    conflict(upsert_fold(&db, &duplicate.expected, draft))?;
    assert_eq!(state(&db, &document.id)?, before);

    let mut duplicated = payload(&db, &document.id)?;
    duplicated["pdfReadingFolds"][0]["chapterID"] = json!("chapter");
    replace_payload(&db, &document.id, &duplicated)?;
    let existing_chapter = capture_fold_snapshot(&db, &document.id, "chapter-fold")?;
    let mut same = fold("chapter-fold", 0);
    same.chapter_id = Some("chapter".into());
    let before = state(&db, &document.id)?;
    conflict(upsert_fold(&db, &existing_chapter.expected, same))?;
    assert_eq!(state(&db, &document.id)?, before);

    // Non-UUID legacy identifiers retain exact-string behavior.
    let distinct = capture_fold_snapshot(&db, &document.id, "FIRST")?;
    upsert_fold(&db, &distinct.expected, fold("FIRST", 0))?;
    let mut raw = payload(&db, &document.id)?;
    raw["pdfReadingFolds"].as_array_mut().context("missing folds")?
        .push(serde_json::to_value(fold(&lower, 0))?);
    replace_payload(&db, &document.id, &raw)?;
    conflict(capture_fold_snapshot(&db, &document.id, upper))?;
    Ok(())
}

#[test]
fn every_band_is_validated_before_any_publication() -> Result<()> {
    let Fixture { db, document, _directory } = fixture()?;
    let snapshot = capture_fold_snapshot(&db, &document.id, "first")?;
    let before = state(&db, &document.id)?;
    let invalid = [
        PdfReadingFoldBand { page_index: -1, from: 0.0, to: 1.0 },
        PdfReadingFoldBand { page_index: 3, from: 0.0, to: 1.0 },
        PdfReadingFoldBand { page_index: 0, from: f64::NAN, to: 1.0 },
        PdfReadingFoldBand { page_index: 0, from: 0.0, to: f64::INFINITY },
        PdfReadingFoldBand { page_index: 0, from: -0.1, to: 1.0 },
        PdfReadingFoldBand { page_index: 0, from: 0.0, to: 1.1 },
        PdfReadingFoldBand { page_index: 0, from: 0.8, to: 0.2 },
        PdfReadingFoldBand { page_index: 0, from: 0.0, to: 0.0049 },
    ];
    for band in invalid {
        let mut draft = fold("first", 1);
        draft.bands.push(band);
        assert!(upsert_fold(&db, &snapshot.expected, draft).is_err());
        assert_eq!(state(&db, &document.id)?, before);
    }
    let mut empty = fold("first", 0);
    empty.bands.clear();
    assert!(upsert_fold(&db, &snapshot.expected, empty).is_err());
    assert_eq!(state(&db, &document.id)?, before);
    let mut minimum = fold("first", 0);
    minimum.bands[0].to = super::super::MINIMUM_BAND_LENGTH;
    upsert_fold(&db, &snapshot.expected, minimum)?;
    Ok(())
}

#[test]
fn failed_publication_rolls_back_the_document_timestamp_and_history() -> Result<()> {
    for failure in ["trigger", "time"] {
        let Fixture { db, document, _directory } = fixture()?;
        if failure == "time" {
            let mut raw = payload(&db, &document.id)?;
            raw["updatedAt"] = json!(f64::MAX);
            replace_payload(&db, &document.id, &raw)?;
        } else {
            db.with_conn(|conn| {
                conn.execute_batch("CREATE TRIGGER fail_fold_save AFTER UPDATE ON documents
                    BEGIN SELECT RAISE(ABORT,'test fold publication failure'); END;")?;
                Ok(())
            })?;
        }
        db.enable_offline_history("Edit page fold")?;
        let snapshot = capture_fold_snapshot(&db, &document.id, "first")?;
        let before = state(&db, &document.id)?;
        let history = db.offline_history_status()?;
        assert!(upsert_fold(&db, &snapshot.expected, fold("first", 1)).is_err());
        assert_eq!(state(&db, &document.id)?, before);
        assert_eq!(db.offline_history_status()?, history);
    }
    Ok(())
}
