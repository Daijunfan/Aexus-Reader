#[path = "../capture_frame.rs"]
mod capture_frame;
#[path = "mind/catalog.rs"]
mod catalog;
#[path = "mind/clipboard.rs"]
mod clipboard;
#[path = "mind/export.rs"]
mod export;
#[path = "mind/inspection.rs"]
mod inspection;
#[path = "mind/live.rs"]
mod live;
#[path = "mind/open.rs"]
mod open;
#[path = "mind/raster.rs"]
mod raster;
#[path = "mind/sheet_edit.rs"]
mod sheet_edit;
#[path = "mind/showcase.rs"]
mod showcase;
#[path = "mind/standalone.rs"]
mod standalone;
#[path = "mind/topic_edit.rs"]
mod topic_edit;
#[path = "mind/topic_fields.rs"]
mod topic_fields;
#[path = "mind/workbook_commands.rs"]
mod workbook_commands;

use aexus_core::AexusDatabase;
use aexus_mind::{
    layout::compute_sheet_layout_with_resources, parse_live_code, read_xmind_file,
    write_xmind_bytes, LiveCodeFormat, Sheet, Skeleton, Topic, Workbook, MIND_MAP_THEMES,
};
use anyhow::{anyhow, Result};
use clap::{Parser, Subcommand};
use serde_json::json;
use std::io::{Read, Write};
use std::path::Path;
use std::path::PathBuf;
use tempfile::NamedTempFile;
use workbook_commands::{parse_skeleton, select_sheet, Edit};

#[derive(Parser)]
#[command(
    name = "aexus-mind",
    version,
    about = "Aexus Mind — Multi-Skeleton Mind Map & Live Code CLI (macOS & Windows)"
)]
struct Cli {
    #[arg(short = 'j', long, global = true, help = "JSON output")]
    json: bool,
    #[arg(short, long, global = true)]
    quiet: bool,
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Control the currently mounted map and wait for its actual state.
    #[command(visible_aliases = ["mode", "history"])]
    Live(live::Session),
    /// Open an isolated hidden workbook on a named endpoint.
    HeadlessSession(standalone::Headless),
    /// Capture the mounted desktop editor and measured scene bounds.
    UiSnapshot(standalone::Snapshot),
    #[command(flatten)]
    Edit(Edit),
    Revision {
        file: PathBuf,
    },
    Version,
    Templates {
        #[arg(long)]
        category: Option<String>,
        #[arg(long)]
        query: Option<String>,
        #[arg(long)]
        skeleton: Option<String>,
        #[arg(long)]
        recent: bool,
    },
    MarkerCatalog,
    Styles,
    Showcase {
        file: PathBuf,
        #[arg(long)]
        force: bool,
    },
    Open {
        file: PathBuf,
        #[arg(long, conflicts_with = "reveal")]
        app: Option<String>,
        #[arg(long)]
        reveal: bool,
    },
    Template {
        #[command(subcommand)]
        action: TemplateAction,
    },
    Skeletons {
        #[arg(long)]
        details: bool,
    },
    Themes,
    New {
        #[arg(short = 'o', long)]
        output: Option<PathBuf>,
        #[arg(conflicts_with = "output", required_unless_present = "output")]
        file: Option<PathBuf>,
        #[arg(long)]
        force: bool,
        #[arg(long)]
        sheet: Option<String>,
        #[arg(long, default_value = "中心主题")]
        title: String,
        #[arg(long, default_value = "mindmap")]
        skeleton: String,
    },
    Import {
        input: PathBuf,
        #[arg(short = 'o', long)]
        output: PathBuf,
        #[arg(long)]
        format: Option<String>,
        #[arg(long)]
        force: bool,
    },
    Info {
        file: PathBuf,
    },
    Render(RenderOptions),
    Export(RenderOptions),
    Study {
        study_id: String,
        #[arg(long, global = true)]
        if_revision: Option<i64>,
        #[arg(long, global = true)]
        db: Option<PathBuf>,
        #[command(subcommand)]
        action: StudyMindAction,
    },
}

#[derive(clap::Args)]
struct RenderOptions {
    input: Option<PathBuf>,
    #[arg(long = "file", alias = "input", conflicts_with = "stdin")]
    input_file: Option<PathBuf>,
    destination: Option<PathBuf>,
    #[arg(short = 'o', long, conflicts_with = "destination")]
    output: Option<PathBuf>,
    #[arg(long)]
    copy: bool,
    #[arg(long)]
    stdin: bool,
    #[arg(long)]
    format: Option<String>,
    #[arg(long)]
    theme: Option<String>,
    #[arg(long)]
    sheet: Option<String>,
    #[arg(long)]
    lang: Option<String>,
    #[arg(long, visible_alias = "root", alias = "selected")]
    branch: Option<String>,
    #[arg(long)]
    scale: Option<f32>,
    #[arg(long)]
    transparent: bool,
    #[arg(long)]
    force: bool,
    #[arg(long)]
    skeleton: Option<String>,
    #[arg(long)]
    dark: bool,
}

#[derive(Subcommand)]
enum StudyMindAction {
    Status,
    Exec {
        #[command(subcommand)]
        command: BoundCommand,
    },
    Layout {
        #[arg(long)]
        dark: bool,
    },
    Export {
        #[arg(long)]
        sheet: Option<String>,
        #[arg(long, visible_alias = "root", alias = "selected")]
        branch: Option<String>,
        #[arg(long, default_value_t = 1.0)]
        scale: f32,
        #[arg(long)]
        dark: bool,
        #[arg(long)]
        transparent: bool,
        #[arg(long, default_value = "xmind")]
        format: String,
        #[arg(short = 'o', long)]
        output: PathBuf,
    },
    Add {
        #[arg(long)]
        title: String,
        #[arg(long)]
        parent: Option<String>,
    },
}

#[derive(Subcommand)]
enum TemplateAction {
    Show {
        id: String,
    },
    Create {
        id: String,
        file: PathBuf,
        #[arg(long)]
        force: bool,
    },
}

#[derive(Subcommand)]
enum BoundCommand {
    #[command(flatten)]
    Edit(Edit),
    #[command(visible_alias = "render")]
    Export {
        /// The optional alias for the active study workbook.
        input: Option<String>,
        #[arg(short = 'o', long)]
        output: PathBuf,
        #[arg(long)]
        format: Option<String>,
        #[arg(long)]
        sheet: Option<String>,
        #[arg(long, visible_alias = "root", alias = "selected")]
        branch: Option<String>,
        #[arg(long, default_value_t = 1.0)]
        scale: f32,
        #[arg(long)]
        transparent: bool,
        #[arg(long)]
        dark: bool,
    },
}

/// Normalize only command tokens; titles, queries, and filesystem paths remain opaque.
fn normalize_aliases(mut args: Vec<std::ffi::OsString>) -> Vec<std::ffi::OsString> {
    let mut i = 1;
    while args
        .get(i)
        .is_some_and(|v| matches!(v.to_str(), Some("--json" | "-j" | "--quiet" | "-q")))
    {
        i += 1;
    }
    let group = args.get(i).and_then(|v| v.to_str());
    if matches!(group, Some("study" | "live")) {
        i += if group == Some("study") { 2 } else { 1 };
        while let Some(flag) = args.get(i).and_then(|v| v.to_str()) {
            if flag == "exec" {
                i += 1;
                break;
            }
            if matches!(
                flag,
                "--db" | "--if-revision" | "--studyset" | "--sock" | "--socket"
            ) {
                i += 2;
            } else if flag.starts_with("--db=")
                || flag.starts_with("--if-revision=")
                || flag.starts_with("--studyset=")
                || flag.starts_with("--sock=")
                || flag.starts_with("--socket=")
                || matches!(flag, "--json" | "-j" | "--quiet" | "-q")
            {
                i += 1;
            } else {
                return args;
            }
        }
    }
    let pair = (
        args.get(i).and_then(|v| v.to_str()),
        args.get(i + 1).and_then(|v| v.to_str()),
    );
    let alias = match pair {
        (Some("marker"), Some("catalog")) => "marker-catalog",
        (Some("marker"), Some("add")) => "marker-add",
        (Some("marker"), Some("remove")) => "marker-remove",
        (Some("workbook"), Some("template-list")) => "templates",
        (Some("workbook"), Some("create-from-template")) => {
            args[i] = "template".into();
            args[i + 1] = "create".into();
            return args;
        }
        (Some("sheet"), Some("duplicate")) => "sheet-duplicate",
        (Some("structure"), Some("list")) => "structure-list",
        (Some("structure"), Some("set"))
        | (Some("topic" | "node"), Some("structure" | "marker")) => "update",
        (Some("topic" | "node"), Some("fold")) => "collapse",
        (Some("workbook" | "map"), Some("list")) => {
            args[i] = "sheet".into();
            return args;
        }
        (Some("topic" | "node"), Some("filter")) => "search",
        (Some("outline"), Some("export-outline")) => "export",
        (Some("topic" | "node"), Some("detach-floating")) => "detach-floating",
        (
            Some("topic" | "node"),
            Some(
                "edit" | "style" | "note" | "label" | "task" | "link" | "equation" | "image"
                | "callout",
            ),
        ) => "update",
        (Some("topic" | "node"), Some("delete")) => "remove",
        (Some("topic" | "node"), Some("reparent" | "reorder")) => "move",
        (Some("workbook"), Some(command @ ("new" | "info" | "validate" | "open"))) => command,
        _ => return args,
    }
    .to_owned();
    args.splice(i..i + 2, [std::ffi::OsString::from(alias)]);
    args
}

fn main() {
    let args: Vec<_> = std::env::args_os().collect();
    let args = normalize_aliases(args);
    let cli = match Cli::try_parse_from(&args) {
        Ok(cli) => cli,
        Err(err) if args.iter().any(|a| a == "--json" || a == "-j") && err.use_stderr() => {
            println!(
                "{}",
                json!({"ok":false,"code":"invalid_arguments","error":err.to_string()})
            );
            std::process::exit(2);
        }
        Err(err) if !err.use_stderr() && args.iter().any(|a| a == "--json" || a == "-j") => {
            println!("{}", json!({"ok":true,"usage":err.to_string()}));
            return;
        }
        Err(err) => err.exit(),
    };
    let json_mode = cli.json;
    if let Err(err) = run(cli) {
        if json_mode {
            println!(
                "{}",
                json!({ "ok": false, "code": error_code(&err), "error": err.to_string() })
            );
        } else {
            eprintln!("aexus-mind: {err}");
        }
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Result<()> {
    let visible = cli.json || !cli.quiet;
    macro_rules! emit { ($($arg:tt)*) => { if visible { std::println!($($arg)*); } }; }
    let render_code = matches!(&cli.command, Commands::Render(_));
    match cli.command {
        Commands::HeadlessSession(session) => session.run(cli.json, cli.quiet)?,
        Commands::UiSnapshot(options) => {
            let report = options.run()?;
            emit!("{}", serde_json::to_string_pretty(&report)?);
        }
        Commands::Live(session) => {
            let result = session.run()?;
            emit!("{}", serde_json::to_string_pretty(&result)?);
        }
        Commands::Version => {
            if cli.json {
                emit!(
                    "{}",
                    json!({"name":"Aexus Mind CLI","version":env!("CARGO_PKG_VERSION"),"ok":true})
                );
            } else {
                emit!("aexus-mind {}", env!("CARGO_PKG_VERSION"));
            }
        }
        Commands::Template { action } => {
            let id = match &action {
                TemplateAction::Show { id } | TemplateAction::Create { id, .. } => id,
            };
            // Keep the DSL starter IDs accepted by earlier cross-platform releases.
            let native = catalog::template(id);
            let (detail, book, is_native) = match native {
                Ok((detail, book)) => (detail, book, true),
                Err(e) => {
                    let Some(starter) = aexus_mind::LIVE_CODE_TEMPLATES.iter().find(|s| s.id == id)
                    else {
                        return Err(e);
                    };
                    let parsed = parse_live_code(starter.code, starter.format, None);
                    anyhow::ensure!(parsed.warnings.is_empty(), "{}", parsed.warnings.join("; "));
                    (
                        serde_json::to_value(starter)?,
                        Workbook::single_sheet(parsed.sheet),
                        false,
                    )
                }
            };
            match action {
                TemplateAction::Show { .. } => emit!("{}", serde_json::to_string_pretty(&detail)?),
                TemplateAction::Create { id, file, force } => {
                    save_new_workbook(&file, &book, force)?;
                    if is_native {
                        record_templates(&json!({"templateID":id}));
                    }
                    emit!(
                        "{}",
                        json!({"ok":true,"template":id,"file":file,"output":file,"sheets":book.sheets.len()})
                    );
                }
            }
        }
        Commands::Templates {
            category,
            query,
            skeleton,
            recent,
        } => {
            let skeleton = skeleton.as_deref().map(parse_skeleton).transpose()?;
            let list = catalog::templates(category.as_deref(), query.as_deref(), skeleton, recent)?;
            emit!("{}", serde_json::to_string_pretty(&list)?);
        }
        Commands::MarkerCatalog => emit!("{}", serde_json::to_string_pretty(&catalog::markers())?),
        Commands::Styles => emit!("{}", serde_json::to_string_pretty(&catalog::styles())?),
        Commands::Showcase { file, force } => {
            let book = showcase::workbook();
            save_new_workbook(&file, &book, force)?;
            emit!(
                "{}",
                json!({"ok":true,"file":file,"sheets":book.sheets.len(),"topics":book.sheets.iter().map(Sheet::topic_count).sum::<usize>()})
            );
        }
        Commands::Open { file, app, reveal } => {
            open::open(&file, app.as_deref(), reveal)?;
            if cli.json {
                emit!("{}", json!({"ok":true,"file":file,"reveal":reveal}));
            }
        }
        Commands::Revision { file } => {
            let (_, revision) = aexus_core::exporters::open_workbook_file(&file)?;
            if cli.json {
                emit!("{}", json!({"revision":revision,"file":file}));
            } else {
                emit!("{revision}");
            }
        }
        Commands::Edit(edit) => {
            let path = edit
                .source()
                .path()
                .ok_or_else(|| anyhow!("workbook path required"))?;
            let (mut book, revision) = if matches!(extension(path).as_str(), "xmind" | "json") {
                let (book, revision) = aexus_core::exporters::open_workbook_file(path)?;
                (book, Some(revision))
            } else {
                (load_any_workbook(path, None)?, None)
            };
            if let Some(expected) = edit.source().if_file_revision.as_deref() {
                anyhow::ensure!(
                    revision.as_deref() == Some(expected),
                    "revision conflict: stale file revision"
                );
            }
            let source = edit.source();
            let destination = source.output.as_deref().unwrap_or(path);
            let same = destination == path
                || (destination.exists() && path.canonicalize()? == destination.canonicalize()?);
            let copy = if !same {
                Some(OutputTarget::prepare(destination, source.force)?)
            } else {
                None
            };
            let (result, changed) = edit.apply(&mut book)?;
            anyhow::ensure!(
                source.output.is_none()
                    || changed
                    || matches!(edit, Edit::Batch { dry_run: true, .. }),
                "--output requires a mutation"
            );
            if changed {
                topic_fields::sync_topic_resources(&mut book)?;
                inspection::validate(&book, false)?;
                let format = extension(destination);
                anyhow::ensure!(
                    matches!(format.as_str(), "xmind" | "json"),
                    "edit a .xmind or .json workbook to preserve all fields"
                );
                if let Some(target) = copy {
                    let bytes = if format == "xmind" {
                        write_xmind_bytes(&book)?
                    } else {
                        aexus_core::exporters::encode_workbook_json(&book)?
                    };
                    target.write(destination, &bytes)?;
                } else if let Some(revision) = revision {
                    aexus_core::exporters::save_workbook_file(path, &book, &revision)?;
                } else {
                    atomic_write(
                        path,
                        &aexus_core::exporters::encode_workbook_json(&book)?,
                        true,
                    )?;
                }
            }
            if changed {
                record_templates(&result);
            }
            emit!("{}", serde_json::to_string_pretty(&result)?);
        }
        Commands::Skeletons { details } => {
            let list: Vec<_> = Skeleton::ALL
                .iter()
                .map(|s| json!({ "key": s.as_key(), "title": s.title_zh(), "tapered": s.supports_tapered_branches() }))
                .collect();
            if cli.json || details {
                emit!("{}", serde_json::to_string_pretty(&list)?);
            } else {
                for s in Skeleton::ALL {
                    emit!("{:<24} {}", s.as_key(), s.title_zh());
                }
            }
        }
        Commands::Themes => {
            if cli.json {
                emit!("{}", serde_json::to_string_pretty(MIND_MAP_THEMES)?);
            } else {
                for t in MIND_MAP_THEMES {
                    emit!("{:<12} {} ({})", t.id, t.name_zh, t.name_en);
                }
            }
        }
        Commands::New {
            output,
            file,
            force,
            sheet,
            title,
            skeleton,
        } => {
            let output = output
                .or(file)
                .ok_or_else(|| anyhow!("output path required"))?;
            let target = OutputTarget::prepare(&output, force)?;
            let mut sheet = Sheet::blank_mind_map(sheet.as_deref().unwrap_or(&title), &title);
            sheet.skeleton = parse_skeleton(&skeleton)?;
            let wb = Workbook::single_sheet(sheet);
            let bytes = if extension(&output) == "json" {
                aexus_core::exporters::encode_workbook_json(&wb)?
            } else {
                write_xmind_bytes(&wb)?
            };
            target.write(&output, &bytes)?;
            if cli.json {
                emit!(
                    "{}",
                    json!({ "ok": true, "output": output, "title": title })
                );
            } else {
                emit!("Created {}", output.display());
            }
        }
        Commands::Import {
            input,
            output,
            format,
            force,
        } => {
            let target = OutputTarget::prepare(&output, force)?;
            let wb = load_any_workbook(&input, format.as_deref())?;
            let bytes = match extension(&output).as_str() {
                "json" => aexus_core::exporters::encode_workbook_json(&wb)?,
                "xmind" => write_xmind_bytes(&wb)?,
                _ => anyhow::bail!("import destination must be a .xmind or .json workbook"),
            };
            target.write(&output, &bytes)?;
            emit!(
                "{}",
                json!({"ok":true,"output":output,"sheets":wb.sheets.len()})
            );
        }
        Commands::Info { file } => {
            let wb = load_any_workbook(&file, None)?;
            let summary: Vec<_> = wb
                .sheets
                .iter()
                .map(|s| {
                    json!({
                        "id": s.id,
                        "title": s.title,
                        "skeleton": s.skeleton.as_key(),
                        "topics": s.topic_count(),
                        "words": s.word_count()
                    })
                })
                .collect();
            if cli.json {
                emit!(
                    "{}",
                    serde_json::to_string_pretty(
                        &json!({"file":file,"sheetCount":summary.len(),"topicCount":wb.sheets.iter().map(Sheet::topic_count).sum::<usize>(),"sheets":summary})
                    )?
                );
            } else {
                for s in &wb.sheets {
                    emit!(
                        "Sheet '{}' | skeleton={} | topics={} | words={}",
                        s.title,
                        s.skeleton.as_key(),
                        s.topic_count(),
                        s.word_count()
                    );
                }
            }
        }
        Commands::Render(options) | Commands::Export(options) => {
            let RenderOptions {
                input,
                input_file,
                destination,
                copy,
                stdin,
                output,
                format,
                theme,
                sheet,
                lang,
                force,
                skeleton,
                dark,
                branch,
                scale,
                transparent,
            } = options;
            let (input, output) = if stdin {
                anyhow::ensure!(
                    destination.is_none() && (input.is_none() || output.is_none()),
                    "--stdin accepts just one output"
                );
                (PathBuf::from("-"), output.or(input))
            } else if let Some(file) = input_file {
                anyhow::ensure!(
                    destination.is_none() && (input.is_none() || output.is_none()),
                    "use only one input and one output"
                );
                (file, output.or(input))
            } else {
                (
                    input.ok_or_else(|| anyhow!("provide an input or --stdin"))?,
                    output.or(destination),
                )
            };
            anyhow::ensure!(
                output.is_some() || copy,
                "provide --output, a destination path, or --copy"
            );
            let format = format
                .or_else(|| output.as_deref().map(extension).filter(|s| !s.is_empty()))
                .unwrap_or_else(|| if copy { "png" } else { "svg" }.into())
                .to_ascii_lowercase();
            anyhow::ensure!(
                !copy
                    || matches!(
                        format.as_str(),
                        "png" | "svg" | "md" | "markdown" | "mmd" | "mermaid" | "json"
                    ),
                "--copy supports PNG, SVG, Markdown, Mermaid or JSON"
            );
            let target = output
                .as_deref()
                .map(|p| OutputTarget::prepare(p, force))
                .transpose()?;
            let mut wb = load_any_workbook(&input, lang.as_deref())?;
            let idx = select_sheet(&wb, sheet.as_deref())?;
            if let Some(theme) = theme {
                let t = MIND_MAP_THEMES
                    .iter()
                    .find(|t| {
                        t.id.eq_ignore_ascii_case(&theme)
                            || t.name_en.eq_ignore_ascii_case(&theme)
                            || t.name_zh == theme
                    })
                    .ok_or_else(|| anyhow!("unknown theme {theme:?}"))?;
                for sheet in &mut wb.sheets {
                    sheet.apply_theme(t);
                }
            }
            if let Some(key) = skeleton {
                let skeleton = parse_skeleton(&key)?;
                for s in &mut wb.sheets {
                    s.skeleton = skeleton;
                    s.root.skeleton = None;
                }
            }
            let scale = scale.unwrap_or(if matches!(format.as_str(), "png" | "jpg" | "jpeg") {
                2.
            } else {
                1.
            });
            let bytes = export::export(
                &wb,
                idx,
                export::Options {
                    format: &format,
                    dark,
                    transparent,
                    scale,
                    all_sheets: sheet.is_none(),
                    render_code,
                    branch: branch.as_deref(),
                },
            )?;
            if let (Some(target), Some(path)) = (target, output.as_deref()) {
                target.write(path, &bytes)?;
            }
            if copy {
                clipboard::copy(&format, &bytes)?;
            }
            if cli.json {
                emit!(
                    "{}",
                    json!({"ok":true,"output":output,"format":format,"copied":copy})
                );
            } else if let Some(path) = output {
                emit!("Rendered {} -> {}", input.display(), path.display());
            } else {
                emit!("Copied {} to the clipboard", format);
            }
        }
        Commands::Study {
            study_id,
            db,
            if_revision,
            action,
        } => {
            let db_path = db
                .or_else(|| std::env::var_os("AEXUS_READER_DB").map(PathBuf::from))
                .unwrap_or_else(AexusDatabase::default_db_path);
            anyhow::ensure!(
                db_path.is_file(),
                "database not found: {}",
                db_path.display()
            );
            let database = AexusDatabase::open(&db_path)?;
            let (rev, mut wb) = database.load_or_create_workbook(&study_id)?;
            if let Some(expected) = if_revision {
                anyhow::ensure!(
                    rev == expected,
                    "revision conflict: expected {expected}, found {rev}"
                );
            }
            match action {
                StudyMindAction::Exec {
                    command:
                        BoundCommand::Export {
                            input,
                            output,
                            format,
                            sheet,
                            branch,
                            scale,
                            transparent,
                            dark,
                        },
                } => {
                    anyhow::ensure!(
                        input.as_deref().is_none_or(|s| s == "@study"),
                        "expected @study"
                    );
                    let index = select_sheet(&wb, sheet.as_deref())?;
                    let format = format.unwrap_or_else(|| extension(&output));
                    let bytes = export::export(
                        &wb,
                        index,
                        export::Options {
                            format: &format,
                            dark,
                            transparent,
                            scale,
                            all_sheets: sheet.is_none(),
                            render_code: false,
                            branch: branch.as_deref(),
                        },
                    )?;
                    atomic_write(&output, &bytes, false)?;
                    emit!("{}", json!({"ok":true,"output":output,"revision":rev}));
                }
                StudyMindAction::Exec {
                    command: BoundCommand::Edit(command),
                } => {
                    anyhow::ensure!(
                        command.source().if_file_revision.is_none(),
                        "use --if-revision for a study"
                    );
                    anyhow::ensure!(
                        command.source().output.is_none(),
                        "use study export to write a separate file"
                    );
                    if let Some(file) = command.source().path() {
                        anyhow::ensure!(file == Path::new("@study"), "expected @study");
                    }
                    let (value, changed) = command.apply(&mut wb)?;
                    if changed {
                        topic_fields::sync_topic_resources(&mut wb)?;
                    }
                    let revision = if changed {
                        inspection::validate(&wb, false)?;
                        database.enable_offline_history("Edit study mind map")?;
                        database.save_study_workbook(&study_id, &wb, Some(rev))?
                    } else {
                        rev
                    };
                    if changed {
                        record_templates(&value);
                    }
                    emit!(
                        "{}",
                        serde_json::to_string_pretty(&json!({"revision":revision,"result":value}))?
                    );
                }
                StudyMindAction::Status => {
                    let payload = json!({
                        "studySetId": study_id,
                        "revision": rev,
                        "sheetCount": wb.sheets.len(),
                        "topics": wb.sheets.iter().map(|s| s.topic_count()).sum::<usize>()
                    });
                    if cli.json {
                        emit!("{}", serde_json::to_string_pretty(&payload)?);
                    } else {
                        emit!(
                            "Study {} | rev={} | sheets={} | topics={}",
                            study_id,
                            rev,
                            wb.sheets.len(),
                            payload["topics"]
                        );
                    }
                }
                StudyMindAction::Layout { dark } => {
                    let sheet = &wb.sheets[select_sheet(&wb, None)?];
                    let layout = compute_sheet_layout_with_resources(sheet, dark, &wb.resources);
                    emit!("{}", serde_json::to_string_pretty(&layout)?);
                }
                StudyMindAction::Export {
                    format,
                    output,
                    sheet,
                    branch,
                    scale,
                    dark,
                    transparent,
                } => {
                    let index = select_sheet(&wb, sheet.as_deref())?;
                    let bytes = export::export(
                        &wb,
                        index,
                        export::Options {
                            format: &format,
                            dark,
                            transparent,
                            scale,
                            all_sheets: sheet.is_none(),
                            render_code: false,
                            branch: branch.as_deref(),
                        },
                    )?;
                    atomic_write(&output, &bytes, false)?;
                    if cli.json {
                        emit!("{}", json!({ "ok": true, "output": output }));
                    } else {
                        emit!("Exported study mind map to {}", output.display());
                    }
                }
                StudyMindAction::Add { title, parent } => {
                    let topic = Topic::new(title);
                    let tid = topic.id.clone();
                    let index = select_sheet(&wb, None)?;
                    {
                        let sheet = &mut wb.sheets[index];
                        let pid = parent.unwrap_or_else(|| sheet.root.id.clone());
                        if !sheet.add_child(&pid, topic) {
                            return Err(anyhow!("parent topic not found: {pid}"));
                        }
                    }
                    database.enable_offline_history("Add mind map topic")?;
                    let next_rev =
                        database.save_study_workbook(&study_id, &wb, if_revision.or(Some(rev)))?;
                    if cli.json {
                        emit!(
                            "{}",
                            json!({ "ok": true, "topicId": tid, "revision": next_rev })
                        );
                    } else {
                        emit!("Added topic {tid} (rev {next_rev})");
                    }
                }
            }
        }
    }
    Ok(())
}

fn save_new_workbook(path: &Path, book: &Workbook, force: bool) -> Result<()> {
    let target = OutputTarget::prepare(path, force)?;
    inspection::validate(book, false)?;
    let bytes = match extension(path).as_str() {
        "json" => aexus_core::exporters::encode_workbook_json(book)?,
        "xmind" => write_xmind_bytes(book)?,
        _ => anyhow::bail!("workbook output must be .xmind or .json"),
    };
    target.write(path, &bytes)
}

/// Template history is ancillary. Once the workbook has committed, never suggest retrying the edit.
fn record_templates(result: &serde_json::Value) {
    if let Some(id) = result.get("templateID").and_then(serde_json::Value::as_str) {
        if let Err(err) = catalog::record_use(id) {
            eprintln!("could not update recent templates: {err}");
        }
    }
    if let Some(list) = result.get("results").and_then(serde_json::Value::as_array) {
        for row in list {
            record_templates(row);
        }
    }
}

fn error_code(error: &anyhow::Error) -> &'static str {
    if let Some(io) = error.downcast_ref::<std::io::Error>() {
        return if io.kind() == std::io::ErrorKind::NotFound {
            "input_not_found"
        } else {
            "io_error"
        };
    }
    if error.downcast_ref::<serde_json::Error>().is_some() {
        return "decoding_error";
    }
    if error.to_string().contains("revision conflict") {
        return "revision_conflict";
    }
    "input_error"
}

fn extension(path: &Path) -> String {
    path.extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
}

/// A replacement of a previously opened XMind file uses the same revision and
/// OS-level lock as a save from a desktop window. New files publish without clobbering.
enum OutputTarget {
    New,
    Replace,
    ExistingWorkbook(String),
}

impl OutputTarget {
    fn prepare(path: &Path, force: bool) -> Result<Self> {
        if !path.try_exists()? {
            return Ok(Self::New);
        }
        anyhow::ensure!(
            force,
            "{} exists; pass --force to replace it",
            path.display()
        );
        if matches!(extension(path).as_str(), "xmind" | "json") {
            let (_, revision) = aexus_core::exporters::open_workbook_file(path)?;
            return Ok(Self::ExistingWorkbook(revision));
        }
        Ok(Self::Replace)
    }

    fn write(self, path: &Path, bytes: &[u8]) -> Result<()> {
        match self {
            Self::New => atomic_write(path, bytes, false),
            Self::Replace => atomic_write(path, bytes, true),
            Self::ExistingWorkbook(revision) => {
                let book = if extension(path) == "json" {
                    aexus_core::exporters::decode_workbook_json(bytes)?
                } else {
                    aexus_mind::read_xmind_bytes(bytes)?
                };
                aexus_core::exporters::save_workbook_file(path, &book, &revision)?;
                Ok(())
            }
        }
    }
}

fn atomic_write(path: &Path, bytes: &[u8], replace: bool) -> Result<()> {
    let dir = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut tmp = NamedTempFile::new_in(dir)?;
    tmp.write_all(bytes)?;
    tmp.as_file().sync_all()?;
    if replace {
        tmp.persist(path)?;
    } else {
        tmp.persist_noclobber(path)?;
    }
    Ok(())
}

fn load_any_workbook(path: &Path, lang: Option<&str>) -> Result<Workbook> {
    let stdin = path == Path::new("-");
    let ext = extension(path);
    let format = lang
        .unwrap_or(if stdin { "markdown" } else { &ext })
        .to_ascii_lowercase();
    if format == "xmind" || (format.is_empty() && !stdin) {
        return read_xmind_file(path);
    }
    let mut source = String::new();
    if stdin {
        std::io::stdin().read_to_string(&mut source)?;
    } else {
        source = std::fs::read_to_string(path)?;
    }
    let syntax = match format.as_str() {
        "json" => return aexus_core::exporters::decode_workbook_json(source.as_bytes()),
        "opml" | "mm" | "freemind" | "txt" | "text" => {
            return aexus_mind::import_outline(&source, &format)
        }
        "md" | "markdown" => return aexus_mind::parse_markdown_workbook(&source),
        "mmd" | "mermaid" => LiveCodeFormat::Mermaid,
        other => anyhow::bail!("unsupported input format {other}"),
    };
    anyhow::ensure!(!source.trim().is_empty(), "empty input");
    let result = parse_live_code(&source, syntax, None);
    anyhow::ensure!(result.warnings.is_empty(), "{}", result.warnings.join("; "));
    Ok(Workbook::single_sheet(result.sheet))
}
