use super::*;
use super::layout::{layout_fixture, record_layout, study_row};
use crate::models::{AexusDocument, AttachedPdfNotebook, DocumentFormat, MindMapLayoutStyle};

#[test]
fn replay_keeps_live_notebook_bindings_and_does_not_revive_a_removed_notebook() -> Result<()> {
    let f = layout_fixture(false)?;
    let saved = record_layout(&f, f.revision, MindMapLayoutStyle::TreeRight, MindMapLayoutStyle::Radial)?;
    let notebook = AexusDocument::new("Notes", "notes.pdf", DocumentFormat::Pdf, 1, 0);
    let pair = AttachedPdfNotebook {
        id: String::new(), source_document_id: f.study.document_ids[0].clone(),
        notebook_document_id: notebook.id.clone(), page_offset: 0,
    };
    let mut attached = f.db.bind_attached_notebook(&f.study.id, &pair, Some(&notebook), None)?;
    attached.active_document_id = Some(notebook.id.clone());
    attached.document_ids.reverse();
    f.db.upsert_study_set(&attached)?;

    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    let view = undone.study.as_ref().context("undo Study")?;
    let mut expected = f.study.document_ids.clone();
    expected.push(notebook.id.clone());
    assert_eq!(view.document_ids, expected);
    assert_eq!(view.attached_notebooks, attached.attached_notebooks);
    assert_eq!(view.active_document_id, f.study.active_document_id);

    let detached = f.db.unbind_attached_notebook(&f.study.id, &pair, true)?;
    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, undone.revision,
    )?;
    let view = redone.study.context("redo Study")?;
    assert!(view.attached_notebooks.is_none());
    assert_eq!(view.active_document_id, detached.active_document_id);
    assert_eq!(view.document_ids, f.study.document_ids.iter().rev().cloned().collect::<Vec<_>>());
    assert!(f.db.get_document(&notebook.id)?.context("removed notebook")?.is_trashed);
    Ok(())
}

#[test]
fn invalid_document_membership_cannot_move_a_layout_entry() -> Result<()> {
    let f = layout_fixture(false)?;
    let saved = record_layout(&f, f.revision, MindMapLayoutStyle::TreeRight, MindMapLayoutStyle::Radial)?;
    let other = AexusDocument::new("Foreign", "foreign.pdf", DocumentFormat::Pdf, 1, 0);
    f.db.upsert_document(&other)?;
    let first = &f.study.document_ids[0];
    let second = &f.study.document_ids[1];
    for ids in [json!([first]), json!([first, second, other.id]), json!([first, second, first]),
                json!([first, second])] {
        f.db.with_conn(|conn| {
            conn.execute(
                "UPDATE study_sets SET payload_json=json_set(payload_json,'$.documentIDs',json(?2))
                 WHERE id=?1", params![f.study.id, ids.to_string()],
            )?;
            if ids == json!([first, second]) {
                conn.execute("UPDATE documents SET is_trashed=1 WHERE id=?1", [second])?;
            }
            Ok(())
        })?;
        let study = study_row(&f.db, &f.study.id)?;
        let before = rollback::persisted_state(&f.db)?;
        assert!(matches!(
            f.db.restore_study_history(&f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision),
            Err(StudyHistoryError::RowConflict { ref table, .. }) if table == "study_sets"
        ));
        assert_eq!(study_row(&f.db, &f.study.id)?, study);
        assert_eq!(rollback::persisted_state(&f.db)?, before);
    }
    Ok(())
}
