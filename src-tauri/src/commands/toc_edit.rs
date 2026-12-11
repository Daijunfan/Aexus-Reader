use super::{blocking, map_err, AppState, CmdResult};
use crate::presentation::trusted_main;
use aexus_core::models::{AexusDocument, TocItem};
use aexus_core::toc::{self, TocConflict, TocEditResult, TocSnapshot};
use aexus_core::AexusDatabase;
use serde::Serialize;
use std::collections::VecDeque;
use std::sync::{Arc, Mutex, Weak};
use std::time::{Duration, Instant};
use tauri::{Runtime, State, WebviewWindow};
use uuid::Uuid;

// Pending editor sessions are bounded across the application. Expiration uses a
// monotonic clock and starts when a completed snapshot is issued to its caller.
const MAX_PENDING_SNAPSHOTS: usize = 16;
const SNAPSHOT_TTL: Duration = Duration::from_secs(15 * 60);
const CONFLICT_PREFIX: &str = "[aexus.toc.conflict]";
const UNAVAILABLE_PREFIX: &str = "[aexus.toc.snapshot-unavailable]";

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TocEditSnapshot {
    pub snapshot_id: String,
    pub document: AexusDocument,
    pub items: Vec<TocItem>,
}

/// Managed once by the host. Core validation state never crosses the IPC boundary.
#[derive(Clone, Default)]
pub struct TocEditSessions {
    store: Arc<Mutex<SnapshotStore>>,
}

#[derive(Default)]
struct SnapshotStore {
    entries: VecDeque<PendingSnapshot>,
}

struct SnapshotOwner {
    database: Weak<AexusDatabase>,
    window_label: String,
}

impl SnapshotOwner {
    fn new(database: &Arc<AexusDatabase>, window_label: String) -> Self {
        Self { database: Arc::downgrade(database), window_label }
    }

    fn matches(&self, other: &Self) -> bool {
        self.window_label == other.window_label && Weak::ptr_eq(&self.database, &other.database)
    }
}

struct PendingSnapshot {
    id: Uuid,
    owner: SnapshotOwner,
    created_at: Instant,
    snapshot: TocSnapshot,
}

impl SnapshotStore {
    fn prune(&mut self, now: Instant) {
        self.entries.retain(|entry| {
            now.saturating_duration_since(entry.created_at) < SNAPSHOT_TTL
                && entry.owner.database.strong_count() != 0
        });
    }
}

impl TocEditSessions {
    // Called only from a blocking worker. UUID entropy is acquired before locking.
    fn insert(&self, owner: SnapshotOwner, snapshot: TocSnapshot) -> CmdResult<String> {
        loop {
            let id = Uuid::new_v4();
            let public_id = id.to_string();
            let mut store = self.store.lock().map_err(map_err)?;
            let now = Instant::now();
            store.prune(now);
            if store.entries.iter().any(|entry| entry.id == id) {
                // Even a UUID collision must not overwrite another editing session.
                continue;
            }
            while store.entries.len() >= MAX_PENDING_SNAPSHOTS {
                drop(store.entries.pop_front());
            }
            store.entries.push_back(PendingSnapshot { id, owner, created_at: now, snapshot });
            return Ok(public_id);
        }
    }

    fn take(&self, id: Uuid, owner: &SnapshotOwner) -> CmdResult<TocSnapshot> {
        let mut store = self.store.lock().map_err(map_err)?;
        store.prune(Instant::now());
        let index = store.entries.iter()
            .position(|entry| entry.id == id && entry.owner.matches(owner))
            .ok_or_else(snapshot_unavailable)?;
        store.entries.remove(index)
            .map(|entry| entry.snapshot)
            .ok_or_else(snapshot_unavailable)
    }

    fn release(&self, id: Uuid, owner: &SnapshotOwner) -> CmdResult<()> {
        let mut store = self.store.lock().map_err(map_err)?;
        store.prune(Instant::now());
        let Some((index, entry)) = store.entries.iter().enumerate().find(|(_, entry)| entry.id == id) else {
            return Ok(());
        };
        if !entry.owner.matches(owner) {
            return Err(snapshot_unavailable());
        }
        drop(store.entries.remove(index));
        Ok(())
    }
}

fn trusted_window_label<R: Runtime>(window: &WebviewWindow<R>) -> CmdResult<String> {
    if !trusted_main(window) {
        return Err("仅可信主窗口可编辑文档目录".into());
    }
    Ok(window.label().to_owned())
}

fn snapshot_unavailable() -> String {
    format!("{UNAVAILABLE_PREFIX} 目录编辑快照已失效，请重新载入后重试")
}

/// Classify while the anyhow error still retains the core error's concrete type.
pub(super) fn map_toc_error(error: anyhow::Error) -> String {
    if error.downcast_ref::<TocConflict>().is_some() {
        format!("{CONFLICT_PREFIX} {error}")
    } else {
        map_err(error)
    }
}

#[tauri::command]
pub async fn get_toc_edit_snapshot<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    sessions: State<'_, TocEditSessions>,
    document_id: String,
) -> CmdResult<TocEditSnapshot> {
    let label = trusted_window_label(&window)?;
    let database = Arc::clone(&state.db);
    let sessions = sessions.inner().clone();
    blocking(move || {
        let snapshot = toc::capture_toc_snapshot(&database, &document_id).map_err(map_toc_error)?;
        let document = snapshot.document().clone();
        let items = snapshot.items().to_vec();
        let owner = SnapshotOwner::new(&database, label);
        let snapshot_id = sessions.insert(owner, snapshot)?;
        Ok(TocEditSnapshot { snapshot_id, document, items })
    }).await
}

#[tauri::command]
pub async fn replace_toc_items<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    sessions: State<'_, TocEditSessions>,
    snapshot_id: String,
    items: Vec<TocItem>,
) -> CmdResult<TocEditResult> {
    let label = trusted_window_label(&window)?;
    let database = Arc::clone(&state.db);
    let sessions = sessions.inner().clone();
    blocking(move || {
        let id = Uuid::parse_str(&snapshot_id).map_err(|_| snapshot_unavailable())?;
        let owner = SnapshotOwner::new(&database, label);
        // take() validates ownership and removes the entry under one memory-only lock.
        // That lock is gone before core starts any source reads or database transaction.
        let snapshot = sessions.take(id, &owner)?;
        // All outcomes consume this token. Validation/conflict failures need a fresh capture.
        toc::replace_toc_items(&database, snapshot, items).map_err(map_toc_error)
    }).await
}

#[tauri::command]
pub async fn release_toc_snapshot<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    sessions: State<'_, TocEditSessions>,
    snapshot_id: String,
) -> CmdResult<()> {
    let label = trusted_window_label(&window)?;
    let database = Arc::clone(&state.db);
    let sessions = sessions.inner().clone();
    blocking(move || {
        // Cleanup of an unknown, expired or already-consumed token is idempotent.
        let Ok(id) = Uuid::parse_str(&snapshot_id) else { return Ok(()) };
        let owner = SnapshotOwner::new(&database, label);
        sessions.release(id, &owner)
    }).await
}
