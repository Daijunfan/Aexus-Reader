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
    window.on_window_event(move |event| {
        if matches!(event, WindowEvent::Destroyed) {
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
pub fn acknowledge_presentation<R: Runtime>(
    window: tauri::WebviewWindow<R>,
    host: State<'_, Arc<PresentationHost>>,
    request_id: String,
    applied: bool,
    error: Option<String>,
) -> bool {
    trusted_main(&window) && host.acknowledge(&request_id, applied, error)
}

#[tauri::command]
pub fn acknowledge_control<R: Runtime>(
    window: tauri::WebviewWindow<R>,
    host: State<'_, Arc<PresentationHost>>,
    request_id: String,
    applied: bool,
    result: Option<serde_json::Value>,
    error: Option<String>,
) -> bool {
    trusted_main(&window) && host.acknowledge_control(&request_id, applied, result, error)
}
