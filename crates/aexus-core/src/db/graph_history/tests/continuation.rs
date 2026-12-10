use super::*;

const BASE: &str = "aexus.margin.richCardReadBase";

#[test]
fn queued_style_from_submitted_title_preserves_the_real_canonical_clock() -> Result<()> {
    let f = fixture()?;
    let mut first_submission = f.book.clone();
    first_submission.sheets[0].root.title = "Queued title".into();
    let details = first_submission.sheets[0].root.extras.get_mut(DETAILS).context("rich fixture")?;
    details["title"] = json!("Queued title");
    details["updatedAt"] = json!(1.0);
    let first = save_book(&f, &f.book, &first_submission, f.revision, "queued-title")?;
    assert_eq!(first.workbook.sheets[0].root.title, "Queued title");
    assert!(first.study.is_none());
    let actual_after_title = native_state(&f.db, native_id(&f.book))?;
    assert!(actual_after_title.indexed_time > 1.0);

    // This edit was created before the first receipt, so its source is S1, not C1.
    let mut second_submission = first_submission.clone();
    second_submission.sheets[0].root.style.bold = Some(true);
    let second = save_book(
        &f, &first_submission, &second_submission, first.revision, "queued-style",
    )?;
    assert_eq!(second.revision, first.revision + 1);
    let mut expected = first.workbook.clone();
    expected.sheets[0].root.style.bold = Some(true);
    assert_eq!(serde_json::to_value(&second.workbook)?, serde_json::to_value(expected)?);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, actual_after_title);
    assert_eq!(second.workbook.sheets[0].root.extras.get(BASE), first.workbook.sheets[0].root.extras.get(BASE));
    let undone = f.db.restore_study_history(
        &f.scope, token(&second)?, HistoryDirection::Undo, second.revision,
    )?;
    assert_eq!(undone.workbook.sheets[0].root.title, "Queued title");
    assert_eq!(undone.workbook.sheets[0].root.style.bold, f.book.sheets[0].root.style.bold);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, actual_after_title);
    Ok(())
}

#[test]
fn source_aware_style_keeps_native_body_and_real_body_conflicts_are_atomic() -> Result<()> {
    let f = fixture()?;
    let actual = native_body(
        &f.db, native_id(&f.book), "Independent body B", now_millis() + 50_000.125,
    )?;
    let mut style_only = f.book.clone();
    style_only.sheets[0].root.style.italic = Some(true);
    let saved = save_book(&f, &f.book, &style_only, f.revision, "style-after-native")?;
    assert_eq!(saved.workbook.sheets[0].root.extras[DETAILS]["bodyText"], "Independent body B");
    assert_eq!(saved.workbook.sheets[0].root.style.italic, Some(true));
    assert_eq!(native_state(&f.db, native_id(&f.book))?, actual);

    let mut conflicting = f.book.clone();
    conflicting.sheets[0].root.notes = "Conflicting body C".into();
    conflicting.sheets[0].root.extras.get_mut(DETAILS).context("rich fixture")?["bodyText"] =
        json!("Conflicting body C");
    let before = rollback::persisted_state(&f.db)?;
    assert!(matches!(
        save_book(&f, &f.book, &conflicting, saved.revision, "conflicting-body"),
        Err(StudyHistoryError::RowConflict { .. })
    ));
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, actual);
    assert_capture_idle(&f.db)?;
    Ok(())
}

#[test]
fn unknown_object_fields_keep_int64_values_but_arrays_conflict_as_whole_values() -> Result<()> {
    let f = fixture()?;
    let mut first_submission = f.book.clone();
    first_submission.metadata.get_mut("unrelated").context("metadata fixture")?["large"] = json!(i64::MAX);
    let first = save_book(&f, &f.book, &first_submission, f.revision, "unknown-current")?;
    let mut queued = f.book.clone();
    queued.metadata.get_mut("unrelated").context("metadata fixture")?["queued"] =
        json!(["opaque", {"id": "vendor", "value": i64::MIN}]);
    let second = save_book(&f, &f.book, &queued, first.revision, "unknown-queued")?;
    assert_eq!(second.workbook.metadata["unrelated"]["large"].as_i64(), Some(i64::MAX));
    assert_eq!(second.workbook.metadata["unrelated"]["queued"][1]["value"].as_i64(), Some(i64::MIN));
    assert_eq!(second.workbook.sheets[0].root.extras[DETAILS]["unknownNative"]["large"].as_i64(), Some(i64::MAX));

    let mut current_array = second.workbook.clone();
    current_array.metadata.get_mut("unrelated").context("metadata fixture")?["keep"] = json!([1, 4, 3]);
    let third = save_book(&f, &second.workbook, &current_array, second.revision, "current-array")?;
    let mut queued_array = second.workbook.clone();
    queued_array.metadata.get_mut("unrelated").context("metadata fixture")?["keep"] = json!([1, 2, 5]);
    let before = rollback::persisted_state(&f.db)?;
    assert!(matches!(
        save_book(&f, &second.workbook, &queued_array, third.revision, "queued-array"),
        Err(StudyHistoryError::RowConflict { .. })
    ));
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    Ok(())
}

#[test]
fn a_new_rich_topic_cannot_claim_an_existing_unprojected_native_identity() -> Result<()> {
    let f = fixture()?;
    let occupied_id = "native-row-outside-the-workbook";
    let mut raw: Value = serde_json::from_str(&native_state(&f.db, native_id(&f.book))?.payload)?;
    raw["id"] = json!(occupied_id);
    raw["title"] = json!("Independent native node");
    raw["parentID"] = Value::Null;
    raw["updatedAt"] = json!(42.125);
    f.db.with_conn(|conn| {
        conn.execute(
            "INSERT INTO mindmap_nodes(id,study_set_id,updated_at,payload_json) VALUES(?1,?2,?3,?4)",
            params![occupied_id, f.study.id, 42.125, serde_json::to_string(&raw)?],
        )?;
        Ok(())
    })?;
    let mut submitted = f.book.clone();
    let mut added = Topic::new("Attempted alias");
    added.extras.insert(LEGACY.into(), json!(occupied_id));
    added.extras.insert(DETAILS.into(), json!({
        "title": "Attempted alias", "bodyText": "new content", "comments": [],
        "tags": [], "colorIndex": 2, "createdAt": 42.125, "updatedAt": 42.125
    }));
    submitted.sheets[0].root.children.push(added);
    let before = rollback::persisted_state(&f.db)?;
    let result = save_book(&f, &f.book, &submitted, f.revision, "occupied-native");
    assert!(matches!(result, Err(StudyHistoryError::RowConflict { .. })
        | Err(StudyHistoryError::ScopeMismatch) | Err(StudyHistoryError::InvalidEdit { .. })));
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    assert_capture_idle(&f.db)?;
    Ok(())
}
