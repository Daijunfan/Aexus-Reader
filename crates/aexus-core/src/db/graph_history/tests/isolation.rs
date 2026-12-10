use super::*;

pub(super) fn cli_state(db: &AexusDatabase) -> Result<Value> {
    db.with_conn(|conn| Ok(json!({
        "entries": query_strings(conn, "SELECT json_object('seq',seq,'id',entry_id,
            'label',label,'undone',undone) FROM cli_history_entries ORDER BY seq")?,
        "rows": query_strings(conn, "SELECT json_object('entry',entry_id,'table',table_name,
            'key',row_key,'before',before_row,'after',after_row) FROM cli_history_rows
            ORDER BY entry_id,table_name,row_key")?,
        "context": query_strings(conn, "SELECT json_object('rowid',rowid,'id',entry_id,
            'label',label) FROM temp.cli_history_context ORDER BY rowid")?,
        "prior": query_strings(conn, "SELECT json_object('table',table_name,'payload',payload)
            FROM temp.cli_history_prior ORDER BY table_name")?,
    })))
}

#[test]
fn graph_capture_and_replay_leave_cli_context_and_redo_untouched() -> Result<()> {
    let f = fixture()?;
    let unrelated = StudySet::new("CLI only", Vec::new());
    f.db.enable_offline_history("CLI create")?;
    f.db.upsert_study_set(&unrelated)?;
    let cli_undo = f.db.undo_offline()?;
    assert_eq!(cli_undo["applied"], true);
    assert_eq!(cli_undo["canRedo"], true);
    assert!(f.db.get_study_set(&unrelated.id)?.is_none());
    f.db.enable_offline_history("Pending CLI command")?;
    let before = cli_state(&f.db)?;

    let saved = save_title(&f, f.revision, &f.book, "UI title", None)?;
    assert_eq!(cli_state(&f.db)?, before);
    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(cli_state(&f.db)?, before);
    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, undone.revision,
    )?;
    assert_eq!(redone.workbook.sheets[0].root.title, "UI title");
    assert_eq!(cli_state(&f.db)?, before);
    assert_capture_idle(&f.db)?;

    let replayed_cli = f.db.redo_offline()?;
    assert_eq!(replayed_cli["applied"], true);
    assert_eq!(f.db.get_study_set(&unrelated.id)?.context("CLI redo study")?.title, "CLI only");
    assert_eq!(current(&f.db, &f.study.id)?.0, redone.revision);
    Ok(())
}
