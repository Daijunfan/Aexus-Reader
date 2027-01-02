use super::{ensure_host, HostWindowMode};
use crate::windows_sta::StaApartment;
use std::{os::windows::ffi::OsStrExt, path::Path};
use tauri::{Runtime, WebviewWindow};
use windows::{
    core::PCWSTR,
    Win32::UI::{
        Shell::{ShellExecuteExW, SEE_MASK_FLAG_NO_UI, SEE_MASK_NOASYNC, SHELLEXECUTEINFOW},
        WindowsAndMessaging::{IsWindow, IsWindowVisible, SW_SHOWNORMAL},
    },
};

fn open_on_thread<R: Runtime>(
    window: &WebviewWindow<R>,
    mode: &HostWindowMode,
    path: &Path,
) -> Result<(), String> {
    let _apartment = StaApartment::new()
        .map_err(|error| format!("无法初始化本地文件打开服务：{error}"))?;
    let clean = aexus_core::portable_path::strip_windows_verbatim(path);
    let wide: Vec<u16> = clean.as_os_str().encode_wide().chain(Some(0)).collect();
    ensure_host(window, mode)?;
    let hwnd = window.hwnd().map_err(|error| format!("链接所属窗口已不可用：{error}"))?;
    // Recheck the native owner immediately before launch, after all queued preparation.
    if !unsafe { IsWindow(Some(hwnd)).as_bool() && IsWindowVisible(hwnd).as_bool() } {
        return Err("链接所属窗口已隐藏或关闭".into());
    }
    let mut request = SHELLEXECUTEINFOW {
        cbSize: std::mem::size_of::<SHELLEXECUTEINFOW>() as u32,
        fMask: SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI,
        hwnd,
        lpFile: PCWSTR(wide.as_ptr()),
        nShow: SW_SHOWNORMAL.0,
        // NULL verb selects the system default; no command parameters are supplied.
        ..Default::default()
    };
    // SAFETY: the whole NUL-terminated path and STA outlive this synchronous handoff.
    // NOCLOSEPROCESS is absent, so Windows retains process-handle ownership.
    unsafe { ShellExecuteExW(&mut request) }
        .map_err(|error| format!("系统无法打开此文件链接：{error}"))
}

pub(super) async fn open<R: Runtime>(
    window: WebviewWindow<R>,
    mode: HostWindowMode,
    path: std::path::PathBuf,
) -> Result<(), String> {
    let (sender, receiver) = tokio::sync::oneshot::channel();
    let _worker = std::thread::Builder::new()
        .name("aexus-open-topic-file".into())
        .spawn(move || {
            if !sender.is_closed() {
                let result = open_on_thread(&window, &mode, &path);
                let _ = sender.send(result);
            }
        })
        .map_err(|error| format!("无法启动本地文件打开任务：{error}"))?;
    receiver.await.map_err(|_| "本地文件打开任务意外中止".to_owned())?
}
