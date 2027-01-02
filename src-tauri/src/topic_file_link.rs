use crate::presentation::{trusted_main, HostWindowMode};
use std::path::PathBuf;
use tauri::{Runtime, State, Url, WebviewWindow};

#[cfg(target_os = "macos")]
#[path = "topic_file_link/macos.rs"]
mod platform;
#[cfg(target_os = "windows")]
#[path = "topic_file_link/windows.rs"]
mod platform;

fn ensure_host<R: Runtime>(
    window: &WebviewWindow<R>,
    mode: &HostWindowMode,
) -> Result<(), String> {
    if mode.hidden || mode.headless || mode.mind_workbook_path.is_some() {
        return Err("静默或回放会话不可打开本地文件链接".into());
    }
    if !trusted_main(window) {
        return Err("仅可信主工作区可打开本地文件链接".into());
    }
    if !window.is_visible().map_err(|error| format!("无法检查链接所属窗口：{error}"))? {
        return Err("链接所属窗口已隐藏或关闭".into());
    }
    Ok(())
}

fn local_path(source: &str) -> Result<PathBuf, String> {
    if source.contains('\0') {
        return Err("本地文件链接包含无效空字符".into());
    }
    let url = Url::parse(source.trim()).map_err(|error| format!("本地文件链接无效：{error}"))?;
    if url.scheme() != "file" {
        return Err("此操作仅支持 file URL".into());
    }
    if url.query().is_some() || url.fragment().is_some() {
        return Err("本地文件链接不能包含查询参数或片段".into());
    }
    // The URL implementation owns percent decoding and platform drive/UNC semantics.
    let path = url.to_file_path().map_err(|_| "链接无法转换为当前平台的本地路径".to_owned())?;
    let path = aexus_core::portable_path::strip_windows_verbatim(&path);
    if !path.is_absolute() || path.as_os_str().as_encoded_bytes().contains(&0) {
        return Err("本地文件链接没有有效的绝对路径".into());
    }
    let metadata = std::fs::metadata(&path).map_err(|error| format!("无法访问链接目标：{error}"))?;
    if !metadata.is_file() && !metadata.is_dir() {
        return Err("链接目标不是普通文件或目录".into());
    }
    Ok(path)
}

/// Converts the dialog's raw path without interpreting percent escapes or POSIX backslashes.
#[tauri::command]
pub fn topic_file_url(path: String) -> Result<String, String> {
    if path.contains('\0') {
        return Err("本地文件路径包含无效空字符".into());
    }
    let path = aexus_core::portable_path::strip_windows_verbatim(&PathBuf::from(path));
    if !path.is_absolute() {
        return Err("本地文件路径必须为绝对路径".into());
    }
    Url::from_file_path(path)
        .map(|url| url.to_string())
        .map_err(|_| "本地文件路径无法转换为 file URL".to_owned())
}

#[tauri::command]
pub async fn open_topic_file_link<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
    url: String,
) -> Result<(), String> {
    ensure_host(&window, &mode)?;
    let path = crate::commands::blocking(move || local_path(&url)).await?;
    // Platform dispatch retains this exact window, then rechecks it before opening.
    platform::open(window, mode.inner().clone(), path).await
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
mod platform {
    use super::*;

    pub(super) async fn open<R: Runtime>(
        _window: WebviewWindow<R>,
        _mode: HostWindowMode,
        _path: PathBuf,
    ) -> Result<(), String> {
        Err("当前平台不支持打开本地文件链接".into())
    }
}
