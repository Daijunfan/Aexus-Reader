use super::*;
use crate::document_ops::selection;

#[test]
fn closed_and_foreign_connection_guards_are_expired() -> Result<()> {
    let lib = Library::new()?;
    let guard = lib.guard(&lib.source)?;
    let request = create(&guard, vec![page(&lib.source, 0, "pages")])?;
    let other = AexusDatabase::open(lib.db.storage_root().join("reader.sqlite"))?;
    let expired = |db: &AexusDatabase| {
        let err = apply_organizer_batch(db, &request).expect_err("unavailable token");
        assert_eq!(err.code, OrganizerErrorCode::Expired);
    };
    expired(&other);
    close_organizer_source(&lib.db, &guard)?;
    close_organizer_source(&lib.db, &guard)?;
    expired(&lib.db);
    Ok(())
}

#[test]
fn replacing_either_physical_input_without_a_library_write_conflicts() -> Result<()> {
    for replace_target in [false, true] {
        let lib = Library::new()?;
        let request = serde_json::from_value(json!({
            "ownerStudySetID":"", "sources":[lib.guard(&lib.source)?],
            "destination":{"kind":"append", "target":lib.guard(&lib.target)?},
            "selections":[page(&lib.source, 0, "pages")]
        }))?;
        let (from, to) = if replace_target {
            (&lib.source, &lib.target)
        } else {
            (&lib.target, &lib.source)
        };
        std::fs::copy(&from.file_path, &to.file_path)?;
        let before = raw_document(&lib.db, &lib.target)?;
        let err = apply_organizer_batch(&lib.db, &request).expect_err("replaced PDF");
        assert_eq!(err.code, OrganizerErrorCode::Conflict);
        assert_eq!(raw_document(&lib.db, &lib.target)?, before);
    }
    Ok(())
}

#[test]
fn changed_typed_row_or_index_is_rejected_even_with_the_same_clock() -> Result<()> {
    let lib = Library::new()?;
    let db = &lib.db;
    let note = annotation(&lib.source)?;
    db.upsert_annotation(&note)?;
    let mut item = Excerpt::new("", &lib.source.id, 0, "id-only", 2);
    db.upsert_excerpt(&item)?;
    let guard = lib.guard(&lib.source)?;
    let stale = |source| -> Result<()> {
        let request = create(&guard, vec![region(&lib.source, source)])?;
        let err = apply_organizer_batch(db, &request).expect_err("stale source row");
        assert_eq!(err.code, OrganizerErrorCode::Conflict);
        Ok(())
    };
    db.with_conn(|conn| {
        conn.execute(
            "UPDATE page_annotations SET payload_json=json_set(payload_json,'$.textGeometryAnchor',NULL)
             WHERE id=?1", [&note.id],
        )?;
        Ok(())
    })?;
    stale(json!({"kind":"annotation", "expected":note}))?;
    let old = item.clone();
    item.tags.push("changed".into());
    db.upsert_excerpt(&item)?;
    stale(json!({"kind":"excerpt", "expected":old}))?;
    db.with_conn(|conn| {
        conn.execute("UPDATE excerpts SET page_index=1 WHERE id=?1", [&item.id])?;
        Ok(())
    })?;
    stale(json!({"kind":"excerpt", "expected":item}))?;
    Ok(())
}

#[test]
fn region_sources_do_not_fall_back_to_the_legacy_empty_selection() -> Result<()> {
    let lib = Library::new()?;
    let valid = page(&lib.source, 0, "selection");
    let pending = region(&lib.source, json!({"kind":"pending", "pendingIndex":0}));
    lib.db.with_conn(|conn| {
        assert_eq!(selection::input(conn, &json!({"selections":[valid]}), "")?.len(), 1);
        assert_eq!(selection::edit(conn, &json!([{"selection":valid}]), &[])?.len(), 1);
        assert!(selection::input(conn, &json!({"selections":[pending]}), "").is_err());
        assert!(selection::edit(conn, &json!([{"selection":pending}]), &[]).is_err());
        Ok(())
    })?;
    let request = create(&lib.guard(&lib.source)?, vec![pending])?;
    let mut wire = serde_json::to_value(&request)?;
    wire["ownerStudySetID"] = Value::Null;
    assert!(serde_json::from_value::<OrganizerBatch>(wire).is_err());
    for field in ["rects", "excerptIDs"] {
        let mut wire = serde_json::to_value(&request)?;
        wire["selections"][0][field] = json!([]);
        assert!(serde_json::from_value::<OrganizerBatch>(wire).is_err());
    }
    Ok(())
}
