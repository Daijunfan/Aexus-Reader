pub(crate) mod ai;
pub(crate) mod archive;
pub(crate) mod backup;
pub(crate) mod clipboard_graph;
pub(crate) mod document_folds;
pub(crate) mod excerpts;
pub(crate) mod inspector_colors;
pub(crate) mod library;
pub(crate) mod mindmap;
pub(crate) mod native_clipboard;
pub(crate) mod notebooks;
pub(crate) mod omni_search;
pub(crate) mod reader;
pub(crate) mod reader_ocr;
pub(crate) mod review;
pub(crate) mod settings;
pub(crate) mod study;
pub(crate) mod study_history;
pub(crate) mod toc_edit;

use crate::AppState;
use aexus_core::AexusDatabase;
use tauri::State;

type CmdResult<T> = Result<T, String>;

pub(super) fn map_err(e: impl std::fmt::Display) -> String {
    e.to_string()
}

pub(super) fn json_arguments<T: serde::de::DeserializeOwned>(
    request: &tauri::ipc::Request<'_>, invalid_body: &'static str,
) -> CmdResult<T> {
    let tauri::ipc::InvokeBody::Json(payload) = request.body() else {
        return Err(invalid_body.into());
    };
    T::deserialize(payload).map_err(map_err)
}

pub(super) async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> CmdResult<T> + Send + 'static,
) -> CmdResult<T> {
    tauri::async_runtime::spawn_blocking(work).await.map_err(map_err)?
}

pub(super) async fn db_work<T: Send + 'static>(
    state: State<'_, AppState>,
    work: impl FnOnce(&AexusDatabase) -> CmdResult<T> + Send + 'static,
) -> CmdResult<T> {
    let db = state.db.clone();
    blocking(move || work(&db)).await
}
