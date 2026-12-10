use super::*;
use crate::models::StudySet;

#[test]
fn owner_is_exact_and_mount_is_checked_again_within_apply() -> Result<()> {
    let lib = Library::new()?;
    let db = &lib.db;
    let mut study = StudySet::new("Read", vec![lib.source.id.clone()]);
    db.upsert_study_set(&study)?;
    let unavailable = prepare_organizer_source(db, &lib.target.id, &study.id, &[])
        .expect_err("a different library PDF is not mounted");
    assert_eq!(unavailable.code, OrganizerErrorCode::Unavailable);
    let snapshot = prepare_organizer_source(db, &lib.source.id, &study.id, &[])?;
    let mut batch = create(&snapshot.guard, vec![page(&lib.source, 0, "pages")])?;
    let mismatch = apply_organizer_batch(db, &batch).expect_err("standalone is not the mounted owner");
    assert_eq!(mismatch.code, OrganizerErrorCode::Conflict);
    batch.owner_study_set_id.clone_from(&study.id);
    study.document_ids.clear();
    db.upsert_study_set(&study)?;
    let removed = apply_organizer_batch(db, &batch).expect_err("source unmounted before save");
    assert_eq!(removed.code, OrganizerErrorCode::Conflict);
    Ok(())
}

#[test]
fn opaque_virtual_layout_and_underlying_file_are_both_guarded() -> Result<()> {
    let lib = Library::new()?;
    let (db, logical, base) = (&lib.db, &lib.target, &lib.source);
    let layout = json!({
        "pages":[{"id":"occurrence", "documentID":base.id, "pageIndex":0}],
        "sourceVersions":{ "future":"v1" }
    });
    let set_layout = |value: &Value| db.with_conn(|conn| {
        conn.execute("UPDATE documents SET payload_json=json_set(payload_json,'$.virtualPDF',json(?1))
            WHERE id=?2", rusqlite::params![value.to_string(), logical.id])?;
        Ok(())
    });
    set_layout(&layout)?;
    let batch = create(&lib.guard(logical)?, vec![page(logical, 0, "pages")])?;
    let mut changed = layout.clone();
    changed["sourceVersions"]["future"] = json!("v2");
    set_layout(&changed)?;
    let stale = apply_organizer_batch(db, &batch).expect_err("reader DTO omits sourceVersions");
    assert_eq!(stale.code, OrganizerErrorCode::Conflict);
    set_layout(&layout)?;
    std::fs::copy(&logical.file_path, &base.file_path)?;
    let swapped = apply_organizer_batch(db, &batch).expect_err("flattened physical page changed");
    assert_eq!(swapped.code, OrganizerErrorCode::Conflict);
    Ok(())
}
