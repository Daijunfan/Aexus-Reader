use super::{export_manual_backup, publish_manual_backup};
use super::super::{
    acquire, backup_schedule_status, date, read, record_backup_success, sidecar, timestamp, write,
    LocalSchedule,
};
use crate::backup::{
    export_library_backup, inspect_library_backup, normalized_backup_path, package, LibraryBackupMode,
};
use crate::AexusDatabase;
use anyhow::{Context, Result};
use std::fs;

fn fixture() -> Result<(tempfile::TempDir, AexusDatabase)> {
    let directory = tempfile::tempdir()?;
    let db = AexusDatabase::open(directory.path().join("Library/reader.sqlite"))?;
    Ok((directory, db))
}

#[test]
fn busy_schedule_rejects_manual_export_before_touching_destination() -> Result<()> {
    let (directory, db) = fixture()?;
    let loc = sidecar(&db)?;
    let _lock = acquire(&loc)?.context("fixture could not reserve schedule")?;
    let requested = directory.path().join("NewBackups/manual.zip");
    let error = export_manual_backup(&db, LibraryBackupMode::Full, &requested)
        .err().context("busy schedule unexpectedly allowed publication")?;
    assert_eq!(error.to_string(), "backup schedule is busy");
    assert!(!requested.parent().context("missing fixture parent")?.exists());
    assert!(!loc.exists());
    Ok(())
}

#[test]
fn invalid_schedule_is_rejected_before_manual_publication() -> Result<()> {
    let (directory, db) = fixture()?;
    let loc = sidecar(&db)?;
    let requested = directory.path().join("NewBackups/manual.aexusbackup");
    for invalid in ["not JSON", r#"{"frequency":"unsupported"}"#] {
        fs::write(&loc, invalid)?;
        assert!(export_manual_backup(&db, LibraryBackupMode::Full, &requested).is_err());
        assert!(!requested.parent().context("missing fixture parent")?.exists());
        assert_eq!(fs::read_to_string(&loc)?, invalid);
    }
    Ok(())
}

#[test]
fn manual_manifest_and_status_identify_the_normalized_published_package() -> Result<()> {
    let (directory, db) = fixture()?;
    let requested = directory.path().join("Backups/manual.zip");
    let actual = package::destination(&normalized_backup_path(&requested))?;
    let report = export_manual_backup(&db, LibraryBackupMode::Full, &requested)?;
    let persisted = inspect_library_backup(&actual)?;
    assert_eq!(serde_json::to_value(&report)?, serde_json::to_value(persisted)?);
    assert!(!requested.exists());
    assert!(actual.is_dir());

    let status = backup_schedule_status(&db)?;
    assert_eq!(status.status.last_backup_path, Some(actual.to_string_lossy().into_owned()));
    assert_eq!(status.status.last_backup_at, timestamp(date(&report.created_at)?));
    assert_eq!(status.last_attempt, status.status.last_backup_at);
    assert!(status.last_error.is_none());
    Ok(())
}

#[test]
fn status_write_failure_reports_partial_success_and_preserves_the_package() -> Result<()> {
    let (directory, db) = fixture()?;
    let loc = sidecar(&db)?;
    assert!(!loc.exists());
    let requested = directory.path().join("Backups/manual.zip");
    let actual = package::destination(&normalized_backup_path(&requested))?;
    let error = publish_manual_backup(&db, LibraryBackupMode::Full, &requested, |db, mode, path| {
        let report = export_library_backup(db, mode, path)?;
        // An existing directory makes the status rename fail on both platforms,
        // independent of whether the test process can bypass permission bits.
        fs::create_dir(&loc)?;
        Ok(report)
    }).err().context("status failure unexpectedly acknowledged publication")?;

    assert_eq!(
        error.to_string(),
        format!("备份已保存至 {}，但状态记录失败", actual.display()),
    );
    assert!(error.chain().count() > 1);
    assert!(loc.is_dir());
    let saved = inspect_library_backup(&actual)?;
    assert_eq!(saved.mode, LibraryBackupMode::Full);
    assert!(actual.join("Library/library.sqlite").is_file());
    Ok(())
}

#[test]
fn success_discards_interrupted_pending_without_rewinding_for_stale_results() -> Result<()> {
    let (directory, db) = fixture()?;
    let loc = sidecar(&db)?;
    let pending = directory.path().join("interrupted.aexusbackup").to_string_lossy().into_owned();
    let mut status = LocalSchedule {
        last_success: Some(date("2025-01-01T00:00:00Z")?),
        pending_package: Some(pending.clone()),
        ..LocalSchedule::default()
    };
    write(&loc, &status)?;
    let earlier = directory.path().join("earlier.aexusbackup");
    record_backup_success(&db, &earlier, "2024-01-01T00:00:00Z")?;
    assert_eq!(read(&db)?.pending_package.as_deref(), Some(pending.as_str()));
    assert_eq!(read(&db)?.last_success, status.last_success);

    let newer = directory.path().join("newer.aexusbackup");
    record_backup_success(&db, &newer, "2026-01-01T00:00:00Z")?;
    status = read(&db)?;
    assert!(status.pending_package.is_none());
    assert_eq!(status.last_success, Some(date("2026-01-01T00:00:00Z")?));
    assert_eq!(status.last_package, Some(newer.to_string_lossy().into_owned()));
    Ok(())
}
