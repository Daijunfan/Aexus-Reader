use super::{db_work, map_err, AppState, CmdResult};
use aexus_core::models::{AttachedPdfNotebook, StudySet};
use tauri::State;

#[tauri::command]
pub async fn create_attached_notebook(state: State<'_, AppState>, study_set_id: String,
    source_document_id: String) -> CmdResult<StudySet> {
    db_work(state, move |db| db.create_attached_notebook(&study_set_id, &source_document_id).map_err(map_err)).await
}

#[tauri::command]
pub async fn bind_attached_notebook(state: State<'_, AppState>, study_set_id: String,
    pair: AttachedPdfNotebook) -> CmdResult<StudySet> {
    db_work(state, move |db| db.bind_attached_notebook(&study_set_id, &pair, None, None).map_err(map_err)).await
}

#[tauri::command]
pub async fn unbind_attached_notebook(state: State<'_, AppState>, study_set_id: String,
    pair: AttachedPdfNotebook, trash_notebook: bool) -> CmdResult<StudySet> {
    db_work(state, move |db| db.unbind_attached_notebook(&study_set_id, &pair, trash_notebook).map_err(map_err)).await
}
