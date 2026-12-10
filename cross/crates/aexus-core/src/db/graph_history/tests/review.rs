use super::*;
use aexus_review::{Flashcard, ReviewRating};

fn review_state(db: &AexusDatabase) -> Result<Value> {
    db.with_conn(|conn| Ok(json!({
        "cards": query_strings(conn, "SELECT json_object('id',id,'study',study_set_id,
            'deck',deck_name,'due',printf('%!.17g',due_at),'state',state,'payload',payload_json)
            FROM flashcards ORDER BY id")?,
        "undo": query_strings(conn, "SELECT json_object('log',log_id,'card',card_id,
            'before',before_json,'after',after_json) FROM review_undo ORDER BY log_id")?,
        "logs": query_strings(conn, "SELECT json_object('rowid',rowid,'id',id,'card',card_id,
            'study',study_set_id,'time',printf('%!.17g',reviewed_at),'payload',payload_json)
            FROM review_logs ORDER BY rowid")?,
    })))
}

#[test]
fn linked_card_recolor_replays_exactly_and_refuses_to_overwrite_later_review() -> Result<()> {
    let f = fixture()?;
    let mut card = Flashcard::new(&f.study.id, "Deck", "Card", "Question", "Answer");
    card.source_node_id = Some(f.book.sheets[0].root.id.clone());
    card.color_index = 2;
    f.db.upsert_flashcard(&card)?;
    let first_review = f.db.rate_flashcard(&card.id, ReviewRating::Good, 73)?;
    let before = review_state(&f.db)?;
    let mut painted = f.book.clone();
    let topic = &mut painted.sheets[0].root;
    topic.extras.insert("aexusColorIndex".into(), json!(8));
    topic.extras.get_mut(DETAILS).context("rich fixture")?["colorIndex"] = json!(8);
    topic.style.fill = Some(crate::tokens::highlight_palette()[8].card_header.into());
    let saved = f.db.save_study_workbook_recorded(
        &f.scope, &StudyHistoryEdit::Workbook {
            source: Box::new(f.book.clone()),
            workbook: Box::new(painted), history_group_id: "recolor".into(),
        }, f.revision, None,
    )?;
    assert_eq!(saved.revision, f.revision + 1);
    assert_eq!(f.db.get_flashcard(&card.id)?.context("saved card")?.color_index, 8);
    f.db.with_conn(|conn| {
        let colors: (i32, i32) = conn.query_row(
            "SELECT json_extract(before_json,'$.colorIndex'),json_extract(after_json,'$.colorIndex')
             FROM review_undo WHERE log_id=?1",
            [&first_review.review_log.id], |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        assert_eq!(colors, (8, 8));
        Ok(())
    })?;
    let after = review_state(&f.db)?;

    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(undone.revision, saved.revision + 1);
    assert_eq!(review_state(&f.db)?, before);
    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, undone.revision,
    )?;
    assert_eq!(redone.revision, undone.revision + 1);
    assert_eq!(review_state(&f.db)?, after);

    f.db.rate_flashcard(&card.id, ReviewRating::Hard, 91)?;
    let reviewed = review_state(&f.db)?;
    let native_after_review = native_state(&f.db, native_id(&redone.workbook))?;
    let error = f.db.restore_study_history(
        &f.scope, token(&redone)?, HistoryDirection::Undo, redone.revision,
    );
    assert!(matches!(error, Err(StudyHistoryError::RowConflict { ref table, .. }) if table == "flashcards"));
    let (revision, book) = current(&f.db, &f.study.id)?;
    assert_eq!(revision, redone.revision);
    assert_eq!(serde_json::to_value(&book)?, serde_json::to_value(&redone.workbook)?);
    assert_eq!(native_state(&f.db, native_id(&book))?, native_after_review);
    assert_eq!(review_state(&f.db)?, reviewed);
    assert_eq!(f.db.get_flashcard(&card.id)?.context("reviewed card")?.reps, 2);
    assert_capture_idle(&f.db)?;
    Ok(())
}
