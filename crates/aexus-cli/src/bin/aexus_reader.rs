#[path = "../reader_commands/ai_broker_client.rs"]
mod ai_broker_client;
#[path = "../reader_commands/ai_guard.rs"]
mod ai_guard;
#[path = "../reader_commands/record_access.rs"]
mod record_access;
#[path = "../reader_commands/command_line.rs"]
mod command_line;
#[path = "../reader_commands/library_cli.rs"]
mod library_cli;
#[path = "../reader_commands/document_cli.rs"]
mod document_cli;
#[path = "../reader_commands/study_cli.rs"]
mod study_cli;
#[path = "../reader_commands/graph_args.rs"]
mod graph_args;
#[path = "../reader_commands/transfer_cli.rs"]
mod transfer_cli;
#[path = "../reader_commands/backup_cli.rs"]
mod backup_cli;
#[path = "../reader_commands/versions_cli.rs"]
mod versions_cli;
#[path = "../reader_commands/ui_cli.rs"]
mod ui_cli;
#[path = "../reader_commands/anki_commands.rs"]
mod anki_commands;
#[path = "../reader_commands/annotations.rs"]
mod annotations;
#[path = "../reader_commands/bench_cli.rs"]
mod bench_cli;
#[path = "../reader_commands/categories.rs"]
mod categories;
#[path = "../reader_commands/collections.rs"]
mod collections;
#[path = "../reader_commands/completion.rs"]
mod completion;
#[path = "../reader_commands/document_import.rs"]
mod document_import;
#[path = "../reader_commands/documents.rs"]
mod documents;
#[path = "../reader_commands/excerpt_merge.rs"]
mod excerpt_merge;
#[path = "../reader_commands/excerpt_text.rs"]
mod excerpt_text;
#[path = "../reader_commands/excerpts.rs"]
mod excerpts;
#[path = "../reader_commands/fold_export.rs"]
mod fold_export;
#[path = "../reader_commands/graph_actions.rs"]
mod graph_actions;
#[path = "../reader_commands/graph_annotations.rs"]
mod graph_annotations;
#[path = "../reader_commands/graph_dispatch.rs"]
mod graph_dispatch;
use graph_dispatch::{all_topics, resolve_topic, verify_linkage};
#[path = "../reader_commands/history.rs"]
mod history;
#[path = "../reader_commands/library_ops.rs"]
mod library_ops;
#[path = "../reader_commands/live.rs"]
mod live;
#[path = "mind/raster.rs"]
mod mind_raster;
#[path = "../reader_commands/native_socket.rs"]
mod native_socket;
#[path = "../reader_commands/notes.rs"]
mod notes;
#[path = "../reader_commands/output.rs"]
mod output;
#[path = "../reader_commands/pdf_commands.rs"]
mod pdf_commands;
#[path = "../reader_commands/review_cli.rs"]
mod review_cli;
#[path = "../reader_commands/route_cli.rs"]
mod route_cli;
#[path = "../reader_commands/scene_cli.rs"]
mod scene_cli;
#[path = "../reader_commands/scoped_export.rs"]
mod scoped_export;
#[path = "../reader_commands/search.rs"]
mod search;
#[path = "../reader_commands/selftest_cli.rs"]
mod selftest_cli;
#[path = "../reader_commands/selftest_probes.rs"]
mod selftest_probes;
#[path = "../reader_commands/source_jump.rs"]
mod source_jump;
#[path = "../reader_commands/study_copy.rs"]
mod study_copy;
#[path = "../reader_commands/study_layout.rs"]
mod study_layout;
#[path = "../reader_commands/study_workspace.rs"]
mod study_workspace;
#[path = "../reader_commands/toc_view.rs"]
mod toc_view;
#[path = "../reader_commands/version_ops.rs"]
mod version_ops;
use aexus_core::backup::{
    export_library_backup, inspect_library_backup, list_backup_history, load_backup_schedule,
    run_due_backup, save_backup_schedule, LibraryBackupMode,
};
use aexus_core::exporters::ImportedNotebookPackage;
use aexus_core::import::import_local_document;
use aexus_core::models::*;
use aexus_core::ocr::run_offline_ocr;
use aexus_core::pdf_engine::generate_blank_notebook_pdf;
use aexus_core::preferences::PreferenceCatalog;
use aexus_core::showcase::seed_demo_workspace_if_empty;
use aexus_core::versions::{
    compact_versions, list_versions, preview_version_restore, restore_version_if_current,
    save_study_version,
};
use aexus_core::AexusDatabase;
use aexus_mind::{Sheet, Topic, Workbook};
use aexus_review::{compute_review_stats, FSRSv5Scheduler, ReviewAlgorithm, ReviewRating};
use anyhow::{anyhow, Context, Result};
use clap::{error::ErrorKind, Subcommand};
use serde_json::json;
use std::collections::{BTreeMap, HashSet};
use std::io::{self, Write};
use std::path::PathBuf;

use output::Output;
use record_access::{
    check_page, destination, document, excerpt, find_folder, merge_known_fields, move_item,
    nonempty, patch_document, patch_study, select, selected_study, study_set,
};
use backup_cli::BackupAction;
use command_line::{Cli, Commands};
use document_cli::DocAction;
use graph_args::{ExcerptAction, FrameAction, GraphAction, LinkAction, MindmapAction, OutlineAction};
use library_cli::{FolderAction, LibraryAction};
use study_cli::StudyAction;
use transfer_cli::{ExportAction, ImportFile};
use ui_cli::{present_surface, reader_preference, SettingsAction, UiAction};
use versions_cli::VersionsAction;

/// The report already contains the failure details in the requested output format.
#[derive(Debug)]
struct ReportedFailure(String);

impl std::fmt::Display for ReportedFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.0)
    }
}
impl std::error::Error for ReportedFailure {}

fn main() {
    use clap::{CommandFactory, FromArgMatches};
    let mut args = std::env::args_os().collect::<Vec<_>>();
    if args
        .get(1)
        .is_some_and(|arg| arg == "__ai-broker-exec")
    {
        std::process::exit(ai_broker_client::run_broker_exec(&args[2..]));
    }
    if (std::env::var_os("AEXUS_AI_BROKER_ADDR").is_some()
        || std::env::var_os("AEXUS_AI_BROKER_SOCK").is_some())
        && std::env::var_os("AEXUS_AI_BROKER_TOKEN").is_some()
        && std::env::var_os("AEXUS_AI_POLICY_FILE").is_none()
    {
        std::process::exit(ai_broker_client::run_broker_exec(&args[1..]));
    }
    // Swift accepts the lowercase short version flag as well as clap’s default.
    for arg in args.iter_mut().skip(1) {
        if arg == "--" {
            break;
        }
        if arg == "-v" {
            *arg = "--version".into();
        }
    }
    let mut command = Cli::command();
    if args.iter().any(|arg| arg == "--no-color") {
        command = command.color(clap::ColorChoice::Never);
    }
    let cli = command
        .try_get_matches_from(args)
        .and_then(|mut matches| Cli::from_arg_matches_mut(&mut matches))
        .unwrap_or_else(|error| {
            let yaml = std::env::args_os().any(|arg| arg == "--yaml");
            let machine = yaml
                || std::env::args_os()
                    .any(|arg| arg == "--json" || arg == "-j" || arg == "--jsonl");
            if machine
                && !matches!(
                    error.kind(),
                    ErrorKind::DisplayHelp | ErrorKind::DisplayVersion
                )
            {
                output::error(yaml, 2, &error.to_string());
                std::process::exit(2);
            }
            error.exit()
        });
    let yaml = cli.yaml;
    let structured = cli.json || cli.jsonl;
    if let Err(err) = run(cli) {
        if err.downcast_ref::<ReportedFailure>().is_some() {
            std::process::exit(1);
        }
        if let Some(denied) = err.downcast_ref::<ai_guard::PolicyDenied>() {
            let detail = denied.to_string();
            if yaml || structured {
                output::policy_denied(yaml, &detail);
            } else {
                eprintln!("{detail}");
            }
            std::process::exit(ai_guard::POLICY_EXIT_CODE);
        }
        if err
            .downcast_ref::<io::Error>()
            .is_some_and(|e| e.kind() == io::ErrorKind::BrokenPipe)
        {
            return;
        }
        let detail = format!("{err:#}");
        if yaml || structured {
            output::error(yaml, 1, &detail);
        } else {
            eprintln!("aexus-reader: {detail}");
        }
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Result<()> {
    ai_guard::init_from_env()?;
    ai_guard::check_command(&cli.command)?;
    let output = Output {
        json: cli.json,
        jsonl: cli.jsonl,
        quiet: cli.quiet,
        yaml: cli.yaml,
    };
    match &cli.command {
        Commands::Doc {
            action: DocAction::Formats,
        } => {
            let rows = aexus_core::document_ops::document_formats();
            return output.emit(&rows, || {
                rows.as_array()
                    .into_iter()
                    .flatten()
                    .map(|item| {
                        format!(
                            "{}  {}",
                            item["fileExtension"].as_str().unwrap_or(""),
                            item["renderingFamily"].as_str().unwrap_or("")
                        )
                    })
                    .collect::<Vec<_>>()
                    .join("\n")
            });
        }
        Commands::Doc {
            action: DocAction::Convert { source, out },
        } => {
            let report = aexus_core::document_ops::convert_document(source, out)?;
            return output.emit(&report, || {
                format!("Converted {} to {}", source.display(), out.display())
            });
        }
        Commands::Export {
            action: ExportAction::Verify { path },
        } => {
            let report = aexus_core::exporters::verify_export_package(path)?;
            return output.emit(&report, || {
                format!(
                    "Verified {} ({})",
                    path.display(),
                    report["packageType"].as_str().unwrap_or("package")
                )
            });
        }
        Commands::UiSnapshot(args) if args.read_only_catalog() => {
            return scene_cli::catalog(&output, args)
        }
        Commands::Completion {
            shell,
            explicit_shell,
        } => {
            let shell = shell
                .as_deref()
                .or(explicit_shell.as_deref())
                .unwrap_or("zsh");
            return completion::script(&output, &shell.to_ascii_lowercase());
        }
        Commands::Complete { words } => return completion::candidates(words),
        _ => {}
    }
    if matches!(&cli.command, Commands::Version) {
        return output.emit(
            &json!({"name": "aexus-reader", "version": APP_VERSION,
            "defaultDatabasePath": AexusDatabase::default_db_path()}),
            || format!("aexus-reader {APP_VERSION}"),
        );
    }
    if let Commands::Selftest(options) = &cli.command {
        return if options.group.is_some() {
            selftest_cli::run(options, &output)
        } else {
            selftest(&output)
        };
    }
    anyhow::ensure!(
        !cli.offline
            || !matches!(&cli.command, Commands::Ui { .. })
            || matches!(
                &cli.command,
                Commands::Ui {
                    action: UiAction::Live(
                        live::UiCommands::VerifyLinkage { .. } | live::UiCommands::Status
                    ) | UiAction::Extended(
                        route_cli::Action::SetTheme { .. }
                            | route_cli::Action::Mode {
                                studyset: Some(_),
                                ..
                            }
                            | route_cli::Action::Split {
                                studyset: Some(_),
                                ..
                            }
                    )
                }
            ),
        "UI presentation requires a running desktop instance"
    );
    if let Commands::Backup { action } = &cli.command {
        match action {
            BackupAction::Session { database } => {
                let path = database
                    .clone()
                    .or_else(|| cli.db.clone())
                    .unwrap_or_else(AexusDatabase::default_db_path);
                let env = aexus_core::backup::library_session_environment(&path)?;
                if output.quiet {
                    return output.emit(&env["AEXUS_READER_DB"], String::new);
                }
                return output.emit(&env, || {
                    env.iter()
                        .map(|(k, v)| format!("{k}={v}"))
                        .collect::<Vec<_>>()
                        .join("\n")
                });
            }
            BackupAction::Inspect { bundle } => {
                let (manifest, digest) =
                    aexus_core::backup::inspect_library_backup_with_digest(bundle)?;
                let mut result = serde_json::to_value(&manifest)?;
                result["packageDigest"] = json!(digest);
                return output.emit(&result, || {
                    format!(
                        "Verified backup {} ({} entries)",
                        manifest.snapshot_id,
                        manifest.entries.len()
                    )
                });
            }
            BackupAction::Restore {
                bundle,
                to,
                if_package,
            } => {
                let path = aexus_core::backup::restore_backup_to_directory_if_package(
                    bundle,
                    to,
                    if_package.as_deref(),
                )?;
                return output.emit(&json!({"ok":true,"database":path}), || {
                    format!("Restored library to {}", path.display())
                });
            }
            _ => {}
        }
    }
    if let Commands::UiSnapshot(args) = cli.command {
        let source = cli.db.unwrap_or_else(AexusDatabase::default_db_path);
        return scene_cli::run_path(&source, &output, args);
    }
    if matches!(&cli.command,Commands::Bench(a) if a.requires_explicit_db()) {
        let source = cli
            .db
            .as_ref()
            .filter(|p| p.is_file())
            .context("bench render requires an explicit existing --db")?;
        if let Commands::Bench(args) = cli.command {
            return bench_cli::render_path(source, &output, args);
        }
        unreachable!();
    }
    native_socket::configure(cli.sock)?;
    let selects_named_host = matches!(
        &cli.command,
        Commands::Study {
            action: StudyAction::Layout(_) | StudyAction::Workspace(_)
        } | Commands::Excerpt {
            action: ExcerptAction::JumpSource(_)
                | ExcerptAction::Create { studyset: Some(_), .. }
                | ExcerptAction::CreateClip { studyset: Some(_), .. }
        } | Commands::Library {
            action: LibraryAction::EmptyTrash { .. }
        }
    ) || matches!(&cli.command, Commands::Excerpt { action: ExcerptAction::Pdf(action) } if action.uses_host())
        || matches!(&cli.command, Commands::Review { action } if action.uses_host())
        || matches!(
            &cli.command,
            Commands::Ui {
                action: UiAction::Extended(
                    route_cli::Action::Mode { .. } | route_cli::Action::Split { .. }
                )
            }
        );
    let selects_named_host = selects_named_host && !cli.offline && native_socket::is_explicit();
    if let Commands::Study {
        action: StudyAction::Layout(args),
    } = &cli.command
    {
        anyhow::ensure!(
            !cli.offline || !args.needs_live_host(),
            "offline layout requires a study set"
        );
    }
    if selects_named_host {
        if let Some(path) = &cli.db {
            anyhow::ensure!(
                path.canonicalize()? == native_socket::database_path()?.canonicalize()?,
                "the requested operation selects different libraries through --db and --sock"
            );
        }
    }
    let requests_host = !cli.offline
        && match &cli.command {
            Commands::Ui { .. } | Commands::Undo | Commands::Redo | Commands::UndoStatus => true,
            Commands::Reader(args) => args.uses_host(),
            _ => selects_named_host,
        };
    let db_path = match cli.db {
        Some(path) => path,
        None if requests_host && native_socket::is_explicit() => native_socket::database_path()?,
        None => AexusDatabase::default_db_path(),
    };
    let db = AexusDatabase::open(&db_path)?;
    if let Some(label) = history::edit_label(&cli.command) {
        db.enable_offline_history(label)?;
    }
    match cli.command {
        Commands::Undo => history::step(&db, &output, "undo", cli.offline)?,
        Commands::Redo => history::step(&db, &output, "redo", cli.offline)?,
        Commands::UndoStatus => history::step(&db, &output, "undo-status", cli.offline)?,
        Commands::Library { action } => library_cli::library(&db, &output, action, cli.offline)?,
        Commands::Doc { action } => document_cli::run(&db, &output, action, cli.stdin)?,
        Commands::Folder { action } => library_cli::folder(&db, &output, action)?,
        Commands::Study { action } => study_cli::run(&db, &output, action, cli.offline)?,
        Commands::Excerpt { action } => excerpts::run(&db, &output, action, cli.offline)?,
        Commands::Mindmap { action } => graph_dispatch::mindmap(&db, &output, action, cli.offline)?,
        Commands::Review { action } => review_cli::run(&db, &output, action, cli.offline)?,
        Commands::Bench(args) => bench_cli::run(&db, &output, args)?,
        Commands::UiSnapshot(_) => unreachable!(),
        Commands::Search(args) => search::run(&db, &output, args)?,
        Commands::Export { action } => transfer_cli::export(&db, &output, action, cli.stdin)?,
        Commands::Import(args) => args.run(&db, &output)?,
        Commands::Versions { action } => versions_cli::run(&db, &output, action)?,
        Commands::Backup { action } => backup_cli::run(&db, &output, action)?,
        Commands::Settings { action } => library_ops::settings(&db, &output, action, cli.stdin)?,
        Commands::Ui { action } => present_surface(&db, &output, action, cli.offline)?,
        Commands::Category { action } => categories::run(&db, &output, action)?,
        Commands::Frame { studyset, action } => {
            graph_annotations::run(&db, &output, studyset.as_deref(), GraphAction::Frame(action))?
        }
        Commands::Link { studyset, action } => {
            graph_annotations::run(&db, &output, studyset.as_deref(), GraphAction::Link(action))?
        }
        Commands::Outline { studyset, action } => {
            graph_dispatch::outline(&db, &output, studyset.as_deref(), action)?
        }
        Commands::Reader(args) => live::reader(&db, &output, args, cli.offline)?,
        Commands::Completion { .. }
        | Commands::Complete { .. }
        | Commands::Selftest(_)
        | Commands::Version => unreachable!(),
    }
    Ok(())
}

fn selftest(output: &Output) -> Result<()> {
    let tmp_dir = tempfile::tempdir()?;
    let test_db = AexusDatabase::open(tmp_dir.path().join("selftest.sqlite"))?;
    seed_demo_workspace_if_empty(&test_db)?;
    let stats = test_db.library_stats()?;
    let hits = test_db.search_full_text("FSRS", 10)?;
    let scheduler = FSRSv5Scheduler::new(ReviewAlgorithm::Fsrs, 0.90);
    let cards = test_db.list_flashcards(None, None)?;
    let card = cards
        .first()
        .ok_or_else(|| anyhow!("selftest produced no review cards"))?;
    let previews = scheduler.preview_all_ratings(card, None, now_millis());
    anyhow::ensure!(
        !hits.is_empty() && previews.len() == 4,
        "search or scheduler selftest failed"
    );
    let backup_out = tmp_dir.path().join("check.aexusbackup");
    let manifest = export_library_backup(&test_db, LibraryBackupMode::Full, &backup_out)?;
    inspect_library_backup(&backup_out)?;
    let report = json!({
        "ok": true,
        "version": APP_VERSION,
        "pdfiumAvailable": aexus_core::pdf_engine::pdfium_available(),
        "documents": stats.document_count,
        "studySets": stats.study_set_count,
        "searchHits": hits.len(),
        "fsrsPreviews": previews.len(),
        "backupEntries": manifest.entries.len()
    });
    output.emit(&report, || format!("Selftest PASSED: {}", report))?;
    Ok(())
}
