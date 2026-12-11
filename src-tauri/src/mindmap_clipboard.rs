//! System clipboard transport. Graph schemas and edit transactions belong to the canvas.
use crate::presentation::{trusted_main, HostWindowMode};
use anyhow::{ensure, Result};
use serde::Serialize;
use tauri::{Runtime, State, WebviewWindow};

mod image;
mod worker;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "windows")]
mod windows;

const SELECTION_TYPE: &str = "com.aexus.mindmap.selection";
const TOPICS_TYPE: &str = "com.aexus.mindmap.topics";
const TOPIC_TYPE: &str = "com.aexus.mindmap.topic";
const MAX_REPRESENTATION_BYTES: usize = 32 * 1024 * 1024;
const MAX_TEXT_BYTES: usize = 4 * 1024 * 1024;
const MAX_SNAPSHOT_BYTES: usize = 64 * 1024 * 1024;
const SNAPSHOT_ATTEMPTS: usize = 2;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct MindmapClipboardSnapshot {
    selection_json: Option<String>,
    legacy_topics_json: Option<String>,
    legacy_topic_json: Option<String>,
    plain_text: Option<String>,
    image: Option<ClipboardImage>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ClipboardImage {
    png_base64: String,
    width: u32,
    height: u32,
}

struct ClipboardWrite {
    selection_json: String,
    plain_text: String,
    legacy_topics_json: Option<String>,
    legacy_topic_json: Option<String>,
}

impl ClipboardWrite {
    fn rich(&self) -> impl Iterator<Item = (&'static str, &str)> {
        [
            Some((SELECTION_TYPE, self.selection_json.as_str())),
            self.legacy_topics_json.as_deref().map(|value| (TOPICS_TYPE, value)),
            self.legacy_topic_json.as_deref().map(|value| (TOPIC_TYPE, value)),
        ].into_iter().flatten()
    }

    fn validate(&self) -> Result<()> {
        let mut budget = Budget::default();
        for (_, value) in self.rich() {
            budget.claim(value.len(), MAX_REPRESENTATION_BYTES, "富内容")?;
            ensure!(
                !value.is_empty() && !value.contains('\0'),
                "剪贴板富内容为空或含有无法传输的空字符"
            );
        }
        budget.claim(self.plain_text.len(), MAX_TEXT_BYTES, "文本")?;
        ensure!(!self.plain_text.contains('\0'), "剪贴板文本含有无法传输的空字符");
        Ok(())
    }
}

#[derive(Clone)]
#[cfg_attr(not(target_os = "macos"), derive(Copy))]
struct Owner {
    #[cfg(target_os = "windows")]
    hwnd: usize,
    #[cfg(target_os = "macos")]
    validate: std::sync::Arc<dyn Fn() -> Result<()> + Send + Sync>,
}

#[cfg(target_os = "macos")]
impl Owner {
    fn verify(&self) -> Result<()> {
        (self.validate)().map_err(|error| {
            error.context("剪贴板请求所属窗口已关闭、隐藏或不再可信")
        })
    }
}

#[derive(Clone, Copy)]
enum ImageKind {
    Png,
    Tiff,
    #[cfg(target_os = "windows")]
    Dib,
}

struct RawImage {
    kind: ImageKind,
    bytes: Vec<u8>,
}

#[derive(Default)]
struct RawSnapshot {
    selection_json: Option<String>,
    legacy_topics_json: Option<String>,
    legacy_topic_json: Option<String>,
    plain_text: Option<String>,
    images: Vec<RawImage>,
    image_error: Option<anyhow::Error>,
    unavailable: bool,
}

impl RawSnapshot {
    fn has_text(&self) -> bool {
        self.selection_json.is_some()
            || self.legacy_topics_json.is_some()
            || self.legacy_topic_json.is_some()
            || self.plain_text.is_some()
    }
}

#[derive(Default)]
struct Budget(usize);

impl Budget {
    fn claim(&mut self, bytes: usize, maximum: usize, label: &str) -> Result<()> {
        ensure!(bytes <= maximum, "剪贴板{label}超出大小限制");
        let next = self.0.checked_add(bytes).ok_or_else(|| anyhow::anyhow!("剪贴板大小溢出"))?;
        ensure!(next <= MAX_SNAPSHOT_BYTES, "剪贴板内容合计超出 64 MiB 限制");
        self.0 = next;
        Ok(())
    }
}

fn keep_first_error(first: &mut Option<anyhow::Error>, error: anyhow::Error) {
    if first.is_none() {
        *first = Some(error);
    }
}

fn opaque_utf8(bytes: Vec<u8>, unavailable: &mut bool) -> Option<String> {
    match String::from_utf8(bytes) {
        Ok(text) => Some(text),
        Err(_) => {
            *unavailable = true;
            None
        }
    }
}

fn verify_window<R: Runtime>(window: &WebviewWindow<R>) -> Result<()> {
    ensure!(trusted_main(window), "需要可信的本地工作区");
    ensure!(
        window.is_visible().map_err(|e| anyhow::anyhow!("无法确认窗口状态：{e}"))?,
        "不可见窗口不能访问系统剪贴板"
    );
    Ok(())
}

fn authorize<R: Runtime>(window: &WebviewWindow<R>, mode: &HostWindowMode) -> Result<Owner> {
    ensure!(
        !mode.hidden && !mode.headless && mode.mind_workbook_path.is_none(),
        "隐藏窗口或回放模式不能访问系统剪贴板"
    );
    verify_window(window)?;
    #[cfg(target_os = "windows")]
    {
        let hwnd = window.hwnd().map_err(|e| anyhow::anyhow!("无法获取剪贴板所属窗口：{e}"))?.0 as usize;
        ensure!(hwnd != 0, "剪贴板所属窗口已关闭");
        Ok(Owner { hwnd })
    }
    #[cfg(target_os = "macos")]
    {
        // This clone retains the original runtime dispatcher IDs. Looking up "main"
        // later could incorrectly authorize a replacement window with the same label.
        // Runtime-owned handles are Send + Sync; no AppKit view crosses this boundary.
        let original_window = window.clone();
        Ok(Owner {
            validate: std::sync::Arc::new(move || verify_window(&original_window)),
        })
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        Ok(Owner {})
    }
}

fn message(error: anyhow::Error) -> String {
    format!("{error:#}")
}

#[tauri::command]
pub(crate) async fn write_mindmap_clipboard<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
    selection_json: String,
    plain_text: String,
    legacy_topics_json: Option<String>,
    legacy_topic_json: Option<String>,
) -> Result<(), String> {
    let owner = authorize(&window, &mode).map_err(message)?;
    let content = ClipboardWrite {
        selection_json, plain_text, legacy_topics_json, legacy_topic_json,
    };
    content.validate().map_err(message)?;
    match worker::request(worker::Action::Write(owner, content)).await.map_err(message)? {
        worker::Reply::Written => Ok(()),
        worker::Reply::Read(_) => Err("剪贴板写入返回了错误的结果类型".into()),
    }
}

#[tauri::command]
pub(crate) async fn read_mindmap_clipboard<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
) -> Result<MindmapClipboardSnapshot, String> {
    let owner = authorize(&window, &mode).map_err(message)?;
    let reply = worker::request(worker::Action::Read(owner)).await.map_err(message)?;
    match reply {
        worker::Reply::Read(snapshot) => Ok(snapshot),
        worker::Reply::Written => Err("剪贴板读取返回了错误的结果类型".into()),
    }
}

fn perform(action: worker::Action, token: &worker::Token) -> Result<worker::NativeReply> {
    #[cfg(target_os = "macos")]
    use macos as platform;
    #[cfg(target_os = "windows")]
    use windows as platform;
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    {
        match action {
            worker::Action::Read(owner) => platform::read(owner, token).map(worker::NativeReply::Read),
            worker::Action::Write(owner, content) => {
                platform::write(owner, &content, token)?;
                Ok(worker::NativeReply::Written)
            }
        }
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        let _ = (action, token);
        anyhow::bail!("当前平台尚未提供系统富剪贴板");
    }
}
