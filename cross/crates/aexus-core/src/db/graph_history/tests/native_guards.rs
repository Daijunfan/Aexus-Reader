use super::*;

const OWNED: &str = "aexus.margin.richCardCreated";

/// A rich child materializes its portable parent too. Only the child is mirror-owned.
fn native_pair(alias: bool) -> Result<Fixture> {
    let mut f = fixture()?;
    let root = &mut f.book.sheets[1].root;
    root.notes = "Portable A".into();
    let mut child = Topic::new("Rich child");
    child.notes = "Child body".into();
    child.extras.insert(DETAILS.into(), json!({
        "title": child.title, "bodyText": child.notes, "colorIndex": 3,
        "tags": [], "comments": [], "unknownNative": {"keep": i64::MAX}
    }));
    let id = child.id.clone();
    root.children.push(child);
    let (revision, mut book) = f.db.save_study_workbook_canonical(&f.study.id, &f.book, Some(f.revision))?;
    let raw: Value = serde_json::from_str(&native_state(&f.db, &id)?.payload)?;
    assert_eq!(raw[OWNED], true);
    assert_eq!(raw["unknownNative"]["keep"].as_i64(), Some(i64::MAX));
    let root = &mut book.sheets[1].root;
    assert_eq!(raw["parentID"].as_str(), Some(root.id.as_str()));
    assert!(!root.extras.contains_key(DETAILS));
    root.children[0].extras.insert(DETAILS.into(), raw.clone());
    if alias { root.foreign_id = Some(id); }
    (f.revision, f.book) = f.db.save_study_workbook_canonical(&f.study.id, &book, Some(revision))?;
    assert_eq!(f.book.sheets[1].root.children[0].extras[DETAILS], raw);
    Ok(f)
}

#[test]
fn rich_child_title_refresh_ignores_the_plain_parents_foreign_alias() -> Result<()> {
    let f = native_pair(true)?;
    let sheet = &f.book.sheets[1];
    let child = &sheet.root.children[0];
    assert_eq!(sheet.root.foreign_id.as_deref(), Some(child.id.as_str()));
    let parent_before = native_state(&f.db, &sheet.root.id)?;
    let child_before = native_state(&f.db, &child.id)?;
    let edit = StudyHistoryEdit::CardTitle {
        sheet_id: sheet.id.clone(), topic_id: child.id.clone(),
        expected_title: child.title.clone(),
        expected_native: Some(StudyNativeTitleExpectation {
            node_id: child.id.clone(), title: child.title.clone(),
        }),
        next_title: "Edited child".into(),
    };
    let saved = f.db.save_study_workbook_recorded(&f.scope, &edit, f.revision, None)?;
    let after = native_state(&f.db, &child.id)?;
    let payload: Value = serde_json::from_str(&after.payload)?;
    assert_eq!(payload["title"], "Edited child");
    assert!(after.indexed_time > child_before.indexed_time);
    assert_eq!(payload["updatedAt"].as_f64(), Some(after.indexed_time));
    assert_eq!(native_state(&f.db, &sheet.root.id)?, parent_before);
    let mut expected = f.book.clone();
    let updated = &mut expected.sheets[1].root.children[0];
    updated.title = "Edited child".into();
    updated.extras.insert(DETAILS.into(), payload);
    assert_eq!(saved.workbook, expected);
    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(undone.workbook, f.book);
    assert_eq!(native_state(&f.db, &child.id)?, child_before);
    assert_eq!(native_state(&f.db, &sheet.root.id)?, parent_before);
    Ok(())
}

#[test]
fn promoting_a_portable_parent_cannot_mask_an_independent_native_body() -> Result<()> {
    let f = native_pair(false)?;
    let parent = &f.book.sheets[1].root;
    let actual = native_body(&f.db, &parent.id, "Independent B", now_millis() + 60_000.125)?;
    let mut details: Value = serde_json::from_str(&actual.payload)?;
    assert_eq!(parent.notes, "Portable A");
    details["bodyText"] = json!(parent.notes);
    let mut promoted = f.book.clone();
    promoted.sheets[1].root.extras.insert(DETAILS.into(), details);
    let before = rollback::persisted_state(&f.db)?;
    assert!(matches!(
        save_book(&f, &f.book, &promoted, f.revision, "promote"),
        Err(StudyHistoryError::RowConflict { ref table, .. }) if table == "mindmap_nodes"
    ));
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    assert_eq!(native_state(&f.db, &parent.id)?, actual);
    assert_capture_idle(&f.db)
}

#[test]
fn deleting_an_owned_node_requires_its_complete_unchanged_native_business_state() -> Result<()> {
    let f = native_pair(false)?;
    let id = &f.book.sheets[1].root.children[0].id;
    let original = native_state(&f.db, id)?;
    let mut deleted = f.book.clone();
    deleted.sheets[1].root.children.clear();
    let saved = save_book(&f, &f.book, &deleted, f.revision, "remove")?;
    assert!(saved.workbook.sheets[1].root.children.is_empty());
    let exists: bool = f.db.with_conn(|conn| Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM mindmap_nodes WHERE id=?1)", [id], |row| row.get(0),
    )?))?;
    assert!(!exists);
    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(undone.workbook, f.book);
    assert_eq!(native_state(&f.db, id)?, original);
    f.db.with_conn(|conn| {
        assert_eq!(conn.execute(
            "UPDATE mindmap_nodes SET payload_json=json_set(payload_json,'$.unknownNative.keep',17)
             WHERE id=?1", [id],
        )?, 1);
        Ok(())
    })?;
    let before = rollback::persisted_state(&f.db)?;
    assert!(matches!(
        save_book(&f, &undone.workbook, &deleted, undone.revision, "remove"),
        Err(StudyHistoryError::RowConflict { ref table, .. }) if table == "mindmap_nodes"
    ));
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    assert_capture_idle(&f.db)
}
