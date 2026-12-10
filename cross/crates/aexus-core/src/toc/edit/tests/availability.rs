use super::{fixture, item, stored};
use super::super::{
    capture_toc_snapshot, insert_toc_item, replace_toc_items, reset_toc, TocConflict, CONFLICT,
};
use crate::models::DocumentFormat;
use anyhow::{Context, Result};

#[test]
fn unavailable_documents_are_rejected_before_opening_the_source() -> Result<()> {
    let directory = tempfile::tempdir()?;
    for location in ["index", "payload"] {
        let (db, mut document) = fixture(DocumentFormat::Pdf)?;
        // No authoritative outline and no source file: reaching source parsing
        // would return a file error instead of the availability error.
        document.custom_toc = None;
        document.file_path = directory.path().join("not-created.pdf").to_string_lossy().into_owned();
        db.upsert_document(&document)?;
        let selected = db.get_document(&document.id)?.context("missing selected document")?;
        assert!(!selected.is_trashed);
        db.with_conn(|conn| {
            let sql = match location {
                "index" => "UPDATE documents SET is_trashed=1 WHERE id=?1",
                "payload" => "UPDATE documents SET payload_json=json_set(payload_json,
                    '$.isTrashed',json('true')) WHERE id=?1",
                _ => unreachable!(),
            };
            conn.execute(sql, [&document.id])?;
            Ok(())
        })?;
        let before = stored(&db, &document.id)?;

        let capture_error = capture_toc_snapshot(&db, &document.id)
            .expect_err("an unavailable document cannot be captured");
        let insertion_error = insert_toc_item(
            &db, &document.id, selected.updated_at, "Added".into(), 0,
        ).expect_err("an unavailable document cannot be edited");
        // Reset receives only the timestamp obtained before the trash update;
        // its own capture must reject the new state without a caller-side guard.
        let reset_error = reset_toc(&db, &document.id, selected.updated_at)
            .expect_err("reset must reject an unavailable document");
        for error in [capture_error, insertion_error, reset_error] {
            assert_eq!(error.to_string(), "document not found");
            assert!(error.downcast_ref::<TocConflict>().is_none());
        }
        assert_eq!(stored(&db, &document.id)?, before);
    }
    Ok(())
}

#[test]
fn index_only_trash_after_capture_rejects_validation_and_publication() -> Result<()> {
    let (db, document) = fixture(DocumentFormat::Pdf)?;
    let snapshot = capture_toc_snapshot(&db, &document.id)?;
    db.with_conn(|conn| {
        conn.execute("UPDATE documents SET is_trashed=1 WHERE id=?1", [&document.id])?;
        Ok(())
    })?;
    let concurrent = stored(&db, &document.id)?;

    let error = db.with_transaction(|conn| snapshot.check_in(conn))
        .expect_err("the index-only availability change must invalidate the guard");
    assert_eq!(error.to_string(), CONFLICT);
    assert!(error.downcast_ref::<TocConflict>().is_some());
    assert_eq!(stored(&db, &document.id)?, concurrent);

    let error = replace_toc_items(&db, snapshot, vec![item("pending", 1)])
        .expect_err("the stale outline must not be published");
    assert_eq!(error.to_string(), CONFLICT);
    assert!(error.downcast_ref::<TocConflict>().is_some());
    assert_eq!(stored(&db, &document.id)?, concurrent);
    Ok(())
}
