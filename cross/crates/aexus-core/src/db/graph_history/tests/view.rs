use super::*;

#[test]
fn active_sheet_and_unchanged_edits_preserve_history_and_redo() -> Result<()> {
    let f = fixture()?;
    let saved = save_title(&f, f.revision, &f.book, "Recorded title", None)?;
    let second_id = saved.workbook.sheets[1].id.clone();
    let selected = f.db.save_study_workbook_recorded(
        &f.scope, &StudyHistoryEdit::SetActiveSheet { sheet_id: second_id.clone() },
        saved.revision, None,
    )?;
    assert_eq!(selected.revision, saved.revision + 1);
    assert!(selected.history.is_none());
    assert_active(&selected.workbook, &second_id);

    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, selected.revision,
    )?;
    assert_eq!(undone.revision, selected.revision + 1);
    assert_eq!(undone.workbook.sheets[0].root.title, "Original");
    assert_active(&undone.workbook, &second_id);
    let native_before = native_state(&f.db, native_id(&undone.workbook))?;
    let noop_title = save_title(&f, undone.revision, &undone.workbook, "Original", None)?;
    let noop_book = f.db.save_study_workbook_recorded(
        &f.scope, &StudyHistoryEdit::Workbook {
            source: Box::new(noop_title.workbook.clone()),
            workbook: Box::new(noop_title.workbook.clone()),
            history_group_id: "unchanged-workbook".into(),
        }, noop_title.revision, None,
    )?;
    assert!(noop_title.history.is_none() && noop_book.history.is_none());
    assert_eq!(noop_title.revision, undone.revision);
    assert_eq!(noop_book.revision, undone.revision);
    assert_eq!(serde_json::to_value(&noop_book.workbook)?, serde_json::to_value(&undone.workbook)?);
    assert_eq!(native_state(&f.db, native_id(&undone.workbook))?, native_before);

    let first_id = undone.workbook.sheets[0].id.clone();
    let selected = f.db.save_study_workbook_recorded(
        &f.scope, &StudyHistoryEdit::SetActiveSheet { sheet_id: first_id.clone() },
        noop_book.revision, None,
    )?;
    assert_eq!(selected.revision, noop_book.revision + 1);
    assert!(selected.history.is_none());
    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, selected.revision,
    )?;
    assert_eq!(redone.revision, selected.revision + 1);
    assert_eq!(redone.workbook.sheets[0].root.title, "Recorded title");
    assert_active(&redone.workbook, &first_id);
    assert_eq!(redone.workbook.metadata["unrelated"], f.book.metadata["unrelated"]);
    assert_eq!(redone.workbook.resources, f.book.resources);
    Ok(())
}

#[test]
fn undo_of_a_created_active_sheet_falls_back_to_a_valid_target_sheet() -> Result<()> {
    let f = fixture()?;
    let first_id = f.book.sheets[0].id.clone();
    let mut next = f.book.clone();
    let added = Sheet::new("Created sheet", Topic::new("Created root"));
    let added_id = added.id.clone();
    next.sheets.push(added);
    next.metadata.insert("activeSheetId".into(), json!(added_id));
    let saved = f.db.save_study_workbook_recorded(
        &f.scope, &StudyHistoryEdit::Workbook {
            source: Box::new(f.book.clone()),
            workbook: Box::new(next), history_group_id: "create-sheet".into(),
        }, f.revision, None,
    )?;
    assert_eq!(saved.revision, f.revision + 1);
    assert_active(&saved.workbook, &added_id);
    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(undone.revision, saved.revision + 1);
    assert!(!undone.workbook.sheets.iter().any(|sheet| sheet.id == added_id));
    assert_active(&undone.workbook, &first_id);
    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, undone.revision,
    )?;
    assert_eq!(redone.revision, undone.revision + 1);
    assert!(redone.workbook.sheets.iter().any(|sheet| sheet.id == added_id));
    assert_active(&redone.workbook, &first_id);
    Ok(())
}
