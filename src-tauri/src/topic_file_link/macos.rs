use super::{ensure_host, HostWindowMode};
use objc2::rc::autoreleasepool;
use objc2_app_kit::NSWorkspace;
use objc2_foundation::NSURL;
use std::path::PathBuf;
use tauri::{Runtime, WebviewWindow};

pub(super) async fn open<R: Runtime>(
    window: WebviewWindow<R>,
    mode: HostWindowMode,
    path: PathBuf,
) -> Result<(), String> {
    let owner = window.clone();
    let (sender, receiver) = tokio::sync::oneshot::channel();
    window.run_on_main_thread(move || {
        if sender.is_closed() {
            return;
        }
        let result = autoreleasepool(|_| {
            ensure_host(&owner, &mode)?;
            // Native objects stay on the main thread; path I/O has already completed.
            let url = NSURL::from_file_path(&path).ok_or_else(|| "本地文件路径无效".to_owned())?;
            if NSWorkspace::sharedWorkspace().openURL(&url) {
                Ok(())
            } else {
                Err("系统未能打开此文件链接".to_owned())
            }
        });
        let _ = sender.send(result);
    }).map_err(|error| format!("无法调度本地文件打开请求：{error}"))?;
    receiver.await.map_err(|_| "本地文件打开请求未完成调度".to_owned())?
}
