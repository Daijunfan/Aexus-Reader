use crate::AppState;
use aexus_core::presentation::{DesktopRequest, PresentationHost};
use anyhow::{Context, Result};
use std::sync::Arc;
use tauri::{Emitter, EventTarget, Manager, Runtime, State, WindowEvent};

pub(crate) fn trusted_main<R: Runtime>(window: &tauri::WebviewWindow<R>) -> bool {
    if window.label() != "main" {
        return false;
    }
    let Ok(url) = window.url() else {
        return false;
    };
    if matches!(
        (url.scheme(), url.host_str(), url.port()),
        ("tauri", Some("localhost"), None) | ("http" | "https", Some("tauri.localhost"), None)
    ) {
        return true;
    }
    cfg!(debug_assertions)
        && window
            .app_handle()
            .config()
            .build
            .dev_url
            .as_ref()
            .is_some_and(|dev| {
                matches!(dev.host_str(), Some("localhost" | "127.0.0.1" | "[::1]"))
                    && dev.origin() == url.origin()
            })
}

#[derive(Default)]
pub(crate) struct ControlListener(std::sync::Mutex<Option<String>>);

impl ControlListener {
    fn set(&self, id: String, ready: bool) -> bool {
        if id.is_empty() || id.len() > 256 || id.chars().any(char::is_control) { return false; }
        let Ok(mut current) = self.0.lock() else { return false };
        if ready {
            *current = Some(id);
        } else if current.as_deref() == Some(id.as_str()) {
            *current = None;
        } else {
            return false;
        }
        true
    }

    fn ready(&self) -> bool {
        self.0.lock().is_ok_and(|current| current.is_some())
    }

    fn reset(&self) {
        if let Ok(mut current) = self.0.lock() { *current = None; }
    }
}

pub(crate) fn page_load<R: Runtime>(
    webview: &tauri::Webview<R>, payload: &tauri::webview::PageLoadPayload<'_>,
) {
    if webview.label() == "main" && payload.event() == tauri::webview::PageLoadEvent::Started {
        if let Some(listener) = webview.try_state::<ControlListener>() { listener.reset(); }
    }
}

#[tauri::command]
pub(crate) fn set_control_listener_ready<R: Runtime>(
    window: tauri::WebviewWindow<R>, listener: State<'_, ControlListener>, listener_id: String, ready: bool,
) -> bool {
    // The ID only matches cleanup to a subscription; window trust remains the authority.
    trusted_main(&window) && listener.set(listener_id, ready)
}

pub(crate) fn install<R: Runtime>(app: &tauri::App<R>, endpoint: Option<&str>) -> Result<()> {
    let window = app
        .get_webview_window("main")
        .context("main desktop window is unavailable")?;
    let app_handle = app.handle().clone();
    let prepared = std::sync::Mutex::new(None::<aexus_core::presentation::SnapshotSize>);
    let host = Arc::new(PresentationHost::start_with_named_native_controls(
        Arc::clone(&app.state::<AppState>().db),
        endpoint,
        move |request| {
            let current = app_handle
                .get_webview_window("main")
                .context("no_live_host: main window is closed")?;
            anyhow::ensure!(
                trusted_main(&current),
                "no_live_host: trusted main window is unavailable"
            );
            if matches!(request, DesktopRequest::Control(r) if r.command != "app.screenshot") {
                anyhow::ensure!(app_handle.try_state::<ControlListener>().is_some_and(|s| s.ready()),
                    "no_live_host: control listener is not ready; retry");
            }
            let target = EventTarget::webview_window("main");
            match request {
                DesktopRequest::Presentation(r) => {
                    current.emit_to(target, "aexus://presentation", r)?
                }
                DesktopRequest::Control(r) if matches!(r.command.as_str(),"app.snapshot-prepare"|"mind.snapshot-scene") => {
                    let mode=app_handle.try_state::<HostWindowMode>().context("missing desktop mode")?;
                    anyhow::ensure!(mode.headless,"snapshot preparation requires a headless host");
                    anyhow::ensure!(r.command!="mind.snapshot-scene" || mode.mind_workbook_path.is_some(),
                        "mind.snapshot-scene requires a standalone workbook host");
                    let size=aexus_core::presentation::SnapshotSize::from_args(&r.args)?;
                    crate::research::prepare_snapshot(&current,size)?;
                    *prepared.lock().map_err(|_|anyhow::anyhow!("snapshot state unavailable"))?=Some(size);
                    let timeout=aexus_core::presentation::control_timeout(&r.command,&r.args);
                    current.emit_to(target,"aexus://control",serde_json::json!({"id":r.id,"command":r.command,"args":r.args,
                        "timeoutMs":timeout.as_millis().saturating_sub(1000) as u64}))?;
                }
                DesktopRequest::Control(r) if matches!(r.command.as_str(), "app.drag" | "app.wheel" | "app.key") => {
                    anyhow::ensure!(app_handle.try_state::<HostWindowMode>().is_some_and(|mode| mode.headless),
                        "native input requires a headless host");
                    #[cfg(target_os = "macos")]
                    {
                        crate::headless::verify_hidden(&app_handle)?;
                        crate::research::headless_input(&current, r)?;
                        crate::headless::verify_hidden(&app_handle)?;
                        return Ok(Some(serde_json::json!({"ok": true, "command": r.command})));
                    }
                    #[cfg(not(target_os = "macos"))]
                    anyhow::bail!("native headless input requires macOS");
                }
                DesktopRequest::Control(r) if r.command == "app.screenshot" => {
                    let path = r.args["outputPath"]
                        .as_str()
                        .context("screenshot requires outputPath")?;
                    let path = std::path::Path::new(path);
                    anyhow::ensure!(
                        path.is_absolute()
                            && path
                                .extension()
                                .is_some_and(|ext| ext.eq_ignore_ascii_case("png")),
                        "screenshot requires an absolute .png output path"
                    );
                    let size=*prepared.lock().map_err(|_|anyhow::anyhow!("snapshot state unavailable"))?;
                    let content_only = match r.args.get("captureScope") {
                        Some(value) if value == "content" => true,
                        Some(value) if value == "window" => false,
                        Some(_) => anyhow::bail!("captureScope must be content or window"),
                        None => app_handle.try_state::<HostWindowMode>().is_some_and(|mode| mode.mind_workbook_path.is_some())
                            || app_handle.try_state::<crate::menu_context::MenuContext>().is_some_and(|menu| menu.is_workbook()),
                    };
                    return crate::research::capture_main(&current, path, size, content_only).map(Some);
                }
                DesktopRequest::Control(r) if matches!(r.command.as_str(),"mind.bench-render"|"mind.bench-layout") => {
                    anyhow::ensure!(app_handle.try_state::<HostWindowMode>().is_some_and(|s|s.headless),
                        "benchmarks require an isolated headless host");
                    current.emit_to(target,"aexus://control",r)?;
                }
                DesktopRequest::Control(r) => current.emit_to(target, "aexus://control", r)?,
            }
            Ok(None)
        },
    )?);
    let closing = Arc::clone(&host);
    let closing_app = app.handle().clone();
    window.on_window_event(move |event| {
        if matches!(event, WindowEvent::Destroyed) {
            if let Some(listener) = closing_app.try_state::<ControlListener>() { listener.reset(); }
            // Joining the IPC worker must not block the Tauri event loop.
            let host = Arc::clone(&closing);
            let _ = std::thread::Builder::new()
                .name("aexus-presentation-close".into())
                .spawn(move || host.stop());
        }
    });
    app.manage(host);
    Ok(())
}

#[derive(Clone, Default, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct HostWindowMode {
    pub(crate) headless: bool,
    pub(crate) hidden: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) mind_workbook_path: Option<String>,
}

#[tauri::command]
pub(crate) fn get_host_window_mode<R: Runtime>(
    window: tauri::WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
) -> Result<HostWindowMode, String> {
    if !trusted_main(&window) {
        return Err("only the trusted main window may inspect its host mode".to_owned());
    }
    Ok(mode.inner().clone())
}

#[tauri::command]
pub async fn acknowledge_presentation<R: Runtime>(
    window: tauri::WebviewWindow<R>,
    host: State<'_, Arc<PresentationHost>>,
    request_id: String,
    applied: bool,
    error: Option<String>,
) -> Result<bool, String> {
    if !trusted_main(&window) {
        return Ok(false);
    }
    let host = Arc::clone(host.inner());
    crate::commands::blocking(move || Ok(host.acknowledge(&request_id, applied, error))).await
}

#[tauri::command]
pub async fn acknowledge_control<R: Runtime>(
    window: tauri::WebviewWindow<R>,
    host: State<'_, Arc<PresentationHost>>,
    request_id: String,
    applied: bool,
    result: Option<serde_json::Value>,
    error: Option<String>,
) -> Result<bool, String> {
    if !trusted_main(&window) {
        return Ok(false);
    }
    let host = Arc::clone(host.inner());
    crate::commands::blocking(move || {
        Ok(host.acknowledge_control(&request_id, applied, result, error))
    })
    .await
}


#[cfg(test)]
mod tests {
    use super::ControlListener;

    #[test]
    fn old_listener_cleanup_preserves_the_new_subscription() {
        let listener = ControlListener::default();
        assert!(!listener.ready());
        assert!(listener.set("old-page".into(), true));
        assert!(listener.set("new-page".into(), true));
        assert!(!listener.set("old-page".into(), false));
        assert!(listener.ready());
        listener.reset();
        assert!(!listener.ready());
        assert!(listener.set("reloaded-page".into(), true));
        assert!(!listener.set("new-page".into(), false));
        assert!(listener.ready());
        assert!(listener.set("reloaded-page".into(), false));
        assert!(!listener.ready());
    }
}
