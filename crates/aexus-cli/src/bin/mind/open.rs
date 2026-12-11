use anyhow::{ensure, Context, Result};
use std::path::Path;

pub(super) fn open(path: &Path, application: Option<&str>, reveal: bool) -> Result<()> {
    let file = path
        .canonicalize()
        .with_context(|| format!("cannot open {}", path.display()))?;
    ensure!(file.is_file(), "expected a workbook file");
    #[cfg(target_os = "macos")]
    {
        let mut command = std::process::Command::new("/usr/bin/open");
        if reveal {
            command.arg("-R");
        } else if let Some(app) = application {
            command.arg("-a").arg(app);
        } else {
            command.arg("-b").arg("com.aexus.reader");
        }
        ensure!(
            command.arg(&file).status()?.success(),
            "desktop rejected the open request"
        );
    }
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::ffi::OsStrExt;
        if reveal {
            let mut selected = std::ffi::OsString::from("/select,");
            selected.push(&file);
            std::process::Command::new("explorer.exe")
                .arg(selected)
                .spawn()?;
        } else if let Some(app) = application {
            std::process::Command::new(app).arg(&file).spawn()?;
        } else {
            #[link(name = "shell32")]
            extern "system" {
                fn ShellExecuteW(
                    hwnd: *mut std::ffi::c_void,
                    operation: *const u16,
                    file: *const u16,
                    parameters: *const u16,
                    directory: *const u16,
                    show: i32,
                ) -> isize;
            }
            let name: Vec<u16> = file.as_os_str().encode_wide().chain(Some(0)).collect();
            let verb: Vec<u16> = "open".encode_utf16().chain(Some(0)).collect();
            // Both strings are NUL terminated and live until the synchronous shell call returns.
            let result = unsafe {
                ShellExecuteW(
                    std::ptr::null_mut(),
                    verb.as_ptr(),
                    name.as_ptr(),
                    std::ptr::null(),
                    std::ptr::null(),
                    1,
                )
            };
            ensure!(
                result > 32,
                "Windows could not open the workbook (ShellExecuteW {result})"
            );
        }
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos")))]
    {
        let mut command = std::process::Command::new(application.unwrap_or("xdg-open"));
        let target = if reveal {
            file.parent().context("workbook has no parent")?
        } else {
            &file
        };
        ensure!(
            command.arg(target).status()?.success(),
            "desktop rejected the open request"
        );
    }
    Ok(())
}
