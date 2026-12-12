use super::{db_work, map_err, AppState, CmdResult};
use crate::presentation::{trusted_main, HostWindowMode};
use aexus_core::backup::{
    self, ActiveRestoreMode, ActiveRestorePreview, ActiveRestoreReport, BackupRun,
};
use std::path::PathBuf;
use tauri::{Runtime, State, WebviewWindow};

#[tauri::command]
pub async fn local_backup_schedule<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    run: bool,
) -> CmdResult<BackupRun> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    db_work(state, move |db| {
        if run {
            backup::run_due_backup(db, true)
        } else {
            backup::backup_schedule_status(db)
        }
        .map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn preview_active_restore<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    bundle_path: PathBuf,
    action: ActiveRestoreMode,
) -> CmdResult<ActiveRestorePreview> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    db_work(state, move |db| {
        backup::preview_active_restore(db, &bundle_path, action).map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn apply_active_restore<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
    state: State<'_, AppState>,
    bundle_path: PathBuf,
    preview: ActiveRestorePreview,
) -> CmdResult<ActiveRestoreReport> {
    if !trusted_main(&window)
        || mode.hidden
        || mode.mind_workbook_path.is_some()
        || !window.is_visible().map_err(map_err)?
    {
        return Err("请在当前文库窗口中确认恢复".into());
    }
    db_work(state, move |db| {
        backup::apply_active_restore(
            db,
            &bundle_path,
            preview.mode,
            Some(&preview.current_digest),
            Some(&preview.package_digest),
        )
        .map_err(map_err)
    })
    .await
}
