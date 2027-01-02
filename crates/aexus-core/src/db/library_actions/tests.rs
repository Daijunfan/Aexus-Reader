use super::*;
use crate::models::DocumentFormat;
use serde_json::{json, Value};

fn payload(db: &AexusDatabase, table: &str, id: &str) -> Result<Value> {
    db.with_conn(|conn| {
        let raw: String = conn.query_row(
            &format!("SELECT payload_json FROM {table} WHERE id=?1"),
            [id],
            |row| row.get(0),
        )?;
        Ok(serde_json::from_str(&raw)?)
    })
}

#[test]
fn library_actions_preserve_latest_fields_and_unknown_metadata() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let parent = db.create_folder("Parent".into(), None)?;
    let folder = db.create_folder("Before".into(), Some(parent.id.clone()))?;
    let document = AexusDocument::new("Before", "/test/source.pdf", DocumentFormat::Pdf, 3, 0);
    db.upsert_document(&document)?;
    let study = db.create_study_set("Before".into(), vec![document.id.clone()], None)?;
    db.with_transaction(|conn| {
        conn.execute(
            "UPDATE folders SET sort_order=7,
             payload_json=json_set(payload_json,'$.sortOrder',7,'$.extension',json('{\"keep\":true}'))
             WHERE id=?1",
            [&folder.id],
        )?;
        conn.execute(
            "UPDATE documents SET title='Latest',
             payload_json=json_set(payload_json,'$.title','Latest',
             '$.currentPage',2,'$.extension',json('{\"keep\":true}')) WHERE id=?1",
            [&document.id],
        )?;
        conn.execute(
            "UPDATE study_sets SET title='Latest',
             payload_json=json_set(payload_json,'$.title','Latest',
             '$.extension',json('{\"keep\":true}')) WHERE id=?1",
            [&study.id],
        )?;
        Ok(())
    })?;

    let renamed = db.rename_folder(&folder.id, "After".into())?;
    assert_eq!(renamed.name, "After");
    assert_eq!(renamed.parent_id, folder.parent_id);
    assert_eq!(renamed.sort_order, 7);
    let saved = payload(&db, "folders", &folder.id)?;
    assert_eq!(saved["name"], "After");
    assert_eq!(saved["extension"], json!({"keep": true}));

    db.delete_document(&document.id, false)?;
    db.delete_study_set(&study.id, false)?;
    let saved_document = db.get_document(&document.id)?.context("missing document")?;
    let saved_study = db.get_study_set(&study.id)?.context("missing study")?;
    assert!(saved_document.is_trashed);
    assert!(saved_study.is_trashed);
    assert_eq!(saved_document.title, "Latest");
    assert_eq!(saved_document.current_page, 2);
    assert_eq!(saved_study.title, "Latest");
    assert_eq!(payload(&db, "documents", &document.id)?["extension"], json!({"keep": true}));
    assert_eq!(payload(&db, "study_sets", &study.id)?["extension"], json!({"keep": true}));

    db.delete_document("missing", false)?;
    db.delete_study_set("missing", false)?;
    assert_eq!(
        db.rename_folder("missing", "After".into()).expect_err("missing folder").to_string(),
        "folder not found",
    );
    assert!(db.rename_folder(&folder.id, "   ".into()).is_err());
    let trimmed = db.rename_folder(&folder.id, "  Trimmed  ".into())?;
    assert_eq!(trimmed.name, "Trimmed");
    Ok(())
}

#[test]
fn patch_library_entries_updates_atomically_and_preserves_concurrent_fields() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let folder = db.create_folder("Target".into(), None)?;
    let mut doc = AexusDocument::new("Notes", "/test/notes.pdf", DocumentFormat::Pdf, 10, 128);
    doc.current_page = 4;
    doc.reading_progress = 0.4;
    doc.bookmarks = vec![1, 4];
    doc.tags = vec!["rust".into()];
    db.upsert_document(&doc)?;

    let study = db.create_study_set("Study".into(), vec![doc.id.clone()], None)?;

    let moved = db.patch_library_entries(
        "document",
        std::slice::from_ref(&doc.id),
        &LibraryEntryPatch {
            folder_id: Some(Some(folder.id.clone())),
            is_pinned: Some(true),
            is_trashed: None,
        },
    )?;
    assert_eq!(moved, 1);
    let after = db.get_document(&doc.id)?.context("missing doc")?;
    assert_eq!(after.folder_id.as_deref(), Some(folder.id.as_str()));
    assert!(after.is_pinned);
    assert_eq!(after.current_page, 4);
    assert_eq!(after.bookmarks, vec![1, 4]);
    assert_eq!(after.tags, vec!["rust"]);

    // No-op patch returns 0.
    let noop = db.patch_library_entries(
        "document",
        std::slice::from_ref(&doc.id),
        &LibraryEntryPatch {
            folder_id: Some(Some(folder.id.clone())),
            is_pinned: Some(true),
            is_trashed: None,
        },
    )?;
    assert_eq!(noop, 0);

    // Moving to root clears folder_id.
    let to_root = db.patch_library_entries(
        "document",
        std::slice::from_ref(&doc.id),
        &LibraryEntryPatch {
            folder_id: Some(None),
            is_pinned: None,
            is_trashed: None,
        },
    )?;
    assert_eq!(to_root, 1);
    assert_eq!(db.get_document(&doc.id)?.unwrap().folder_id, None);

    // Study patch & invalid folder rejection.
    assert!(db
        .patch_library_entries(
            "study",
            std::slice::from_ref(&study.id),
            &LibraryEntryPatch {
                folder_id: Some(Some("nonexistent".into())),
                is_pinned: None,
                is_trashed: None,
            },
        )
        .is_err());
    let trashed = db.patch_library_entries(
        "study",
        std::slice::from_ref(&study.id),
        &LibraryEntryPatch {
            folder_id: None,
            is_pinned: None,
            is_trashed: Some(true),
        },
    )?;
    assert_eq!(trashed, 1);
    assert!(db.get_study_set(&study.id)?.unwrap().is_trashed);
    Ok(())
}

#[test]
fn failed_study_publication_rolls_back_library_graph_and_search() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    db.with_conn(|conn| {
        conn.execute_batch(
            "CREATE TRIGGER reject_workbook BEFORE INSERT ON study_mind_maps
             BEGIN SELECT RAISE(ABORT,'injected workbook failure'); END;",
        )?;
        Ok(())
    })?;
    let error = db.create_study_set("Failed".into(), Vec::new(), None)
        .expect_err("workbook publication must fail");
    assert!(error.to_string().contains("injected workbook failure"));
    assert!(db.list_study_sets(true)?.is_empty());
    db.with_conn(|conn| {
        for table in ["study_mind_maps", "mindmap_nodes", "aexus_fts"] {
            let count: i64 = conn.query_row(
                &format!("SELECT COUNT(*) FROM {table}"), [], |row| row.get(0),
            )?;
            assert_eq!(count, 0, "{table} must roll back with its study");
        }
        Ok(())
    })
}

#[test]
fn workbook_revision_overflow_preserves_the_saved_generation() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = db.create_study_set("Revision".into(), Vec::new(), None)?;
    let (_, mut book) = db.get_study_workbook(&study.id)?.context("missing workbook")?;
    let before = serde_json::to_value(&book)?;
    db.with_transaction(|conn| {
        conn.execute(
            "UPDATE study_mind_maps SET revision=?1 WHERE study_set_id=?2",
            params![i64::MAX, study.id],
        )?;
        Ok(())
    })?;
    book.sheets.first_mut().context("missing sheet")?.root.title = "Unsaved".into();
    let error = db.save_study_workbook(&study.id, &book, Some(i64::MAX))
        .expect_err("revision must not wrap");
    assert_eq!(error.to_string(), "工作簿版本超出范围");
    let (revision, saved) = db.get_study_workbook(&study.id)?.context("missing workbook")?;
    assert_eq!(revision, i64::MAX);
    assert_eq!(serde_json::to_value(saved)?, before);
    Ok(())
}
