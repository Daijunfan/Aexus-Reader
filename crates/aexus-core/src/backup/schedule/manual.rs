//! Manual publication and schedule acknowledgement share one lock lifetime.

use super::{acquire, frequency, read, record_success_locked, sidecar};
use crate::backup::{
    export_library_backup, normalized_backup_path, package, BackupManifest, LibraryBackupMode,
};
use crate::AexusDatabase;
use anyhow::{Context, Result};
use std::path::Path;

/// Publish a manual backup while reserving its schedule state through acknowledgement.
///
/// A busy or invalid schedule is rejected before the destination is touched. Once
/// publication succeeds, a later status failure reports the saved path and leaves
/// the valid package available for inspection and recovery.
pub fn export_manual_backup(
    db: &AexusDatabase,
    mode: LibraryBackupMode,
    path: &Path,
) -> Result<BackupManifest> {
    publish_manual_backup(db, mode, path, export_library_backup)
}

fn publish_manual_backup(
    db: &AexusDatabase,
    mode: LibraryBackupMode,
    path: &Path,
    publish: impl FnOnce(&AexusDatabase, LibraryBackupMode, &Path) -> Result<BackupManifest>,
) -> Result<BackupManifest> {
    let loc = sidecar(db)?;
    let _lock = acquire(&loc)?.context("backup schedule is busy")?;
    let mut status = read(db)?;
    let _ = frequency(&status.frequency)?;
    let path = package::destination(&normalized_backup_path(path))?;
    let report = publish(db, mode, &path)?;
    record_success_locked(&loc, &mut status, &path, &report.created_at)
        .with_context(|| format!("备份已保存至 {}，但状态记录失败", path.display()))?;
    Ok(report)
}

#[cfg(test)]
mod tests;
