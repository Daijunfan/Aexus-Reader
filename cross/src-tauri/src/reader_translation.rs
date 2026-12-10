use crate::presentation::{trusted_main, HostWindowMode};
use serde::Deserialize;
use tauri::{Runtime, State, WebviewWindow};

#[cfg(target_os = "macos")]
#[path = "reader_translation/macos.rs"]
mod platform;

// Keep the synchronous native String copy and initial panel layout bounded.
// The bridge enforces the same limit and never truncates selected text.
const MAX_TRANSLATION_TEXT_BYTES: usize = 64 * 1024;

/// getBoundingClientRect coordinates relative to the WebView's content viewport.
/// The current host keeps WKWebView pageZoom at 1.0; reader CSS scale is already applied.
/// Changing native pageZoom requires updating this coordinate contract as well.
/// These are CSS logical units, not screen coordinates or backing pixels.
#[derive(Clone, Copy, Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TranslationAnchor {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

impl TranslationAnchor {
    fn validate(self) -> Result<(), String> {
        if ![self.x, self.y, self.width, self.height, self.x + self.width, self.y + self.height]
            .into_iter()
            .all(f64::is_finite)
            || self.width <= 0.0
            || self.height <= 0.0
        {
            return Err("翻译锚点必须是有效的非空视口矩形".into());
        }
        Ok(())
    }
}

fn ensure_trusted<R: Runtime>(window: &WebviewWindow<R>) -> Result<(), String> {
    if !trusted_main(window) {
        return Err("仅可信主工作区可控制系统翻译面板".into());
    }
    Ok(())
}

fn silent_or_replay(mode: &HostWindowMode) -> bool {
    mode.hidden || mode.headless || mode.mind_workbook_path.is_some()
}

fn request_identity(value: &str) -> Result<String, String> {
    let id = uuid::Uuid::parse_str(value).map_err(|_| "翻译请求编号必须是新的 UUID".to_owned())?;
    if id.is_nil() {
        return Err("翻译请求编号不可为空 UUID".into());
    }
    Ok(id.hyphenated().to_string())
}

#[tauri::command]
pub async fn reader_translation_available<R: Runtime>(
    window: WebviewWindow<R>,
) -> Result<bool, String> {
    ensure_trusted(&window)?;
    // Report platform capability without presenting UI, including isolated captures.
    // The presentation command separately enforces the visible desktop requirement.
    platform::available().await
}

#[tauri::command]
pub async fn present_reader_translation<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
    request_id: String,
    text: String,
    anchor: TranslationAnchor,
) -> Result<(), String> {
    ensure_trusted(&window)?;
    if silent_or_replay(&mode) {
        return Err("静默或回放会话不可打开系统翻译面板".into());
    }
    if !window.is_visible().map_err(crate::commands::map_err)? {
        return Err("系统翻译需要可见的主工作区".into());
    }
    let request_id = request_identity(&request_id)?;
    if text.trim().is_empty() {
        return Err("没有可翻译的选中文字".into());
    }
    if text.len() > MAX_TRANSLATION_TEXT_BYTES {
        return Err(format!(
            "选中文字超过翻译请求的 {} KiB 输入上限，请缩小选区",
            MAX_TRANSLATION_TEXT_BYTES / 1024
        ));
    }
    anchor.validate()?;
    platform::present(window, request_id, text, anchor).await
}

#[tauri::command]
pub async fn dismiss_reader_translation<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
    request_id: String,
) -> Result<(), String> {
    ensure_trusted(&window)?;
    if silent_or_replay(&mode) {
        return Ok(());
    }
    let request_id = request_identity(&request_id)?;
    // A cleanup remains valid after the main window becomes hidden.
    platform::dismiss(window, request_id).await
}

#[cfg(not(target_os = "macos"))]
mod platform {
    use super::TranslationAnchor;
    use tauri::{Runtime, WebviewWindow};

    pub(super) async fn available() -> Result<bool, String> {
        Ok(false)
    }

    pub(super) async fn present<R: Runtime>(
        _window: WebviewWindow<R>,
        _request_id: String,
        _text: String,
        _anchor: TranslationAnchor,
    ) -> Result<(), String> {
        Err("当前平台未提供系统翻译面板".into())
    }

    pub(super) async fn dismiss<R: Runtime>(
        _window: WebviewWindow<R>,
        _request_id: String,
    ) -> Result<(), String> {
        Ok(())
    }
}
