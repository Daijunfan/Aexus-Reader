use super::*;
use super::layout::{assert_future, layout_fixture, record_layout, study_row};
use crate::models::MindMapLayoutStyle;

#[test]
fn adjacent_layouts_undo_and_redo_twice_without_losing_raw_unknown_numbers() -> Result<()> {
    for (indexed, stamp) in [(1.125_f64, 1125.0_f64), (9_000_000_000_000.125, 9_000_000_000_000.125)] {
        let f = layout_fixture(true)?;
        f.db.with_conn(|conn| {
            conn.execute(
                "UPDATE study_sets SET updated_at=?2,
                 payload_json=json_set(payload_json,'$.updatedAt',json(?3)) WHERE id=?1",
                params![f.study.id, indexed, serde_json::to_string(&stamp)?],
            )?;
            Ok(())
        })?;
        assert_eq!(study_row(&f.db, &f.study.id)?.0, indexed);
        assert_eq!(f.db.get_study_set(&f.study.id)?.context("clock fixture")?.updated_at, stamp);
        adjacent_layout_roundtrip(f)?;
    }
    Ok(())
}

fn adjacent_layout_roundtrip(f: Fixture) -> Result<()> {
    let original_node = native_state(&f.db, native_id(&f.book))?;
    let first = record_layout(&f, f.revision, MindMapLayoutStyle::TreeRight, MindMapLayoutStyle::Radial)?;
    assert_eq!(first.study.as_ref().context("first Study clock")?.updated_at, study_row(&f.db, &f.study.id)?.0);
    let first_node = native_state(&f.db, native_id(&f.book))?;
    let second = record_layout(&f, first.revision, MindMapLayoutStyle::Radial, MindMapLayoutStyle::TreeDown)?;
    let second_node = native_state(&f.db, native_id(&f.book))?;
    assert!(!first.history.as_ref().context("first layout")?.coalesced);
    assert!(!second.history.as_ref().context("second layout")?.coalesced);

    let undo_second = f.db.restore_study_history(
        &f.scope, token(&second)?, HistoryDirection::Undo, second.revision,
    )?;
    assert_eq!(undo_second.revision, second.revision + 1);
    assert_eq!(undo_second.study.as_ref().context("Study receipt")?.layout_style, MindMapLayoutStyle::Radial);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, first_node);
    let undo_first = f.db.restore_study_history(
        &f.scope, token(&first)?, HistoryDirection::Undo, undo_second.revision,
    )?;
    assert_eq!(undo_first.revision, undo_second.revision + 1);
    assert_eq!(undo_first.study.as_ref().context("Study receipt")?.layout_style, MindMapLayoutStyle::TreeRight);
    assert_eq!(undo_first.study.as_ref().context("restored Study clock")?.updated_at, study_row(&f.db, &f.study.id)?.0);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, original_node);
    assert_future(&f.db, &f.study.id, "0.12345678901234567890123456789")?;

    let redo_first = f.db.restore_study_history(
        &f.scope, token(&undo_first)?, HistoryDirection::Redo, undo_first.revision,
    )?;
    assert_eq!(redo_first.revision, undo_first.revision + 1);
    assert_eq!(redo_first.study.as_ref().context("Study receipt")?.layout_style, MindMapLayoutStyle::Radial);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, first_node);
    let redo_second = f.db.restore_study_history(
        &f.scope, token(&undo_second)?, HistoryDirection::Redo, redo_first.revision,
    )?;
    assert_eq!(redo_second.revision, redo_first.revision + 1);
    assert_eq!(redo_second.study.as_ref().context("Study receipt")?.layout_style, MindMapLayoutStyle::TreeDown);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, second_node);
    assert_future(&f.db, &f.study.id, "0.12345678901234567890123456789")?;
    assert_capture_idle(&f.db)?;
    Ok(())
}

#[test]
fn ordinary_workbook_cannot_acquire_layout_privileges_through_a_study_write_trigger() -> Result<()> {
    let f = fixture()?;
    let before = rollback::persisted_state(&f.db)?;
    let study_before = study_row(&f.db, &f.study.id)?;
    f.db.with_conn(|conn| {
        conn.execute_batch(
            "CREATE TEMP TRIGGER unexpected_study_write AFTER INSERT ON main.study_mind_maps
             BEGIN UPDATE study_sets SET title='Must roll back',
               payload_json=json_set(payload_json,'$.title','Must roll back')
               WHERE id=NEW.study_set_id;
             END;",
        )?;
        Ok(())
    })?;
    let mut submitted = f.book.clone();
    submitted.sheets[0].root.style.bold = Some(true);
    assert!(matches!(
        save_book(&f, &f.book, &submitted, f.revision, "ordinary-style"),
        Err(StudyHistoryError::ScopeMismatch)
    ));
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    assert_eq!(study_row(&f.db, &f.study.id)?, study_before);
    assert_capture_idle(&f.db)?;
    Ok(())
}
