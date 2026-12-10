use super::*;
use aexus_mind::Boundary;

const RECT: &str = "aexus.margin.frameRect";

fn fixed_frame() -> Result<Fixture> {
    let mut f = fixture()?;
    let mut frame = Boundary::new(vec![f.book.sheets[0].root.id.clone()], "Fixed");
    frame.native_fields.insert(RECT.into(), json!({
        "x": 1, "y": 2, "width": 100, "height": 80,
        "vendor": {"layers": [{"name": "old", "counter": i64::MAX}]}
    }));
    f.book.sheets[0].boundaries.push(frame);
    f.book.metadata.insert("aexus.margin.frameProjectionVersion".into(), json!(2));
    f.db.save_study_workbook(&f.study.id, &f.book, Some(f.revision))?;
    (f.revision, f.book) = current(&f.db, &f.study.id)?;
    Ok(f)
}

fn raw_frame(f: &Fixture) -> Result<String> {
    let id = &f.book.sheets[0].boundaries[0].id;
    f.db.with_conn(|conn| Ok(conn.query_row(
        "SELECT payload_json FROM mindmap_frames WHERE id=?1", [id], |row| row.get(0),
    )?))
}

#[test]
fn title_and_resize_preserve_fixed_frame_extensions_through_replay() -> Result<()> {
    let f = fixed_frame()?;
    let original: Value = serde_json::from_str(&raw_frame(&f)?)?;
    let mut renamed = f.book.clone();
    renamed.sheets[0].boundaries[0].title = "Renamed".into();
    let saved = save_book(&f, &f.book, &renamed, f.revision, "rename")?;
    let before = raw_frame(&f)?;
    let renamed_row: Value = serde_json::from_str(&before)?;
    assert_eq!(renamed_row["title"], "Renamed");
    assert_eq!(renamed_row[RECT], original[RECT]);

    let mut resized = saved.workbook.clone();
    resized.sheets[0].boundaries[0].native_fields.insert(
        RECT.into(), json!({"x": 7, "y": 9, "width": 200, "height": 80}),
    );
    let moved = save_book(&f, &saved.workbook, &resized, saved.revision, "resize")?;
    let after = raw_frame(&f)?;
    let row: Value = serde_json::from_str(&after)?;
    assert_eq!(row[RECT]["width"], 200);
    assert_eq!(row["rect"]["width"].as_f64(), Some(200.0));
    assert_eq!(row[RECT]["vendor"]["layers"][0]["counter"].as_i64(), Some(i64::MAX));
    assert_eq!(row[RECT]["vendor"], original[RECT]["vendor"]);
    assert_eq!(moved.workbook.sheets[0].boundaries[0].native_fields[RECT], row[RECT]);
    let undo = f.db.restore_study_history(
        &f.scope, token(&moved)?, HistoryDirection::Undo, moved.revision,
    )?;
    assert_eq!(raw_frame(&f)?, before);
    f.db.restore_study_history(&f.scope, token(&undo)?, HistoryDirection::Redo, undo.revision)?;
    assert_eq!(raw_frame(&f)?, after);
    Ok(())
}

#[test]
fn native_fixed_frame_extension_drift_blocks_rewrite_but_not_unrelated_edits() -> Result<()> {
    let f = fixed_frame()?;
    let mut row: Value = serde_json::from_str(&raw_frame(&f)?)?;
    row[RECT]["vendor"]["layers"][0]["name"] = json!("fresh");
    let raw = format!("\n{row}\t");
    f.db.with_conn(|conn| {
        conn.execute("UPDATE mindmap_frames SET payload_json=?1 WHERE id=?2",
            params![raw, f.book.sheets[0].boundaries[0].id])?;
        Ok(())
    })?;
    let before = rollback::persisted_state(&f.db)?;
    let mut renamed = f.book.clone();
    renamed.sheets[0].boundaries[0].title = "Late edit".into();
    assert!(matches!(
        save_book(&f, &f.book, &renamed, f.revision, "rename"),
        Err(StudyHistoryError::RowConflict { table, .. }) if table == "mindmap_frames"
    ));
    assert_eq!(raw_frame(&f)?, raw);
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    assert_capture_idle(&f.db)?;

    let mut unrelated = f.book.clone();
    unrelated.sheets[1].title = "Another sheet".into();
    let saved = save_book(&f, &f.book, &unrelated, f.revision, "other")?;
    assert_eq!(saved.revision, f.revision + 1);
    assert_eq!(raw_frame(&f)?, raw);
    Ok(())
}
