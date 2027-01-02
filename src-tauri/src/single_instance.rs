use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::fs::{self, File, OpenOptions};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Ipv4Addr, Shutdown, SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

const MAX_DESCRIPTOR_BYTES: u64 = 16 * 1024;
const MAX_REQUEST_BYTES: u64 = 64 * 1024;
const FORWARD_WAIT: Duration = Duration::from_millis(500);
const IO_TIMEOUT: Duration = Duration::from_secs(2);

pub fn should_enforce(hidden: bool, headless: bool, _endpoint: Option<&str>) -> bool {
    !hidden && !headless
}

#[derive(Default)]
struct SingleInstanceInner {
    primary: Option<PrimaryGuard>,
    reacquire_target: Option<(PathBuf, PathBuf)>,
    attached_handler: Option<ForwardHandler>,
}

#[derive(Default)]
pub struct SingleInstanceGuard(Mutex<SingleInstanceInner>);

impl SingleInstanceGuard {
    pub fn new(guard: Option<PrimaryGuard>) -> Self {
        let reacquire_target = guard
            .as_ref()
            .map(|p| (p.dir.clone(), p.db_path.clone()));
        Self(Mutex::new(SingleInstanceInner {
            primary: guard,
            reacquire_target,
            attached_handler: None,
        }))
    }

    #[cfg(any(target_os = "windows", target_os = "macos"))]
    pub fn attach<R: tauri::Runtime>(&self, app: tauri::AppHandle<R>) {
        let handler: ForwardHandler = Arc::new(move |paths| {
            if paths.is_empty() {
                crate::open_file::focus_main_window(&app);
            } else {
                crate::open_file::enqueue_and_emit(&app, paths);
            }
        });
        let mut inner = self.0.lock().unwrap_or_else(|e| e.into_inner());
        inner.attached_handler = Some(Arc::clone(&handler));
        if let Some(primary) = inner.primary.as_ref() {
            primary.attach_shared_handler(handler);
        }
    }

    #[cfg(test)]
    pub fn attach_handler<F>(&self, handler: F)
    where
        F: Fn(Vec<PathBuf>) + Send + Sync + 'static,
    {
        let shared: ForwardHandler = Arc::new(handler);
        let mut inner = self.0.lock().unwrap_or_else(|e| e.into_inner());
        inner.attached_handler = Some(Arc::clone(&shared));
        if let Some(primary) = inner.primary.as_ref() {
            primary.attach_shared_handler(shared);
        }
    }

    pub fn release(&self) {
        let released = self
            .0
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .primary
            .take();
        drop(released);
    }

    pub fn reacquire(&self) -> bool {
        let mut inner = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if inner.primary.is_some() {
            return true;
        }
        let Some((dir, db_path)) = inner.reacquire_target.clone() else {
            return false;
        };
        match acquire_or_forward_in(&dir, &db_path, &[]) {
            Ok(Acquisition::Primary(primary)) => {
                if let Some(handler) = inner.attached_handler.as_ref() {
                    primary.attach_shared_handler(Arc::clone(handler));
                }
                inner.primary = Some(primary);
                true
            }
            _ => false,
        }
    }
}

pub enum Acquisition {
    Primary(PrimaryGuard),
    Forwarded,
}

type ForwardHandler = Arc<dyn Fn(Vec<PathBuf>) + Send + Sync>;

enum ReceiverState {
    Buffered {
        pending: Vec<Vec<PathBuf>>,
        had_empty_focus: bool,
    },
    Attached(ForwardHandler),
}

pub struct PrimaryGuard {
    _lock: File,
    dir: PathBuf,
    db_path: PathBuf,
    descriptor_path: PathBuf,
    shutdown: Arc<AtomicBool>,
    port: u16,
    receiver: Arc<Mutex<ReceiverState>>,
    worker: Option<JoinHandle<()>>,
}

impl PrimaryGuard {
    pub(crate) fn attach_shared_handler(&self, handler: ForwardHandler) {
        let (pending, had_empty_focus) = {
            let mut guard = self.receiver.lock().unwrap_or_else(|e| e.into_inner());
            let previous = std::mem::replace(&mut *guard, ReceiverState::Attached(Arc::clone(&handler)));
            match previous {
                ReceiverState::Buffered {
                    pending,
                    had_empty_focus,
                } => (pending, had_empty_focus),
                ReceiverState::Attached(_) => (Vec::new(), false),
            }
        };
        let had_pending = !pending.is_empty();
        for batch in pending {
            handler(batch);
        }
        if had_empty_focus && !had_pending {
            handler(Vec::new());
        }
    }

    #[cfg(test)]
    pub fn attach_handler<F>(&self, handler: F)
    where
        F: Fn(Vec<PathBuf>) + Send + Sync + 'static,
    {
        self.attach_shared_handler(Arc::new(handler));
    }
}

impl Drop for PrimaryGuard {
    fn drop(&mut self) {
        self.shutdown.store(true, Ordering::Release);
        let _ = TcpStream::connect_timeout(
            &SocketAddr::from((Ipv4Addr::LOCALHOST, self.port)),
            Duration::from_millis(200),
        );
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
        let _ = fs::remove_file(&self.descriptor_path);
    }
}

#[derive(Serialize, Deserialize)]
struct Descriptor {
    port: u16,
    token: String,
    pid: u32,
}

#[derive(Serialize, Deserialize)]
struct ForwardRequest {
    token: String,
    paths: Vec<PathBuf>,
}

#[derive(Serialize, Deserialize)]
struct ForwardResponse {
    ok: bool,
}

fn fnv1a_128_hex(bytes: &[u8]) -> String {
    const OFFSET_LO: u64 = 0x6c62_272e_07bb_0142;
    const OFFSET_HI: u64 = 0x62b8_2175_6295_c58d;
    const PRIME_LO: u64 = 0x0000_0100_0000_01b3;
    const PRIME_HI: u64 = 0x0000_0100_0000_013b;
    let mut lo = OFFSET_LO;
    let mut hi = OFFSET_HI;
    for &b in bytes {
        lo ^= u64::from(b);
        lo = lo.wrapping_mul(PRIME_LO);
        hi ^= u64::from(b).wrapping_add(1);
        hi = hi.wrapping_mul(PRIME_HI);
    }
    format!("{hi:016x}{lo:016x}")
}

fn canonical_or_parent(path: &Path) -> PathBuf {
    let absolute = std::path::absolute(path).unwrap_or_else(|_| path.to_path_buf());
    if let Ok(canon) = aexus_core::portable_path::canonicalize_portable(&absolute) {
        return canon;
    }
    let mut tail = Vec::new();
    let mut cursor = absolute.as_path();
    while let Some(name) = cursor.file_name() {
        tail.push(name.to_os_string());
        let Some(parent) = cursor.parent() else {
            break;
        };
        if let Ok(mut canon) = aexus_core::portable_path::canonicalize_portable(parent) {
            for segment in tail.into_iter().rev() {
                canon.push(segment);
            }
            return canon;
        }
        cursor = parent;
    }
    aexus_core::portable_path::strip_windows_verbatim(&absolute)
}

fn canonical_db_key(db_path: &Path) -> String {
    let resolved = canonical_or_parent(db_path);
    let normalized = aexus_core::portable_path::normalized_path_key(&resolved);
    fnv1a_128_hex(normalized.as_bytes())
}

fn open_lock_file(path: &Path) -> Result<File> {
    let mut options = OpenOptions::new();
    options.read(true).write(true).create(true).truncate(false);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    Ok(options.open(path)?)
}

fn write_descriptor(dir: &Path, descriptor_path: &Path, descriptor: &Descriptor) -> Result<()> {
    let mut temporary = tempfile::NamedTempFile::new_in(dir)?;
    serde_json::to_writer(temporary.as_file_mut(), descriptor)?;
    temporary.flush()?;
    temporary.as_file().sync_all()?;
    temporary.persist(descriptor_path)?;
    Ok(())
}

fn read_descriptor(path: &Path) -> Result<Descriptor> {
    let file = File::open(path)?;
    let mut bytes = Vec::new();
    file.take(MAX_DESCRIPTOR_BYTES + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_DESCRIPTOR_BYTES {
        bail!("single-instance descriptor exceeds size limit");
    }
    let descriptor: Descriptor = serde_json::from_slice(&bytes)?;
    if descriptor.port == 0 || descriptor.token.is_empty() {
        bail!("invalid single-instance descriptor");
    }
    Ok(descriptor)
}

#[cfg(target_os = "windows")]
fn allow_foreground(pid: u32) {
    unsafe {
        let _ = windows::Win32::UI::WindowsAndMessaging::AllowSetForegroundWindow(pid);
    }
}

#[cfg(not(target_os = "windows"))]
fn allow_foreground(_pid: u32) {}

fn deliver_to_receiver(receiver: &Arc<Mutex<ReceiverState>>, paths: Vec<PathBuf>) {
    let handler = {
        let mut guard = receiver.lock().unwrap_or_else(|e| e.into_inner());
        match &mut *guard {
            ReceiverState::Attached(handler) => Arc::clone(handler),
            ReceiverState::Buffered {
                pending,
                had_empty_focus,
            } => {
                if paths.is_empty() {
                    *had_empty_focus = true;
                } else {
                    pending.push(paths);
                }
                return;
            }
        }
    };
    handler(paths);
}

fn handle_client(
    mut stream: TcpStream,
    expected_token: &str,
    receiver: &Arc<Mutex<ReceiverState>>,
) {
    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
    let _ = stream.set_write_timeout(Some(IO_TIMEOUT));
    let Ok(cloned) = stream.try_clone() else {
        return;
    };
    let mut reader = BufReader::new(cloned.take(MAX_REQUEST_BYTES + 1));
    let mut line = String::new();
    let Ok(read_len) = reader.read_line(&mut line) else {
        return;
    };
    if read_len == 0 || read_len as u64 > MAX_REQUEST_BYTES {
        return;
    }
    let Ok(req) = serde_json::from_str::<ForwardRequest>(&line) else {
        let _ = stream.write_all(b"{\"ok\":false}\n");
        let _ = stream.flush();
        return;
    };
    if req.token != expected_token {
        let _ = stream.write_all(b"{\"ok\":false}\n");
        let _ = stream.flush();
        return;
    }
    deliver_to_receiver(receiver, req.paths);
    let _ = stream.write_all(b"{\"ok\":true}\n");
    let _ = stream.flush();
}

fn send_forward_request(descriptor: &Descriptor, open_files: &[PathBuf]) -> Result<bool> {
    let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, descriptor.port));
    let mut stream = TcpStream::connect_timeout(&addr, IO_TIMEOUT)?;
    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
    let _ = stream.set_write_timeout(Some(IO_TIMEOUT));
    let req = ForwardRequest {
        token: descriptor.token.clone(),
        paths: open_files.to_vec(),
    };
    let mut payload = serde_json::to_vec(&req)?;
    payload.push(b'\n');
    stream.write_all(&payload)?;
    stream.flush()?;
    let _ = stream.shutdown(Shutdown::Write);
    let mut reader = BufReader::new(stream.take(1024));
    let mut line = String::new();
    if reader.read_line(&mut line)? == 0 {
        return Ok(false);
    }
    let resp: ForwardResponse = serde_json::from_str(&line)?;
    Ok(resp.ok)
}

fn try_forward(descriptor_path: &Path, open_files: &[PathBuf]) -> bool {
    let deadline = Instant::now() + FORWARD_WAIT;
    loop {
        if let Ok(descriptor) = read_descriptor(descriptor_path) {
            allow_foreground(descriptor.pid);
            if let Ok(true) = send_forward_request(&descriptor, open_files) {
                return true;
            }
        }
        if Instant::now() >= deadline {
            return false;
        }
        thread::sleep(Duration::from_millis(25));
    }
}

#[cfg(any(target_os = "windows", target_os = "macos"))]
fn instance_dir() -> Result<PathBuf> {
    let base = dirs::data_local_dir().context("cannot resolve local app data directory")?;
    Ok(base.join("AexusReader").join("SingleInstance"))
}

#[cfg(any(target_os = "windows", target_os = "macos"))]
pub fn acquire_or_forward(db_path: &Path, open_files: &[PathBuf]) -> Result<Acquisition> {
    let dir = instance_dir()?;
    acquire_or_forward_in(&dir, db_path, open_files)
}

pub fn acquire_or_forward_in(
    dir: &Path,
    db_path: &Path,
    open_files: &[PathBuf],
) -> Result<Acquisition> {
    fs::create_dir_all(dir)?;
    let key = canonical_db_key(db_path);
    let lock_path = dir.join(format!("{key}.lock"));
    let descriptor_path = dir.join(format!("{key}.json"));

    for attempt in 0..3 {
        let lock = open_lock_file(&lock_path)?;
        match lock.try_lock() {
            Ok(()) => {
                let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
                let port = listener.local_addr()?.port();
                let token = uuid::Uuid::new_v4().to_string();
                let descriptor = Descriptor {
                    port,
                    token: token.clone(),
                    pid: std::process::id(),
                };
                write_descriptor(dir, &descriptor_path, &descriptor)?;
                let shutdown = Arc::new(AtomicBool::new(false));
                let receiver = Arc::new(Mutex::new(ReceiverState::Buffered {
                    pending: Vec::new(),
                    had_empty_focus: false,
                }));
                let thread_shutdown = Arc::clone(&shutdown);
                let thread_receiver = Arc::clone(&receiver);
                let worker = thread::Builder::new()
                    .name("aexus-single-instance".into())
                    .spawn(move || {
                        for incoming in listener.incoming() {
                            if thread_shutdown.load(Ordering::Acquire) {
                                break;
                            }
                            if let Ok(stream) = incoming {
                                if thread_shutdown.load(Ordering::Acquire) {
                                    break;
                                }
                                handle_client(stream, &token, &thread_receiver);
                            }
                        }
                    })?;
                return Ok(Acquisition::Primary(PrimaryGuard {
                    _lock: lock,
                    dir: dir.to_path_buf(),
                    db_path: db_path.to_path_buf(),
                    descriptor_path,
                    shutdown,
                    port,
                    receiver,
                    worker: Some(worker),
                }));
            }
            Err(std::fs::TryLockError::WouldBlock) => {
                if try_forward(&descriptor_path, open_files) {
                    return Ok(Acquisition::Forwarded);
                }
                if attempt == 2 {
                    bail!("existing Aexus Reader instance did not respond");
                }
            }
            Err(std::fs::TryLockError::Error(error)) => {
                return Err(error).context("could not acquire single-instance lock");
            }
        }
    }
    unreachable!()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    #[test]
    fn should_enforce_bypasses_only_hidden_and_headless_launches() {
        assert!(should_enforce(false, false, None));
        assert!(!should_enforce(true, false, None));
        assert!(!should_enforce(false, true, None));
        assert!(should_enforce(false, false, Some("/tmp/test.sock")));
        assert!(!should_enforce(true, true, Some("tcp://127.0.0.1:9999")));
    }

    #[test]
    fn single_instance_guard_release_frees_lock_for_restart() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let db_path = dir.path().join("reader.sqlite");
        fs::write(&db_path, b"")?;

        let primary = match acquire_or_forward_in(dir.path(), &db_path, &[])? {
            Acquisition::Primary(guard) => guard,
            Acquisition::Forwarded => panic!("expected primary acquisition"),
        };
        let managed = SingleInstanceGuard::new(Some(primary));
        assert!(matches!(
            acquire_or_forward_in(dir.path(), &db_path, &[])?,
            Acquisition::Forwarded
        ));

        managed.release();
        // Idempotent second release must be a safe no-op.
        managed.release();

        let relaunched = acquire_or_forward_in(dir.path(), &db_path, &[])?;
        assert!(
            matches!(relaunched, Acquisition::Primary(_)),
            "new instance after release() must acquire primary lock instead of forwarding to exiting process"
        );
        drop(relaunched);

        let (tx, rx) = mpsc::channel();
        managed.attach_handler(move |paths| {
            let _ = tx.send(paths);
        });
        assert!(managed.reacquire(), "reacquire() must reclaim primary lock once released");
        assert!(managed.reacquire(), "reacquire() must be idempotent when already held");
        let forwarded_file = dir.path().join("after-reacquire.pdf");
        assert!(matches!(
            acquire_or_forward_in(dir.path(), &db_path, std::slice::from_ref(&forwarded_file))?,
            Acquisition::Forwarded
        ));
        assert_eq!(rx.recv_timeout(Duration::from_secs(2))?, vec![forwarded_file]);
        Ok(())
    }

    #[test]
    fn primary_receives_forwarded_paths_and_buffers_before_attach() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let db_path = dir.path().join("reader.sqlite");
        fs::write(&db_path, b"")?;

        let primary = match acquire_or_forward_in(dir.path(), &db_path, &[])? {
            Acquisition::Primary(guard) => guard,
            Acquisition::Forwarded => panic!("expected primary acquisition"),
        };

        let early_file = dir.path().join("early.txt");
        let late_file = dir.path().join("late.pdf");
        assert!(matches!(
            acquire_or_forward_in(dir.path(), &db_path, std::slice::from_ref(&early_file))?,
            Acquisition::Forwarded
        ));

        let (tx, rx) = mpsc::channel();
        primary.attach_handler(move |paths| {
            let _ = tx.send(paths);
        });
        assert_eq!(rx.recv_timeout(Duration::from_secs(2))?, vec![early_file]);

        assert!(matches!(
            acquire_or_forward_in(dir.path(), &db_path, std::slice::from_ref(&late_file))?,
            Acquisition::Forwarded
        ));
        assert_eq!(rx.recv_timeout(Duration::from_secs(2))?, vec![late_file]);

        assert!(matches!(
            acquire_or_forward_in(dir.path(), &db_path, &[])?,
            Acquisition::Forwarded
        ));
        assert!(rx.recv_timeout(Duration::from_secs(2))?.is_empty());
        Ok(())
    }

    #[test]
    fn wrong_token_is_rejected_without_invoking_callback() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let db_path = dir.path().join("reader.sqlite");
        let primary = match acquire_or_forward_in(dir.path(), &db_path, &[])? {
            Acquisition::Primary(guard) => guard,
            Acquisition::Forwarded => panic!("expected primary acquisition"),
        };
        let (tx, rx) = mpsc::channel();
        primary.attach_handler(move |paths| {
            let _ = tx.send(paths);
        });

        let bad_descriptor = Descriptor {
            port: primary.port,
            token: "wrong-token".into(),
            pid: std::process::id(),
        };
        let ok = send_forward_request(&bad_descriptor, &[PathBuf::from("/tmp/blocked.pdf")])?;
        assert!(!ok);
        assert!(rx.recv_timeout(Duration::from_millis(150)).is_err());
        Ok(())
    }

    #[test]
    fn distinct_databases_acquire_independent_primary_locks() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let db_one = dir.path().join("one.sqlite");
        let db_two = dir.path().join("two.sqlite");
        let g1 = acquire_or_forward_in(dir.path(), &db_one, &[])?;
        let g2 = acquire_or_forward_in(dir.path(), &db_two, &[])?;
        assert!(matches!(g1, Acquisition::Primary(_)));
        assert!(matches!(g2, Acquisition::Primary(_)));
        drop(g1);
        drop(g2);
        Ok(())
    }

    #[test]
    fn canonical_db_key_matches_before_and_after_directory_and_file_creation() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let db_path = dir.path().join("nested").join("fresh").join("reader.sqlite");
        let key_before = canonical_db_key(&db_path);
        let primary = match acquire_or_forward_in(dir.path(), &db_path, &[])? {
            Acquisition::Primary(guard) => guard,
            Acquisition::Forwarded => panic!("expected primary acquisition"),
        };

        fs::create_dir_all(db_path.parent().expect("db parent"))?;
        fs::write(&db_path, b"")?;

        let key_after = canonical_db_key(&db_path);
        assert_eq!(key_before, key_after);
        assert!(matches!(
            acquire_or_forward_in(dir.path(), &db_path, &[])?,
            Acquisition::Forwarded
        ));
        drop(primary);
        Ok(())
    }
}
