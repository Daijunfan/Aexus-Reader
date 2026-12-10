use super::*;
use std::path::Path;

#[test]
fn source_stamps_allow_stable_missing_files_and_detect_observed_file_changes() -> Result<()> {
    let Fixture { db, document, _directory } = fixture()?;
    let missing = capture_fold_snapshot(&db, &document.id, "new")?;
    upsert_fold(&db, &missing.expected, fold("new", 0))?;

    let absent = capture_fold_snapshot(&db, &document.id, "first")?;
    std::fs::write(&document.file_path, b"metadata fixture")?;
    let before = state(&db, &document.id)?;
    conflict(upsert_fold(&db, &absent.expected, fold("first", 1)))?;
    assert_eq!(state(&db, &document.id)?, before);

    let present = capture_fold_snapshot(&db, &document.id, "first")?;
    // Length changes make this independent of filesystem timestamp resolution.
    std::fs::write(&document.file_path, b"changed metadata fixture with a different length")?;
    conflict(remove_fold(&db, &present.expected))?;
    assert_eq!(state(&db, &document.id)?, before);

    let present = capture_fold_snapshot(&db, &document.id, "first")?;
    std::fs::remove_file(&document.file_path)?;
    conflict(remove_fold(&db, &present.expected))?;
    assert_eq!(state(&db, &document.id)?, before);
    assert!(!Path::new(&document.file_path).exists());
    let absent_again = capture_fold_snapshot(&db, &document.id, "first")?;
    remove_fold(&db, &absent_again.expected)?;
    Ok(())
}

#[test]
fn unavailable_document_states_do_not_produce_an_editable_snapshot() -> Result<()> {
    for unavailable in ["indexTrash", "payloadTrash", "format", "identity", "path", "directory"] {
        let Fixture { db, document, _directory } = fixture()?;
        let mut raw = payload(&db, &document.id)?;
        match unavailable {
            "payloadTrash" => raw["isTrashed"] = json!(true),
            "format" => raw["format"] = json!("markdown"),
            "identity" => raw["id"] = json!("other-document"),
            "path" => raw["filePath"] = json!("other.pdf"),
            "directory" => std::fs::create_dir(&document.file_path)?,
            _ => {}
        }
        replace_payload(&db, &document.id, &raw)?;
        if unavailable == "indexTrash" {
            db.with_conn(|conn| {
                conn.execute("UPDATE documents SET is_trashed=1 WHERE id=?1", [&document.id])?;
                Ok(())
            })?;
        }
        let before = state(&db, &document.id)?;
        assert!(capture_fold_snapshot(&db, &document.id, "first").is_err(), "{unavailable}");
        assert_eq!(state(&db, &document.id)?, before);
    }
    Ok(())
}
