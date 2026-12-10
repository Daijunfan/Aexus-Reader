use super::capture_pixels;
use crate::presentation::{trusted_main, HostWindowMode};
use aexus_core::presentation::PresentationHost;
use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::sync::Arc;
use tauri::{Manager, Runtime, State, WebviewWindow};

use aexus_core::process_memory::resident_bytes;

fn sample<R: Runtime>(
    window: &WebviewWindow<R>,
    host: &PresentationHost,
    commit: bool,
) -> Result<Value> {
    let (owner, size) = host.with_active_mind_snapshot(None, |id, s| Ok((id.to_owned(), s)))?;
    crate::headless::verify_hidden(window.app_handle())?;
    let (width, height) = if commit {
        let (png, dimensions) = capture_pixels(window, Some(size))?;
        drop(png);
        dimensions
    } else {
        let actual = window.inner_size()?;
        (actual.width, actual.height)
    };
    let resident =
        resident_bytes().context("cannot sample native desktop process resident memory")?;
    crate::headless::verify_hidden(window.app_handle())?;
    host.with_active_mind_snapshot(Some(&owner),|_,_|Ok(json!({
        "processID":std::process::id(),"residentBytes":resident,"windowLabel":window.label(),
        "rssMetric": if cfg!(target_os="windows"){"Desktop host process working set; excludes separate WebView2 renderer processes"}else{"Desktop host process resident memory; excludes separate WebKit renderer processes"},
        "pixelWidth":width,"pixelHeight":height,"committed":commit
    })))
}

#[tauri::command]
pub async fn sample_workbook_lifecycle<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
    host: State<'_, Arc<PresentationHost>>,
    commit_frame: bool,
) -> Result<Value, String> {
    if !trusted_main(&window) || !mode.headless || mode.mind_workbook_path.is_none() {
        return Err("lifecycle sampling needs the isolated standalone workbook".into());
    }
    let host = Arc::clone(host.inner());
    tauri::async_runtime::spawn_blocking(move || sample(&window, &host, commit_frame))
        .await
        .map_err(|e| e.to_string())?
        .map_err(|e| e.to_string())
}
