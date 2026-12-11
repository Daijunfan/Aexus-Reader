use super::db_work;
use crate::AppState;
use aexus_core::db::{
    HistoryDirection, RecordedTopicCommentCommit, RecordedWorkbookCommit, StudyHistoryEdit,
    StudyHistoryError, StudyHistoryResult, StudyHistoryScope, StudyHistoryToken,
};
use aexus_core::models::CommentBlockKind;
use aexus_core::AexusDatabase;
use serde::Serialize;
use tauri::State;

#[derive(Serialize)]
#[serde(untagged)]
enum Failure {
    Domain(StudyHistoryError),
    Host { code: &'static str },
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryCommandError {
    #[serde(flatten)]
    detail: Failure,
    display_message: String,
}

type HistoryCommandResult<T> = Result<T, HistoryCommandError>;

// Keep the domain result intact across the blocking boundary. A failed task
// carries no evidence about whether the underlying transaction committed.
async fn history_work<T: Send + 'static>(
    state: State<'_, AppState>,
    work: impl FnOnce(&AexusDatabase) -> StudyHistoryResult<T> + Send + 'static,
) -> HistoryCommandResult<T> {
    db_work(state, move |db| Ok(work(db)))
        .await
        .map_err(|display_message| HistoryCommandError {
            detail: Failure::Host { code: "executionFailed" },
            display_message,
        })?
        .map_err(|error| HistoryCommandError {
            display_message: error.to_string(),
            detail: Failure::Domain(error),
        })
}

#[tauri::command]
pub async fn open_study_history(
    state: State<'_, AppState>,
    study_set_id: String,
) -> HistoryCommandResult<StudyHistoryScope> {
    history_work(state, move |db| db.open_study_history(&study_set_id)).await
}

#[tauri::command]
pub async fn close_study_history(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
) -> HistoryCommandResult<()> {
    history_work(state, move |db| db.close_study_history(&scope)).await
}

#[tauri::command]
pub async fn save_study_workbook_recorded(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    edit: StudyHistoryEdit,
    expected_revision: i64,
    coalesce_with: Option<StudyHistoryToken>,
) -> HistoryCommandResult<RecordedWorkbookCommit> {
    history_work(state, move |db| {
        db.save_study_workbook_recorded(&scope, &edit, expected_revision, coalesce_with.as_ref())
    })
    .await
}

#[tauri::command]
pub async fn restore_study_history(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    token: StudyHistoryToken,
    direction: HistoryDirection,
    expected_revision: i64,
) -> HistoryCommandResult<RecordedWorkbookCommit> {
    history_work(state, move |db| {
        db.restore_study_history(&scope, &token, direction, expected_revision)
    })
    .await
}

#[tauri::command]
pub async fn append_study_topic_comment_recorded(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    expected_revision: i64,
    topic_id: String,
    content: String,
    history_group_id: String,
    source_card_id: Option<String>,
) -> HistoryCommandResult<RecordedTopicCommentCommit> {
    history_work(state, move |db| {
        db.append_study_topic_comment_recorded(
            &scope,
            expected_revision,
            &topic_id,
            CommentBlockKind::PlainText,
            &content,
            &history_group_id,
            source_card_id.as_deref(),
        )
    })
    .await
}
