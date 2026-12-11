use super::*;
use crate::models::MindMapLayoutStyle;

#[test]
fn failed_layout_inverse_publication_rolls_back_all_rows_and_keeps_the_token_retryable() -> Result<()> {
    let f = layout::layout_fixture(false)?;
    let original = native_state(&f.db, native_id(&f.book))?;
    let saved = layout::record_layout(
        &f, f.revision, MindMapLayoutStyle::TreeRight, MindMapLayoutStyle::Radial,
    )?;
    let mut view = f.db.get_study_set(&f.study.id)?.context("current layout view")?;
    view.split_ratio = 0.37;
    f.db.update_study_set(view)?;
    f.db.enable_offline_history("Pending CLI operation")?;
    let study = layout::study_row(&f.db, &f.study.id)?;
    let before = rollback::persisted_state(&f.db)?;
    let cli = isolation::cli_state(&f.db)?;
    let geometry = || f.db.with_conn(|conn| query_strings(conn,
        "SELECT json_array(id,printf('%!.17g',x),printf('%!.17g',y),
         printf('%!.17g',width),printf('%!.17g',height)) FROM mindmap_nodes ORDER BY id",
    ));
    let placed = geometry()?;
    f.db.with_conn(|conn| {
        // Replay has already restored the Study and graph, rebuilt FTS and rebased
        // workbook endpoints when it publishes this inverse Study snapshot.
        conn.execute_batch(
            "CREATE TEMP TRIGGER fail_layout_inverse AFTER UPDATE OF before_row,after_row
             ON temp.graph_history_rows WHEN NEW.table_name='study_sets'
             BEGIN SELECT RAISE(ABORT,'forced layout inverse failure'); END;",
        )?;
        Ok(())
    })?;
    let saved_token = token(&saved)?;
    let undo = || f.db.restore_study_history(
        &f.scope, saved_token, HistoryDirection::Undo, saved.revision,
    );
    assert!(matches!(undo(), Err(StudyHistoryError::Storage { ref message })
        if message.contains("forced layout inverse failure")));
    assert_eq!(layout::study_row(&f.db, &f.study.id)?, study);
    assert_eq!(geometry()?, placed);
    assert_eq!(rollback::persisted_state(&f.db)?, before);
    assert_eq!(isolation::cli_state(&f.db)?, cli);
    assert_capture_idle(&f.db)?;
    f.db.with_conn(|conn| {
        conn.execute_batch("DROP TRIGGER temp.fail_layout_inverse;")?;
        Ok(())
    })?;
    let undone = undo()?;
    assert_eq!(undone.revision, saved.revision + 1);
    assert_ne!(token(&undone)?, token(&saved)?);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, original);
    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, undone.revision,
    )?;
    assert_eq!(redone.study.context("inverse Study receipt")?.split_ratio, 0.37);
    assert_eq!(isolation::cli_state(&f.db)?, cli);
    Ok(())
}
