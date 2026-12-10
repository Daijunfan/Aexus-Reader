use super::{ensure_workspace, HostWindowMode};
use objc2::rc::autoreleasepool;
use objc2_app_kit::NSWorkspace;
use objc2_foundation::{NSArray, NSURL};
use std::path::PathBuf;
use tauri::{Runtime, WebviewWindow};

pub(super) async fn reveal<R: Runtime>(
    window: WebviewWindow<R>,
    mode: HostWindowMode,
    path: PathBuf,
) -> Result<(), String> {
    let owner = window.clone();
    let (sender, receiver) = tokio::sync::oneshot::channel();
    window
        .run_on_main_thread(move || {
            if sender.is_closed() {
                return;
            }
            // Objective-C objects stay on this thread; path I/O already completed.
            let result = autoreleasepool(|_| {
                ensure_workspace(&owner, &mode)?;
                let url = NSURL::from_file_path(&path)
                    .ok_or_else(|| "文档源文件路径无效".to_owned())?;
                let urls = NSArray::<NSURL>::from_retained_slice(&[url]);
                NSWorkspace::sharedWorkspace().activateFileViewerSelectingURLs(&urls);
                // AppKit provides no completion/error callback for this request.
                Ok::<(), String>(())
            });
            let _ = sender.send(result);
        })
        .map_err(|error| format!("无法调度文件管理器请求：{error}"))?;
    receiver.await.map_err(|_| "文件管理器请求未完成调度".to_owned())?
}
