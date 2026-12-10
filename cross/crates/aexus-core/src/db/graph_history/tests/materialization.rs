use super::*;
use aexus_mind::Relationship;

const FUTURE: f64 = 9_000_000_000_000.125;

fn details(topic: &Topic, study: &str, peers: &[&str]) -> Value {
    json!({
        "id": topic.id, "studySetID": study, "title": topic.title, "bodyText": topic.notes,
        "tags": [], "comments": [], "colorIndex": 3, "linkedNodeIDs": peers,
        "createdAt": FUTURE, "updatedAt": FUTURE,
        "vendor": {"large": i64::MAX, "opaque": ["kept", true]}
    })
}

fn assert_materialized(
    f: &Fixture, topic: &Topic, parent: Option<&str>, order: i64, peers: &[&str], started: f64,
) -> Result<()> {
    let (study, indexed_parent, indexed_order): (String, Option<String>, i64) = f.db.with_conn(|conn| {
        Ok(conn.query_row(
            "SELECT study_set_id,parent_id,sort_order FROM mindmap_nodes WHERE id=?1",
            [&topic.id], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )?)
    })?;
    assert_eq!(study, f.study.id);
    assert_eq!(indexed_parent.as_deref(), parent);
    assert_eq!(indexed_order, order);
    let state = native_state(&f.db, &topic.id)?;
    let raw: Value = serde_json::from_str(&state.payload)?;
    for row in [&raw, &topic.extras[DETAILS]] {
        assert_eq!(row["id"], topic.id);
        assert_eq!(row["studySetID"], f.study.id);
        assert_eq!(row["parentID"], json!(parent));
        assert!(row["childMindMapOwnerID"].is_null());
        assert_eq!(row["hasChildMindMap"], false);
        assert_eq!(row["sortOrder"], order);
        assert_eq!(row["linkedNodeIDs"], json!(peers));
        assert_eq!(row["vendor"], json!({"large": i64::MAX, "opaque": ["kept", true]}));
        let created = row["createdAt"].as_f64().context("recorded creation clock")?;
        assert!((started..FUTURE).contains(&created));
        assert!(state.indexed_time >= created && state.indexed_time < FUTURE);
        assert_eq!(row["updatedAt"].as_f64(), Some(state.indexed_time));
    }
    assert_eq!(raw["createdAt"], topic.extras[DETAILS]["createdAt"]);
    Ok(())
}

fn links(db: &AexusDatabase) -> Result<Vec<String>> {
    db.with_conn(|conn| query_strings(conn,
        "SELECT json_object('id',id,'study',study_set_id,'source',source_node_id,
         'target',target_node_id,'payload',payload_json) FROM cross_links ORDER BY id",
    ))
}

#[test]
fn new_rich_node_uses_the_real_legacy_parent_order_and_clocks_without_foreign_neighbors() -> Result<()> {
    let f = fixture()?;
    let (_, _, other) = populate(&f.db)?;
    let foreign = native_id(&other);
    let untouched = native_state(&f.db, foreign)?;
    let mut book = f.book.clone();
    let mut added = Topic::new("New rich node");
    let mut descriptor = details(&added, &f.study.id, &[foreign]);
    descriptor["parentID"] = json!(foreign);
    descriptor["childMindMapOwnerID"] = json!(foreign);
    descriptor["sortOrder"] = json!(99);
    descriptor["hasChildMindMap"] = json!(true);
    added.extras.insert(DETAILS.into(), descriptor);
    book.sheets[0].root.children = vec![Topic::new("First sibling"), added];
    let mut floating = Topic::new("Detached root");
    let floating_data = details(&floating, &f.study.id, &[]);
    floating.extras.insert(DETAILS.into(), floating_data);
    book.sheets[0].floating.push(floating);
    let started = now_millis();
    let saved = save_book(&f, &f.book, &book, f.revision, "new-rich")?;
    let child = &saved.workbook.sheets[0].root.children[1];
    assert_materialized(&f, child, Some(native_id(&f.book)), 1, &[], started)?;
    assert_materialized(&f, &saved.workbook.sheets[0].floating[0], None, 1, &[], started)?;
    assert_eq!(native_state(&f.db, foreign)?, untouched);
    assert!(links(&f.db)?.is_empty());
    assert_eq!(current(&f.db, &f.study.id)?.1, saved.workbook);
    Ok(())
}

#[test]
fn first_materialization_and_a_real_relationship_replay_as_one_atomic_edit() -> Result<()> {
    let f = fixture()?;
    let before = rollback::persisted_state(&f.db)?;
    let mut book = f.book.clone();
    let sheet = &mut book.sheets[1];
    let parent = &mut sheet.root;
    assert!(!parent.extras.contains_key(DETAILS));
    parent.notes = "New parent body".into();
    let mut child = Topic::new("Linked child");
    let mut parent_data = details(parent, &f.study.id, &[&child.id]);
    parent_data["parentID"] = json!("not-a-parent");
    parent_data["sortOrder"] = json!(42);
    parent.extras.insert(DETAILS.into(), parent_data);
    let child_data = details(&child, &f.study.id, &[&parent.id]);
    child.extras.insert(DETAILS.into(), child_data);
    let mut edge = Relationship::new(parent.id.clone(), child.id.clone(), "Related");
    edge.native_fields.insert("aexus.margin.colorIndex".into(), json!(8));
    parent.children.push(child);
    sheet.relationships.push(edge);

    let started = now_millis();
    let saved = save_book(&f, &f.book, &book, f.revision, "promote-and-link")?;
    let sheet = &saved.workbook.sheets[1];
    let parent = &sheet.root;
    let child = &parent.children[0];
    assert_materialized(&f, parent, None, 1, &[&child.id], started)?;
    assert_materialized(&f, child, Some(&parent.id), 0, &[&parent.id], started)?;
    let rows = links(&f.db)?;
    assert_eq!(rows.len(), 1);
    let row: Value = serde_json::from_str(&rows[0])?;
    assert_eq!(row["id"], sheet.relationships[0].id);
    assert_eq!(row["study"], f.study.id);
    assert_eq!(row["source"], parent.id);
    assert_eq!(row["target"], child.id);
    let record: Value = serde_json::from_str(row["payload"].as_str().context("native link payload")?)?;
    assert_eq!(sheet.relationships[0].native_fields["aexus.margin.linkRecord"], record);
    let after = rollback::persisted_state(&f.db)?;

    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(undone.revision, saved.revision + 1);
    assert_eq!(undone.workbook, f.book);
    assert_eq!(rollback::persisted_state(&f.db)?["nodes"], before["nodes"]);
    assert!(links(&f.db)?.is_empty());
    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, undone.revision,
    )?;
    assert_eq!(redone.revision, undone.revision + 1);
    assert_eq!(redone.workbook, saved.workbook);
    assert_eq!(rollback::persisted_state(&f.db)?["nodes"], after["nodes"]);
    assert_eq!(links(&f.db)?, rows);
    assert_capture_idle(&f.db)
}

#[test]
fn a_new_sheet_cannot_materialize_nodes_under_another_studys_owner() -> Result<()> {
    let f = fixture()?;
    let (_, _, other) = populate(&f.db)?;
    let foreign = native_id(&other);
    let mut book = f.book.clone();
    let mut sheet = Sheet::new("Foreign owner", Topic::new("Attempted root"));
    sheet.extras.insert("aexus.margin.childMapID".into(), json!(foreign));
    let descriptor = details(&sheet.root, &f.study.id, &[]);
    sheet.root.extras.insert(DETAILS.into(), descriptor);
    book.sheets.push(sheet);
    let before = rollback::persisted_state(&f.db)?;
    assert!(matches!(
        save_book(&f, &f.book, &book, f.revision, "foreign-owner"),
        Err(StudyHistoryError::RowConflict { ref table, .. }) if table == "mindmap_nodes"
    ));
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    assert!(links(&f.db)?.is_empty());
    assert_capture_idle(&f.db)
}

#[test]
fn adding_only_a_descriptor_still_materializes_the_portable_node() -> Result<()> {
    let f = fixture()?;
    let mut book = f.book.clone();
    let root = &mut book.sheets[1].root;
    let mut descriptor = details(root, &f.study.id, &[]);
    descriptor["colorIndex"] = json!(0);
    descriptor["parentID"] = json!("forged");
    descriptor["sortOrder"] = json!(99);
    root.extras.insert(DETAILS.into(), descriptor);
    let started = now_millis();
    let saved = save_book(&f, &f.book, &book, f.revision, "descriptor-only")?;
    let card = &saved.workbook.sheets[1].root;
    assert_materialized(&f, card, None, 1, &[], started)?;
    let edited = f.db.save_study_workbook_recorded(
        &f.scope,
        &StudyHistoryEdit::CardTitle {
            sheet_id: saved.workbook.sheets[1].id.clone(),
            topic_id: card.id.clone(),
            expected_title: card.title.clone(),
            expected_native: Some(StudyNativeTitleExpectation {
                node_id: card.id.clone(), title: card.title.clone(),
            }),
            next_title: "Now editable".into(),
        },
        saved.revision, None,
    )?;
    assert_eq!(edited.workbook.sheets[1].root.title, "Now editable");
    Ok(())
}

#[test]
fn independent_sheet_insertions_cannot_collapse_onto_one_native_identity() -> Result<()> {
    let f = fixture()?;
    let mut first = f.book.clone();
    let plain = Topic::new("Portable insertion");
    let id = plain.id.clone();
    first.sheets[0].root.children.push(plain);
    let saved = save_book(&f, &f.book, &first, f.revision, "first-sheet")?;
    let before = rollback::persisted_state(&f.db)?;
    let mut queued = f.book.clone();
    let mut second = Topic::new("Other insertion");
    let mut descriptor = details(&second, &f.study.id, &[]);
    descriptor["id"] = json!(id);
    second.extras.insert(LEGACY.into(), json!(id));
    second.extras.insert(DETAILS.into(), descriptor);
    queued.sheets[1].root.children.push(second);
    assert!(matches!(
        save_book(&f, &f.book, &queued, saved.revision, "second-sheet"),
        Err(StudyHistoryError::InvalidEdit { .. })
    ));
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    Ok(())
}
