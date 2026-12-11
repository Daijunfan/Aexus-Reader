use super::*;
use crate::models::StudySet;

#[test]
fn analytics_shares_visibility_and_retains_deleted_card_history() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let live = StudySet::new("active", vec![]);
    let mut trashed = StudySet::new("trash", vec![]);
    db.upsert_study_set(&live)?;
    db.upsert_study_set(&trashed)?;
    for study in [&live, &trashed] {
        let card = Flashcard::new(&study.id, "deck", "title", "question", "answer");
        db.upsert_flashcard(&card)?;
        db.rate_flashcard(&card.id, ReviewRating::Good, 100)?;
    }
    trashed.is_trashed = true;
    db.upsert_study_set(&trashed)?;
    let (cards, logs) = db.review_stats_snapshot(None)?;
    assert_eq!((cards.len(), logs.len()), (1, 1));
    assert_eq!(cards[0].study_set_id, live.id);
    assert_eq!(logs[0].card_id, cards[0].id);
    assert_eq!(db.list_review_logs(None)?.len(), 2);
    let hidden = db.review_stats_snapshot(Some(&trashed.id))?;
    assert!(hidden.0.is_empty() && hidden.1.is_empty());

    db.delete_review_deck(&live.id, "deck", std::slice::from_ref(&cards[0].id))?;
    let (remaining, history) = db.review_stats_snapshot(Some(&live.id))?;
    assert!(remaining.is_empty());
    assert_eq!(history, logs);
    Ok(())
}

#[test]
fn stale_review_log_or_changed_owner_cannot_be_undone() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let card = Flashcard::new("study", "deck", "title", "question", "answer");
    db.upsert_flashcard(&card)?;
    let preview = db.rate_flashcard(&card.id, ReviewRating::Easy, 500)?;
    let id = &preview.review_log.id;
    db.with_transaction(|conn| {
        conn.execute("UPDATE review_logs SET payload_json=json_set(payload_json,'$.durationMs',501)
                      WHERE id=?1", [id])?;
        Ok(())
    })?;
    assert!(db.undo_flashcard_rating(id).is_err());
    assert_eq!(db.list_review_logs(None)?[0].duration_ms, 501);
    assert_eq!(db.get_flashcard(&card.id)?.unwrap().reps, 1);
    db.with_transaction(|conn| {
        conn.execute("UPDATE review_logs SET payload_json=json_set(payload_json,'$.durationMs',500),
                      study_set_id='different' WHERE id=?1", [id])?;
        Ok(())
    })?;
    assert!(db.undo_flashcard_rating(id).is_err());
    db.with_transaction(|conn| {
        conn.execute("UPDATE review_logs SET study_set_id='study' WHERE id=?1", [id])?;
        Ok(())
    })?;
    assert_eq!(db.undo_flashcard_rating(id)?, card);
    assert!(db.list_review_logs(None)?.is_empty());
    Ok(())
}

#[test]
fn repeated_undo_checks_latest_row_and_accepts_legacy_card_snapshots() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let card = Flashcard::new("study", "deck", "title", "question", "answer");
    db.upsert_flashcard(&card)?;
    let first = db.rate_flashcard(&card.id, ReviewRating::Hard, 100)?;
    db.with_transaction(|conn| {
        conn.execute("UPDATE review_undo SET after_json=json_remove(after_json,'$._reviewLog')", [])?;
        Ok(())
    })?;
    let second = db.rate_flashcard(&card.id, ReviewRating::Good, 200)?;
    assert!(db.undo_flashcard_rating(&first.review_log.id).is_err());
    assert_eq!(db.undo_flashcard_rating(&second.review_log.id)?.reps, 1);
    assert_eq!(db.undo_flashcard_rating(&first.review_log.id)?, card);
    assert!(db.undo_flashcard_rating(&first.review_log.id).is_err());
    Ok(())
}
