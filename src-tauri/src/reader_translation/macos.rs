use super::TranslationAnchor;
use std::ffi::c_void;
use tauri::{Runtime, WebviewWindow};

// build.rs must link the Swift bridge object/archive defining these C symbols.
// UInt/Double/Int32 in Swift correspond to usize/f64/i32 on supported macOS targets.
unsafe extern "C" {
    fn aexus_reader_translation_available() -> i32;
    fn aexus_reader_translation_present(
        host_view: *mut c_void,
        request: *const u8,
        request_len: usize,
        text: *const u8,
        text_len: usize,
        x: f64,
        y: f64,
        width: f64,
        height: f64,
    ) -> i32;
    fn aexus_reader_translation_dismiss(
        host_view: *mut c_void,
        request: *const u8,
        request_len: usize,
    ) -> i32;
}

// Stable bridge status values; Swift owns no memory that Rust needs to release.
const ACCEPTED: i32 = 0;
const UNSUPPORTED: i32 = 1;
const INVALID_INPUT: i32 = 2;
const HOST_UNAVAILABLE: i32 = 3;
const WRONG_THREAD: i32 = 4;
const DUPLICATE_REQUEST: i32 = 5;

fn bridge_result(status: i32) -> Result<(), String> {
    match status {
        ACCEPTED => Ok(()),
        UNSUPPORTED => Err("系统翻译面板需要 macOS 14.4 或更高版本".into()),
        INVALID_INPUT => Err("翻译请求的文本、编号或锚点无效".into()),
        HOST_UNAVAILABLE => Err("系统翻译的可见阅读器宿主已不可用".into()),
        WRONG_THREAD => Err("系统翻译请求未在主线程执行".into()),
        DUPLICATE_REQUEST => Err("翻译请求编号已在使用，请为新选区创建新的 UUID".into()),
        value => Err(format!("系统翻译桥返回未知状态：{value}")),
    }
}

pub(super) async fn available() -> Result<bool, String> {
    // SAFETY: this entry only checks SDK/runtime availability and takes no pointers.
    match unsafe { aexus_reader_translation_available() } {
        0 => Ok(false),
        1 => Ok(true),
        value => Err(format!("系统翻译桥返回未知能力状态：{value}")),
    }
}

async fn with_host<R: Runtime>(
    window: WebviewWindow<R>,
    operation: impl FnOnce(*mut c_void) -> i32 + Send + 'static,
) -> Result<(), String> {
    let (sender, receiver) = tokio::sync::oneshot::channel();
    let current_window = window.clone();
    window
        .with_webview(move |native| {
            if sender.is_closed() {
                return;
            }
            let result = (|| {
                super::ensure_trusted(&current_window)?;
                // Tauri provides this live WKWebView only inside the main-thread callback.
                let host = native.inner();
                if host.is_null() {
                    return Err("系统翻译的阅读器宿主已不可用".into());
                }
                bridge_result(operation(host))
            })();
            let _ = sender.send(result);
        })
        .map_err(|error| format!("无法调度系统翻译请求：{error}"))?;
    receiver.await.map_err(|_| "系统翻译请求的宿主已关闭".to_owned())?
}

pub(super) async fn present<R: Runtime>(
    window: WebviewWindow<R>,
    request_id: String,
    text: String,
    anchor: TranslationAnchor,
) -> Result<(), String> {
    with_host(window, move |host| {
        // SAFETY: all borrowed buffers remain alive for this synchronous call. Swift
        // copies their UTF-8 contents before retaining any state; the host stays on UI.
        unsafe {
            aexus_reader_translation_present(
                host,
                request_id.as_ptr(),
                request_id.len(),
                text.as_ptr(),
                text.len(),
                anchor.x,
                anchor.y,
                anchor.width,
                anchor.height,
            )
        }
    })
    .await
}

pub(super) async fn dismiss<R: Runtime>(
    window: WebviewWindow<R>,
    request_id: String,
) -> Result<(), String> {
    with_host(window, move |host| {
        // SAFETY: host and request buffer are borrowed only for this UI-thread call.
        unsafe { aexus_reader_translation_dismiss(host, request_id.as_ptr(), request_id.len()) }
    })
    .await
}
