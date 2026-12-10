use super::require_workspace;
use crate::{commands::db_work, AppState};
use aexus_core::document_ops::{
    self, OrganizerBatch, OrganizerError, OrganizerPendingRegion, OrganizerResult,
    OrganizerSourceGuard, OrganizerSourceSnapshot,
};
use aexus_core::{AexusDatabase, AexusDocument};
use serde::Serialize;
use tauri::{Runtime, State, WebviewWindow};

#[derive(Serialize)]
#[serde(untagged)]
pub enum OrganizerCommandError {
    Domain(OrganizerError),
    Host { code: &'static str, message: String },
}

type CommandResult<T> = Result<T, OrganizerCommandError>;

async fn organizer_work<R: Runtime, T: Send + 'static>(
    window: &WebviewWindow<R>,
    state: State<'_, AppState>,
    work: impl FnOnce(&AexusDatabase) -> OrganizerResult<T> + Send + 'static,
) -> CommandResult<T> {
    require_workspace(window).map_err(|message| OrganizerCommandError::Host {
        code: "workspaceRequired",
        message,
    })?;
    // Only Core knows the transaction outcome. A failed task is not a safe retry.
    db_work(state, move |db| Ok(work(db)))
        .await
        .map_err(|message| OrganizerCommandError::Host {
            code: "executionFailed",
            message,
        })?
        .map_err(OrganizerCommandError::Domain)
}

#[tauri::command]
pub async fn prepare_organizer_source<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    document_id: String,
    owner_study_set_id: String,
    pending: Option<Vec<OrganizerPendingRegion>>,
) -> CommandResult<OrganizerSourceSnapshot> {
    organizer_work(&window, state, move |db| {
        document_ops::prepare_organizer_source(
            db, &document_id, &owner_study_set_id, pending.as_deref().unwrap_or_default(),
        )
    }).await
}

#[tauri::command]
pub async fn close_organizer_source<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    guard: OrganizerSourceGuard,
) -> CommandResult<()> {
    organizer_work(&window, state, move |db| {
        document_ops::close_organizer_source(db, &guard)
    }).await
}

#[tauri::command]
pub async fn apply_organizer_batch<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    batch: OrganizerBatch,
) -> CommandResult<AexusDocument> {
    organizer_work(&window, state, move |db| {
        document_ops::apply_organizer_batch(db, &batch)
    }).await
}
