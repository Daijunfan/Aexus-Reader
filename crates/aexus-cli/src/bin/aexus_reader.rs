use aexus_core::backup::{
    export_library_backup, inspect_library_backup, list_backup_history, load_backup_schedule,
    restore_backup_to_directory, save_backup_schedule, LibraryBackupMode,
};
use aexus_core::exporters::{
    export_study_markdown, export_study_opkg, export_study_opml, export_study_svg,
    import_legacy_marginnotes_sqlite, import_study_package, import_xmind_as_study,
};
use aexus_core::import::import_local_document;
use aexus_core::models::*;
use aexus_core::ocr::run_offline_ocr;
use aexus_core::pdf_engine::generate_blank_notebook_pdf;
use aexus_core::preferences::PreferenceCatalog;
use aexus_core::showcase::seed_demo_workspace_if_empty;
use aexus_core::versions::{
    compact_versions, delete_version, list_versions, preview_version_restore, restore_version,
    save_study_version, version_storage_stats,
};
use aexus_core::AexusDatabase;
use aexus_mind::{Sheet, Topic, Workbook};
use aexus_review::{
    compute_review_stats, export_apkg, ApkgExportOptions, FSRSv5Scheduler, ReviewAlgorithm,
    ReviewRating,
};
use anyhow::{anyhow, Result};
use clap::{Parser, Subcommand};
use serde_json::json;
use std::path::PathBuf;

#[derive(Parser)]
#[command(
    name = "aexus-reader",
    version = APP_VERSION,
    about = "Aexus Reader v4 Cross-Platform CLI (macOS & Windows)"
)]
struct Cli {
    #[arg(long, global = true, help = "Path to reader.sqlite database")]
    db: Option<PathBuf>,
    #[arg(short = 'j', long, global = true, help = "Machine-readable JSON output")]
    json: bool,
    #[arg(short = 'q', long, global = true, help = "Quiet output (IDs only)")]
    quiet: bool,
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    Library {
        #[command(subcommand)]
        action: LibraryAction,
    },
    Doc {
        #[command(subcommand)]
        action: DocAction,
    },
    Folder {
        #[command(subcommand)]
        action: FolderAction,
    },
    Study {
        #[command(subcommand)]
        action: StudyAction,
    },
    Excerpt {
        #[command(subcommand)]
        action: ExcerptAction,
    },
    Mindmap {
        #[command(subcommand)]
        action: MindmapAction,
    },
    Review {
        #[command(subcommand)]
        action: ReviewAction,
    },
    Search {
        query: String,
        #[arg(long, default_value_t = 30)]
        limit: usize,
    },
    Export {
        #[command(subcommand)]
        action: ExportAction,
    },
    Import {
        path: PathBuf,
    },
    Versions {
        #[command(subcommand)]
        action: VersionsAction,
    },
    Backup {
        #[command(subcommand)]
        action: BackupAction,
    },
    Settings {
        #[command(subcommand)]
        action: SettingsAction,
    },
    Selftest,
}

#[derive(Subcommand)]
enum LibraryAction {
    Stats,
    List,
    SeedDemo,
}

#[derive(Subcommand)]
enum DocAction {
    Import {
        path: PathBuf,
        #[arg(long)]
        folder: Option<String>,
    },
    List {
        #[arg(long)]
        trashed: bool,
    },
    Info {
        id: String,
    },
    Notebook {
        #[arg(long)]
        title: String,
        #[arg(long, default_value = "ruled")]
        paper: String,
        #[arg(long, default_value_t = 12)]
        pages: usize,
    },
    Ocr {
        image: PathBuf,
    },
    Delete {
        id: String,
        #[arg(long)]
        permanent: bool,
    },
}

#[derive(Subcommand)]
enum FolderAction {
    List,
    Create {
        name: String,
        #[arg(long)]
        parent: Option<String>,
    },
    Delete {
        id: String,
    },
}

#[derive(Subcommand)]
enum StudyAction {
    List,
    Create {
        #[arg(long)]
        title: String,
        #[arg(long)]
        docs: Vec<String>,
    },
    Info {
        id: String,
    },
    Delete {
        id: String,
        #[arg(long)]
        permanent: bool,
    },
}

#[derive(Subcommand)]
enum ExcerptAction {
    List {
        #[arg(long)]
        studyset: Option<String>,
        #[arg(long)]
        doc: Option<String>,
    },
    Create {
        #[arg(long)]
        studyset: String,
        #[arg(long)]
        doc: String,
        #[arg(long, default_value_t = 0)]
        page: i32,
        #[arg(long)]
        text: String,
        #[arg(long, default_value_t = 1)]
        color: i32,
    },
    Delete {
        id: String,
    },
}

#[derive(Subcommand)]
enum MindmapAction {
    Tree {
        #[arg(long)]
        studyset: String,
    },
    Add {
        #[arg(long)]
        studyset: String,
        #[arg(long)]
        title: String,
        #[arg(long)]
        parent: Option<String>,
        #[arg(long, default_value_t = 2)]
        color: i32,
    },
}

#[derive(Subcommand)]
enum ReviewAction {
    Sync {
        #[arg(long)]
        studyset: String,
    },
    Due {
        #[arg(long)]
        studyset: Option<String>,
    },
    Rate {
        card_id: String,
        #[arg(long)]
        rating: String,
    },
    Stats {
        #[arg(long)]
        studyset: Option<String>,
    },
}

#[derive(Subcommand)]
enum ExportAction {
    Markdown {
        #[arg(long)]
        studyset: String,
        #[arg(long)]
        out: PathBuf,
    },
    Opml {
        #[arg(long)]
        studyset: String,
        #[arg(long)]
        out: PathBuf,
    },
    Svg {
        #[arg(long)]
        studyset: String,
        #[arg(long)]
        out: PathBuf,
        #[arg(long)]
        dark: bool,
    },
    Anki {
        #[arg(long)]
        studyset: String,
        #[arg(long)]
        out: PathBuf,
    },
    Opkg {
        #[arg(long)]
        studyset: String,
        #[arg(long)]
        out: PathBuf,
    },
}

#[derive(Subcommand)]
enum VersionsAction {
    List {
        #[arg(long)]
        studyset: Option<String>,
    },
    Save {
        #[arg(long)]
        studyset: String,
        #[arg(long, default_value = "CLI 手动快照")]
        note: String,
    },
    Preview {
        version_id: String,
    },
    Restore {
        version_id: String,
    },
    Delete {
        version_id: String,
    },
    Storage,
    Compact,
}

#[derive(Subcommand)]
enum BackupAction {
    Export {
        #[arg(long, default_value = "full")]
        mode: String,
        #[arg(long)]
        out: PathBuf,
    },
    Inspect {
        bundle: PathBuf,
    },
    Restore {
        bundle: PathBuf,
        #[arg(long)]
        to: PathBuf,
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
    },
}

#[derive(Subcommand)]
enum SettingsAction {
    List,
    Get { key: String },
    Set { key: String, value: String },
}

fn main() {
    let cli = Cli::parse();
    let json_mode = cli.json;
    if let Err(err) = run(cli) {
        if json_mode {
            eprintln!(
                "{}",
                json!({ "ok": false, "exitCode": 1, "error": err.to_string() })
            );
        } else {
            eprintln!("aexus-reader error: {err}");
        }
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Result<()> {
    let db_path = cli.db.unwrap_or_else(AexusDatabase::default_db_path);
    let db = AexusDatabase::open(&db_path)?;

    match cli.command {
        Commands::Library { action } => match action {
            LibraryAction::Stats => {
                let stats = db.library_stats()?;
                print_out(cli.json, cli.quiet, &stats, || {
                    format!(
                        "Documents: {} | StudySets: {} | Excerpts: {} | Flashcards: {} (Due: {}) | Versions: {}",
                        stats.document_count,
                        stats.study_set_count,
                        stats.excerpt_count,
                        stats.flashcard_count,
                        stats.due_flashcard_count,
                        stats.version_count
                    )
                });
            }
            LibraryAction::List => {
                let docs = db.list_documents(false)?;
                let studies = db.list_study_sets(false)?;
                print_out(
                    cli.json,
                    cli.quiet,
                    &json!({ "documents": docs, "studySets": studies }),
                    || format!("{} documents, {} study sets", docs.len(), studies.len()),
                );
            }
            LibraryAction::SeedDemo => {
                let seeded = seed_demo_workspace_if_empty(&db)?;
                print_out(cli.json, cli.quiet, &json!({ "seeded": seeded }), || {
                    if seeded {
                        "Seeded demo workspace".into()
                    } else {
                        "Database not empty; skipped demo seeding".into()
                    }
                });
            }
        },
        Commands::Doc { action } => match action {
            DocAction::Import { path, folder } => {
                let doc = import_local_document(&db, &path, folder)?;
                print_out(cli.json, cli.quiet, &doc, || {
                    if cli.quiet {
                        doc.id.clone()
                    } else {
                        format!("Imported {} ({}) [{} pages]", doc.title, doc.id, doc.page_count)
                    }
                });
            }
            DocAction::List { trashed } => {
                let docs = db.list_documents(trashed)?;
                print_out(cli.json, cli.quiet, &docs, || {
                    docs.iter()
                        .map(|d| format!("{}  [{}]  {}", d.id, d.format.as_str(), d.title))
                        .collect::<Vec<_>>()
                        .join("\n")
                });
            }
            DocAction::Info { id } => {
                let doc = db
                    .get_document(&id)?
                    .ok_or_else(|| anyhow!("document not found: {id}"))?;
                print_out(cli.json, cli.quiet, &doc, || {
                    format!("{} ({}) · {} pages", doc.title, doc.id, doc.page_count)
                });
            }
            DocAction::Notebook {
                title,
                paper,
                pages,
            } => {
                let tmp = tempfile::Builder::new().suffix(".pdf").tempfile()?;
                generate_blank_notebook_pdf(tmp.path(), &paper, pages)?;
                let mut doc = import_local_document(&db, tmp.path(), None)?;
                doc.title = title;
                db.upsert_document(&doc)?;
                print_out(cli.json, cli.quiet, &doc, || {
                    format!("Created notebook '{}' ({}) [{} pages]", doc.title, doc.id, doc.page_count)
                });
            }
            DocAction::Ocr { image } => {
                let res = run_offline_ocr(&image)?;
                print_out(cli.json, cli.quiet, &res, || res.text.clone());
            }
            DocAction::Delete { id, permanent } => {
                if permanent {
                    db.delete_document_permanently(&id)?;
                } else if let Some(mut d) = db.get_document(&id)? {
                    d.is_trashed = true;
                    db.upsert_document(&d)?;
                }
                print_out(
                    cli.json,
                    cli.quiet,
                    &json!({ "ok": true, "id": id, "permanent": permanent }),
                    || format!("Deleted document {id}"),
                );
            }
        },
        Commands::Folder { action } => match action {
            FolderAction::List => {
                let folders = db.list_folders()?;
                print_out(cli.json, cli.quiet, &folders, || {
                    folders
                        .iter()
                        .map(|f| format!("{}  {}", f.id, f.name))
                        .collect::<Vec<_>>()
                        .join("\n")
                });
            }
            FolderAction::Create { name, parent } => {
                let f = CategoryFolder::new(name, parent);
                db.upsert_folder(&f)?;
                print_out(cli.json, cli.quiet, &f, || {
                    if cli.quiet {
                        f.id.clone()
                    } else {
                        format!("Created folder '{}' ({})", f.name, f.id)
                    }
                });
            }
            FolderAction::Delete { id } => {
                db.delete_folder(&id)?;
                print_out(cli.json, cli.quiet, &json!({ "ok": true, "id": id }), || {
                    format!("Deleted folder {id}")
                });
            }
        },
        Commands::Study { action } => match action {
            StudyAction::List => {
                let list = db.list_study_sets(false)?;
                print_out(cli.json, cli.quiet, &list, || {
                    list.iter()
                        .map(|s| format!("{}  {} ({} docs)", s.id, s.title, s.document_ids.len()))
                        .collect::<Vec<_>>()
                        .join("\n")
                });
            }
            StudyAction::Create { title, docs } => {
                let study = StudySet::new(title.clone(), docs);
                db.upsert_study_set(&study)?;
                let sheet = Sheet::new(&title, Topic::new(&title));
                db.save_study_workbook(&study.id, &Workbook::single_sheet(sheet), None)?;
                print_out(cli.json, cli.quiet, &study, || {
                    if cli.quiet {
                        study.id.clone()
                    } else {
                        format!("Created study set '{}' ({})", study.title, study.id)
                    }
                });
            }
            StudyAction::Info { id } => {
                let study = db
                    .get_study_set(&id)?
                    .ok_or_else(|| anyhow!("study set not found: {id}"))?;
                print_out(cli.json, cli.quiet, &study, || {
                    format!("{} ({}) · {} docs", study.title, study.id, study.document_ids.len())
                });
            }
            StudyAction::Delete { id, permanent } => {
                if permanent {
                    db.delete_study_set_permanently(&id)?;
                } else if let Some(mut s) = db.get_study_set(&id)? {
                    s.is_trashed = true;
                    db.upsert_study_set(&s)?;
                }
                print_out(
                    cli.json,
                    cli.quiet,
                    &json!({ "ok": true, "id": id, "permanent": permanent }),
                    || format!("Deleted study set {id}"),
                );
            }
        },
        Commands::Excerpt { action } => match action {
            ExcerptAction::List { studyset, doc } => {
                let list = db.list_excerpts(studyset.as_deref(), doc.as_deref())?;
                print_out(cli.json, cli.quiet, &list, || {
                    list.iter()
                        .map(|e| format!("{}  [P.{}] {}", e.id, e.page_index + 1, e.text))
                        .collect::<Vec<_>>()
                        .join("\n")
                });
            }
            ExcerptAction::Create {
                studyset,
                doc,
                page,
                text,
                color,
            } => {
                let ex = Excerpt::new(studyset, doc, page, text, color);
                db.upsert_excerpt(&ex)?;
                print_out(cli.json, cli.quiet, &ex, || {
                    if cli.quiet {
                        ex.id.clone()
                    } else {
                        format!("Created excerpt {}", ex.id)
                    }
                });
            }
            ExcerptAction::Delete { id } => {
                db.delete_excerpt(&id)?;
                print_out(cli.json, cli.quiet, &json!({ "ok": true, "id": id }), || {
                    format!("Deleted excerpt {id}")
                });
            }
        },
        Commands::Mindmap { action } => match action {
            MindmapAction::Tree { studyset } => {
                let (rev, wb) = db
                    .get_study_workbook(&studyset)?
                    .ok_or_else(|| anyhow!("workbook not found for {studyset}"))?;
                print_out(
                    cli.json,
                    cli.quiet,
                    &json!({ "revision": rev, "workbook": wb }),
                    || {
                        wb.sheets
                            .first()
                            .map(|s| {
                                aexus_mind::serialize_live_code(
                                    s,
                                    aexus_mind::LiveCodeFormat::Markdown,
                                )
                            })
                            .unwrap_or_default()
                    },
                );
            }
            MindmapAction::Add {
                studyset,
                title,
                parent,
                color,
            } => {
                let (rev, mut wb) = db.get_study_workbook(&studyset)?.unwrap_or_else(|| {
                    (
                        0,
                        Workbook::single_sheet(Sheet::new("画布 1", Topic::new("中心主题"))),
                    )
                });
                let mut topic = Topic::new(title);
                topic.set_source_metadata(None, None, None, Some(color));
                let topic_id = topic.id.clone();
                if let Some(sheet) = wb.sheets.first_mut() {
                    let target_parent = parent.unwrap_or_else(|| sheet.root.id.clone());
                    if !sheet.add_child(&target_parent, topic) {
                        return Err(anyhow!("parent topic not found: {target_parent}"));
                    }
                }
                let next_rev = db.save_study_workbook(&studyset, &wb, Some(rev))?;
                print_out(
                    cli.json,
                    cli.quiet,
                    &json!({ "ok": true, "topicId": topic_id, "revision": next_rev }),
                    || {
                        if cli.quiet {
                            topic_id.clone()
                        } else {
                            format!("Added topic {topic_id} (rev {next_rev})")
                        }
                    },
                );
            }
        },
        Commands::Review { action } => match action {
            ReviewAction::Sync { studyset } => {
                let count = db.sync_flashcards_from_study(&studyset)?;
                print_out(
                    cli.json,
                    cli.quiet,
                    &json!({ "ok": true, "synced": count }),
                    || format!("Synced {count} flashcards from study set {studyset}"),
                );
            }
            ReviewAction::Due { studyset } => {
                let due = db.list_flashcards(studyset.as_deref(), Some(now_millis()))?;
                print_out(cli.json, cli.quiet, &due, || {
                    due.iter()
                        .map(|c| format!("{}  [{}] {}", c.id, c.deck_name, c.front_title))
                        .collect::<Vec<_>>()
                        .join("\n")
                });
            }
            ReviewAction::Rate { card_id, rating } => {
                let r = ReviewRating::from_str_opt(&rating)
                    .ok_or_else(|| anyhow!("invalid rating '{rating}' (use 1..4 or again|hard|good|easy)"))?;
                let preview = db.rate_flashcard(&card_id, r, 1500)?;
                print_out(cli.json, cli.quiet, &preview, || {
                    format!(
                        "Rated {} -> next interval: {}",
                        card_id, preview.formatted_interval
                    )
                });
            }
            ReviewAction::Stats { studyset } => {
                let cards = db.list_flashcards(studyset.as_deref(), None)?;
                let logs = db.list_review_logs(studyset.as_deref())?;
                let stats = compute_review_stats(&cards, &logs, now_millis());
                print_out(cli.json, cli.quiet, &stats, || {
                    format!(
                        "Total: {} | Due: {} | Today: {} | Retention: {:.1}% | Streak: {}d",
                        stats.total_cards,
                        stats.due_cards,
                        stats.reviewed_today,
                        stats.retention_rate * 100.0,
                        stats.streak_days
                    )
                });
            }
        },
        Commands::Search { query, limit } => {
            let hits = db.search_full_text(&query, limit)?;
            print_out(cli.json, cli.quiet, &hits, || {
                hits.iter()
                    .map(|h| format!("[{:?}] {} — {}", h.kind, h.title, h.snippet))
                    .collect::<Vec<_>>()
                    .join("\n")
            });
        }
        Commands::Export { action } => match action {
            ExportAction::Markdown { studyset, out } => {
                export_study_markdown(&db, &studyset, &out)?;
                print_out(cli.json, cli.quiet, &json!({ "ok": true, "out": out }), || {
                    format!("Exported Markdown to {}", out.display())
                });
            }
            ExportAction::Opml { studyset, out } => {
                export_study_opml(&db, &studyset, &out)?;
                print_out(cli.json, cli.quiet, &json!({ "ok": true, "out": out }), || {
                    format!("Exported OPML to {}", out.display())
                });
            }
            ExportAction::Svg {
                studyset,
                out,
                dark,
            } => {
                export_study_svg(&db, &studyset, &out, dark)?;
                print_out(cli.json, cli.quiet, &json!({ "ok": true, "out": out }), || {
                    format!("Exported SVG to {}", out.display())
                });
            }
            ExportAction::Anki { studyset, out } => {
                let study = db
                    .get_study_set(&studyset)?
                    .ok_or_else(|| anyhow!("study set not found"))?;
                let cards = db.list_flashcards(Some(&studyset), None)?;
                let n = export_apkg(
                    &cards,
                    &out,
                    &ApkgExportOptions {
                        deck_name: study.title,
                        ..Default::default()
                    },
                )?;
                print_out(
                    cli.json,
                    cli.quiet,
                    &json!({ "ok": true, "cards": n, "out": out }),
                    || format!("Exported {n} cards to {}", out.display()),
                );
            }
            ExportAction::Opkg { studyset, out } => {
                export_study_opkg(&db, &studyset, &out)?;
                print_out(cli.json, cli.quiet, &json!({ "ok": true, "out": out }), || {
                    format!("Exported .opkg to {}", out.display())
                });
            }
        },
        Commands::Import { path } => {
            let ext = path
                .extension()
                .and_then(|s| s.to_str())
                .unwrap_or("")
                .to_ascii_lowercase();
            match ext.as_str() {
                "opkg" | "marginpkg" => {
                    let s = import_study_package(&db, &path)?;
                    print_out(cli.json, cli.quiet, &s, || {
                        format!("Imported study package '{}' ({})", s.title, s.id)
                    });
                }
                "xmind" => {
                    let s = import_xmind_as_study(&db, &path)?;
                    print_out(cli.json, cli.quiet, &s, || {
                        format!("Imported .xmind '{}' ({})", s.title, s.id)
                    });
                }
                "marginnotes" => {
                    let s = import_legacy_marginnotes_sqlite(&db, &path)?;
                    print_out(cli.json, cli.quiet, &s, || {
                        format!("Imported legacy archive '{}' ({})", s.title, s.id)
                    });
                }
                _ => {
                    let d = import_local_document(&db, &path, None)?;
                    print_out(cli.json, cli.quiet, &d, || {
                        format!("Imported document '{}' ({})", d.title, d.id)
                    });
                }
            }
        }
        Commands::Versions { action } => match action {
            VersionsAction::List { studyset } => {
                let list = list_versions(&db, studyset.as_deref())?;
                print_out(cli.json, cli.quiet, &list, || {
                    list.iter()
                        .map(|v| format!("{}  [{}] {} — {}", v.id, v.reason, v.owner_title, v.note))
                        .collect::<Vec<_>>()
                        .join("\n")
                });
            }
            VersionsAction::Save { studyset, note } => {
                let info = save_study_version(&db, &studyset, "manual", &note)?;
                print_out(cli.json, cli.quiet, &info, || {
                    format!("Saved version {} ({} bytes)", info.id, info.size_bytes)
                });
            }
            VersionsAction::Preview { version_id } => {
                let diff = preview_version_restore(&db, &version_id)?;
                print_out(cli.json, cli.quiet, &diff, || diff.summary.clone());
            }
            VersionsAction::Restore { version_id } => {
                let info = restore_version(&db, &version_id)?;
                print_out(cli.json, cli.quiet, &info, || {
                    format!("Restored version {}", info.id)
                });
            }
            VersionsAction::Delete { version_id } => {
                delete_version(&db, &version_id)?;
                print_out(cli.json, cli.quiet, &json!({ "ok": true }), || {
                    format!("Deleted version {version_id}")
                });
            }
            VersionsAction::Storage => {
                let st = version_storage_stats(&db)?;
                print_out(cli.json, cli.quiet, &st, || {
                    format!(
                        "{} versions · {} unique objects · {} bytes",
                        st.version_count, st.unique_object_count, st.deduped_bytes
                    )
                });
            }
            VersionsAction::Compact => {
                let st = compact_versions(&db)?;
                print_out(cli.json, cli.quiet, &st, || {
                    format!("Compacted: {} unique objects · {} bytes", st.unique_object_count, st.deduped_bytes)
                });
            }
        },
        Commands::Backup { action } => match action {
            BackupAction::Export { mode, out } => {
                let m = LibraryBackupMode::from_str_opt(&mode)
                    .ok_or_else(|| anyhow!("invalid backup mode: {mode}"))?;
                let manifest = export_library_backup(&db, m, &out)?;
                print_out(cli.json, cli.quiet, &manifest, || {
                    format!(
                        "Exported backup {} ({} entries)",
                        manifest.snapshot_id,
                        manifest.entries.len()
                    )
                });
            }
            BackupAction::Inspect { bundle } => {
                let manifest = inspect_library_backup(&bundle)?;
                print_out(cli.json, cli.quiet, &manifest, || {
                    format!(
                        "Verified backup {} ({:?}, {} entries)",
                        manifest.snapshot_id,
                        manifest.mode,
                        manifest.entries.len()
                    )
                });
            }
            BackupAction::Restore { bundle, to } => {
                let restored_db = restore_backup_to_directory(&bundle, &to)?;
                print_out(
                    cli.json,
                    cli.quiet,
                    &json!({ "ok": true, "database": restored_db }),
                    || format!("Restored standalone library to {}", restored_db.display()),
                );
            }
            BackupAction::History { folder } => {
                let cfg = load_backup_schedule(&db)?;
                let dir = folder.unwrap_or_else(|| PathBuf::from(&cfg.folder));
                let history = list_backup_history(&dir)?;
                let out_json: Vec<_> = history
                    .iter()
                    .map(|(p, m)| json!({ "path": p, "manifest": m }))
                    .collect();
                print_out(cli.json, cli.quiet, &out_json, || {
                    history
                        .iter()
                        .map(|(p, m)| format!("{}  [{}]  {}", m.created_at, m.snapshot_id, p.display()))
                        .collect::<Vec<_>>()
                        .join("\n")
                });
            }
            BackupAction::Schedule { folder, frequency } => {
                let mut cfg = load_backup_schedule(&db)?;
                if let Some(f) = folder {
                    cfg.folder = f;
                }
                if let Some(freq) = frequency {
                    cfg.frequency = freq;
                }
                save_backup_schedule(&db, &cfg)?;
                print_out(cli.json, cli.quiet, &cfg, || {
                    format!("Backup schedule: {} -> {}", cfg.frequency, cfg.folder)
                });
            }
        },
        Commands::Settings { action } => match action {
            SettingsAction::List => {
                let kv = db.list_all_kv()?;
                let list: Vec<_> = PreferenceCatalog::ALL
                    .iter()
                    .map(|d| {
                        json!({
                            "key": d.key,
                            "category": d.category,
                            "value": kv.get(d.key).map(String::as_str).unwrap_or(d.default_value),
                            "default": d.default_value,
                            "description": d.description
                        })
                    })
                    .collect();
                print_out(cli.json, cli.quiet, &list, || {
                    list.iter()
                        .map(|item| format!("{} = {}", item["key"].as_str().unwrap_or(""), item["value"].as_str().unwrap_or("")))
                        .collect::<Vec<_>>()
                        .join("\n")
                });
            }
            SettingsAction::Get { key } => {
                let val = db
                    .get_kv(&key)?
                    .or_else(|| PreferenceCatalog::default_for(&key).map(|s| s.to_string()))
                    .ok_or_else(|| anyhow!("unknown setting key: {key}"))?;
                print_out(cli.json, cli.quiet, &json!({ "key": key, "value": val }), || val.clone());
            }
            SettingsAction::Set { key, value } => {
                let validated = PreferenceCatalog::validate(&key, &value)?;
                db.set_kv(&key, &validated)?;
                print_out(
                    cli.json,
                    cli.quiet,
                    &json!({ "ok": true, "key": key, "value": validated }),
                    || format!("{key} = {validated}"),
                );
            }
        },
        Commands::Selftest => {
            let tmp_dir = tempfile::tempdir()?;
            let test_db = AexusDatabase::open(tmp_dir.path().join("selftest.sqlite"))?;
            seed_demo_workspace_if_empty(&test_db)?;
            let stats = test_db.library_stats()?;
            let hits = test_db.search_full_text("FSRS", 10)?;
            let scheduler = FSRSv5Scheduler::new(ReviewAlgorithm::Fsrs, 0.90);
            let cards = test_db.list_flashcards(None, None)?;
            let previews = scheduler.preview_all_ratings(&cards[0], None, now_millis());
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
            print_out(cli.json, cli.quiet, &report, || {
                format!("Selftest PASSED: {}", report)
            });
        }
    }
    Ok(())
}

fn print_out<T: serde::Serialize>(
    json_mode: bool,
    quiet: bool,
    val: &T,
    human: impl FnOnce() -> String,
) {
    if json_mode {
        println!("{}", serde_json::to_string_pretty(val).unwrap_or_default());
    } else if quiet {
        let s = human();
        if !s.is_empty() {
            println!("{s}");
        }
    } else {
        println!("{}", human());
    }
}
