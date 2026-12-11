use std::path::PathBuf;
use std::time::Duration;
use aexus_core::AexusDatabase;
use aexus_reader_desktop_lib::desktop_builder;
use anyhow::{ensure, Context, Result};
use tauri::Manager;

// Runs the real WebView, production IPC, and desktop CLI transport without an on-screen window.
fn main() -> Result<()> {
    let root = PathBuf::from(std::env::args_os().nth(1).context("pass an isolated fixture directory")?).canonicalize()?;
    let db_path = root.join("reader.sqlite");
    ensure!(db_path.is_file(), "fixture database missing");
    let mut context = tauri::generate_context!();
    let config = context.config_mut();
    config.identifier = "com.aexus.reader.parity".into();
    if let Ok(port) = std::env::var("AEXUS_PARITY_WEB_PORT") {
        let port: u16 = port.parse().context("invalid local fixture port")?;
        config.build.dev_url = Some(format!("http://127.0.0.1:{port}").parse()?);
    }
    let window = config.app.windows.iter_mut().find(|w| w.label == "main").context("missing main window")?;
    window.visible = false;
    window.focus = false;
    window.skip_taskbar = true;
    window.background_throttling = Some(tauri::utils::config::BackgroundThrottlingPolicy::Disabled);
    window.x = Some(-24000.);
    window.y = Some(-24000.);
    window.data_directory = Some(root.join("webview"));
    #[cfg(target_os = "macos")]
    {
        use objc2::MainThreadMarker;
        use objc2_app_kit::{NSApplication, NSApplicationActivationPolicy};
        let thread = MainThreadMarker::new().context("main UI thread required")?;
        NSApplication::sharedApplication(thread).setActivationPolicy(NSApplicationActivationPolicy::Prohibited);
    }
    #[cfg_attr(not(target_os = "macos"), allow(unused_mut))]
    let mut app = desktop_builder(AexusDatabase::open(db_path)?).build(context)?;
    #[cfg(target_os = "macos")]
    app.set_activation_policy(tauri::ActivationPolicy::Prohibited);
    let handle = app.handle().clone();
    std::thread::spawn(move || {
        // End the isolated test process when the parent completes, or after its bounded lifetime.
        for _ in 0..240 {
            if root.join("stop").is_file() { break; }
            std::thread::sleep(Duration::from_secs(1));
        }
        handle.exit(0);
    });
    app.run(|handle, event| {
        if matches!(event, tauri::RunEvent::Ready) {
            if let Some(main) = handle.get_webview_window("main") {
                if main.is_visible().unwrap_or(true) { handle.exit(2); }
            }
        }
    });
    Ok(())
}
