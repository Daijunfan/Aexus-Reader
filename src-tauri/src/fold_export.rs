//! Host-owned jobs for the shared fold export service; domain work stays in core.
mod jobs;
mod owner;
mod types;

pub(crate) use jobs::FoldExportJobs;
pub(crate) use owner::on_window_event;

use crate::presentation::HostWindowMode;
use crate::AppState;
use aexus_core::fold_export::{FoldExportCancelResult, FoldExportRequest};
use owner::OwnerToken;
use std::sync::Arc;
use tauri::{Runtime, State, WebviewWindow};
use types::{FoldExportJob, FoldExportOutcome, FoldJobError, FoldJobErrorKind};

fn require_mode(mode: &HostWindowMode) -> Result<(), FoldJobError> {
    if mode.hidden || mode.headless || mode.mind_workbook_path.is_some() {
        return Err(FoldJobError::new(
            FoldJobErrorKind::HostUnavailable, "Fold export requires the interactive reader host",
        ));
    }
    Ok(())
}

pub(crate) fn page_load<R: Runtime>(
    webview: &tauri::Webview<R>, payload: &tauri::webview::PageLoadPayload<'_>,
) {
    crate::presentation::page_load(webview, payload);
    if payload.event() == tauri::webview::PageLoadEvent::Started {
        owner::on_page_started(webview);
    }
}

#[tauri::command]
pub async fn start_fold_export<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    mode: State<'_, HostWindowMode>,
    jobs: State<'_, FoldExportJobs>,
    request: FoldExportRequest,
) -> Result<FoldExportJob, FoldJobError> {
    require_mode(&mode)?;
    let owner = OwnerToken::capture(&window)?;
    if !window.is_visible().map_err(|error| FoldJobError::new(
        FoldJobErrorKind::HostUnavailable, format!("Cannot inspect export window: {error}"),
    ))? {
        return Err(FoldJobError::new(
            FoldJobErrorKind::HostUnavailable, "The export window is hidden or closed",
        ));
    }
    jobs.start(window, Arc::clone(&state.db), owner, request)
}

#[tauri::command]
pub async fn wait_fold_export<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    mode: State<'_, HostWindowMode>,
    jobs: State<'_, FoldExportJobs>,
    job_id: String,
) -> Result<FoldExportOutcome, FoldJobError> {
    require_mode(&mode)?;
    let owner = OwnerToken::capture(&window)?;
    let job = jobs.find(&job_id, &state.db, &owner)?;
    job.wait().await
}

#[tauri::command]
pub async fn cancel_fold_export<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    mode: State<'_, HostWindowMode>,
    jobs: State<'_, FoldExportJobs>,
    job_id: String,
) -> Result<FoldExportCancelResult, FoldJobError> {
    require_mode(&mode)?;
    let owner = OwnerToken::capture(&window)?;
    let job = jobs.find(&job_id, &state.db, &owner)?;
    job.cancel().await
}
