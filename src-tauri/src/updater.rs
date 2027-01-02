use serde::Serialize;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Duration;
use tauri::{AppHandle, Emitter, Manager, Runtime};
use tauri_plugin_updater::{Update, UpdaterExt};

pub const RELEASE_LATEST_URL: &str =
    "https://github.com/Daijunfan/Aexus-Reader/releases/latest";

const CHECK_TIMEOUT: Duration = Duration::from_secs(30);
const DOWNLOAD_TIMEOUT: Duration = Duration::from_secs(600);

#[derive(Default)]
pub struct UpdaterState {
    pending: Mutex<Option<Update>>,
    installing: AtomicBool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateCheckResult {
    pub current_version: String,
    pub available: bool,
    pub version: Option<String>,
    pub date: Option<String>,
    pub body: Option<String>,
    pub release_url: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateProgressEvent {
    pub stage: &'static str,
    pub downloaded: u64,
    pub total: Option<u64>,
    pub percent: Option<u8>,
}

struct InstallGuard<'a>(&'a AtomicBool);
impl Drop for InstallGuard<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

fn lock_pending(state: &UpdaterState) -> std::sync::MutexGuard<'_, Option<Update>> {
    state.pending.lock().unwrap_or_else(|e| e.into_inner())
}

fn is_english<R: Runtime>(app: &AppHandle<R>) -> bool {
    app.try_state::<crate::AppState>()
        .and_then(|state| aexus_core::preferences::PreferenceCatalog::get(&state.db, "language").ok().flatten())
        .is_some_and(|lang| crate::native_menu::is_english_locale(&lang))
}

fn override_endpoint(en: bool) -> Result<Option<tauri::Url>, String> {
    let Some(raw) = std::env::var("AEXUS_UPDATER_ENDPOINT")
        .ok()
        .map(|v| v.trim().to_owned())
        .filter(|v| !v.is_empty())
    else {
        return Ok(None);
    };
    let url = tauri::Url::parse(&raw).map_err(|e| {
        if en {
            format!("Invalid updater endpoint URL: {e}")
        } else {
            format!("更新地址格式无效：{e}")
        }
    })?;
    if !matches!(url.scheme(), "https" | "http") {
        return Err(if en {
            format!("Unsupported updater URL scheme: {}", url.scheme())
        } else {
            format!("不支持的更新协议：{}", url.scheme())
        });
    }
    Ok(Some(url))
}

fn build_updater<R: Runtime>(
    app: &AppHandle<R>,
    timeout: Duration,
    en: bool,
) -> Result<tauri_plugin_updater::Updater, String> {
    let mut builder = app
        .updater_builder()
        .timeout(timeout)
        .header("Cache-Control", "no-cache")
        .map_err(|e| {
            if en {
                format!("Failed to configure updater request header: {e}")
            } else {
                format!("无法配置更新请求头：{e}")
            }
        })?;
    if let Some(endpoint) = override_endpoint(en)? {
        builder = builder
            .endpoints(vec![endpoint])
            .map_err(|e| {
                if en {
                    format!("Failed to configure updater endpoint: {e}")
                } else {
                    format!("无法配置更新源：{e}")
                }
            })?;
    }
    builder.build().map_err(|e| {
        if en {
            format!("Failed to initialize updater: {e}")
        } else {
            format!("无法初始化更新器：{e}")
        }
    })
}

#[cfg(target_os = "macos")]
fn is_path_on_readonly_volume(path: &std::path::Path) -> bool {
    use std::ffi::{c_char, c_int, c_ulong, CString};
    use std::os::unix::ffi::OsStrExt;

    #[repr(C)]
    struct MacOsStatVfs {
        f_bsize: c_ulong,
        f_frsize: c_ulong,
        f_blocks: u32,
        f_bfree: u32,
        f_bavail: u32,
        f_files: u32,
        f_ffree: u32,
        f_favail: u32,
        f_fsid: c_ulong,
        f_flag: c_ulong,
        f_namemax: c_ulong,
    }

    const ST_RDONLY: c_ulong = 0x1;

    extern "C" {
        fn statvfs(path: *const c_char, buf: *mut MacOsStatVfs) -> c_int;
    }

    let Some(existing) = path.ancestors().find(|p| p.exists()) else {
        return false;
    };
    let Ok(c_path) = CString::new(existing.as_os_str().as_bytes()) else {
        return false;
    };
    let mut stat = std::mem::MaybeUninit::<MacOsStatVfs>::zeroed();
    // SAFETY: `c_path` is a valid NUL-terminated path and `stat` is valid writable storage for macOS `struct statvfs`.
    if unsafe { statvfs(c_path.as_ptr(), stat.as_mut_ptr()) } == 0 {
        let stat = unsafe { stat.assume_init() };
        return (stat.f_flag & ST_RDONLY) != 0;
    }
    false
}

#[cfg(target_os = "macos")]
fn readonly_dmg_error(en: bool) -> String {
    if en {
        "Aexus Reader is running from a read-only disk image (DMG) or read-only volume. Move it to a writable Applications folder and reopen before updating."
            .to_owned()
    } else {
        "当前正在只读磁盘镜像（DMG）或只读卷中运行，请先将 Aexus Reader 拖入可写的「应用程序」文件夹后重新打开，再执行一键更新。"
            .to_owned()
    }
}

#[cfg(target_os = "macos")]
fn validate_macos_install_path(exe_path: &std::path::Path, en: bool) -> Result<(), String> {
    validate_macos_install_path_with(exe_path, en, is_path_on_readonly_volume)
}

#[cfg(target_os = "macos")]
fn validate_macos_install_path_with(
    exe_path: &std::path::Path,
    en: bool,
    readonly_probe: impl Fn(&std::path::Path) -> bool,
) -> Result<(), String> {
    const EROFS: i32 = 30;
    let check_root = exe_path
        .ancestors()
        .find(|p| p.extension().is_some_and(|ext| ext == "app"))
        .and_then(|app_bundle| app_bundle.parent())
        .unwrap_or(exe_path);

    if readonly_probe(check_root) {
        return Err(readonly_dmg_error(en));
    }
    // Locate enclosing `.app` bundle when running inside an installed macOS app bundle.
    if let Some(app_bundle) = exe_path
        .ancestors()
        .find(|p| p.extension().is_some_and(|ext| ext == "app"))
    {
        if let Some(parent) = app_bundle.parent() {
            let probe = parent.join(format!(".aexus-update-probe-{}", std::process::id()));
            match std::fs::OpenOptions::new()
                .create_new(true)
                .write(true)
                .open(&probe)
            {
                Ok(_) => {
                    let _ = std::fs::remove_file(&probe);
                }
                Err(err) if err.raw_os_error() == Some(EROFS) => {
                    return Err(readonly_dmg_error(en));
                }
                Err(_) => {
                    return Err(if en {
                        format!(
                            "The installation folder ({}) is not writable. Move Aexus Reader to a writable Applications folder or update manually.",
                            parent.display()
                        )
                    } else {
                        format!(
                            "当前安装目录（{}）缺少写入权限，无法直接覆盖更新。请移至可写的「应用程序」目录或手动下载覆盖安装。",
                            parent.display()
                        )
                    });
                }
            }
        }
    }
    Ok(())
}

#[tauri::command]
pub fn get_app_version() -> String {
    env!("CARGO_PKG_VERSION").to_owned()
}

#[tauri::command]
pub async fn check_app_update<R: Runtime>(
    app: AppHandle<R>,
) -> Result<UpdateCheckResult, String> {
    let en = is_english(&app);
    let current_version = env!("CARGO_PKG_VERSION").to_owned();
    let updater = build_updater(&app, CHECK_TIMEOUT, en)?;
    let found = updater.check().await.map_err(|e| {
        if en {
            format!("Update check failed. Check your network or proxy settings: {e}")
        } else {
            format!("检查更新失败，请确认网络连接或代理设置：{e}")
        }
    })?;

    let state = app.state::<UpdaterState>();
    let result = match found {
        Some(update) => {
            let info = UpdateCheckResult {
                current_version,
                available: true,
                version: Some(update.version.clone()),
                date: update.date.map(|d| d.to_string()),
                body: update.body.clone(),
                release_url: RELEASE_LATEST_URL.to_owned(),
            };
            *lock_pending(&state) = Some(update);
            info
        }
        None => {
            *lock_pending(&state) = None;
            UpdateCheckResult {
                current_version,
                available: false,
                version: None,
                date: None,
                body: None,
                release_url: RELEASE_LATEST_URL.to_owned(),
            }
        }
    };
    Ok(result)
}

#[tauri::command]
pub async fn install_app_update<R: Runtime>(app: AppHandle<R>) -> Result<(), String> {
    let en = is_english(&app);
    let state = app.state::<UpdaterState>();
    if state
        .installing
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return Err(if en {
            "An update is already being downloaded or installed. Please wait…".to_owned()
        } else {
            "正在下载或安装更新，请稍候…".to_owned()
        });
    }
    let _guard = InstallGuard(&state.installing);

    #[cfg(target_os = "macos")]
    {
        if let Ok(exe) = std::env::current_exe() {
            validate_macos_install_path(&exe, en)?;
        }
    }

    // Always query the latest release manifest fresh on install (falling back to cached
    // metadata only if the fresh manifest check transiently fails) so users always jump
    // directly to the newest published version regardless of intermediate releases.
    let cached = lock_pending(&state).take();
    let updater = build_updater(&app, DOWNLOAD_TIMEOUT, en)?;
    let update = match updater.check().await {
        Ok(Some(fresh)) => fresh,
        Ok(None) => {
            return Err(if en {
                "You are already on the latest version.".to_owned()
            } else {
                "当前已是最新版本。".to_owned()
            });
        }
        Err(fresh_err) => match cached {
            Some(fallback) => fallback,
            None => {
                return Err(if en {
                    format!("Failed to fetch latest release metadata: {fresh_err}")
                } else {
                    format!("获取最新版本信息失败：{fresh_err}")
                });
            }
        },
    };

    let _ = app.emit(
        "aexus://update-progress",
        UpdateProgressEvent {
            stage: "downloading",
            downloaded: 0,
            total: None,
            percent: Some(0),
        },
    );

    let app_for_chunk = app.clone();
    let app_for_finish = app.clone();
    let mut downloaded: u64 = 0;
    let mut last_reported_bytes: u64 = 0;
    let mut last_reported_pct: Option<u8> = Some(0);

    let install_result = update
        .download_and_install(
            move |chunk_len, content_len| {
                downloaded = downloaded.saturating_add(chunk_len as u64);
                let pct = content_len.and_then(|total| {
                    downloaded
                        .saturating_mul(100)
                        .checked_div(total)
                        .map(|p| p.min(100) as u8)
                });
                let enough_bytes = downloaded.saturating_sub(last_reported_bytes) >= 65_536;
                let pct_changed = pct != last_reported_pct;
                let finished = content_len.is_some_and(|total| downloaded >= total);
                if enough_bytes || pct_changed || finished {
                    last_reported_bytes = downloaded;
                    last_reported_pct = pct;
                    let _ = app_for_chunk.emit(
                        "aexus://update-progress",
                        UpdateProgressEvent {
                            stage: "downloading",
                            downloaded,
                            total: content_len,
                            percent: pct,
                        },
                    );
                }
            },
            move || {
                // Flush SQLite WAL before platform install replaces or exits the process
                // (especially on Windows NSIS passive installs where execution does not return).
                if let Some(app_state) = app_for_finish.try_state::<crate::AppState>() {
                    let _ = app_state
                        .db
                        .with_conn(|conn| Ok(conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")?));
                }
                let _ = app_for_finish.emit(
                    "aexus://update-progress",
                    UpdateProgressEvent {
                        stage: "installing",
                        downloaded: 0,
                        total: None,
                        percent: Some(100),
                    },
                );
            },
        )
        .await;

    if let Err(err) = install_result {
        return Err(if en {
            format!("Failed to download or verify update package: {err}")
        } else {
            format!("下载或校验更新包失败：{err}")
        });
    }

    // Flush SQLite WAL cleanly before restarting into the replaced binary so user data is intact.
    if let Some(app_state) = app.try_state::<crate::AppState>() {
        let _ = app_state
            .db
            .with_conn(|conn| Ok(conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")?));
    }

    let _ = app.emit(
        "aexus://update-progress",
        UpdateProgressEvent {
            stage: "restarting",
            downloaded: 0,
            total: None,
            percent: Some(100),
        },
    );

    // On Windows NSIS passive install, tauri-plugin-updater spawns the installer and exits
    // cleanly while NSIS relaunches the updated app. On macOS, call restart() to launch the
    // newly replaced .app bundle immediately.
    #[cfg(not(target_os = "windows"))]
    {
        app.restart();
    }

    #[cfg(target_os = "windows")]
    {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn app_version_matches_cargo_pkg() {
        assert_eq!(get_app_version(), env!("CARGO_PKG_VERSION"));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_install_path_guard_rejects_readonly_volume_and_allows_writable_dir() {
        let dmg_exe = std::path::Path::new(
            "/Volumes/Aexus Reader/Aexus Reader.app/Contents/MacOS/aexus-reader-app",
        );
        let err = validate_macos_install_path_with(dmg_exe, false, |_| true).unwrap_err();
        assert!(err.contains("DMG") || err.contains("应用程序"));
        let err_en = validate_macos_install_path_with(dmg_exe, true, |_| true).unwrap_err();
        assert!(err_en.contains("DMG") && err_en.contains("Applications"));

        // A writable directory (even under a `/Volumes/`-style path) must not be rejected by prefix alone.
        let temp = tempfile::tempdir().unwrap();
        let fake_external_vol = temp.path().join("Volumes/ExternalSSD");
        std::fs::create_dir_all(&fake_external_vol).unwrap();
        let external_exe =
            fake_external_vol.join("Aexus Reader.app/Contents/MacOS/aexus-reader-app");
        assert!(!is_path_on_readonly_volume(&fake_external_vol));
        assert!(validate_macos_install_path(&external_exe, false).is_ok());
        assert!(validate_macos_install_path(&external_exe, true).is_ok());

        // Real macOS statvfs on read-only root system volume must report read-only when ST_RDONLY is set.
        if is_path_on_readonly_volume(std::path::Path::new("/")) {
            let root_exe = std::path::Path::new("/Aexus Reader.app/Contents/MacOS/aexus-reader-app");
            let root_err = validate_macos_install_path(root_exe, true).unwrap_err();
            assert!(root_err.contains("DMG") || root_err.contains("read-only"));
        }
    }

    #[test]
    fn updater_checks_and_verifies_real_http_manifest() {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let target = if cfg!(target_os = "windows") {
            "windows-x86_64"
        } else if cfg!(target_arch = "aarch64") {
            "darwin-aarch64"
        } else {
            "darwin-x86_64"
        };
        let manifest = serde_json::json!({
            "version": "99.0.0",
            "notes": "Test release notes",
            "pub_date": "2026-12-13T14:00:00Z",
            "platforms": {
                target: {
                    "signature": "dW50cnVzdGVkIGNvbW1lbnQ6IHRlc3Q=",
                    "url": format!("http://{addr}/payload.bin")
                }
            }
        })
        .to_string();

        let server = std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut buf = [0u8; 1024];
                let _ = stream.read(&mut buf);
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    manifest.len(),
                    manifest
                );
                let _ = stream.write_all(response.as_bytes());
                let _ = stream.flush();
            }
        });

        let mut context = tauri::test::mock_context(tauri::test::noop_assets());
        let raw_conf: serde_json::Value =
            serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
        context.config_mut().plugins.0.insert(
            "updater".to_owned(),
            raw_conf["plugins"]["updater"].clone(),
        );
        let app = tauri::test::mock_builder()
            .plugin(tauri_plugin_updater::Builder::new().build())
            .build(context)
            .unwrap();
        let rt = tokio::runtime::Runtime::new().unwrap();
        let endpoint = tauri::Url::parse(&format!("http://{addr}/latest.json")).unwrap();
        let updater = app
            .updater_builder()
            .endpoints(vec![endpoint])
            .unwrap()
            .build()
            .unwrap();
        let update = rt.block_on(updater.check()).unwrap().expect("update found");
        assert_eq!(update.version, "99.0.0");
        assert_eq!(update.body.as_deref(), Some("Test release notes"));
        server.join().unwrap();
    }

    #[test]
    fn updater_verifies_real_signed_archive_and_rejects_tampering() {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let Ok(archive_path) = std::env::var("AEXUS_TEST_SIGNED_ARCHIVE") else {
            return;
        };
        let sig_path = std::env::var("AEXUS_TEST_SIGNED_SIG").unwrap();
        let archive_bytes = std::fs::read(&archive_path).unwrap();
        let sig_text = std::fs::read_to_string(&sig_path).unwrap().trim().to_owned();

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let target = if cfg!(target_os = "windows") {
            "windows-x86_64"
        } else if cfg!(target_arch = "aarch64") {
            "darwin-aarch64"
        } else {
            "darwin-x86_64"
        };
        let manifest = serde_json::json!({
            "version": "99.0.0",
            "notes": "Signed end-to-end verification",
            "pub_date": "2026-12-13T14:00:00Z",
            "platforms": {
                target: {
                    "signature": sig_text,
                    "url": format!("http://{addr}/update.tar.gz")
                }
            }
        })
        .to_string();

        let expected = archive_bytes.clone();
        let mut tampered = archive_bytes.clone();
        tampered[0] ^= 0xff;

        let server = std::thread::spawn(move || {
            // 1: manifest, 2: valid archive, 3: manifest, 4: tampered archive
            for step in 0..4 {
                let (mut stream, _) = listener.accept().unwrap();
                let mut buf = [0u8; 1024];
                let _ = stream.read(&mut buf);
                let (ctype, body): (&str, &[u8]) = match step {
                    0 | 2 => ("application/json", manifest.as_bytes()),
                    1 => ("application/octet-stream", &expected),
                    _ => ("application/octet-stream", &tampered),
                };
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                stream.write_all(header.as_bytes()).unwrap();
                stream.write_all(body).unwrap();
                stream.flush().unwrap();
            }
        });

        let mut context = tauri::test::mock_context(tauri::test::noop_assets());
        let raw_conf: serde_json::Value =
            serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
        context.config_mut().plugins.0.insert(
            "updater".to_owned(),
            raw_conf["plugins"]["updater"].clone(),
        );
        let app = tauri::test::mock_builder()
            .plugin(tauri_plugin_updater::Builder::new().build())
            .build(context)
            .unwrap();
        let rt = tokio::runtime::Runtime::new().unwrap();
        let endpoint = tauri::Url::parse(&format!("http://{addr}/latest.json")).unwrap();
        let updater = app
            .updater_builder()
            .endpoints(vec![endpoint])
            .unwrap()
            .build()
            .unwrap();

        // Valid signed payload must succeed and report progress.
        let update = rt.block_on(updater.check()).unwrap().expect("update found");
        let mut seen_bytes = 0usize;
        let downloaded = rt
            .block_on(update.download(|chunk, _| seen_bytes += chunk, || {}))
            .expect("valid Ed25519 signature must pass against tauri.conf.json pubkey");
        assert_eq!(seen_bytes, archive_bytes.len());
        assert_eq!(downloaded, archive_bytes);

        // Tampered payload must be rejected by Ed25519 verification.
        let update2 = rt.block_on(updater.check()).unwrap().expect("update found");
        let err = rt.block_on(update2.download(|_, _| {}, || {})).unwrap_err();
        assert!(
            !err.to_string().is_empty(),
            "tampered payload must fail signature verification"
        );
        server.join().unwrap();
    }
}
