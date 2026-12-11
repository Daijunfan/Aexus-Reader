use super::files::{self, Identity};
use super::snapshot::{self, Snapshot};
use super::types::{require, FoldExportErrorKind};
use crate::db::AexusDatabase;
use anyhow::{Context, Result};
use std::fs;
use std::path::{Path, PathBuf};
use unicode_normalization::UnicodeNormalization;

pub(super) struct Destination {
    pub path: PathBuf,
    parent: PathBuf,
    requested_parent: PathBuf,
    parent_identity: Identity,
    protected: Vec<PathBuf>,
    protected_roots: Vec<PathBuf>,
}

fn target_identity(path: &Path) -> Result<Option<Identity>> {
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            require(metadata.is_file() && !metadata.file_type().is_symlink(),
                FoldExportErrorKind::ProtectedPath, "Output must be a regular file, not a link or directory")?;
            Ok(Some(files::identity(path)?))
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

/// Missing names cannot be queried for file identity. This intentionally rejects
/// case/canonical equivalents conservatively even on a case-sensitive volume;
/// it is not a claim of exact Windows/APFS name equivalence. Preserve non-UTF8
/// components exactly instead of using lossy text as an identity.
fn possible_missing_alias(left: &Path, right: &Path) -> bool {
    let mut right = right.components();
    for left in left.components() {
        let Some(right) = right.next() else { return false; };
        if left == right { continue; }
        let (Some(left), Some(right)) = (left.as_os_str().to_str(), right.as_os_str().to_str()) else { return false; };
        if !left.nfc().flat_map(char::to_uppercase).nfc()
            .eq(right.nfc().flat_map(char::to_uppercase).nfc()) { return false; }
    }
    right.next().is_none()
}

fn protect(target: &Path, paths: &[PathBuf], roots: &[PathBuf]) -> Result<()> {
    let target_id = target_identity(target)?;
    for root in roots {
        let root = files::locator(root)?;
        require(!target.starts_with(&root), FoldExportErrorKind::ProtectedPath,
            format!("Output is inside protected library storage: {}", root.display()))?;
    }
    for source in paths {
        let resolved = files::locator(source)?;
        require(target != resolved, FoldExportErrorKind::ProtectedPath,
            format!("Output would replace a protected input: {}", source.display()))?;
        match fs::metadata(source) {
            Ok(_) => {
                if let Some(target_id) = &target_id {
                    require(*target_id != files::identity(source)?, FoldExportErrorKind::ProtectedPath,
                        format!("Output shares a protected file identity: {}", source.display()))?;
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                require(!possible_missing_alias(target, &resolved), FoldExportErrorKind::ProtectedPath,
                    format!("Output may occupy a missing protected input: {}", source.display()))?;
            }
            Err(error) => return Err(error.into()),
        }
    }
    Ok(())
}

fn database_paths(db: &AexusDatabase) -> Vec<PathBuf> {
    let mut paths = vec![db.db_path.clone()];
    for suffix in ["-wal", "-shm", "-journal"] {
        let mut path = db.db_path.as_os_str().to_owned();
        path.push(suffix);
        paths.push(PathBuf::from(path));
    }
    paths
}

impl Destination {
    pub(super) fn prepare(db: &AexusDatabase, snapshot: &Snapshot, output: &Path) -> Result<Self> {
        let requested = std::path::absolute(output)?;
        let name = requested.file_name().context("Missing output filename")?;
        let requested_parent = requested.parent().context("Missing output parent")?.to_owned();
        let parent = files::locator(&requested_parent)?;
        let path = parent.join(name);
        require(path.to_str().is_some(), FoldExportErrorKind::InvalidRequest, "Output path must be valid UTF-8")?;
        let protected_roots = vec![db.media_dir(), db.managed_documents_dir()];
        let mut protected = snapshot.protected_paths.clone();
        protected.extend(database_paths(db));
        // Apply the same protections to absent targets before creating parents.
        protect(&path, &protected, &protected_roots)?;
        fs::create_dir_all(&requested_parent)?;
        require(fs::canonicalize(&requested_parent)? == parent, FoldExportErrorKind::Conflict,
            "Output directory changed; retry export")?;
        let parent_identity = files::identity(&parent)?;
        Ok(Self { path, parent, requested_parent, parent_identity, protected, protected_roots })
    }

    pub(super) fn parent(&self) -> &Path { &self.parent }

    pub(super) fn recheck(&self, db: &AexusDatabase) -> Result<()> {
        require(fs::canonicalize(&self.requested_parent)? == self.parent
            && files::identity(&self.parent)? == self.parent_identity,
            FoldExportErrorKind::Conflict, "Output directory changed; retry export")?;
        let mut protected = self.protected.clone();
        protected.extend(db.with_conn(|conn| snapshot::protected_paths(conn, &db.storage_root()))?);
        protect(&self.path, &protected, &self.protected_roots)
    }
}

#[cfg(test)]
mod tests;
