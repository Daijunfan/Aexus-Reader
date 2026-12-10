use super::{db_work, map_err, CmdResult};
use crate::AppState;
use aexus_core::db::{OmniSearchRequest, OmniSearchResult};
use tauri::State;

#[tauri::command]
pub async fn search_omni(
    state: State<'_, AppState>,
    request: OmniSearchRequest,
) -> CmdResult<OmniSearchResult> {
    db_work(state, move |db| db.search_omni(&request).map_err(map_err)).await
}
