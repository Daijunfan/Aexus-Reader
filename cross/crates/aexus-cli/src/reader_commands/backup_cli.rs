//! Backup arguments and operations against an already selected library.
use super::{
    export_library_backup, list_backup_history, load_backup_schedule, run_due_backup,
    save_backup_schedule, AexusDatabase, LibraryBackupMode, Output,
};
use anyhow::{anyhow, Result};
use clap::Subcommand;
use serde_json::json;
use std::path::PathBuf;

#[derive(clap::Args)]
pub(super) struct ActiveRestoreArgs {
    bundle: PathBuf,
    /// Inspect the package and current library before applying the operation.
    #[arg(long, conflicts_with_all=["if_current","if_package"])]
    preview: bool,
    #[arg(long)]
    if_current: Option<String>,
    #[arg(long)]
    if_package: Option<String>,
}

#[derive(Subcommand)]
pub(super) enum BackupAction {
    Merge(ActiveRestoreArgs),
    Replace(ActiveRestoreArgs),
    Now,
    RunDue,
    Export {
        #[arg(long, default_value = "full")]
        mode: String,
        #[arg(long)]
        out: PathBuf,
    },
    Session {
        database: Option<PathBuf>,
    },
    Inspect {
        bundle: PathBuf,
    },
    Restore {
        bundle: PathBuf,
        #[arg(long)]
        to: PathBuf,
        #[arg(long = "if-package")]
        if_package: Option<String>,
    },
    History {
        #[arg(long)]
        folder: Option<PathBuf>,
    },
    Schedule {
        #[arg(long)]
        folder: Option<String>,
        #[arg(long)]
        frequency: Option<String>,
        #[arg(long)]
        mode: Option<String>,
    },
}


pub(super) fn run(db: &AexusDatabase, output: &Output, action: BackupAction) -> Result<()> {
    match action {
        BackupAction::Merge(args) => active_restore(
            db,
            output,
            args,
            aexus_core::backup::ActiveRestoreMode::Merge,
        )?,
        BackupAction::Replace(args) => active_restore(
            db,
            output,
            args,
            aexus_core::backup::ActiveRestoreMode::Replace,
        )?,
        action @ (BackupAction::Now | BackupAction::RunDue) => {
            let run = run_due_backup(db, matches!(action, BackupAction::Now))?;
            output.emit(&run, || run.outcome.clone())?;
        }
        BackupAction::Export { mode, out } => {
            let m = LibraryBackupMode::from_str_opt(&mode)
                .ok_or_else(|| anyhow!("invalid backup mode: {mode}"))?;
            let manifest = export_library_backup(db, m, &out)?;
            output.emit(&manifest, || {
                format!(
                    "Exported backup {} ({} entries)",
                    manifest.snapshot_id,
                    manifest.entries.len()
                )
            })?;
        }
        BackupAction::Session { .. }
        | BackupAction::Inspect { .. }
        | BackupAction::Restore { .. } => unreachable!(),
        BackupAction::History { folder } => {
            let cfg = load_backup_schedule(db)?;
            let dir = folder.unwrap_or_else(|| PathBuf::from(&cfg.folder));
            let history = list_backup_history(&dir)?;
            let out_json: Vec<_> = history
                .iter()
                .map(|(p, m)| json!({ "path": p, "manifest": m }))
                .collect();
            output.emit(&out_json, || {
                history
                    .iter()
                    .map(|(p, m)| {
                        format!("{}  [{}]  {}", m.created_at, m.snapshot_id, p.display())
                    })
                    .collect::<Vec<_>>()
                    .join("\n")
            })?;
        }
        BackupAction::Schedule {
            folder,
            frequency,
            mode,
        } => {
            let changed = folder.is_some() || frequency.is_some() || mode.is_some();
            let mut cfg = load_backup_schedule(db)?;
            if let Some(f) = folder {
                cfg.folder = f;
            }
            if let Some(freq) = frequency {
                anyhow::ensure!(
                    matches!(
                        freq.as_str(),
                        "manual" | "hourly" | "6h" | "12h" | "daily" | "weekly"
                    ),
                    "invalid backup frequency"
                );
                cfg.frequency = freq;
            }
            if let Some(mode) = mode {
                cfg.mode = LibraryBackupMode::from_str_opt(&mode)
                    .ok_or_else(|| anyhow!("invalid backup mode: {mode}"))?;
            }
            if changed {
                save_backup_schedule(db, &cfg)?;
            }
            output.emit(&cfg, || {
                format!("Backup schedule: {} -> {}", cfg.frequency, cfg.folder)
            })?;
        }
    }
    Ok(())
}

fn active_restore(
    db: &AexusDatabase,
    out: &Output,
    args: ActiveRestoreArgs,
    mode: aexus_core::backup::ActiveRestoreMode,
) -> Result<()> {
    if args.preview {
        let preview = aexus_core::backup::preview_active_restore(db, &args.bundle, mode)?;
        out.emit(&preview, || {
            format!(
                "Package {} · current {}",
                preview.package_digest, preview.current_digest
            )
        })
    } else {
        let report = aexus_core::backup::apply_active_restore(
            db,
            &args.bundle,
            mode,
            args.if_current.as_deref(),
            args.if_package.as_deref(),
        )?;
        out.emit(&report, || {
            format!(
                "Restored {} studies and {} documents; previous database: {}",
                report.study_ids.len(),
                report.document_ids.len(),
                report.previous_database_path.display()
            )
        })
    }
}
