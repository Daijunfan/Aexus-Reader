use super::*;
use crate::models::{
    AexusDocument, DocumentFormat, MindMapLayoutStyle, SplitOrientation, StudyViewMode,
};

const FUTURE_EXACT: &str = "\"historyFuture\":{\"large\":9223372036854775807,\"fraction\":0.12345678901234567890123456789}";
const FUTURE_STABLE: &str = "\"historyFuture\":{\"large\":9223372036854775807,\"fraction\":0.125}";

pub(super) fn study_row(db: &AexusDatabase, id: &str) -> Result<(f64, String)> {
    db.with_conn(|conn| Ok(conn.query_row(
        "SELECT updated_at,payload_json FROM study_sets WHERE id=?1",
        [id], |row| Ok((row.get(0)?, row.get(1)?)),
    )?))
}

pub(super) fn layout_fixture(exact_fraction: bool) -> Result<Fixture> {
    let mut f = fixture()?;
    let mut study = f.study.clone();
    study.updated_at = 1.125;
    for title in ["First document", "Second document"] {
        let document = AexusDocument::new(title, "history-fixture.pdf", DocumentFormat::Pdf, 1, 0);
        f.db.upsert_document(&document)?;
        study.document_ids.push(document.id);
    }
    f.db.upsert_study_set(&study)?;
    let (_, raw) = study_row(&f.db, &study.id)?;
    let mut known: Value = serde_json::from_str(&raw)?;
    known.as_object_mut().context("study object")?.remove("autoOCR");
    known["autoOcr"] = json!(false);
    known["inkLayersByDocument"] = json!({
        (study.document_ids[0].clone()): {
            "activeID": "default", "bindsTextboxes": false,
            "customLayers": [{"id": "history-layer", "name": "Imported alias"}]
        }
    });
    let raw = serde_json::to_string(&known)?;
    let head = raw.strip_suffix('}').context("study object")?;
    let extra = if exact_fraction { FUTURE_EXACT } else { FUTURE_STABLE };
    let raw = format!("{head},{extra}}}");
    f.db.with_conn(|conn| {
        conn.execute("UPDATE study_sets SET payload_json=?2 WHERE id=?1", params![study.id, raw])?;
        Ok(())
    })?;
    native_body(&f.db, native_id(&f.book), "original body", 88.125)?;
    f.study = study;
    Ok(f)
}

fn set_view(db: &AexusDatabase, id: &str, orientation: SplitOrientation, ratio: f64, mode: StudyViewMode) -> Result<()> {
    let mut study = db.get_study_set(id)?.context("view study")?;
    study.split_orientation = orientation;
    study.split_ratio = ratio;
    study.view_mode = mode;
    study.document_ids.reverse();
    study.active_document_id = study.document_ids.first().cloned();
    for state in study.ink_layers_by_document.as_mut().into_iter().flat_map(|layers| layers.values_mut()) {
        state.active_id = "history-layer".into();
        state.reference_id = Some("default".into());
        state.binds_textboxes = true;
    }
    db.update_study_set(study)?;
    Ok(())
}

pub(super) fn record_layout(f: &Fixture, revision: i64, before: MindMapLayoutStyle, after: MindMapLayoutStyle)
    -> StudyHistoryResult<RecordedWorkbookCommit>
{
    f.db.save_study_workbook_recorded(
        &f.scope, &StudyHistoryEdit::Layout { expected_style: before, style: after },
        revision, None,
    )
}

pub(super) fn assert_future(db: &AexusDatabase, id: &str, fraction: &str) -> Result<()> {
    let raw = study_row(db, id)?.1;
    assert!(raw.contains("\"large\":9223372036854775807"));
    assert!(raw.contains(&format!("\"fraction\":{fraction}")));
    Ok(())
}

#[test]
fn layout_replay_restores_snapshot_views_and_uses_each_actual_state_as_the_inverse() -> Result<()> {
    let f = layout_fixture(false)?;
    let old_node = native_state(&f.db, native_id(&f.book))?;
    let saved = record_layout(&f, f.revision, MindMapLayoutStyle::TreeRight, MindMapLayoutStyle::Radial)?;
    assert_eq!(saved.revision, f.revision + 1);
    assert_eq!(saved.study.as_ref().context("layout Study receipt")?.layout_style, MindMapLayoutStyle::Radial);
    let placed_node = native_state(&f.db, native_id(&f.book))?;
    assert_ne!(placed_node.indexed_time, old_node.indexed_time);
    set_view(&f.db, &f.study.id, SplitOrientation::TopDocBottomMap, 0.31, StudyViewMode::MindMapOnly)?;
    assert_future(&f.db, &f.study.id, "0.125")?;
    let current_view = f.db.get_study_set(&f.study.id)?.context("current view")?;
    let undo_started = now_millis();
    let undone = f.db.restore_study_history(
        &f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision,
    )?;
    assert_eq!(undone.revision, saved.revision + 1);
    let study = f.db.get_study_set(&f.study.id)?.context("undone study")?;
    assert_eq!(undone.study.as_ref(), Some(&study));
    assert_eq!(study.layout_style, MindMapLayoutStyle::TreeRight);
    assert_eq!(study.split_orientation, SplitOrientation::LeftMapRightDoc);
    assert_eq!(study.split_ratio, 0.54);
    assert_eq!(study.view_mode, StudyViewMode::SplitDocAndMindMap);
    assert_eq!(study.document_ids, f.study.document_ids);
    assert!(study.active_document_id.is_none());
    let layers = study.ink_layers_by_document.as_ref().context("restored ink")?;
    let ink = layers.get(&f.study.document_ids[0]).context("restored document layers")?;
    assert_eq!(ink.active_id, "history-layer");
    assert_eq!(ink.reference_id.as_deref(), Some("default"));
    assert!(ink.binds_textboxes && ink.custom_layers[0].visible);
    assert_eq!(ink.custom_layers[0].name, "Imported alias");
    assert!(study.updated_at >= undo_started);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, old_node);
    assert_future(&f.db, &f.study.id, "0.125")?;

    set_view(&f.db, &f.study.id, SplitOrientation::LeftDocRightMap, 0.72, StudyViewMode::OutlineOnly)?;
    let redo_started = now_millis();
    let redone = f.db.restore_study_history(
        &f.scope, token(&undone)?, HistoryDirection::Redo, undone.revision,
    )?;
    assert_eq!(redone.revision, undone.revision + 1);
    let study = f.db.get_study_set(&f.study.id)?.context("redone study")?;
    assert_eq!(redone.study.as_ref(), Some(&study));
    assert_eq!(study.layout_style, MindMapLayoutStyle::Radial);
    assert_eq!(study.split_orientation, current_view.split_orientation);
    assert_eq!(study.split_ratio, current_view.split_ratio);
    assert_eq!(study.view_mode, current_view.view_mode);
    assert_eq!(study.document_ids, current_view.document_ids);
    assert_eq!(study.active_document_id, current_view.active_document_id);
    assert!(study.updated_at >= redo_started);
    assert_eq!(native_state(&f.db, native_id(&f.book))?, placed_node);
    assert_future(&f.db, &f.study.id, "0.125")?;

    let repeated = record_layout(&f, redone.revision, MindMapLayoutStyle::Radial, MindMapLayoutStyle::Radial)?;
    assert_eq!(repeated.revision, redone.revision + 1);
    assert!(repeated.history.is_some());
    assert_capture_idle(&f.db)?;
    Ok(())
}

#[test]
fn layout_replay_refuses_independent_title_unknown_and_layer_visibility_changes_atomically() -> Result<()> {
    for changed_field in ["title", "unknown", "visibility"] {
        let f = layout_fixture(false)?;
        let saved = record_layout(&f, f.revision, MindMapLayoutStyle::TreeRight, MindMapLayoutStyle::Radial)?;
        if changed_field == "visibility" {
            let mut study = f.db.get_study_set(&f.study.id)?.context("current study")?;
            let layers = study.ink_layers_by_document.as_mut().context("ink fixture")?;
            layers.get_mut(&f.study.document_ids[0]).context("document ink")?.custom_layers[0].visible = false;
            f.db.update_study_set(study)?;
        } else {
            f.db.with_conn(|conn| {
                if changed_field == "title" {
                    conn.execute(
                        "UPDATE study_sets SET title='Independent title',
                         payload_json=json_set(payload_json,'$.title','Independent title') WHERE id=?1",
                        [&f.study.id],
                    )?;
                } else {
                    conn.execute(
                        "UPDATE study_sets SET payload_json=json_set(payload_json,'$.historyFuture.changed',1)
                         WHERE id=?1", [&f.study.id],
                    )?;
                }
                Ok(())
            })?;
        }
        let study_before = study_row(&f.db, &f.study.id)?;
        let before = rollback::persisted_state(&f.db)?;
        assert!(matches!(
            f.db.restore_study_history(&f.scope, token(&saved)?, HistoryDirection::Undo, saved.revision),
            Err(StudyHistoryError::RowConflict { ref table, .. }) if table == "study_sets"
        ));
        assert_eq!(study_row(&f.db, &f.study.id)?, study_before);
        assert_eq!(rollback::persisted_state(&f.db)?, before);
        assert_capture_idle(&f.db)?;
    }
    Ok(())
}
