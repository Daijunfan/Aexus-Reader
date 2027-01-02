use super::{db_work, map_err, CmdResult};
use crate::ai_agent::{
    AiAgentManager, AiCustomEngineProfile, AiEngineInfo, AiSendMessageRequest,
    AiSendMessageResponse,
};
use crate::AppState;
use aexus_core::ai_policy::{validate_page_scope, PageRangeValidation};
use aexus_core::db::{AiMessage, AiSession, CreateAiSessionInput, UpdateAiSessionPatch};
use aexus_core::PreferenceCatalog;
use std::sync::Arc;
use tauri::{AppHandle, Runtime, State};

#[tauri::command]
pub async fn ai_list_engines(
    state: State<'_, AppState>,
    manager: State<'_, Arc<AiAgentManager>>,
    refresh: Option<bool>,
) -> CmdResult<Vec<AiEngineInfo>> {
    manager
        .list_engines(state.db.clone(), refresh.unwrap_or(false))
        .await
        .map_err(map_err)
}

#[tauri::command]
pub async fn ai_test_engine(
    state: State<'_, AppState>,
    manager: State<'_, Arc<AiAgentManager>>,
    engine_id: String,
) -> CmdResult<AiEngineInfo> {
    manager
        .test_engine(state.db.clone(), &engine_id)
        .await
        .map_err(map_err)
}

#[tauri::command]
pub async fn ai_save_custom_engine(
    state: State<'_, AppState>,
    manager: State<'_, Arc<AiAgentManager>>,
    profile: AiCustomEngineProfile,
) -> CmdResult<Vec<AiEngineInfo>> {
    manager
        .save_custom_engine(state.db.clone(), profile)
        .await
        .map_err(map_err)
}

#[tauri::command]
pub async fn ai_delete_custom_engine(
    state: State<'_, AppState>,
    manager: State<'_, Arc<AiAgentManager>>,
    id: String,
) -> CmdResult<Vec<AiEngineInfo>> {
    manager
        .delete_custom_engine(state.db.clone(), &id)
        .await
        .map_err(map_err)
}

#[tauri::command]
pub async fn ai_list_sessions(
    state: State<'_, AppState>,
    scope_kind: Option<String>,
    scope_id: Option<String>,
) -> CmdResult<Vec<AiSession>> {
    db_work(state, move |db| {
        db.list_ai_sessions(scope_kind.as_deref(), scope_id.as_deref())
            .map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn ai_create_session(
    state: State<'_, AppState>,
    manager: State<'_, Arc<AiAgentManager>>,
    input: CreateAiSessionInput,
) -> CmdResult<AiSession> {
    let fallback_ready = manager.cached_first_ready_engine();
    db_work(state, move |db| {
        let saved_default = PreferenceCatalog::get(db, "ai.default-engine")
            .ok()
            .flatten()
            .filter(|s| !s.trim().is_empty() && s != "auto");
        let fallback = saved_default
            .or(fallback_ready)
            .unwrap_or_else(|| "codex".into());
        db.create_ai_session(input, &fallback).map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn ai_update_session(
    state: State<'_, AppState>,
    id: String,
    patch: UpdateAiSessionPatch,
) -> CmdResult<AiSession> {
    db_work(state, move |db| {
        db.update_ai_session(&id, patch).map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn ai_delete_session(
    state: State<'_, AppState>,
    manager: State<'_, Arc<AiAgentManager>>,
    id: String,
) -> CmdResult<()> {
    let _ = manager.cancel_run(&id, None);
    db_work(state, move |db| {
        db.delete_ai_session(&id).map_err(map_err)?;
        Ok(())
    })
    .await
}

#[tauri::command]
pub async fn ai_get_messages(
    state: State<'_, AppState>,
    manager: State<'_, Arc<AiAgentManager>>,
    session_id: String,
) -> CmdResult<Vec<AiMessage>> {
    let manager = Arc::clone(&*manager);
    db_work(state, move |db| {
        if let Err(err) = db.reconcile_interrupted_streaming_messages_if(Some(&session_id), || {
            !manager.is_running(&session_id)
        }) {
            eprintln!("[ai-agent] failed to reconcile streaming messages for {session_id}: {err:#}");
        }
        db.list_ai_messages(&session_id).map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn ai_send_message<R: Runtime>(
    app: AppHandle<R>,
    state: State<'_, AppState>,
    manager: State<'_, Arc<AiAgentManager>>,
    request: AiSendMessageRequest,
) -> CmdResult<AiSendMessageResponse> {
    manager
        .send_message(app, state.db.clone(), request)
        .await
        .map_err(map_err)
}

#[tauri::command]
pub fn ai_cancel_run(
    manager: State<'_, Arc<AiAgentManager>>,
    session_id: String,
    run_id: Option<String>,
) -> bool {
    manager.cancel_run(&session_id, run_id.as_deref())
}

#[tauri::command]
pub fn ai_validate_page_scope(
    ranges: String,
    total_pages: Option<i32>,
) -> PageRangeValidation {
    validate_page_scope(&ranges, total_pages)
}
