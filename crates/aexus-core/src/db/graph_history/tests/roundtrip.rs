use super::*;

#[test]
fn title_history_restores_real_native_preimage_and_fractional_clock() -> Result<()> {
    let f = fixture()?;
    let id = native_id(&f.book);
    let actual_before = native_body(&f.db, id, "native body B", now_millis() + 30_000.125)?;
    let saved = save_title(&f, f.revision, &f.book, "Changed title", None)?;
    assert_eq!(saved.revision, f.revision + 1);
    assert_eq!(saved.workbook.sheets[0].root.extras[DETAILS]["bodyText"], "native body B");
    assert_eq!(saved.workbook.resources, f.book.resources);
    assert_eq!(saved.workbook.metadata["unrelated"], f.book.metadata["unrelated"]);
    let after = native_state(&f.db, id)?;
    assert!(after.indexed_time > actual_before.indexed_time);
    let saved_token = token(&saved)?.clone();

    let undone = f.db.restore_study_history(
        &f.scope, &saved_token, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(undone.revision, saved.revision + 1);
    assert_eq!(undone.workbook.sheets[0].root.title, "Original");
    assert_eq!(undone.workbook.sheets[0].root.extras[DETAILS]["bodyText"], "native body B");
    assert_eq!(native_state(&f.db, id)?, actual_before);
    assert_ne!(token(&undone)?, &saved_token);
    assert!(matches!(
        f.db.restore_study_history(&f.scope, &saved_token, HistoryDirection::Redo, undone.revision),
        Err(StudyHistoryError::Superseded)
    ));

    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, undone.revision,
    )?;
    assert_eq!(redone.revision, undone.revision + 1);
    assert_eq!(redone.workbook.sheets[0].root.title, "Changed title");
    assert_eq!(native_state(&f.db, id)?, after);
    let payload: Value = serde_json::from_str(&after.payload)?;
    assert_eq!(payload["unknownNative"]["large"].as_i64(), Some(i64::MAX));
    assert_eq!(redone.workbook.resources, f.book.resources);
    Ok(())
}

#[test]
fn title_coalescing_rotates_heads_and_splits_at_independent_native_changes() -> Result<()> {
    let f = fixture()?;
    let id = native_id(&f.book);
    let original = native_state(&f.db, id)?;
    let first = save_title(&f, f.revision, &f.book, "One", None)?;
    let second = save_title(&f, first.revision, &first.workbook, "Two", Some(token(&first)?))?;
    assert!(second.history.as_ref().context("coalesced entry")?.coalesced);
    assert_ne!(token(&first)?, token(&second)?);
    assert!(matches!(
        f.db.restore_study_history(&f.scope, token(&first)?, HistoryDirection::Undo, second.revision),
        Err(StudyHistoryError::Superseded)
    ));

    let undone = f.db.restore_study_history(
        &f.scope, token(&second)?, HistoryDirection::Undo, second.revision,
    )?;
    assert_eq!(undone.workbook.sheets[0].root.title, "Original");
    assert_eq!(native_state(&f.db, id)?, original);
    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, undone.revision,
    )?;
    assert_eq!(redone.workbook.sheets[0].root.title, "Two");

    let split_before = native_body(
        &f.db, id, "independent native body", native_state(&f.db, id)?.indexed_time + 1000.125,
    )?;
    let third = save_title(&f, redone.revision, &redone.workbook, "Three", Some(token(&redone)?))?;
    assert!(!third.history.as_ref().context("separate entry")?.coalesced);
    assert_eq!(third.workbook.sheets[0].root.title, "Three");
    assert_eq!(third.workbook.sheets[0].root.extras[DETAILS]["bodyText"], "independent native body");

    let undo_third = f.db.restore_study_history(
        &f.scope, token(&third)?, HistoryDirection::Undo, third.revision,
    )?;
    assert_eq!(undo_third.workbook.sheets[0].root.title, "Two");
    assert_eq!(native_state(&f.db, id)?, split_before);
    let before_conflict = current(&f.db, &f.study.id)?;
    assert!(matches!(
        f.db.restore_study_history(&f.scope, token(&redone)?, HistoryDirection::Undo, undo_third.revision),
        Err(StudyHistoryError::RowConflict { .. })
    ));
    let after_conflict = current(&f.db, &f.study.id)?;
    assert_eq!(after_conflict.0, before_conflict.0);
    assert_eq!(serde_json::to_value(after_conflict.1)?, serde_json::to_value(before_conflict.1)?);
    assert_eq!(native_state(&f.db, id)?, split_before);
    Ok(())
}

#[test]
fn title_intent_uses_exact_child_id_even_when_the_root_alias_matches() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Alias collision", Vec::new());
    let mut child = Topic::new("Child title");
    child.notes = "Child body".into();
    child.extras.insert("opaque".into(), json!({"keep": i64::MAX}));
    let child_id = child.id.clone();
    let mut root = Topic::new("Unchanged root");
    root.foreign_id = Some(child_id.clone());
    root.notes = "Root body".into();
    root.children = vec![child, Topic::new("Unchanged sibling")];
    let mut initial = Workbook::new(vec![Sheet::new("Main", root)]);
    initial.metadata.insert("opaque".into(), json!({"keep": ["metadata"]}));
    initial.resources.insert("asset.bin".into(), "AAECAw==".into());
    db.create_study_with_workbook(&study, &initial)?;
    let (revision, before) = current(&db, &study.id)?;
    let scope = db.open_study_history(&study.id)?;

    let saved = db.save_study_workbook_recorded(
        &scope, &StudyHistoryEdit::CardTitle {
            sheet_id: before.sheets[0].id.clone(), topic_id: child_id,
            expected_title: "Child title".into(), expected_native: None,
            next_title: "Changed child".into(),
        }, revision, None,
    )?;
    let mut expected = before.clone();
    expected.sheets[0].root.children[0].title = "Changed child".into();
    assert_eq!(saved.revision, revision + 1);
    assert_eq!(serde_json::to_value(&saved.workbook)?, serde_json::to_value(expected)?);
    let undone = db.restore_study_history(
        &scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(undone.revision, saved.revision + 1);
    assert_eq!(serde_json::to_value(undone.workbook)?, serde_json::to_value(before)?);
    Ok(())
}
