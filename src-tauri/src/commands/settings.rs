use super::{db_work, map_err, CmdResult};
use crate::AppState;
use aexus_core::preferences::PreferenceCatalog;
use std::collections::HashMap;
use tauri::State;

#[tauri::command]
pub async fn get_setting(state: State<'_, AppState>, key: String) -> CmdResult<Option<String>> {
    db_work(state, move |db| {
        PreferenceCatalog::get(db, &key).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn set_setting<R: tauri::Runtime>(
    app: tauri::AppHandle<R>,
    state: State<'_, AppState>,
    key: String,
    value: String,
) -> CmdResult<String> {
    let validated = PreferenceCatalog::validate(&key, &value).map_err(map_err)?;
    let preference_key = key.trim();
    let changes_language = preference_key.eq_ignore_ascii_case("language")
        || PreferenceCatalog::storage_key("language")
            .is_some_and(|alias| preference_key.eq_ignore_ascii_case(alias));
    if changes_language {
        crate::install_native_menu(&app, &validated).map_err(map_err)?;
    }
    db_work(state, move |db| PreferenceCatalog::set(db, &key, &validated).map_err(map_err)).await
}

#[tauri::command]
pub async fn list_settings(state: State<'_, AppState>) -> CmdResult<HashMap<String, String>> {
    db_work(state, move |db| {
        PreferenceCatalog::values(db).map_err(map_err)
    }).await
}
