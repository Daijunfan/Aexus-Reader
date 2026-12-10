use super::*;

const LINK_ID: &str = "continuation-native-link";
const LINK_RECORD: &str = "aexus.margin.linkRecord";

fn link_payload(db: &AexusDatabase) -> Result<String> {
    db.with_conn(|conn| Ok(conn.query_row(
        "SELECT payload_json FROM cross_links WHERE id=?1", [LINK_ID], |row| row.get(0),
    )?))
}

fn linked_fixture() -> Result<Fixture> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Native relationships", Vec::new());
    db.upsert_study_set(&study)?;
    db.with_conn(|conn| {
        for (id, peer) in [("continuation-a", "continuation-b"), ("continuation-b", "continuation-a")] {
            let row = json!({
                "id": id, "studySetID": study.id, "title": id, "bodyText": "",
                "createdAt": 1.125, "updatedAt": 2.125, "linkedNodeIDs": [peer]
            });
            conn.execute(
                "INSERT INTO mindmap_nodes(id,study_set_id,updated_at,payload_json) VALUES(?1,?2,?3,?4)",
                params![id, study.id, 2.125, row.to_string()],
            )?;
        }
        let link = json!({
            "id": LINK_ID, "studySetID": study.id,
            "sourceNodeID": "continuation-a", "targetNodeID": "continuation-b",
            "label": "Original edge", "style": "curvedArrow", "colorIndex": 8,
            "controlOffset": {"x": 17.5, "y": -8.0}, "createdAt": 123.125,
            "future": {"large": i64::MAX}
        });
        conn.execute(
            "INSERT INTO cross_links(id,study_set_id,source_node_id,target_node_id,payload_json)
             VALUES(?1,?2,'continuation-a','continuation-b',?3)",
            params![LINK_ID, study.id, link.to_string()],
        )?;
        Ok(())
    })?;
    db.load_or_create_workbook(&study.id)?;
    let (revision, book) = current(&db, &study.id)?;
    let scope = db.open_study_history(&study.id)?;
    Ok(Fixture { db, study, revision, book, scope })
}

#[test]
fn queued_relationship_edits_keep_derived_records_and_guard_independent_native_changes() -> Result<()> {
    let f = linked_fixture()?;
    assert_eq!(f.book.sheets[0].relationships.len(), 1);
    let mut first_submission = f.book.clone();
    first_submission.sheets[0].relationships[0].title = "First edge edit".into();
    let first = save_book(&f, &f.book, &first_submission, f.revision, "first-edge")?;
    let mut queued = first_submission.clone();
    queued.sheets[0].relationships[0].line_width = Some(3.0);
    let second = save_book(&f, &first_submission, &queued, first.revision, "queued-edge-style")?;
    let saved_raw = link_payload(&f.db)?;
    let saved_link: Value = serde_json::from_str(&saved_raw)?;
    assert_eq!(saved_link["label"], "First edge edit");
    assert_eq!(saved_link["lineWidth"], json!(3.0));
    assert_eq!(saved_link["future"]["large"].as_i64(), Some(i64::MAX));
    assert_eq!(saved_link["controlOffset"], json!({"x": 17.5, "y": -8.0}));
    assert_eq!(second.workbook.sheets[0].relationships[0].native_fields[LINK_RECORD], saved_link);

    let mut external: Value = serde_json::from_str(&saved_raw)?;
    external["label"] = json!("Independent native edge");
    external["controlOffset"]["x"] = json!(99.25);
    let external_raw = format!("{}\n", serde_json::to_string(&external)?);
    f.db.with_conn(|conn| {
        conn.execute("UPDATE cross_links SET payload_json=?2 WHERE id=?1", params![LINK_ID, external_raw])?;
        Ok(())
    })?;
    let mut unrelated_style = second.workbook.clone();
    unrelated_style.sheets[0].root.style.bold = Some(true);
    let third = save_book(
        &f, &second.workbook, &unrelated_style, second.revision, "unrelated-style",
    )?;
    assert_eq!(link_payload(&f.db)?, external_raw);

    let mut conflicting = third.workbook.clone();
    conflicting.sheets[0].relationships[0].title = "Must not overwrite native".into();
    let before = rollback::persisted_state(&f.db)?;
    assert!(matches!(
        save_book(&f, &third.workbook, &conflicting, third.revision, "conflicting-edge"),
        Err(StudyHistoryError::RowConflict { ref table, .. }) if table == "cross_links"
    ));
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    assert_eq!(link_payload(&f.db)?, external_raw);
    assert_capture_idle(&f.db)?;
    Ok(())
}
