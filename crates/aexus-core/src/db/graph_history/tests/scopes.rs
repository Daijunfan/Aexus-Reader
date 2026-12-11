use super::*;

#[test]
fn history_handles_remain_bound_to_their_editor_study_and_database() -> Result<()> {
    let f = fixture()?;
    let saved = save_title(&f, f.revision, &f.book, "Scoped title", None)?;
    let saved_token = token(&saved)?.clone();
    let other_editor = f.db.open_study_history(&f.study.id)?;
    assert!(matches!(
        f.db.restore_study_history(&other_editor, &saved_token, HistoryDirection::Undo, saved.revision),
        Err(StudyHistoryError::ScopeMismatch)
    ));
    let (other_study, other_revision, _) = populate(&f.db)?;
    let other_scope = f.db.open_study_history(&other_study.id)?;
    assert!(matches!(
        f.db.restore_study_history(&other_scope, &saved_token, HistoryDirection::Undo, other_revision),
        Err(StudyHistoryError::ScopeMismatch)
    ));
    let other_database = AexusDatabase::open_in_memory()?;
    assert!(matches!(
        other_database.restore_study_history(&f.scope, &saved_token, HistoryDirection::Undo, saved.revision),
        Err(StudyHistoryError::Expired)
    ));
    assert_eq!(current(&f.db, &f.study.id)?.0, saved.revision);
    assert_eq!(current(&f.db, &f.study.id)?.1.sheets[0].root.title, "Scoped title");

    f.db.close_study_history(&f.scope)?;
    assert!(matches!(
        f.db.restore_study_history(&f.scope, &saved_token, HistoryDirection::Undo, saved.revision),
        Err(StudyHistoryError::Expired)
    ));
    let (_, book) = current(&f.db, &f.study.id)?;
    let another = f.db.save_study_workbook_recorded(
        &other_editor, &title_edit(&book, "Other editor"), saved.revision, None,
    )?;
    assert_eq!(another.workbook.sheets[0].root.title, "Other editor");
    Ok(())
}

#[test]
fn history_capacity_expires_the_oldest_entry_without_disabling_the_current_head() -> Result<()> {
    let f = fixture()?;
    let mut revision = f.revision;
    let mut book = f.book.clone();
    let mut oldest = None;
    let mut latest = None;
    for index in 0..41 {
        let saved = save_title(&f, revision, &book, &format!("History {index}"), None)?;
        if oldest.is_none() { oldest = Some(token(&saved)?.clone()); }
        latest = Some(token(&saved)?.clone());
        revision = saved.revision;
        book = saved.workbook;
    }
    assert!(matches!(
        f.db.restore_study_history(
            &f.scope, &oldest.context("oldest token")?, HistoryDirection::Undo, revision,
        ),
        Err(StudyHistoryError::Expired)
    ));
    let undone = f.db.restore_study_history(
        &f.scope, &latest.context("latest token")?, HistoryDirection::Undo, revision,
    )?;
    assert_eq!(undone.revision, revision + 1);
    assert_eq!(undone.workbook.sheets[0].root.title, "History 39");
    Ok(())
}

#[test]
fn history_open_requires_an_existing_materialized_workbook() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Not materialized", Vec::new());
    db.upsert_study_set(&study)?;
    assert!(matches!(
        db.open_study_history(&study.id),
        Err(StudyHistoryError::InvalidEdit { .. })
    ));
    db.with_conn(|conn| {
        for table in ["study_mind_maps", "mindmap_nodes"] {
            let count: i64 = conn.query_row(
                &format!("SELECT count(*) FROM {table} WHERE study_set_id=?1"),
                [&study.id], |row| row.get(0),
            )?;
            assert_eq!(count, 0);
        }
        let exists: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_temp_master WHERE name='graph_history_scopes')",
            [], |row| row.get(0),
        )?;
        if exists {
            let count: i64 = conn.query_row(
                "SELECT count(*) FROM temp.graph_history_scopes", [], |row| row.get(0),
            )?;
            assert_eq!(count, 0);
        }
        Ok(())
    })?;
    Ok(())
}
