use crate::presentation::{trusted_main, HostWindowMode};
use crate::AppState;
use std::path::PathBuf;
use tauri::{Runtime, State, WebviewWindow};

#[cfg(target_os = "macos")]
#[path = "document_source/macos.rs"]
mod platform;
#[cfg(target_os = "windows")]
#[path = "document_source/windows.rs"]
mod platform;

fn ensure_workspace<R: Runtime>(
    window: &WebviewWindow<R>,
    mode: &HostWindowMode,
) -> Result<(), String> {
    if !trusted_main(window) || mode.mind_workbook_path.is_some() {
        return Err("仅可信主工作区可显示文档源文件".into());
    }
    if mode.hidden || mode.headless {
        return Err("静默会话不可打开文件管理器".into());
    }
    if !window.is_visible().map_err(|error| format!("无法检查文档所属窗口：{error}"))? {
        return Err("文档所属窗口已隐藏或关闭".into());
    }
    Ok(())
}

#[tauri::command]
pub async fn reveal_library_database<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    mode: State<'_, HostWindowMode>,
) -> Result<(), String> {
    ensure_workspace(&window, &mode)?;
    platform::reveal(window, mode.inner().clone(), state.db.db_path.clone()).await
}

#[tauri::command]
pub async fn reveal_document_source<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    mode: State<'_, HostWindowMode>,
    document_id: String,
) -> Result<(), String> {
    ensure_workspace(&window, &mode)?;
    let path = crate::commands::db_work(state, move |db| {
        let document = db
            .get_document(&document_id)
            .map_err(crate::commands::map_err)?
            .ok_or_else(|| "文档已不存在".to_owned())?;
        let source_path = document.original_file_path.as_deref()
            .filter(|path| !path.trim().is_empty())
            .unwrap_or(&document.file_path);
        if source_path.trim().is_empty() {
            return Err("此文档没有可显示的本地源文件".into());
        }
        if source_path.contains('\0') {
            return Err("文档源文件路径无效".into());
        }
        let path = PathBuf::from(source_path);
        if !path.is_absolute() {
            return Err("文档没有有效的本地源文件绝对路径".into());
        }
        let metadata = std::fs::metadata(&path)
            .map_err(|error| format!("无法访问文档源文件：{error}"))?;
        if !metadata.is_file() {
            return Err("文档源文件不是普通文件".into());
        }
        Ok(path)
    })
    .await?;
    // Platform dispatch rechecks this originating window immediately before revealing.
    platform::reveal(window, mode.inner().clone(), path).await
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
mod platform {
    use super::*;

    pub(super) async fn reveal<R: Runtime>(
        _window: WebviewWindow<R>,
        _mode: HostWindowMode,
        _path: PathBuf,
    ) -> Result<(), String> {
        Err("当前平台不支持在文件管理器中显示文档源文件".into())
    }
}
