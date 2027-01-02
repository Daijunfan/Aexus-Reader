use super::broker::AiCliBroker;
use super::engines::{
    build_invocation, delete_custom_engine, load_custom_engines, probe_all_engines,
    probe_single_engine, save_custom_engine, AiCustomEngineProfile, AiEngineInfo,
    InvocationParams,
};
use super::prompt::build_prompt;
use super::stream_parser::{ParsedStreamEvent, StreamParser};
use aexus_core::ai_policy::AiLiveContext;
use aexus_core::db::{now_iso8601_utc, AiDeepLink, AiMessage, AiToolCall};
use aexus_core::AexusDatabase;
use anyhow::{anyhow, ensure, Result};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter, Runtime};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::process::Command;
use tokio::sync::{oneshot, watch};

fn deserialize_some_option<'de, D, T>(
    deserializer: D,
) -> std::result::Result<Option<Option<T>>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de>,
{
    Option::<T>::deserialize(deserializer).map(Some)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiSendMessageRequest {
    pub session_id: String,
    pub prompt: String,
    #[serde(default)]
    pub context: Option<AiLiveContext>,
    #[serde(default)]
    pub quick_action: Option<String>,
    #[serde(default = "default_true")]
    pub attach_context: bool,
    #[serde(default, deserialize_with = "deserialize_some_option")]
    pub model: Option<Option<String>>,
    #[serde(default)]
    pub client_run_id: Option<String>,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiSendMessageResponse {
    pub run_id: String,
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_title: Option<String>,
    pub session_model: Option<String>,
    pub user_message: AiMessage,
    pub assistant_message: AiMessage,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AiStreamEvent {
    pub run_id: String,
    pub session_id: String,
    pub message_id: String,
    pub seq: u64,
    pub kind: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tool_summary: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub output: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub native_session_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub deep_links: Option<Vec<AiDeepLink>>,
}

pub(crate) struct AiStreamEmitter<R: Runtime> {
    pub app: AppHandle<R>,
    pub run_id: String,
    pub session_id: String,
    pub message_id: String,
    seq: Arc<AtomicU64>,
    closed: Arc<AtomicBool>,
}

impl<R: Runtime> Clone for AiStreamEmitter<R> {
    fn clone(&self) -> Self {
        Self {
            app: self.app.clone(),
            run_id: self.run_id.clone(),
            session_id: self.session_id.clone(),
            message_id: self.message_id.clone(),
            seq: Arc::clone(&self.seq),
            closed: Arc::clone(&self.closed),
        }
    }
}

impl<R: Runtime> AiStreamEmitter<R> {
    fn new(app: AppHandle<R>, run_id: String, session_id: String, message_id: String) -> Self {
        Self {
            app,
            run_id,
            session_id,
            message_id,
            seq: Arc::new(AtomicU64::new(0)),
            closed: Arc::new(AtomicBool::new(false)),
        }
    }

    pub(crate) fn close_streaming(&self) {
        self.closed.store(true, Ordering::Release);
    }

    fn next_seq(&self) -> u64 {
        self.seq.fetch_add(1, Ordering::SeqCst) + 1
    }

    fn emit_event(&self, event: AiStreamEvent) {
        if self.closed.load(Ordering::Acquire) {
            return;
        }
        let _ = self.app.emit("aexus://ai-stream", &event);
    }

    fn emit_terminal_event(&self, event: AiStreamEvent) {
        self.close_streaming();
        let _ = self.app.emit("aexus://ai-stream", &event);
    }

    fn base(&self, kind: &str) -> AiStreamEvent {
        AiStreamEvent {
            run_id: self.run_id.clone(),
            session_id: self.session_id.clone(),
            message_id: self.message_id.clone(),
            seq: self.next_seq(),
            kind: kind.to_owned(),
            text: None,
            tool_id: None,
            tool_name: None,
            tool_summary: None,
            command: None,
            output: None,
            status: None,
            error: None,
            native_session_id: None,
            deep_links: None,
        }
    }

    pub(crate) fn emit_turn_started(&self) {
        self.emit_event(self.base("turnStarted"));
    }

    pub(crate) fn emit_text_delta(&self, text: String) {
        let mut ev = self.base("textDelta");
        ev.text = Some(text);
        self.emit_event(ev);
    }

    pub(crate) fn emit_reasoning_delta(&self, text: String) {
        let mut ev = self.base("reasoningDelta");
        ev.text = Some(text);
        self.emit_event(ev);
    }

    pub(crate) fn emit_tool_started(
        &self,
        tool_id: String,
        tool_name: String,
        tool_summary: String,
        command: Option<String>,
    ) {
        let mut ev = self.base("toolStarted");
        ev.tool_id = Some(tool_id);
        ev.tool_name = Some(tool_name);
        ev.tool_summary = Some(tool_summary);
        ev.command = command;
        ev.status = Some("running".into());
        self.emit_event(ev);
    }

    pub(crate) fn emit_tool_completed(
        &self,
        tool_id: String,
        tool_name: String,
        tool_summary: String,
        output: Option<String>,
        status: String,
        deep_links: Vec<AiDeepLink>,
    ) {
        let mut ev = self.base("toolCompleted");
        ev.tool_id = Some(tool_id);
        ev.tool_name = Some(tool_name);
        ev.tool_summary = Some(tool_summary);
        ev.output = output;
        ev.status = Some(status);
        if !deep_links.is_empty() {
            ev.deep_links = Some(deep_links);
        }
        self.emit_event(ev);
    }

    pub(crate) fn emit_turn_completed(
        &self,
        native_session_id: Option<String>,
        deep_links: Vec<AiDeepLink>,
    ) {
        let mut ev = self.base("turnCompleted");
        ev.native_session_id = native_session_id;
        if !deep_links.is_empty() {
            ev.deep_links = Some(deep_links);
        }
        self.emit_terminal_event(ev);
    }

    pub(crate) fn emit_turn_error(&self, error: String) {
        let mut ev = self.base("turnError");
        ev.error = Some(error);
        self.emit_terminal_event(ev);
    }

    pub(crate) fn emit_turn_cancelled(&self) {
        self.emit_terminal_event(self.base("turnCancelled"));
    }
}

#[derive(Default)]
struct RunAccumulatorState {
    content: String,
    reasoning: String,
    tool_calls: Vec<AiToolCall>,
    deep_links: Vec<AiDeepLink>,
    native_session_id: Option<String>,
    stream_error: Option<String>,
}

#[derive(Default)]
pub(crate) struct RunAccumulator {
    state: Mutex<RunAccumulatorState>,
}

impl RunAccumulator {
    pub(crate) fn append_text(&self, delta: &str) {
        if let Ok(mut guard) = self.state.lock() {
            guard.content.push_str(delta);
        }
    }

    pub(crate) fn append_reasoning(&self, delta: &str) {
        if let Ok(mut guard) = self.state.lock() {
            guard.reasoning.push_str(delta);
        }
    }

    pub(crate) fn set_native_session_id(&self, sid: String) {
        if let Ok(mut guard) = self.state.lock() {
            guard.native_session_id = Some(sid);
        }
    }

    pub(crate) fn set_error(&self, err: String) {
        if let Ok(mut guard) = self.state.lock() {
            guard.stream_error = Some(err);
        }
    }

    pub(crate) fn record_tool_started(
        &self,
        id: String,
        name: String,
        summary: String,
        command: Option<String>,
    ) {
        if let Ok(mut guard) = self.state.lock() {
            guard.tool_calls.push(AiToolCall {
                id,
                name,
                summary,
                command,
                output: None,
                status: "running".into(),
            });
        }
    }

    pub(crate) fn record_tool_completed(
        &self,
        id: &str,
        summary: &str,
        output: Option<String>,
        status: &str,
        links: &[AiDeepLink],
    ) {
        if let Ok(mut guard) = self.state.lock() {
            if let Some(call) = guard.tool_calls.iter_mut().find(|c| c.id == id) {
                call.summary = summary.to_owned();
                call.output = output;
                call.status = status.to_owned();
            }
            for link in links {
                if !guard.deep_links.contains(link) {
                    guard.deep_links.push(link.clone());
                }
            }
        }
    }

    pub(crate) fn stream_error(&self) -> Option<String> {
        self.state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .stream_error
            .clone()
    }

    fn finalize_into_message(&self, mut msg: AiMessage, status: &str, error: Option<String>) -> (AiMessage, Option<String>) {
        let guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        msg.content = guard.content.clone();
        msg.reasoning = if guard.reasoning.trim().is_empty() {
            None
        } else {
            Some(guard.reasoning.clone())
        };
        msg.tool_calls = guard.tool_calls.clone();
        msg.deep_links = guard.deep_links.clone();
        let combined_error = error.or_else(|| guard.stream_error.clone());
        msg.status = if status == "completed" && combined_error.is_some() {
            "error".to_owned()
        } else {
            status.to_owned()
        };
        msg.error = combined_error;
        (msg, guard.native_session_id.clone())
    }
}

struct ActiveRunHandle {
    run_id: String,
    cancel_tx: Option<oneshot::Sender<()>>,
    pid: Arc<AtomicU32>,
    discard_db: Arc<AtomicBool>,
    done_rx: watch::Receiver<bool>,
}

struct DoneSignal(watch::Sender<bool>);

impl Drop for DoneSignal {
    fn drop(&mut self) {
        let _ = self.0.send(true);
    }
}

impl ActiveRunHandle {
    fn terminate(&mut self) {
        if let Some(tx) = self.cancel_tx.take() {
            let _ = tx.send(());
        }
        let pid = self.pid.load(Ordering::SeqCst);
        if pid != 0 {
            kill_process_group(pid);
        }
    }
}

#[derive(Default)]
struct ActiveRunsState {
    runs: HashMap<String, ActiveRunHandle>,
    draining_runs: HashMap<String, ActiveRunHandle>,
    restore_blockers: usize,
}

impl ActiveRunsState {
    fn prune_finished_draining(&mut self) {
        self.draining_runs
            .retain(|_, h| !*h.done_rx.borrow() && h.done_rx.has_changed().is_ok());
    }

    fn park_for_drain(&mut self, mut handle: ActiveRunHandle) {
        self.prune_finished_draining();
        handle.terminate();
        if !*handle.done_rx.borrow() && handle.done_rx.has_changed().is_ok() {
            self.draining_runs.insert(handle.run_id.clone(), handle);
        }
    }
}

struct RunReservationGuard {
    active_runs: Arc<Mutex<ActiveRunsState>>,
    session_id: String,
    run_id: String,
    disarmed: bool,
}

impl RunReservationGuard {
    fn disarm(mut self) {
        self.disarmed = true;
    }
}

impl Drop for RunReservationGuard {
    fn drop(&mut self) {
        if !self.disarmed {
            let mut state = self.active_runs.lock().unwrap_or_else(|e| e.into_inner());
            if state
                .runs
                .get(&self.session_id)
                .is_some_and(|h| h.run_id == self.run_id)
            {
                state.runs.remove(&self.session_id);
            }
            state.draining_runs.remove(&self.run_id);
        }
    }
}

#[derive(Default)]
pub struct AiAgentManager {
    active_runs: Arc<Mutex<ActiveRunsState>>,
    engine_cache: Mutex<Option<Vec<AiEngineInfo>>>,
}

impl AiAgentManager {
    pub async fn list_engines(
        &self,
        db: Arc<AexusDatabase>,
        refresh: bool,
    ) -> Result<Vec<AiEngineInfo>> {
        if !refresh {
            if let Ok(guard) = self.engine_cache.lock() {
                if let Some(cached) = guard.as_ref() {
                    return Ok(cached.clone());
                }
            }
        }
        let customs = tokio::task::spawn_blocking(move || load_custom_engines(&db)).await??;
        let probed = probe_all_engines(customs).await;
        if let Ok(mut guard) = self.engine_cache.lock() {
            *guard = Some(probed.clone());
        }
        Ok(probed)
    }

    pub async fn test_engine(
        &self,
        db: Arc<AexusDatabase>,
        engine_id: &str,
    ) -> Result<AiEngineInfo> {
        let customs = tokio::task::spawn_blocking(move || load_custom_engines(&db)).await??;
        let info = probe_single_engine(engine_id, &customs).await?;
        if let Ok(mut guard) = self.engine_cache.lock() {
            if let Some(list) = guard.as_mut() {
                if let Some(existing) = list.iter_mut().find(|e| e.id == info.id) {
                    *existing = info.clone();
                } else {
                    list.push(info.clone());
                }
            }
        }
        Ok(info)
    }

    pub async fn save_custom_engine(
        &self,
        db: Arc<AexusDatabase>,
        profile: AiCustomEngineProfile,
    ) -> Result<Vec<AiEngineInfo>> {
        let db_save = Arc::clone(&db);
        tokio::task::spawn_blocking(move || save_custom_engine(&db_save, profile)).await??;
        self.list_engines(db, true).await
    }

    pub async fn delete_custom_engine(
        &self,
        db: Arc<AexusDatabase>,
        id: &str,
    ) -> Result<Vec<AiEngineInfo>> {
        let db_del = Arc::clone(&db);
        let id_owned = id.to_owned();
        tokio::task::spawn_blocking(move || delete_custom_engine(&db_del, &id_owned)).await??;
        self.list_engines(db, true).await
    }

    pub fn cached_first_ready_engine(&self) -> Option<String> {
        self.engine_cache
            .lock()
            .ok()
            .and_then(|g| {
                g.as_ref()?
                    .iter()
                    .find(|e| e.status == "ready")
                    .map(|e| e.id.clone())
            })
    }

    pub fn is_running(&self, session_id: &str) -> bool {
        self.active_runs
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .runs
            .contains_key(session_id)
    }

    pub(crate) fn begin_restore_block(&self) {
        let mut state = self.active_runs.lock().unwrap_or_else(|e| e.into_inner());
        state.restore_blockers = state.restore_blockers.saturating_add(1);
    }

    pub(crate) fn end_restore_block(&self) {
        let mut state = self.active_runs.lock().unwrap_or_else(|e| e.into_inner());
        state.restore_blockers = state.restore_blockers.saturating_sub(1);
    }

    fn reserve_run(
        &self,
        session_id: String,
        handle: ActiveRunHandle,
    ) -> Result<RunReservationGuard> {
        let run_id = handle.run_id.clone();
        {
            let mut state = self.active_runs.lock().unwrap_or_else(|e| e.into_inner());
            if state.restore_blockers > 0 {
                return Err(anyhow!("正在恢复文库，请稍后再发送 AI 消息"));
            }
            if let Some(prev) = state.runs.remove(&session_id) {
                state.park_for_drain(prev);
            }
            state.runs.insert(session_id.clone(), handle);
        }
        Ok(RunReservationGuard {
            active_runs: Arc::clone(&self.active_runs),
            session_id,
            run_id,
            disarmed: false,
        })
    }

    pub fn cancel_run(&self, session_id: &str, expected_run_id: Option<&str>) -> bool {
        let mut state = self.active_runs.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(expected) = expected_run_id {
            if state
                .runs
                .get(session_id)
                .is_none_or(|handle| handle.run_id != expected)
            {
                return false;
            }
        }
        if let Some(handle) = state.runs.remove(session_id) {
            state.park_for_drain(handle);
            true
        } else {
            false
        }
    }

    pub fn cancel_all(&self) {
        let mut state = self.active_runs.lock().unwrap_or_else(|e| e.into_inner());
        let handles: Vec<ActiveRunHandle> = state.runs.drain().map(|(_, h)| h).collect();
        for handle in handles {
            state.park_for_drain(handle);
        }
    }

    pub async fn cancel_all_for_restore(&self) -> bool {
        self.cancel_all_for_restore_with_timeout(std::time::Duration::from_secs(2))
            .await
    }

    pub(crate) async fn cancel_all_for_restore_with_timeout(
        &self,
        timeout: std::time::Duration,
    ) -> bool {
        let mut waiters: Vec<(Option<String>, String, watch::Receiver<bool>)> = {
            let mut state = self.active_runs.lock().unwrap_or_else(|e| e.into_inner());
            state.prune_finished_draining();
            let mut out = Vec::with_capacity(state.runs.len() + state.draining_runs.len());
            for (session_id, handle) in state.runs.iter_mut() {
                handle.discard_db.store(true, Ordering::Release);
                handle.terminate();
                out.push((
                    Some(session_id.clone()),
                    handle.run_id.clone(),
                    handle.done_rx.clone(),
                ));
            }
            for handle in state.draining_runs.values_mut() {
                handle.discard_db.store(true, Ordering::Release);
                handle.terminate();
                out.push((None, handle.run_id.clone(), handle.done_rx.clone()));
            }
            out
        };
        let drained = tokio::time::timeout(timeout, async {
            for (_, _, rx) in &mut waiters {
                while !*rx.borrow_and_update() {
                    if rx.changed().await.is_err() {
                        break;
                    }
                }
            }
        })
        .await
        .is_ok();

        let mut state = self.active_runs.lock().unwrap_or_else(|e| e.into_inner());
        for (session_id, run_id, rx) in &waiters {
            if *rx.borrow() || rx.has_changed().is_err() {
                if let Some(sid) = session_id {
                    if state.runs.get(sid).is_some_and(|h| h.run_id == *run_id) {
                        state.runs.remove(sid);
                    }
                }
                state.draining_runs.remove(run_id);
            }
        }
        state.prune_finished_draining();
        drained && state.runs.is_empty() && state.draining_runs.is_empty()
    }

    #[cfg(test)]
    pub(crate) fn insert_stub_run_for_test(
        &self,
        session_id: &str,
        run_id: &str,
    ) -> Result<(oneshot::Receiver<()>, Arc<AtomicBool>, watch::Sender<bool>)> {
        let (cancel_tx, cancel_rx) = oneshot::channel();
        let discard_db = Arc::new(AtomicBool::new(false));
        let (done_tx, done_rx) = watch::channel(false);
        let guard = self.reserve_run(
            session_id.to_owned(),
            ActiveRunHandle {
                run_id: run_id.to_owned(),
                cancel_tx: Some(cancel_tx),
                pid: Arc::new(AtomicU32::new(0)),
                discard_db: Arc::clone(&discard_db),
                done_rx,
            },
        )?;
        guard.disarm();
        Ok((cancel_rx, discard_db, done_tx))
    }

    pub async fn send_message<R: Runtime>(
        &self,
        app: AppHandle<R>,
        db: Arc<AexusDatabase>,
        request: AiSendMessageRequest,
    ) -> Result<AiSendMessageResponse> {
        let prompt_trimmed = request.prompt.trim().to_owned();
        ensure!(!prompt_trimmed.is_empty(), "消息内容不能为空");

        // Reserve active run ownership BEFORE inserting any `status = 'streaming'` row
        // in SQLite so concurrent `ai_get_messages` calls can never mis-reconcile a live turn.
        let run_id = request
            .client_run_id
            .as_deref()
            .map(str::trim)
            .filter(|id| {
                !id.is_empty()
                    && id.len() <= 128
                    && id
                        .chars()
                        .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
            })
            .map(str::to_owned)
            .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
        let (cancel_tx, cancel_rx) = oneshot::channel::<()>();
        let pid_slot = Arc::new(AtomicU32::new(0));
        let discard_db = Arc::new(AtomicBool::new(false));
        let (done_tx, done_rx) = watch::channel(false);
        let reservation = self.reserve_run(
            request.session_id.clone(),
            ActiveRunHandle {
                run_id: run_id.clone(),
                cancel_tx: Some(cancel_tx),
                pid: Arc::clone(&pid_slot),
                discard_db: Arc::clone(&discard_db),
                done_rx,
            },
        )?;

        let db_prep = Arc::clone(&db);
        let req_session_id = request.session_id.clone();
        let req_context = request.context.clone();
        let req_quick_action = request.quick_action.clone();
        let req_attach_context = request.attach_context;
        let req_model = request.model.clone();
        let prompt_for_prep = prompt_trimmed.clone();

        let (session, customs, prompt_bundle, user_message, assistant_message, updated_title) =
            tokio::task::spawn_blocking(move || -> Result<_> {
                let mut bundle_slot: Option<super::prompt::PromptBundle> = None;
                let (session, updated_title, user_message, assistant_message) =
                    db_prep.prepare_ai_turn(
                        &req_session_id,
                        req_model,
                        &prompt_for_prep,
                        |session| {
                            let prompt_bundle = build_prompt(
                                &prompt_for_prep,
                                &session.permission,
                                req_context.as_ref(),
                                req_quick_action.as_deref(),
                                req_attach_context,
                            );
                            let now = now_iso8601_utc();
                            let user_message = AiMessage {
                                id: uuid::Uuid::new_v4().to_string(),
                                session_id: session.id.clone(),
                                role: "user".into(),
                                content: prompt_for_prep.clone(),
                                reasoning: None,
                                status: "completed".into(),
                                error: None,
                                context_snapshot: prompt_bundle.sanitized_context.clone(),
                                tool_calls: Vec::new(),
                                deep_links: Vec::new(),
                                created_at: now.clone(),
                            };
                            let assistant_message = AiMessage {
                                id: uuid::Uuid::new_v4().to_string(),
                                session_id: session.id.clone(),
                                role: "assistant".into(),
                                content: String::new(),
                                reasoning: None,
                                status: "streaming".into(),
                                error: None,
                                context_snapshot: None,
                                tool_calls: Vec::new(),
                                deep_links: Vec::new(),
                                created_at: now,
                            };
                            bundle_slot = Some(prompt_bundle);
                            Ok((user_message, assistant_message))
                        },
                    )?;
                let prompt_bundle = bundle_slot.ok_or_else(|| anyhow!("missing prompt bundle"))?;
                let customs = load_custom_engines(&db_prep)?;
                Ok((
                    session,
                    customs,
                    prompt_bundle,
                    user_message,
                    assistant_message,
                    updated_title,
                ))
            })
            .await??;

        let emitter = AiStreamEmitter::new(
            app,
            run_id.clone(),
            session.id.clone(),
            assistant_message.id.clone(),
        );
        let active_runs = Arc::clone(&self.active_runs);
        let run_id_task = run_id.clone();
        let session_id_task = session.id.clone();
        let session_model = session.model.clone();
        let assistant_for_task = assistant_message.clone();

        reservation.disarm();
        tauri::async_runtime::spawn(async move {
            let _done = DoneSignal(done_tx);
            execute_turn(TurnExecution {
                db,
                session,
                customs,
                prompt_bundle,
                assistant_template: assistant_for_task,
                emitter,
                cancel_rx,
                pid_slot,
                discard_db,
            })
            .await;

            let mut state = active_runs.lock().unwrap_or_else(|e| e.into_inner());
            if state
                .runs
                .get(&session_id_task)
                .is_some_and(|h| h.run_id == run_id_task)
            {
                state.runs.remove(&session_id_task);
            }
            state.draining_runs.remove(&run_id_task);
        });

        Ok(AiSendMessageResponse {
            run_id,
            session_id: request.session_id,
            session_title: updated_title,
            session_model,
            user_message,
            assistant_message,
        })
    }
}

struct TurnExecution<R: Runtime> {
    db: Arc<AexusDatabase>,
    session: aexus_core::db::AiSession,
    customs: Vec<AiCustomEngineProfile>,
    prompt_bundle: super::prompt::PromptBundle,
    assistant_template: AiMessage,
    emitter: AiStreamEmitter<R>,
    cancel_rx: oneshot::Receiver<()>,
    pid_slot: Arc<AtomicU32>,
    discard_db: Arc<AtomicBool>,
}

async fn execute_turn<R: Runtime>(exec: TurnExecution<R>) {
    let TurnExecution {
        db,
        session,
        customs,
        prompt_bundle,
        assistant_template,
        emitter,
        mut cancel_rx,
        pid_slot,
        discard_db,
    } = exec;
    let accumulator = Arc::new(RunAccumulator::default());
    emitter.emit_turn_started();

    if cancel_rx.try_recv().is_ok() {
        finish_cancelled(&db, &accumulator, assistant_template, &emitter, &discard_db).await;
        return;
    }

    let sandbox_dir = match tempfile::Builder::new()
        .prefix("aexus-ai-sandbox-")
        .tempdir()
    {
        Ok(dir) => dir,
        Err(err) => {
            finish_with_error(&db, &accumulator, assistant_template, &emitter, &discard_db, format!("创建沙箱工作目录失败: {err}")).await;
            return;
        }
    };

    let mut broker = match AiCliBroker::start(
        db.db_path.clone(),
        session.permission.clone(),
        sandbox_dir.path(),
        emitter.clone(),
        Arc::clone(&accumulator),
    )
    .await
    {
        Ok(broker) => broker,
        Err(err) => {
            finish_with_error(&db, &accumulator, assistant_template, &emitter, &discard_db, format!("启动权限代理失败: {err}")).await;
            return;
        }
    };

    let invocation = match build_invocation(InvocationParams {
        engine_id: &session.engine_id,
        customs: &customs,
        model: session.model.as_deref(),
        native_session_id: session.native_session_id.as_deref(),
        policy: &session.permission,
        sandbox_cwd: sandbox_dir.path(),
        system_prompt: &prompt_bundle.system_prompt,
        user_prompt: &prompt_bundle.user_prompt,
        combined_prompt: &prompt_bundle.combined_prompt,
    }) {
        Ok(inv) => inv,
        Err(err) => {
            broker.shutdown();
            finish_with_error(&db, &accumulator, assistant_template, &emitter, &discard_db, err.to_string()).await;
            return;
        }
    };

    if cancel_rx.try_recv().is_ok() {
        broker.shutdown();
        finish_cancelled(&db, &accumulator, assistant_template, &emitter, &discard_db).await;
        return;
    }

    let shim_bin_path = broker.shim_dir.path().join(if cfg!(target_os = "windows") {
        "aexus-reader.exe"
    } else {
        "aexus-reader"
    });
    #[cfg(unix)]
    let zsh_guard_dir = match create_zsh_guard_dir(broker.shim_dir.path()) {
        Ok(dir) => dir,
        Err(err) => {
            broker.shutdown();
            finish_with_error(
                &db,
                &accumulator,
                assistant_template,
                &emitter,
                &discard_db,
                format!("创建 zsh 环境隔离目录失败: {err}"),
            )
            .await;
            return;
        }
    };

    let mut cmd = Command::new(&invocation.program);
    // Apply custom engine env BEFORE security-critical PATH & broker env vars so custom
    // profiles can never override the broker shim PATH or smuggle DB/policy env vars.
    for (k, v) in &invocation.env {
        cmd.env(k, v);
    }
    cmd.args(&invocation.args)
        .current_dir(sandbox_dir.path())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .env("PATH", super::engines::augmented_path(Some(broker.shim_dir.path())))
        .env("AEXUS_READER_BIN", &shim_bin_path)
        .env("AEXUS_AI_BROKER_ADDR", broker.addr.to_string())
        .env("AEXUS_AI_BROKER_TOKEN", &broker.token)
        .env_remove("AEXUS_READER_DB")
        .env_remove("AEXUS_READER_SOCK")
        .env_remove("AEXUS_AI_POLICY")
        .env_remove("AEXUS_AI_POLICY_FILE")
        .env_remove("AEXUS_AI_POLICY_KEY")
        .kill_on_drop(true);
    if let Some(ref unix_sock) = broker.unix_sock_path {
        cmd.env("AEXUS_AI_BROKER_SOCK", unix_sock);
    } else {
        cmd.env_remove("AEXUS_AI_BROKER_SOCK");
    }
    #[cfg(unix)]
    {
        if let Some(orig_zdotdir) = std::env::var_os("ZDOTDIR").filter(|v| !v.is_empty()) {
            cmd.env("AEXUS_ORIG_ZDOTDIR", orig_zdotdir);
        } else {
            cmd.env_remove("AEXUS_ORIG_ZDOTDIR");
        }
        cmd.env("ZDOTDIR", zsh_guard_dir.path());
    }
    if invocation.stdin_payload.is_some() {
        cmd.stdin(Stdio::piped());
    } else {
        cmd.stdin(Stdio::null());
    }

    #[cfg(unix)]
    {
        cmd.process_group(0);
    }
    #[cfg(target_os = "windows")]
    {
        cmd.creation_flags(
            super::engines::CREATE_NO_WINDOW | super::engines::CREATE_NEW_PROCESS_GROUP,
        );
    }

    let mut child = match cmd.spawn() {
        Ok(child) => child,
        Err(err) => {
            broker.shutdown();
            finish_with_error(
                &db,
                &accumulator,
                assistant_template,
                &emitter,
                &discard_db,
                format!("启动 AI CLI 进程失败: {err}"),
            )
            .await;
            return;
        }
    };
    if let Some(pid) = child.id() {
        pid_slot.store(pid, Ordering::SeqCst);
    }
    if cancel_rx.try_recv().is_ok() {
        let pid = pid_slot.load(Ordering::SeqCst);
        if pid != 0 {
            kill_process_group(pid);
        }
        let _ = child.start_kill();
        let _ = child.wait().await;
        broker.shutdown();
        finish_cancelled(&db, &accumulator, assistant_template, &emitter, &discard_db).await;
        return;
    }

    if let (Some(payload), Some(mut stdin)) = (invocation.stdin_payload, child.stdin.take()) {
        tokio::spawn(async move {
            let _ = stdin.write_all(payload.as_bytes()).await;
            let _ = stdin.shutdown().await;
        });
    }

    let (parent_exited_tx, parent_exited_rx) = watch::channel(false);
    let stderr_handle = child
        .stderr
        .take()
        .map(|stderr| spawn_stderr_reader(stderr, parent_exited_rx.clone()));

    let mut stdout_reader = child.stdout.take().map(|stdout| {
        spawn_stdout_reader(
            stdout,
            StreamParser::new(invocation.kind),
            Arc::clone(&accumulator),
            emitter.clone(),
            parent_exited_rx,
        )
    });

    // Await parent process exit FIRST rather than stdout EOF so background grandchildren
    // inheriting stdout/stderr FDs cannot hold the turn open after the parent exits.
    let status = tokio::select! {
        _ = &mut cancel_rx => {
            let pid = pid_slot.load(Ordering::SeqCst);
            if pid != 0 {
                kill_process_group(pid);
            }
            let _ = child.start_kill();
            let _ = child.wait().await;
            emitter.close_streaming();
            if let Some(reader) = stdout_reader.take() {
                reader.abort_and_wait().await;
            }
            if let Some(h) = stderr_handle {
                h.abort();
                let _ = h.await;
            }
            broker.shutdown();
            finish_cancelled(&db, &accumulator, assistant_template, &emitter, &discard_db).await;
            return;
        }
        res = child.wait() => res,
    };

    let drain_outcome = drain_pipes_and_reap_group(
        pid_slot.load(Ordering::SeqCst),
        stdout_reader,
        stderr_handle,
        &parent_exited_tx,
        &mut cancel_rx,
        &emitter,
    )
    .await;

    broker.shutdown();

    let (stderr_text, parse_error) = match drain_outcome {
        DrainOutcome::Cancelled => {
            finish_cancelled(&db, &accumulator, assistant_template, &emitter, &discard_db).await;
            return;
        }
        DrainOutcome::Finished {
            stderr_text,
            parse_error,
        } => {
            if cancel_rx.try_recv().is_ok() {
                finish_cancelled(&db, &accumulator, assistant_template, &emitter, &discard_db).await;
                return;
            }
            (stderr_text, parse_error)
        }
    };

    if discard_db.load(Ordering::Acquire) {
        emitter.emit_turn_cancelled();
        return;
    }

    let exit_ok = status.as_ref().is_ok_and(|s| s.success());
    let (final_msg, native_sid) = if let Some(parse_err) = parse_error {
        accumulator.finalize_into_message(assistant_template, "error", Some(parse_err))
    } else if exit_ok {
        accumulator.finalize_into_message(assistant_template, "completed", None)
    } else if accumulator.stream_error().is_some() {
        accumulator.finalize_into_message(assistant_template, "error", None)
    } else {
        let code = status
            .ok()
            .and_then(|s| s.code())
            .map(|c| format!("exit code {c}"))
            .unwrap_or_else(|| "process terminated".into());
        let detail = stderr_text
            .lines()
            .rev()
            .find(|l| !l.trim().is_empty())
            .map(|l| l.trim().to_owned())
            .unwrap_or_else(|| format!("AI CLI 执行失败 ({code})"));
        accumulator.finalize_into_message(assistant_template, "error", Some(detail))
    };

    let db_persist = Arc::clone(&db);
    let session_id_persist = session.id.clone();
    let launch_engine_id = session.engine_id.clone();
    let launch_permission_json = serde_json::to_string(&session.permission).unwrap_or_default();
    let native_sid_persist = native_sid.clone();
    let msg_persist = final_msg.clone();
    let persist_outcome: Result<bool> = tokio::task::spawn_blocking(move || -> Result<bool> {
        let mut native_saved = false;
        if let Some(sid) = native_sid_persist.as_deref() {
            native_saved = db_persist.set_ai_session_native_id_if_matches(
                &session_id_persist,
                &launch_engine_id,
                &launch_permission_json,
                Some(sid),
            )?;
        }
        db_persist.update_ai_message(&msg_persist)?;
        Ok(native_saved)
    })
    .await
    .map_err(|e| anyhow!("AI 消息持久化任务中断: {e}"))
    .and_then(|res| res);

    match persist_outcome {
        Ok(native_saved) => {
            emit_final_turn_outcome(&emitter, &final_msg, if native_saved { native_sid } else { None });
        }
        Err(persist_err) => {
            let err_msg = format!("保存 AI 响应失败: {persist_err:#}");
            eprintln!("[ai-agent] {err_msg}");
            emitter.emit_turn_error(err_msg);
        }
    }
}

fn emit_final_turn_outcome<R: Runtime>(
    emitter: &AiStreamEmitter<R>,
    final_msg: &AiMessage,
    native_sid: Option<String>,
) {
    if final_msg.status == "completed" {
        emitter.emit_turn_completed(native_sid, final_msg.deep_links.clone());
    } else {
        emitter.emit_turn_error(
            final_msg
                .error
                .clone()
                .unwrap_or_else(|| "AI CLI 执行失败".into()),
        );
    }
}

struct StdoutPipeState {
    parser: StreamParser,
    pending: Vec<u8>,
}

fn flush_stdout_trailing<R: Runtime>(
    state: &mut StdoutPipeState,
    acc: &RunAccumulator,
    em: &AiStreamEmitter<R>,
) {
    if state.pending.is_empty() {
        return;
    }
    let tail = std::mem::take(&mut state.pending);
    let decoded = String::from_utf8_lossy(&tail);
    let stripped = decoded.trim_end_matches(['\r', '\n']);
    if !stripped.is_empty() {
        for ev in state.parser.parse_line(stripped) {
            apply_parsed_event(ev, acc, em);
        }
    }
}

const MAX_POST_EXIT_DRAIN_BYTES: usize = 1024 * 1024;

fn feed_stdout_chunk<R: Runtime>(
    state: &mut StdoutPipeState,
    bytes: &[u8],
    acc: &RunAccumulator,
    em: &AiStreamEmitter<R>,
) {
    // O(N) scanning: only search newly appended bytes for newlines, avoiding O(N^2) rescans
    // across multi-megabyte JSON lines (e.g. 4 MiB tool output arriving in 8 KiB chunks).
    let prev_len = state.pending.len();
    state.pending.extend_from_slice(bytes);
    let mut scan_from = prev_len;
    let mut consumed = 0usize;
    let mut out = Vec::new();
    while let Some(rel) = state.pending[scan_from..].iter().position(|&b| b == b'\n') {
        let nl = scan_from + rel;
        let decoded = String::from_utf8_lossy(&state.pending[consumed..nl]);
        let stripped = decoded.trim_end_matches('\r');
        out.extend(state.parser.parse_line(stripped));
        consumed = nl + 1;
        scan_from = consumed;
    }
    if consumed > 0 {
        state.pending.drain(..consumed);
    }
    for ev in out {
        apply_parsed_event(ev, acc, em);
    }
}

struct StdoutReaderHandles {
    pipe_handle: tokio::task::JoinHandle<()>,
    parser_thread: std::thread::JoinHandle<()>,
    cancelled: Arc<AtomicBool>,
}

impl StdoutReaderHandles {
    async fn abort_and_wait(self) {
        self.cancelled.store(true, Ordering::SeqCst);
        self.pipe_handle.abort();
        let _ = self.pipe_handle.await;
        let _ = tokio::task::spawn_blocking(move || {
            let _ = self.parser_thread.join();
        })
        .await;
    }
}

fn spawn_stderr_reader(
    mut stderr: tokio::process::ChildStderr,
    mut parent_exited_rx: watch::Receiver<bool>,
) -> tokio::task::JoinHandle<String> {
    tokio::spawn(async move {
        const MAX_STDERR_BYTES: usize = 65_536;
        let mut retained = Vec::new();
        let mut chunk = [0u8; 4096];
        loop {
            if *parent_exited_rx.borrow() {
                break;
            }
            tokio::select! {
                biased;
                res = stderr.read(&mut chunk) => match res {
                    Ok(0) | Err(_) => {
                        drop(stderr);
                        return String::from_utf8_lossy(&retained).into_owned();
                    }
                    Ok(n) => {
                        if retained.len() < MAX_STDERR_BYTES {
                            let take = (MAX_STDERR_BYTES - retained.len()).min(n);
                            retained.extend_from_slice(&chunk[..take]);
                        }
                    }
                },
                changed = parent_exited_rx.changed() => {
                    if changed.is_err() || *parent_exited_rx.borrow() {
                        break;
                    }
                }
            }
        }
        if *parent_exited_rx.borrow() {
            let mut drained = 0usize;
            while drained < MAX_POST_EXIT_DRAIN_BYTES {
                tokio::select! {
                    biased;
                    res = stderr.read(&mut chunk) => match res {
                        Ok(0) | Err(_) => break,
                        Ok(n) => {
                            drained += n;
                            if retained.len() < MAX_STDERR_BYTES {
                                let take = (MAX_STDERR_BYTES - retained.len()).min(n);
                                retained.extend_from_slice(&chunk[..take]);
                            }
                        }
                    },
                    _ = tokio::task::yield_now() => break,
                }
            }
        }
        drop(stderr);
        String::from_utf8_lossy(&retained).into_owned()
    })
}

fn spawn_stdout_reader<R: Runtime>(
    mut stdout: tokio::process::ChildStdout,
    parser: StreamParser,
    acc: Arc<RunAccumulator>,
    em: AiStreamEmitter<R>,
    mut parent_exited_rx: watch::Receiver<bool>,
) -> StdoutReaderHandles {
    let cancelled = Arc::new(AtomicBool::new(false));
    let cancelled_bg = Arc::clone(&cancelled);
    let (tx, rx) = std::sync::mpsc::channel::<Vec<u8>>();

    // Decouple raw OS pipe reading from CPU-bound JSON parsing onto a dedicated OS thread
    // so closing stdout after parent exit is never delayed by Tokio reactor saturation
    // during large JSON parses (e.g. 640 KiB / 4 MiB tool output).
    let pipe_handle = tokio::spawn(async move {
        let mut chunk = [0u8; 8192];
        loop {
            if *parent_exited_rx.borrow() {
                break;
            }
            tokio::select! {
                biased;
                res = stdout.read(&mut chunk) => match res {
                    Ok(0) | Err(_) => {
                        drop(stdout);
                        return;
                    }
                    Ok(n) => {
                        if tx.send(chunk[..n].to_vec()).is_err() {
                            drop(stdout);
                            return;
                        }
                    }
                },
                changed = parent_exited_rx.changed() => {
                    if changed.is_err() || *parent_exited_rx.borrow() {
                        break;
                    }
                }
            }
        }
        if *parent_exited_rx.borrow() {
            // Parent exited & process group killed: drain ONLY bytes already buffered in the
            // OS kernel pipe without running JSON parsing, then drop(stdout) immediately so
            // any detached helper attempting a delayed write receives EPIPE.
            let mut drained = 0usize;
            while drained < MAX_POST_EXIT_DRAIN_BYTES {
                tokio::select! {
                    biased;
                    res = stdout.read(&mut chunk) => match res {
                        Ok(0) | Err(_) => break,
                        Ok(n) => {
                            drained += n;
                            if tx.send(chunk[..n].to_vec()).is_err() {
                                break;
                            }
                        }
                    },
                    _ = tokio::task::yield_now() => break,
                }
            }
        }
        drop(stdout);
    });

    // Parser thread is the sole owner of StdoutPipeState; trailing bytes are ONLY flushed
    // after draining the closed channel to true EOF (never on cancellation or timeout).
    let parser_thread = std::thread::Builder::new()
        .name("aexus-ai-stdout-parse".into())
        .spawn(move || {
            let mut state = StdoutPipeState {
                parser,
                pending: Vec::new(),
            };
            while let Ok(bytes) = rx.recv() {
                if cancelled_bg.load(Ordering::Acquire) {
                    return;
                }
                feed_stdout_chunk(&mut state, &bytes, &acc, &em);
            }
            if !cancelled_bg.load(Ordering::Acquire) {
                flush_stdout_trailing(&mut state, &acc, &em);
            }
        })
        .expect("spawn ai stdout parser thread");

    StdoutReaderHandles {
        pipe_handle,
        parser_thread,
        cancelled,
    }
}

enum DrainOutcome {
    Cancelled,
    Finished {
        stderr_text: String,
        parse_error: Option<String>,
    },
}

async fn drain_pipes_and_reap_group<R: Runtime>(
    pid: u32,
    stdout_reader: Option<StdoutReaderHandles>,
    mut stderr_handle: Option<tokio::task::JoinHandle<String>>,
    parent_exited_tx: &watch::Sender<bool>,
    cancel_rx: &mut oneshot::Receiver<()>,
    emitter: &AiStreamEmitter<R>,
) -> DrainOutcome {
    if pid != 0 {
        kill_process_group(pid);
    }
    let _ = parent_exited_tx.send(true);
    if cancel_rx.try_recv().is_ok() {
        emitter.close_streaming();
        if let Some(reader) = stdout_reader {
            reader.abort_and_wait().await;
        }
        if let Some(h) = stderr_handle.take() {
            h.abort();
            let _ = h.await;
        }
        return DrainOutcome::Cancelled;
    }

    let pipe_cap = std::time::Duration::from_millis(500);
    let parse_cap = std::time::Duration::from_secs(15);
    let mut parse_error: Option<String> = None;
    if let Some(StdoutReaderHandles {
        mut pipe_handle,
        parser_thread,
        cancelled,
    }) = stdout_reader
    {
        let pipe_wait = tokio::select! {
            biased;
            _ = &mut *cancel_rx => {
                cancelled.store(true, Ordering::SeqCst);
                emitter.close_streaming();
                pipe_handle.abort();
                let _ = pipe_handle.await;
                let _ = tokio::task::spawn_blocking(move || { let _ = parser_thread.join(); }).await;
                if let Some(h) = stderr_handle.take() {
                    h.abort();
                    let _ = h.await;
                }
                return DrainOutcome::Cancelled;
            }
            res = tokio::time::timeout(pipe_cap, &mut pipe_handle) => res,
        };
        if pipe_wait.is_err() {
            pipe_handle.abort();
            let _ = pipe_handle.await;
            parse_error = Some("AI 标准输出管道排空超时".into());
        }
        let mut join_handle = tokio::task::spawn_blocking(move || parser_thread.join().is_ok());
        let parse_wait = tokio::select! {
            biased;
            _ = &mut *cancel_rx => {
                cancelled.store(true, Ordering::SeqCst);
                emitter.close_streaming();
                let _ = join_handle.await;
                if let Some(h) = stderr_handle.take() {
                    h.abort();
                    let _ = h.await;
                }
                return DrainOutcome::Cancelled;
            }
            res = tokio::time::timeout(parse_cap, &mut join_handle) => res,
        };
        match parse_wait {
            Ok(Ok(true)) => {}
            Ok(Ok(false)) | Ok(Err(_)) => {
                if parse_error.is_none() {
                    parse_error = Some("AI 输出流解析线程异常中止".into());
                }
            }
            Err(_) => {
                cancelled.store(true, Ordering::SeqCst);
                emitter.close_streaming();
                let _ = join_handle.await;
                parse_error = Some("AI 输出流解析超时，响应已被中止".into());
            }
        }
    }
    emitter.close_streaming();
    let stderr_text = match stderr_handle {
        Some(mut handle) => match tokio::time::timeout(pipe_cap, &mut handle).await {
            Ok(Ok(text)) => text,
            Ok(Err(_)) => String::new(),
            Err(_) => {
                handle.abort();
                let _ = handle.await;
                String::new()
            }
        },
        None => String::new(),
    };
    if cancel_rx.try_recv().is_ok() {
        return DrainOutcome::Cancelled;
    }
    DrainOutcome::Finished {
        stderr_text,
        parse_error,
    }
}

async fn finish_cancelled<R: Runtime>(
    db: &Arc<AexusDatabase>,
    accumulator: &RunAccumulator,
    assistant_template: AiMessage,
    emitter: &AiStreamEmitter<R>,
    discard_db: &AtomicBool,
) {
    if discard_db.load(Ordering::Acquire) {
        emitter.emit_turn_cancelled();
        return;
    }
    let (final_msg, _) =
        accumulator.finalize_into_message(assistant_template, "cancelled", None);
    let db_save = Arc::clone(db);
    let saved = tokio::task::spawn_blocking(move || db_save.update_ai_message(&final_msg))
        .await
        .map_err(|e| anyhow!("取消状态持久化中断: {e}"))
        .and_then(|res| res);
    if let Err(err) = saved {
        let err_msg = format!("保存已取消的 AI 消息失败: {err:#}");
        eprintln!("[ai-agent] {err_msg}");
        emitter.emit_turn_error(err_msg);
        return;
    }
    emitter.emit_turn_cancelled();
}

async fn finish_with_error<R: Runtime>(
    db: &Arc<AexusDatabase>,
    accumulator: &RunAccumulator,
    assistant_template: AiMessage,
    emitter: &AiStreamEmitter<R>,
    discard_db: &AtomicBool,
    error: String,
) {
    if discard_db.load(Ordering::Acquire) {
        emitter.emit_turn_cancelled();
        return;
    }
    let (final_msg, _) =
        accumulator.finalize_into_message(assistant_template, "error", Some(error.clone()));
    let db_save = Arc::clone(db);
    let saved = tokio::task::spawn_blocking(move || db_save.update_ai_message(&final_msg))
        .await
        .map_err(|e| anyhow!("错误状态持久化中断: {e}"))
        .and_then(|res| res);
    let emitted_error = match saved {
        Ok(()) => error,
        Err(err) => {
            let msg = format!("{error}（保存消息状态失败: {err:#}）");
            eprintln!("[ai-agent] {msg}");
            msg
        }
    };
    emitter.emit_turn_error(emitted_error);
}

fn apply_parsed_event<R: Runtime>(
    ev: ParsedStreamEvent,
    accumulator: &RunAccumulator,
    emitter: &AiStreamEmitter<R>,
) {
    match ev {
        ParsedStreamEvent::SessionId(sid) => accumulator.set_native_session_id(sid),
        ParsedStreamEvent::TextDelta(delta) => {
            accumulator.append_text(&delta);
            emitter.emit_text_delta(delta);
        }
        ParsedStreamEvent::ReasoningDelta(delta) => {
            accumulator.append_reasoning(&delta);
            emitter.emit_reasoning_delta(delta);
        }
        ParsedStreamEvent::ToolStarted {
            tool_id,
            tool_name,
            tool_summary,
            command,
        } => {
            accumulator.record_tool_started(
                tool_id.clone(),
                tool_name.clone(),
                tool_summary.clone(),
                command.clone(),
            );
            emitter.emit_tool_started(tool_id, tool_name, tool_summary, command);
        }
        ParsedStreamEvent::ToolCompleted {
            tool_id,
            tool_name,
            tool_summary,
            output,
            status,
            deep_links,
        } => {
            accumulator.record_tool_completed(
                &tool_id,
                &tool_summary,
                output.clone(),
                &status,
                &deep_links,
            );
            emitter.emit_tool_completed(tool_id, tool_name, tool_summary, output, status, deep_links);
        }
        ParsedStreamEvent::Error(err) => {
            accumulator.set_error(err);
        }
    }
}

#[cfg(unix)]
fn create_zsh_guard_dir(shim_dir: &std::path::Path) -> Result<tempfile::TempDir> {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::Builder::new()
        .prefix("aexus-ai-zdotdir-")
        .tempdir()?;
    let escaped = shim_dir.display().to_string().replace('\'', "'\\''");
    for rc_file in [".zshenv", ".zprofile", ".zshrc"] {
        let script = format!(
            "_aexus_orig=\"${{AEXUS_ORIG_ZDOTDIR:-$HOME}}\"\n\
             if [ -f \"$_aexus_orig/{rc_file}\" ]; then\n\
             \x20 . \"$_aexus_orig/{rc_file}\"\n\
             fi\n\
             unset _aexus_orig\n\
             export PATH='{escaped}':\"$PATH\"\n"
        );
        let path = dir.path().join(rc_file);
        std::fs::write(&path, script)?;
        let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
    }
    Ok(dir)
}

pub(crate) fn kill_process_group(pid: u32) {
    #[cfg(unix)]
    {
        let _ = std::process::Command::new("/bin/kill")
            .args(["-KILL", "--", &format!("-{pid}")])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
        let _ = std::process::Command::new("/bin/kill")
            .args(["-KILL", &pid.to_string()])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    }
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        let _ = std::process::Command::new("taskkill")
            .args(["/F", "/T", "/PID", &pid.to_string()])
            .creation_flags(super::engines::CREATE_NO_WINDOW)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_assistant_template() -> AiMessage {
        AiMessage {
            id: "msg-1".into(),
            session_id: "sess-1".into(),
            role: "assistant".into(),
            content: String::new(),
            reasoning: None,
            status: "streaming".into(),
            error: None,
            context_snapshot: None,
            tool_calls: Vec::new(),
            deep_links: Vec::new(),
            created_at: now_iso8601_utc(),
        }
    }

    #[test]
    fn structured_stream_error_with_partial_content_marks_exit_zero_as_error() {
        use tauri::Listener;

        let acc = RunAccumulator::default();
        acc.set_error("rate limit exceeded".into());
        let (final_msg, _) =
            acc.finalize_into_message(sample_assistant_template(), "completed", None);
        assert_eq!(final_msg.status, "error");
        assert_eq!(final_msg.error.as_deref(), Some("rate limit exceeded"));

        let acc_partial = RunAccumulator::default();
        acc_partial.append_text("Halfway");
        acc_partial.set_error("Judge interrupted".into());
        let (partial_msg, _) =
            acc_partial.finalize_into_message(sample_assistant_template(), "completed", None);
        assert_eq!(partial_msg.status, "error");
        assert_eq!(partial_msg.content, "Halfway");
        assert_eq!(partial_msg.error.as_deref(), Some("Judge interrupted"));

        let app = tauri::test::mock_app();
        let captured = Arc::new(Mutex::new(Vec::<String>::new()));
        let captured_clone = Arc::clone(&captured);
        app.listen("aexus://ai-stream", move |ev| {
            if let Ok(val) = serde_json::from_str::<serde_json::Value>(ev.payload()) {
                if let Some(kind) = val["kind"].as_str() {
                    captured_clone
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .push(kind.to_owned());
                }
            }
        });
        let emitter = AiStreamEmitter::new(
            app.handle().clone(),
            "run-1".into(),
            "sess-1".into(),
            "msg-1".into(),
        );
        emit_final_turn_outcome(&emitter, &partial_msg, None);
        let events = captured.lock().unwrap_or_else(|e| e.into_inner()).clone();
        assert_eq!(events, vec!["turnError".to_owned()]);
    }

    #[cfg(unix)]
    #[test]
    fn normal_exit_process_group_cleanup_kills_forked_background_children() -> Result<()> {
        let rt = tokio::runtime::Runtime::new()?;
        rt.block_on(async {
            let started = std::time::Instant::now();
            let mut cmd = Command::new("/bin/sh");
            // Intentionally do NOT redirect stdout/stderr on `sleep 30 &` so the background
            // grandchild inherits live pipe FDs just like a misbehaving CLI/custom script.
            cmd.args(["-c", "sleep 30 & echo $!"])
                .stdin(Stdio::null())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .process_group(0);

            let mut child = cmd.spawn()?;
            let pgid = child.id().expect("spawned child pid");
            let app = tauri::test::mock_app();
            let emitter = AiStreamEmitter::new(
                app.handle().clone(),
                "run-reap".into(),
                "sess-reap".into(),
                "msg-reap".into(),
            );
            let accumulator = Arc::new(RunAccumulator::default());
            let (parent_exited_tx, parent_exited_rx) = watch::channel(false);
            let stdout_reader = child.stdout.take().map(|stdout| {
                spawn_stdout_reader(
                    stdout,
                    StreamParser::new("custom"),
                    Arc::clone(&accumulator),
                    emitter.clone(),
                    parent_exited_rx.clone(),
                )
            });
            let stderr_handle = child
                .stderr
                .take()
                .map(|stderr| spawn_stderr_reader(stderr, parent_exited_rx));

            let status = child.wait().await?;
            assert!(status.success());
            let (_cancel_tx, mut cancel_rx) = oneshot::channel::<()>();
            let _ = drain_pipes_and_reap_group(
                pgid,
                stdout_reader,
                stderr_handle,
                &parent_exited_tx,
                &mut cancel_rx,
                &emitter,
            )
            .await;

            assert!(
                started.elapsed() < std::time::Duration::from_secs(3),
                "turn must finish quickly without waiting 30s on inherited grandchild pipes (elapsed={:?})",
                started.elapsed()
            );

            let (final_msg, _) =
                accumulator.finalize_into_message(sample_assistant_template(), "completed", None);
            let bg_pid: u32 = final_msg.content.trim().parse()?;
            let mut alive = true;
            for _ in 0..20 {
                let probe = std::process::Command::new("/bin/kill")
                    .args(["-0", &bg_pid.to_string()])
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status()?;
                if !probe.success() {
                    alive = false;
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(25)).await;
            }
            assert!(
                !alive,
                "background grandchild {bg_pid} inheriting stdout/stderr must be terminated immediately"
            );
            Ok(())
        })
    }

    #[cfg(unix)]
    #[test]
    fn detached_helper_keeping_stdout_open_is_aborted_and_emits_zero_events_after_turn_completed(
    ) -> Result<()> {
        use tauri::Listener;

        let rt = tokio::runtime::Runtime::new()?;
        rt.block_on(async {
            let app = tauri::test::mock_app();
            let events = Arc::new(Mutex::new(Vec::<(String, Option<String>)>::new()));
            let events_sink = Arc::clone(&events);
            app.listen("aexus://ai-stream", move |ev| {
                if let Ok(val) = serde_json::from_str::<serde_json::Value>(ev.payload()) {
                    let kind = val["kind"].as_str().unwrap_or("").to_owned();
                    let text = val["text"].as_str().map(str::to_owned);
                    events_sink
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .push((kind, text));
                }
            });
            let emitter = AiStreamEmitter::new(
                app.handle().clone(),
                "run-detached".into(),
                "sess-detached".into(),
                "msg-detached".into(),
            );
            let accumulator = Arc::new(RunAccumulator::default());

            let marker = std::env::temp_dir().join(format!(
                "aexus-detached-helper-{}.marker",
                uuid::Uuid::new_v4()
            ));
            let ready = std::env::temp_dir().join(format!(
                "aexus-detached-helper-{}.ready",
                uuid::Uuid::new_v4()
            ));
            let _ = std::fs::remove_file(&marker);
            let _ = std::fs::remove_file(&ready);
            let marker_str = marker.to_string_lossy().to_string();
            let ready_str = ready.to_string_lossy().to_string();

            // Spawn a parent that creates a detached (new-session) helper holding stdout open,
            // waits for the helper's ready handshake before exiting so nested python3 cold-start
            // on slow CI VMs completes before parent exit, then helper sleeps 20ms and writes "Late\n".
            let mut cmd = Command::new("/usr/bin/python3");
            cmd.args([
                "-c",
                r#"import os, pathlib, subprocess, sys, time
marker = sys.argv[1]
ready = sys.argv[2]
ppid = str(os.getpid())
child_code = "import os, pathlib, time, sys\npathlib.Path(sys.argv[3]).write_text('ready')\nppid = int(sys.argv[2])\nwhile os.getppid() == ppid:\n    time.sleep(0.002)\ntime.sleep(0.02)\ntry:\n    sys.stdout.write('Late\\n')\n    sys.stdout.flush()\n    pathlib.Path(sys.argv[1]).write_text('wrote')\nexcept BrokenPipeError:\n    pathlib.Path(sys.argv[1]).write_text('epipe')\n"
subprocess.Popen([sys.executable, "-c", child_code, marker, ppid, ready], start_new_session=True)
deadline = time.monotonic() + 2.0
while not pathlib.Path(ready).exists() and time.monotonic() < deadline:
    time.sleep(0.005)
sys.stdout.write("Early\n")
sys.stdout.flush()
"#,
                &marker_str,
                &ready_str,
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .process_group(0);

            let mut child = cmd.spawn()?;
            let pgid = child.id().expect("child pid");
            let (parent_exited_tx, parent_exited_rx) = watch::channel(false);
            let stdout_reader = child.stdout.take().map(|stdout| {
                spawn_stdout_reader(
                    stdout,
                    StreamParser::new("custom"),
                    Arc::clone(&accumulator),
                    emitter.clone(),
                    parent_exited_rx.clone(),
                )
            });
            let stderr_handle = child
                .stderr
                .take()
                .map(|stderr| spawn_stderr_reader(stderr, parent_exited_rx));

            let status = child.wait().await?;
            assert!(status.success());
            let (_cancel_tx, mut cancel_rx) = oneshot::channel::<()>();
            let drain = drain_pipes_and_reap_group(
                pgid,
                stdout_reader,
                stderr_handle,
                &parent_exited_tx,
                &mut cancel_rx,
                &emitter,
            )
            .await;
            match drain {
                DrainOutcome::Finished { parse_error, .. } => assert!(parse_error.is_none()),
                DrainOutcome::Cancelled => panic!("unexpected cancel"),
            }

            let (final_msg, _) =
                accumulator.finalize_into_message(sample_assistant_template(), "completed", None);
            assert!(
                !final_msg.content.contains("Late"),
                "detached helper output at 20ms must not pollute final answer: {:?}",
                final_msg.content
            );
            emit_final_turn_outcome(&emitter, &final_msg, None);

            // Poll past the detached helper's 20ms write attempt and verify it actually ran and got EPIPE.
            let mut helper_outcome = None;
            for _ in 0..100 {
                if let Ok(content) = std::fs::read_to_string(&marker) {
                    if !content.is_empty() {
                        helper_outcome = Some(content);
                        break;
                    }
                }
                tokio::time::sleep(std::time::Duration::from_millis(20)).await;
            }
            let _ = std::fs::remove_file(&marker);
            let _ = std::fs::remove_file(&ready);
            assert_eq!(
                helper_outcome.as_deref(),
                Some("epipe"),
                "detached helper must actually attempt writing Late at 20ms and hit BrokenPipeError"
            );

            let snapshot = events.lock().unwrap_or_else(|e| e.into_inner()).clone();
            assert!(
                snapshot
                    .iter()
                    .any(|(k, t)| k == "textDelta" && t.as_deref() == Some("Early\n")),
                "Early output must arrive before completion, got {snapshot:?}"
            );
            assert_eq!(
                snapshot.last().map(|(k, _)| k.as_str()),
                Some("turnCompleted"),
                "turnCompleted must be the final event with zero late deltas after it: {snapshot:?}"
            );
            assert!(
                !snapshot
                    .iter()
                    .any(|(_, t)| t.as_deref().is_some_and(|s| s.contains("Late"))),
                "detached helper 'Late' output must never be emitted: {snapshot:?}"
            );
            Ok(())
        })
    }

    #[cfg(unix)]
    #[test]
    fn non_newline_terminated_codex_json_survives_detached_helper_holding_stdout() -> Result<()> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio rt");
        rt.block_on(async {
            let app = tauri::test::mock_app();
            let emitter = AiStreamEmitter::new(
                app.handle().clone(),
                "run-nonl".into(),
                "sess-nonl".into(),
                "msg-nonl".into(),
            );
            let accumulator = Arc::new(RunAccumulator::default());

            let mut cmd = Command::new("/usr/bin/python3");
            cmd.args([
                "-c",
                r#"import subprocess, sys
subprocess.Popen([sys.executable, "-c", "import time; time.sleep(0.3)"], start_new_session=True)
sys.stdout.write('{"type":"item.completed","item":{"id":"i1","type":"agent_message","text":"Early"}}')
sys.stdout.flush()
"#,
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .process_group(0);

            let mut child = cmd.spawn()?;
            let pgid = child.id().expect("child pid");
            let (parent_exited_tx, parent_exited_rx) = watch::channel(false);
            let stdout_reader = child.stdout.take().map(|stdout| {
                spawn_stdout_reader(
                    stdout,
                    StreamParser::new("codex"),
                    Arc::clone(&accumulator),
                    emitter.clone(),
                    parent_exited_rx.clone(),
                )
            });
            let stderr_handle = child
                .stderr
                .take()
                .map(|stderr| spawn_stderr_reader(stderr, parent_exited_rx));

            let status = child.wait().await?;
            assert!(status.success());
            let drain_started = std::time::Instant::now();
            let (_cancel_tx, mut cancel_rx) = oneshot::channel::<()>();
            let drain = drain_pipes_and_reap_group(
                pgid,
                stdout_reader,
                stderr_handle,
                &parent_exited_tx,
                &mut cancel_rx,
                &emitter,
            )
            .await;
            match drain {
                DrainOutcome::Finished { parse_error, .. } => assert!(parse_error.is_none()),
                DrainOutcome::Cancelled => panic!("unexpected cancel"),
            }
            assert!(
                drain_started.elapsed() < std::time::Duration::from_millis(60),
                "non-blocking drain must complete immediately instead of waiting 300ms for detached helper EOF (elapsed={:?})",
                drain_started.elapsed()
            );

            let (final_msg, _) =
                accumulator.finalize_into_message(sample_assistant_template(), "completed", None);
            assert_eq!(
                final_msg.content, "Early",
                "non-newline-terminated parent JSON output must be flushed on parent exit"
            );
            Ok(())
        })
    }

    #[cfg(unix)]
    #[test]
    fn bulk_640kib_json_still_isolates_20ms_detached_helper_without_missing_exit_signal() -> Result<()> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio rt");
        rt.block_on(async {
            let app = tauri::test::mock_app();
            let emitter = AiStreamEmitter::new(
                app.handle().clone(),
                "run-bulk-640k".into(),
                "sess-bulk-640k".into(),
                "msg-bulk-640k".into(),
            );
            let accumulator = Arc::new(RunAccumulator::default());
            let marker = std::env::temp_dir().join(format!(
                "aexus_detached_bulk_marker_{}.txt",
                uuid::Uuid::new_v4()
            ));
            let ready = std::env::temp_dir().join(format!(
                "aexus_detached_bulk_ready_{}.txt",
                uuid::Uuid::new_v4()
            ));
            let _ = std::fs::remove_file(&marker);
            let _ = std::fs::remove_file(&ready);
            let marker_str = marker.to_string_lossy().to_string();
            let ready_str = ready.to_string_lossy().to_string();

            // Parent emits a 640 KiB valid Codex tool-result JSON line followed by Early,
            // while a detached helper signals ready before parent exits, sleeps 20ms, and tries to write Late.
            let mut cmd = Command::new("/usr/bin/python3");
            cmd.args([
                "-c",
                r#"import json, os, pathlib, subprocess, sys, time
marker = sys.argv[1]
ready = sys.argv[2]
ppid = str(os.getpid())
child_code = "import json, os, pathlib, time, sys\npathlib.Path(sys.argv[3]).write_text('ready')\nppid = int(sys.argv[2])\nwhile os.getppid() == ppid:\n    time.sleep(0.002)\ntime.sleep(0.02)\ntry:\n    sys.stdout.write(json.dumps({'type':'item.completed','item':{'id':'i2','type':'agent_message','text':'Late'}}) + '\\n')\n    sys.stdout.flush()\n    pathlib.Path(sys.argv[1]).write_text('wrote')\nexcept BrokenPipeError:\n    pathlib.Path(sys.argv[1]).write_text('epipe')\n"
subprocess.Popen([sys.executable, "-c", child_code, marker, ppid, ready], start_new_session=True)
deadline = time.monotonic() + 2.0
while not pathlib.Path(ready).exists() and time.monotonic() < deadline:
    time.sleep(0.005)
big_line = json.dumps({"type": "item.completed", "item": {"id": "t1", "type": "command_execution", "command": "echo big", "aggregated_output": "x" * (640 * 1024), "status": "completed"}})
early_line = json.dumps({"type": "item.completed", "item": {"id": "i1", "type": "agent_message", "text": "Early"}})
sys.stdout.write(big_line + "\n" + early_line + "\n")
sys.stdout.flush()
"#,
                &marker_str,
                &ready_str,
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .process_group(0);

            let mut child = cmd.spawn()?;
            let pgid = child.id().expect("child pid");
            let (parent_exited_tx, parent_exited_rx) = watch::channel(false);
            let stdout_reader = child.stdout.take().map(|stdout| {
                spawn_stdout_reader(
                    stdout,
                    StreamParser::new("codex"),
                    Arc::clone(&accumulator),
                    emitter.clone(),
                    parent_exited_rx.clone(),
                )
            });
            let stderr_handle = child
                .stderr
                .take()
                .map(|stderr| spawn_stderr_reader(stderr, parent_exited_rx));

            let status = child.wait().await?;
            assert!(status.success());
            let drain_started = std::time::Instant::now();
            let (_cancel_tx, mut cancel_rx) = oneshot::channel::<()>();
            let drain = drain_pipes_and_reap_group(
                pgid,
                stdout_reader,
                stderr_handle,
                &parent_exited_tx,
                &mut cancel_rx,
                &emitter,
            )
            .await;
            match drain {
                DrainOutcome::Finished { parse_error, .. } => assert!(parse_error.is_none()),
                DrainOutcome::Cancelled => panic!("unexpected cancel"),
            }
            let drain_elapsed = drain_started.elapsed();
            assert!(
                drain_elapsed < std::time::Duration::from_millis(180),
                "640 KiB drain + parse must not block on detached helper (elapsed={drain_elapsed:?})"
            );

            let (final_msg, _) =
                accumulator.finalize_into_message(sample_assistant_template(), "completed", None);
            assert_eq!(
                final_msg.content, "Early",
                "final message must contain only Early and zero Late pollution"
            );

            let mut helper_outcome = None;
            for _ in 0..100 {
                if let Ok(content) = std::fs::read_to_string(&marker) {
                    if !content.is_empty() {
                        helper_outcome = Some(content);
                        break;
                    }
                }
                tokio::time::sleep(std::time::Duration::from_millis(20)).await;
            }
            let _ = std::fs::remove_file(&marker);
            let _ = std::fs::remove_file(&ready);
            assert_eq!(
                helper_outcome.as_deref(),
                Some("epipe"),
                "detached helper after 640 KiB parent output must hit BrokenPipeError at 20ms"
            );
            Ok(())
        })
    }

    #[cfg(unix)]
    #[test]
    fn large_4mib_and_multi_burst_json_completes_without_truncation_or_quadratic_stall() -> Result<()> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio rt");
        rt.block_on(async {
            let app = tauri::test::mock_app();
            let emitter = AiStreamEmitter::new(
                app.handle().clone(),
                "run-4mib".into(),
                "sess-4mib".into(),
                "msg-4mib".into(),
            );
            let accumulator = Arc::new(RunAccumulator::default());

            // Emit 1 x 4 MiB tool output + 16 x 640 KiB tool outputs (with paired item.started)
            // followed by Early. O(N) scanning must complete cleanly without truncating JSON into text.
            let mut cmd = Command::new("/usr/bin/python3");
            cmd.args([
                "-c",
                r#"import json, sys
def emit(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
emit({"type": "item.started", "item": {"id": "big0", "type": "command_execution", "command": "echo 4m"}})
emit({"type": "item.completed", "item": {"id": "big0", "type": "command_execution", "command": "echo 4m", "aggregated_output": "x" * (4 * 1024 * 1024), "status": "completed"}})
for i in range(16):
    tid = f"b{i}"
    emit({"type": "item.started", "item": {"id": tid, "type": "command_execution", "command": f"echo {i}"}})
    emit({"type": "item.completed", "item": {"id": tid, "type": "command_execution", "command": f"echo {i}", "aggregated_output": "y" * (640 * 1024), "status": "completed"}})
emit({"type": "item.completed", "item": {"id": "final", "type": "agent_message", "text": "Early"}})
sys.stdout.flush()
"#,
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .process_group(0);

            let mut child = cmd.spawn()?;
            let pgid = child.id().expect("child pid");
            let (parent_exited_tx, parent_exited_rx) = watch::channel(false);
            let stdout_reader = child.stdout.take().map(|stdout| {
                spawn_stdout_reader(
                    stdout,
                    StreamParser::new("codex"),
                    Arc::clone(&accumulator),
                    emitter.clone(),
                    parent_exited_rx.clone(),
                )
            });
            let stderr_handle = child
                .stderr
                .take()
                .map(|stderr| spawn_stderr_reader(stderr, parent_exited_rx));

            let status = child.wait().await?;
            assert!(status.success());
            let drain_started = std::time::Instant::now();
            let (_cancel_tx, mut cancel_rx) = oneshot::channel::<()>();
            let drain = drain_pipes_and_reap_group(
                pgid,
                stdout_reader,
                stderr_handle,
                &parent_exited_tx,
                &mut cancel_rx,
                &emitter,
            )
            .await;
            match drain {
                DrainOutcome::Finished { parse_error, .. } => {
                    assert!(parse_error.is_none(), "unexpected parse error: {parse_error:?}");
                }
                DrainOutcome::Cancelled => panic!("unexpected cancel"),
            }
            assert!(
                drain_started.elapsed() < std::time::Duration::from_millis(1500),
                "O(N) 4 MiB + 16x640 KiB parse must stay well under quadratic stall threshold (elapsed={:?})",
                drain_started.elapsed()
            );

            let (final_msg, _) =
                accumulator.finalize_into_message(sample_assistant_template(), "completed", None);
            assert_eq!(
                final_msg.content, "Early",
                "4 MiB + 16x640 KiB bursts must never leak truncated JSON into message content"
            );
            assert_eq!(final_msg.tool_calls.len(), 17);
            assert!(
                final_msg.tool_calls.iter().all(|tc| tc.status == "success"),
                "all 17 tool calls must settle to success"
            );
            Ok(())
        })
    }

    #[cfg(unix)]
    #[test]
    fn cancel_during_post_exit_parse_settles_as_cancelled() -> Result<()> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio rt");
        rt.block_on(async {
            let app = tauri::test::mock_app();
            let emitter = AiStreamEmitter::new(
                app.handle().clone(),
                "run-post-cancel".into(),
                "sess-post-cancel".into(),
                "msg-post-cancel".into(),
            );
            let accumulator = Arc::new(RunAccumulator::default());

            let mut cmd = Command::new("/usr/bin/python3");
            cmd.args([
                "-c",
                r#"import json, sys
for i in range(8):
    sys.stdout.write(json.dumps({"type": "item.completed", "item": {"id": f"t{i}", "type": "command_execution", "command": "echo", "aggregated_output": "x" * (640 * 1024), "status": "completed"}}) + "\n")
sys.stdout.write(json.dumps({"type": "item.completed", "item": {"id": "final", "type": "agent_message", "text": "Early"}}) + "\n")
sys.stdout.flush()
"#,
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .process_group(0);

            let mut child = cmd.spawn()?;
            let pgid = child.id().expect("child pid");
            let (parent_exited_tx, parent_exited_rx) = watch::channel(false);
            let stdout_reader = child.stdout.take().map(|stdout| {
                spawn_stdout_reader(
                    stdout,
                    StreamParser::new("codex"),
                    Arc::clone(&accumulator),
                    emitter.clone(),
                    parent_exited_rx.clone(),
                )
            });
            let stderr_handle = child
                .stderr
                .take()
                .map(|stderr| spawn_stderr_reader(stderr, parent_exited_rx));

            let status = child.wait().await?;
            assert!(status.success());

            let (cancel_tx, mut cancel_rx) = oneshot::channel::<()>();
            let _ = cancel_tx.send(());
            let drain = drain_pipes_and_reap_group(
                pgid,
                stdout_reader,
                stderr_handle,
                &parent_exited_tx,
                &mut cancel_rx,
                &emitter,
            )
            .await;
            assert!(matches!(drain, DrainOutcome::Cancelled));
            Ok(())
        })
    }

    #[cfg(unix)]
    #[test]
    fn truncated_structured_codex_json_on_exit_zero_fails_as_error_not_raw_text() -> Result<()> {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("tokio rt");
        rt.block_on(async {
            let app = tauri::test::mock_app();
            let emitter = AiStreamEmitter::new(
                app.handle().clone(),
                "run-trunc-json".into(),
                "sess-trunc-json".into(),
                "msg-trunc-json".into(),
            );
            let accumulator = Arc::new(RunAccumulator::default());

            let mut cmd = Command::new("/usr/bin/python3");
            cmd.args([
                "-c",
                r#"import sys
sys.stdout.write('{"type":"item.completed","item":{"type":"command_execution","aggregated_output":"xxx')
sys.stdout.flush()
"#,
            ])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .process_group(0);

            let mut child = cmd.spawn()?;
            let pgid = child.id().expect("child pid");
            let (parent_exited_tx, parent_exited_rx) = watch::channel(false);
            let stdout_reader = child.stdout.take().map(|stdout| {
                spawn_stdout_reader(
                    stdout,
                    StreamParser::new("codex"),
                    Arc::clone(&accumulator),
                    emitter.clone(),
                    parent_exited_rx.clone(),
                )
            });
            let stderr_handle = child
                .stderr
                .take()
                .map(|stderr| spawn_stderr_reader(stderr, parent_exited_rx));

            let status = child.wait().await?;
            assert!(status.success());
            let (_cancel_tx, mut cancel_rx) = oneshot::channel::<()>();
            let drain = drain_pipes_and_reap_group(
                pgid,
                stdout_reader,
                stderr_handle,
                &parent_exited_tx,
                &mut cancel_rx,
                &emitter,
            )
            .await;
            assert!(matches!(drain, DrainOutcome::Finished { parse_error: None, .. }));

            let (final_msg, _) =
                accumulator.finalize_into_message(sample_assistant_template(), "completed", None);
            assert_eq!(final_msg.status, "error");
            assert!(final_msg.content.is_empty(), "truncated JSON fragment must never leak into content: {:?}", final_msg.content);
            assert!(final_msg.error.as_deref().is_some_and(|e| e.contains("JSON")));
            Ok(())
        })
    }

    #[test]
    fn concurrent_reconcile_never_flips_reserved_live_streaming_run_to_error() -> Result<()> {
        let db = Arc::new(AexusDatabase::open_in_memory()?);
        let session = db.create_ai_session(
            aexus_core::db::CreateAiSessionInput::default(),
            "codex",
        )?;
        let manager = Arc::new(AiAgentManager::default());

        // Step 1: Reserve run ownership BEFORE inserting streaming row (exact send_message order).
        let run_id = "run-live-1".to_owned();
        let (cancel_tx, _cancel_rx) = oneshot::channel::<()>();
        let (_done_tx, done_rx) = watch::channel(false);
        {
            let mut state = manager
                .active_runs
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            state.runs.insert(
                session.id.clone(),
                ActiveRunHandle {
                    run_id: run_id.clone(),
                    cancel_tx: Some(cancel_tx),
                    pid: Arc::new(AtomicU32::new(0)),
                    discard_db: Arc::new(AtomicBool::new(false)),
                    done_rx,
                },
            );
        }

        // Step 2: Concurrent readers hammer reconcile+list while turn prepares & writes streaming row.
        let stop = Arc::new(AtomicBool::new(false));
        let mut readers = Vec::new();
        for _ in 0..4 {
            let db_r = Arc::clone(&db);
            let mgr_r = Arc::clone(&manager);
            let sid_r = session.id.clone();
            let stop_r = Arc::clone(&stop);
            readers.push(std::thread::spawn(move || -> Result<()> {
                while !stop_r.load(Ordering::Acquire) {
                    db_r.reconcile_interrupted_streaming_messages_if(Some(&sid_r), || {
                        !mgr_r.is_running(&sid_r)
                    })?;
                    for msg in db_r.list_ai_messages(&sid_r)? {
                        if msg.role == "assistant" {
                            assert_eq!(
                                msg.status, "streaming",
                                "live reserved streaming row must never be flipped to error"
                            );
                        }
                    }
                }
                Ok(())
            }));
        }

        // Simulate delayed DB insert while readers are hammering reconcile.
        std::thread::sleep(std::time::Duration::from_millis(25));
        let now = now_iso8601_utc();
        let user_msg = AiMessage {
            id: "u1".into(),
            session_id: session.id.clone(),
            role: "user".into(),
            content: "hi".into(),
            reasoning: None,
            status: "completed".into(),
            error: None,
            context_snapshot: None,
            tool_calls: Vec::new(),
            deep_links: Vec::new(),
            created_at: now.clone(),
        };
        let asst_msg = AiMessage {
            id: "a1".into(),
            session_id: session.id.clone(),
            role: "assistant".into(),
            content: String::new(),
            reasoning: None,
            status: "streaming".into(),
            error: None,
            context_snapshot: None,
            tool_calls: Vec::new(),
            deep_links: Vec::new(),
            created_at: now,
        };
        db.prepare_ai_turn(&session.id, None, "hi", |_| Ok((user_msg, asst_msg)))?;
        std::thread::sleep(std::time::Duration::from_millis(30));
        stop.store(true, Ordering::Release);
        for h in readers {
            h.join().unwrap()?;
        }

        // After active_runs releases without finalizing, reconcile immediately flips orphan to error.
        manager
            .active_runs
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .runs
            .remove(&session.id);
        let reconciled = db.reconcile_interrupted_streaming_messages_if(Some(&session.id), || {
            !manager.is_running(&session.id)
        })?;
        assert_eq!(reconciled, 1);
        let msgs = db.list_ai_messages(&session.id)?;
        assert_eq!(msgs[1].status, "error");
        assert_eq!(
            msgs[1].error.as_deref(),
            Some("Interrupted before completion")
        );
        Ok(())
    }

    #[cfg(unix)]
    #[test]
    fn zsh_guard_zdotdir_prevents_zshenv_path_preemption_while_preserving_user_path() -> Result<()> {
        use std::os::unix::fs::PermissionsExt;
        let zsh = std::path::Path::new("/bin/zsh");
        if !zsh.is_file() {
            return Ok(());
        }
        let temp = tempfile::tempdir()?;
        let fake_home = temp.path().join("home");
        let user_bin = temp.path().join("user-local-bin");
        let shim_dir = temp.path().join("aexus-ai-shim-test");
        std::fs::create_dir_all(&fake_home)?;
        std::fs::create_dir_all(&user_bin)?;
        std::fs::create_dir_all(&shim_dir)?;

        let user_cli = user_bin.join("aexus-reader");
        std::fs::write(&user_cli, "#!/bin/sh\necho USER_BIN\n")?;
        std::fs::set_permissions(&user_cli, std::fs::Permissions::from_mode(0o755))?;

        let user_tool = user_bin.join("custom-node-tool");
        std::fs::write(&user_tool, "#!/bin/sh\necho OK\n")?;
        std::fs::set_permissions(&user_tool, std::fs::Permissions::from_mode(0o755))?;

        let shim_cli = shim_dir.join("aexus-reader");
        std::fs::write(&shim_cli, "#!/bin/sh\necho SHIM_BIN\n")?;
        std::fs::set_permissions(&shim_cli, std::fs::Permissions::from_mode(0o755))?;

        // Simulate ~/.zshenv prepending ~/.local/bin ahead of PATH.
        std::fs::write(
            fake_home.join(".zshenv"),
            format!("export PATH=\"{}:$PATH\"\n", user_bin.display()),
        )?;

        let zdotdir = create_zsh_guard_dir(&shim_dir)?;
        let out = std::process::Command::new(zsh)
            .args([
                "-c",
                "printf '%s|%s' \"$(command -v aexus-reader)\" \"$(command -v custom-node-tool)\"",
            ])
            .env("HOME", &fake_home)
            .env("ZDOTDIR", zdotdir.path())
            .env_remove("AEXUS_ORIG_ZDOTDIR")
            .env("PATH", crate::ai_agent::engines::augmented_path(Some(&shim_dir)))
            .output()?;
        assert!(out.status.success(), "zsh failed: {:?}", out);
        let stdout = String::from_utf8_lossy(&out.stdout);
        let (resolved_cli, resolved_tool) = stdout.split_once('|').expect("two paths");
        assert_eq!(
            std::path::Path::new(resolved_cli),
            shim_cli.as_path(),
            "broker shim must win over ~/.zshenv PATH preemption"
        );
        assert_eq!(
            std::path::Path::new(resolved_tool),
            user_tool.as_path(),
            "user PATH entries from ~/.zshenv must still be preserved"
        );
        Ok(())
    }

    #[test]
    fn non_zero_exit_prefers_stream_error_while_parse_error_overrides() {
        let acc = RunAccumulator::default();
        acc.set_error("Invalid API key".into());

        // Non-zero exit without parse_error preserves stream_error
        let err_for_nonzero = if acc.stream_error().is_some() {
            None
        } else {
            Some("AI CLI 执行失败 (exit code 1)".to_owned())
        };
        let (msg, _) =
            acc.finalize_into_message(sample_assistant_template(), "error", err_for_nonzero);
        assert_eq!(msg.status, "error");
        assert_eq!(msg.error.as_deref(), Some("Invalid API key"));

        // Host parse_error still overrides stream_error
        let (msg_parse, _) = acc.finalize_into_message(
            sample_assistant_template(),
            "error",
            Some("AI 输出流解析超时".into()),
        );
        assert_eq!(msg_parse.error.as_deref(), Some("AI 输出流解析超时"));
    }

    #[tokio::test]
    async fn cancel_all_for_restore_marks_discard_and_awaits_task_exit() {
        let manager = AiAgentManager::default();
        let (cancel_rx, discard_db, done_tx) = manager
            .insert_stub_run_for_test("sess-restore", "run-restore")
            .unwrap();
        let exited = Arc::new(AtomicBool::new(false));
        let exited_task = Arc::clone(&exited);
        let discard_task = Arc::clone(&discard_db);
        tokio::spawn(async move {
            let _done = DoneSignal(done_tx);
            let _ = cancel_rx.await;
            assert!(discard_task.load(Ordering::Acquire));
            exited_task.store(true, Ordering::Release);
        });

        assert!(manager.cancel_all_for_restore().await);
        assert!(!manager.is_running("sess-restore"));
        assert!(discard_db.load(Ordering::Acquire));
        assert!(exited.load(Ordering::Acquire));
    }

    #[tokio::test]
    async fn restore_block_rejects_new_runs_and_timeout_preserves_stuck_run_until_exit() {
        let manager = AiAgentManager::default();
        let (_cancel_rx, discard_db, done_tx) = manager
            .insert_stub_run_for_test("sess-stuck", "run-stuck")
            .unwrap();

        manager.begin_restore_block();
        assert!(
            manager
                .insert_stub_run_for_test("sess-new", "run-new")
                .is_err(),
            "new AI runs must be blocked during restore"
        );
        assert!(
            !manager
                .cancel_all_for_restore_with_timeout(std::time::Duration::from_millis(40))
                .await,
            "hung AI run must report false on timeout"
        );
        assert!(discard_db.load(Ordering::Acquire));
        assert!(
            manager.is_running("sess-stuck"),
            "hung run must remain tracked so retries still wait for it"
        );

        let _ = done_tx.send(true);
        assert!(
            manager
                .cancel_all_for_restore_with_timeout(std::time::Duration::from_millis(100))
                .await,
            "retry after hung run completes must succeed"
        );
        assert!(!manager.is_running("sess-stuck"));

        manager.end_restore_block();
        assert!(manager
            .insert_stub_run_for_test("sess-after", "run-after")
            .is_ok());
    }

    #[tokio::test]
    async fn restore_drains_previously_cancelled_and_superseded_runs_until_exit() {
        let manager = AiAgentManager::default();

        // Case 1: Cancelled run already removed from `runs` must remain tracked in `draining_runs`.
        let (_cancel_rx_c, discard_db_c, done_tx_c) = manager
            .insert_stub_run_for_test("sess-cancel", "run-cancel-1")
            .unwrap();
        assert!(manager.cancel_run("sess-cancel", Some("run-cancel-1")));
        assert!(!manager.is_running("sess-cancel"));

        // Case 2: Superseded run replaced by a newer run in the same session must also be drained.
        let (_cancel_rx_s1, discard_db_s1, done_tx_s1) = manager
            .insert_stub_run_for_test("sess-super", "run-super-1")
            .unwrap();
        let (_cancel_rx_s2, discard_db_s2, done_tx_s2) = manager
            .insert_stub_run_for_test("sess-super", "run-super-2")
            .unwrap();

        manager.begin_restore_block();
        assert!(
            !manager
                .cancel_all_for_restore_with_timeout(std::time::Duration::from_millis(40))
                .await,
            "restore must fail timeout while cancelled/superseded writers have not dropped DoneSignal"
        );
        assert!(
            discard_db_c.load(Ordering::Acquire),
            "previously cancelled writer must receive discard_db = true on restore"
        );
        assert!(
            discard_db_s1.load(Ordering::Acquire),
            "previously superseded writer must receive discard_db = true on restore"
        );
        assert!(discard_db_s2.load(Ordering::Acquire));

        // Finishing only the active run must still wait for the two draining writers.
        let _ = done_tx_s2.send(true);
        assert!(
            !manager
                .cancel_all_for_restore_with_timeout(std::time::Duration::from_millis(30))
                .await,
            "restore must still wait for draining cancelled/superseded runs"
        );

        // Once both draining writers exit, restore drain succeeds cleanly.
        let _ = done_tx_c.send(true);
        let _ = done_tx_s1.send(true);
        assert!(
            manager
                .cancel_all_for_restore_with_timeout(std::time::Duration::from_millis(100))
                .await,
            "restore must succeed once cancelled and superseded draining runs complete"
        );
        manager.end_restore_block();
    }
}
