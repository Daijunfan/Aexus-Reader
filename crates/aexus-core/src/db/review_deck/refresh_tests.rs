use super::{AexusDatabase, Excerpt, Flashcard, Mode};
use crate::StudySet;
use aexus_review::ReviewRating;
use anyhow::Result;
use serde_json::json;

#[test]
fn exact_refresh_preserves_manual_questions_schedule_history_and_request_order() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("refresh", vec![]);
    db.upsert_study_set(&study)?;
    let excerpt: Excerpt = serde_json::from_value(json!({
        "id":"source", "studySetID":study.id, "documentID":"doc", "pageIndex":7,
        "text":"Current excerpt", "colorIndex":4, "tags":["source tag"], "createdAt":1, "updatedAt":2
    }))?;
    db.upsert_excerpt(&excerpt)?;
    let mut manual = Flashcard::new(&study.id, "deck", "Personal title", "Personal prompt", "Old back");
    manual.id = "a-manual".into();
    manual.source_excerpt_id = Some(excerpt.id.clone());
    manual.question_mode = Mode::Cloze;
    manual.cloze_markup = "{{c3::personal}}".into();
    manual.is_question_manually_edited = Some(true);
    db.upsert_flashcard(&manual)?;
    for (id, source) in [("z-auto", Some("source")), ("stable", Some("source")),
        ("unlinked", None), ("unavailable", Some("gone")), ("split#c3", Some("source"))] {
        let mut card = Flashcard::new(&study.id, "deck", "", "", "");
        card.id = id.into();
        card.source_excerpt_id = source.map(str::to_owned);
        db.upsert_flashcard(&card)?;
    }
    db.refresh_existing_review_questions(&["stable".into()])?;
    for card in db.list_flashcards(Some(&study.id), None)? {
        db.rate_flashcard(&card.id, ReviewRating::Good, 320)?;
    }
    let logs = db.list_review_logs(Some(&study.id))?;
    assert_eq!(logs.len(), 6);
    let mut expected = db.get_flashcard(&manual.id)?.unwrap();
    expected.back_content = excerpt.text.clone();
    expected.document_id = Some(excerpt.document_id.clone());
    expected.page_index = Some(excerpt.page_index);
    expected.tags = excerpt.tags.clone();
    expected.color_index = excerpt.color_index;

    let writes = || db.with_conn(|conn| Ok(conn.query_row("SELECT total_changes()", [], |r| r.get::<_, i64>(0))?));
    let before_empty = writes()?;
    let empty = db.refresh_existing_review_questions(&[])?;
    assert!(empty.updated_card_ids.is_empty());
    assert_eq!(writes()?, before_empty);

    let mut ids = vec!["z-auto".into(), "z-aut".into(), "Z-AUTO".into()];
    ids.extend((0..257).map(|i| format!("missing-{i}")));
    ids.extend(["a-manual", "z-auto", "a-manual", "stable", "unlinked", "unavailable", "split#c3"].map(str::to_owned));
    let changes = db.refresh_existing_review_questions(&ids)?;
    assert_eq!(changes.updated_card_ids, ["z-auto", "a-manual"]);
    assert_eq!((changes.updated_count, changes.unchanged_count, changes.unlinked_card_count,
        changes.unavailable_source_count, changes.unmatched_split_cloze_count, changes.missing_card_count),
        (2, 1, 1, 1, 1, 259));
    assert_eq!(db.get_flashcard(&manual.id)?.unwrap(), expected);
    assert_eq!(db.list_review_logs(Some(&study.id))?, logs);
    assert_eq!(db.list_flashcards(Some(&study.id), None)?.len(), 6);
    let undos = db.with_conn(|conn| {
        let mut stmt = conn.prepare("SELECT card_id FROM review_undo ORDER BY card_id")?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
    })?;
    assert_eq!(undos, ["split#c3", "stable", "unavailable", "unlinked"]);
    Ok(())
}
