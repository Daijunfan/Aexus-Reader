use super::{db_work, map_err, CmdResult};
use crate::AppState;
use aexus_core::db::{
    AppendStudyTopicCommentResult, CreateStudySetInput, StudyDocumentSelectionChange,
};
use aexus_core::models::{CommentBlockKind, StudySet};
use tauri::State;

#[tauri::command]
pub async fn list_study_sets(
    state: State<'_, AppState>,
    include_trashed: Option<bool>,
) -> CmdResult<Vec<StudySet>> {
    db_work(state, move |db| {
        db
            .list_study_sets(include_trashed.unwrap_or(false))
            .map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn create_study_set(
    state: State<'_, AppState>,
    title: String,
    document_ids: Vec<String>,
    folder_id: Option<String>,
) -> CmdResult<StudySet> {
    db_work(state, move |db| {
        db.create_study_set(title, document_ids, folder_id).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn create_study_set_configured(
    state: State<'_, AppState>,
    input: CreateStudySetInput,
) -> CmdResult<StudySet> {
    db_work(state, move |db| db.create_study_set_configured(input).map_err(map_err)).await
}

#[tauri::command]
pub async fn apply_study_document_selection(
    state: State<'_, AppState>,
    study_id: String,
    changes: Vec<StudyDocumentSelectionChange>,
) -> CmdResult<StudySet> {
    db_work(state, move |db| {
        db.apply_study_document_selection(&study_id, &changes).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn update_study_set(
    state: State<'_, AppState>,
    study: StudySet,
) -> CmdResult<StudySet> {
    db_work(state, move |db| db.update_study_set(study).map_err(map_err)).await
}

#[tauri::command]
pub async fn delete_study_set(
    state: State<'_, AppState>,
    id: String,
    permanent: bool,
) -> CmdResult<()> {
    db_work(state, move |db| db.delete_study_set(&id, permanent).map_err(map_err)).await
}

#[tauri::command]
pub async fn append_study_topic_comment(
    state: State<'_, AppState>,
    study_set_id: String,
    topic_id: String,
    content: String,
    source_card_id: Option<String>,
) -> CmdResult<AppendStudyTopicCommentResult> {
    db_work(state, move |db| {
        db.append_study_topic_comment(
            &study_set_id,
            &topic_id,
            CommentBlockKind::PlainText,
            &content,
            source_card_id.as_deref(),
        )
        .map_err(map_err)
    })
    .await
}
