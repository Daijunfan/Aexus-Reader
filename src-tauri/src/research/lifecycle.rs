use super::capture_pixels;
use crate::presentation::{trusted_main, HostWindowMode};
use aexus_core::presentation::PresentationHost;
use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::sync::Arc;
use tauri::{Manager, Runtime, State, WebviewWindow};

#[cfg(target_os = "macos")]
fn resident_bytes() -> Option<u64> {
    use std::ffi::c_void;
    #[link(name = "proc")]
    unsafe extern "C" {
        fn proc_pidinfo(pid: i32, flavor: i32, arg: u64, buffer: *mut c_void, size: i32) -> i32;
    }
    // Darwin PROC_PIDTASKINFO starts with virtual size and resident size (both uint64_t).
    let mut data = [0u64; 64];
    let used = unsafe {
        proc_pidinfo(
            std::process::id() as i32,
            4,
            0,
            data.as_mut_ptr().cast(),
            std::mem::size_of_val(&data) as i32,
        )
    };
    (used >= 16 && data[1] > 0).then_some(data[1])
}

#[cfg(target_os = "windows")]
fn resident_bytes() -> Option<u64> {
    use std::ffi::c_void;
    #[repr(C)]
    #[derive(Default)]
    struct Counters {
        cb: u32,
        faults: u32,
        peak_working_set: usize,
        working_set: usize,
        pool_paged_peak: usize,
        pool_paged: usize,
        pool_nonpaged_peak: usize,
        pool_nonpaged: usize,
        pagefile: usize,
        peak_pagefile: usize,
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetCurrentProcess() -> *mut c_void;
    }
    #[link(name = "psapi")]
    unsafe extern "system" {
        fn GetProcessMemoryInfo(handle: *mut c_void, counters: *mut Counters, size: u32) -> i32;
    }
    let size = std::mem::size_of::<Counters>() as u32;
    let mut c = Counters {
        cb: size,
        ..Default::default()
    };
    let ok = unsafe { GetProcessMemoryInfo(GetCurrentProcess(), &mut c, size) };
    (ok != 0 && c.working_set > 0).then_some(c.working_set as u64)
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
fn resident_bytes() -> Option<u64> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    status
        .lines()
        .find_map(|l| l.strip_prefix("VmRSS:"))?
        .split_whitespace()
        .next()?
        .parse::<u64>()
        .ok()?
        .checked_mul(1024)
}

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
