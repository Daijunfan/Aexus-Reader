use super::*;

pub(super) fn persisted_state(db: &AexusDatabase) -> Result<Value> {
    db.with_conn(|conn| Ok(json!({
        "books": query_strings(conn, "SELECT json_object('study',study_set_id,'revision',revision,
            'payload',payload_json) FROM study_mind_maps ORDER BY study_set_id")?,
        "nodes": query_strings(conn, "SELECT json_object('id',id,'time',printf('%!.17g',updated_at),
            'payload',payload_json) FROM mindmap_nodes ORDER BY id")?,
        "fts": query_strings(conn, "SELECT json_object('rowid',rowid,'kind',entity_kind,
            'id',entity_id,'study',study_set_id,'document',document_id,'page',page_index,
            'title',title,'body',body,'tags',tags) FROM aexus_fts ORDER BY rowid")?,
        "entries": query_strings(conn, "SELECT json_object('entry',entry_id,'scope',scope_id,
            'ordinal',ordinal,'head',head,'group',group_key,'undone',undone)
            FROM temp.graph_history_entries ORDER BY entry_id")?,
        "rows": query_strings(conn, "SELECT json_object('entry',entry_id,'ordinal',ordinal,
            'table',table_name,'key',row_key,'before',before_row,'after',after_row)
            FROM temp.graph_history_rows ORDER BY entry_id,ordinal")?,
    })))
}

#[test]
fn late_read_failure_rolls_back_rows_history_and_capture_context_before_retry() -> Result<()> {
    let f = fixture()?;
    f.db.enable_offline_history("Unfinished CLI command")?;
    let before = persisted_state(&f.db)?;
    let cli_before = isolation::cli_state(&f.db)?;
    let native_before = native_state(&f.db, native_id(&f.book))?;
    f.db.with_conn(|conn| {
        conn.execute_batch(
            "PRAGMA recursive_triggers=ON;
             CREATE TEMP TRIGGER poison_recorded_read AFTER INSERT ON main.study_mind_maps
             BEGIN UPDATE study_mind_maps
               SET payload_json=json_set(payload_json,'$.sheets','unreadable')
               WHERE study_set_id=NEW.study_set_id;
             END;",
        )?;
        Ok(())
    })?;

    // The write and FTS projection use the submitted in-memory graph. Its final
    // canonical read sees the poisoned row only after all those writes occurred.
    let failure = f.db.save_study_workbook_recorded(
        &f.scope, &title_edit(&f.book, "Must roll back"), f.revision, None,
    );
    assert!(matches!(failure, Err(StudyHistoryError::Storage { .. })));
    assert_eq!(persisted_state(&f.db)?, before);
    assert_eq!(isolation::cli_state(&f.db)?, cli_before);
    assert_capture_idle(&f.db)?;
    f.db.with_conn(|conn| {
        conn.execute_batch("DROP TRIGGER poison_recorded_read;")?;
        Ok(())
    })?;

    // Recursive REPLACE delete/insert triggers still form one before/after fact.
    let saved = save_title(&f, f.revision, &f.book, "Retry succeeds", None)?;
    assert_eq!(saved.revision, f.revision + 1);
    assert_eq!(saved.workbook.sheets[0].root.title, "Retry succeeds");
    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(undone.revision, saved.revision + 1);
    assert_eq!(undone.workbook.sheets[0].root.title, "Original");
    assert_eq!(native_state(&f.db, native_id(&f.book))?, native_before);
    assert_eq!(isolation::cli_state(&f.db)?, cli_before);
    assert_capture_idle(&f.db)?;
    Ok(())
}
