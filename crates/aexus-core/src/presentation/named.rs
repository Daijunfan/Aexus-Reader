//! Per-user lookup of authenticated, loopback-only desktop hosts.
//! A name is opaque, including when the caller spells it like a filesystem path.
use anyhow::{bail, ensure, Context, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use uuid::Uuid;

#[cfg(unix)]
type NativePath = Vec<u8>;
#[cfg(windows)]
type NativePath = Vec<u16>;

#[cfg(unix)]
fn encode_path(path: &Path) -> NativePath {
    use std::os::unix::ffi::OsStrExt;
    path.as_os_str().as_bytes().to_owned()
}
#[cfg(windows)]
fn encode_path(path: &Path) -> NativePath {
    use std::os::windows::ffi::OsStrExt;
    path.as_os_str().encode_wide().collect()
}

#[derive(Serialize, Deserialize)]
pub(super) struct Descriptor {
    pub port: u16,
    pub token: String,
    library: NativePath,
}

impl Descriptor {
    pub fn library_path(self) -> PathBuf {
        #[cfg(unix)]
        {
            use std::os::unix::ffi::OsStringExt;
            std::ffi::OsString::from_vec(self.library).into()
        }
        #[cfg(windows)]
        {
            use std::os::windows::ffi::OsStringExt;
            std::ffi::OsString::from_wide(&self.library).into()
        }
    }
}

fn location(name: &str, create: bool) -> Result<PathBuf> {
    ensure!(!name.trim().is_empty() && name.len() <= 4096 && !name.chars().any(char::is_control),
        "invalid live endpoint name");
    let directory = dirs::data_local_dir().context("local application data directory unavailable")?
        .join("AexusReader").join("LiveEndpoints");
    if create {
        let mut builder = fs::DirBuilder::new();
        builder.recursive(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        builder.create(&directory)?;
    }
    let metadata = fs::symlink_metadata(&directory).context("no_live_host: named host directory unavailable")?;
    ensure!(metadata.is_dir() && !metadata.file_type().is_symlink(), "invalid named host directory");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        ensure!(metadata.permissions().mode() & 0o077 == 0, "named host directory must be private to the current user");
    }
    Ok(directory.join(hex::encode(Sha256::digest(name.as_bytes()))))
}

fn marker_path(stem: &Path, token: &str) -> PathBuf {
    stem.with_extension(format!("{}.live", hex::encode(Sha256::digest(token.as_bytes()))))
}

fn read_record(stem: &Path) -> Result<Descriptor> {
    let file = File::open(stem.with_extension("json")).context("no_live_host: named endpoint is unavailable")?;
    const LIMIT: u64 = 256 * 1024;
    let mut bytes = Vec::new();
    file.take(LIMIT + 1).read_to_end(&mut bytes)?;
    ensure!(bytes.len() as u64 <= LIMIT, "named endpoint record is too large");
    let record: Descriptor = serde_json::from_slice(&bytes)?;
    ensure!(record.port != 0 && Uuid::parse_str(&record.token).is_ok(), "invalid named endpoint record");
    Ok(record)
}

// Each generation has its own live lock. A reader cannot mistake a previous
// generation's descriptor for the new one while a crashed host is being replaced.
struct Generation {
    guard: Option<File>,
    path: PathBuf,
}
impl Drop for Generation {
    fn drop(&mut self) {
        drop(self.guard.take());
        let _ = fs::remove_file(&self.path);
    }
}

/// The lock file has a stable inode across generations. Removing it at shutdown
/// would allow two launchers holding different inodes to publish the same name.
pub(super) struct Lease {
    _generation: Generation,
    _guard: File,
    descriptor_path: PathBuf,
}

impl Lease {
    pub fn publish(name: &str, library: &Path, port: u16, token: &str) -> Result<Self> {
        let stem = location(name, true)?;
        let lock_path = stem.with_extension("lock");
        let mut options = OpenOptions::new();
        options.read(true).write(true).create(true).truncate(false);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let guard = options.open(lock_path)?;
        guard.try_lock().context("named desktop endpoint already in use or unavailable")?;

        if let Ok(previous) = read_record(&stem) {
            let _ = fs::remove_file(marker_path(&stem, &previous.token));
        }
        let marker = marker_path(&stem, token);
        let mut marker_options = OpenOptions::new();
        marker_options.read(true).write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            marker_options.mode(0o600);
        }
        let file = marker_options.open(&marker)?;
        let generation = Generation { guard: Some(file), path: marker };
        if let Some(file) = &generation.guard { file.try_lock().context("could not lock new host generation")?; }

        let descriptor_path = stem.with_extension("json");
        let directory = stem.parent().context("missing endpoint directory")?;
        let mut temporary = tempfile::NamedTempFile::new_in(directory)?;
        let descriptor = Descriptor { port, token: token.to_owned(), library: encode_path(&library.canonicalize()?) };
        serde_json::to_writer(temporary.as_file_mut(), &descriptor)?;
        temporary.flush()?;
        temporary.as_file().sync_all()?;
        temporary.persist(&descriptor_path)?;
        Ok(Self { _generation: generation, _guard: guard, descriptor_path })
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        // Every publisher acquires _guard before replacing the descriptor. This
        // generation still owns that lock until after its Drop body returns.
        let _ = fs::remove_file(&self.descriptor_path);
    }
}

pub(super) fn resolve(name: &str) -> Result<Descriptor> {
    let stem = location(name, false)?;
    let record = read_record(&stem)?;
    let lock = OpenOptions::new().read(true).write(true).open(marker_path(&stem, &record.token))
        .context("no_live_host: named endpoint generation has ended")?;
    match lock.try_lock() {
        Ok(()) => bail!("no_live_host: named desktop endpoint has stopped"),
        Err(std::fs::TryLockError::WouldBlock) => Ok(record),
        Err(std::fs::TryLockError::Error(error)) => Err(error).context("could not query named desktop endpoint"),
    }
}
