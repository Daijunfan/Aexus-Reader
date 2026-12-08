use aexus_core::AexusDatabase;
use aexus_mind::{
    compute_sheet_layout, export_sheet_svg, parse_live_code, read_xmind_file, serialize_live_code,
    write_xmind_file, LiveCodeFormat, Sheet, Skeleton, SvgExportOptions, Topic, Workbook,
    MIND_MAP_THEMES,
};
use anyhow::{anyhow, Result};
use clap::{Parser, Subcommand};
use serde_json::json;
use std::path::PathBuf;

#[derive(Parser)]
#[command(
    name = "aexus-mind",
    version = "4.0.0",
    about = "Aexus Mind — Multi-Skeleton Mind Map & Live Code CLI (macOS & Windows)"
)]
struct Cli {
    #[arg(short = 'j', long, global = true, help = "JSON output")]
    json: bool,
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    Skeletons,
    Themes,
    New {
        #[arg(short = 'o', long)]
        output: PathBuf,
        #[arg(long, default_value = "中心主题")]
        title: String,
        #[arg(long, default_value = "mindmap")]
        skeleton: String,
    },
    Info {
        file: PathBuf,
    },
    Render {
        input: PathBuf,
        #[arg(short = 'o', long)]
        output: PathBuf,
        #[arg(long, default_value = "svg")]
        format: String,
        #[arg(long, default_value = "classic")]
        theme: String,
        #[arg(long)]
        skeleton: Option<String>,
        #[arg(long)]
        dark: bool,
    },
    Study {
        study_id: String,
        #[arg(long)]
        db: Option<PathBuf>,
        #[command(subcommand)]
        action: StudyMindAction,
    },
}

#[derive(Subcommand)]
enum StudyMindAction {
    Status,
    Layout {
        #[arg(long)]
        dark: bool,
    },
    Export {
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
        #[arg(long)]
        if_revision: Option<i64>,
    },
}

fn main() {
    let cli = Cli::parse();
    let json_mode = cli.json;
    if let Err(err) = run(cli) {
        if json_mode {
            println!("{}", json!({ "ok": false, "error": err.to_string() }));
        } else {
            eprintln!("aexus-mind: {err}");
        }
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Result<()> {
    match cli.command {
        Commands::Skeletons => {
            let list: Vec<_> = Skeleton::ALL
                .iter()
                .map(|s| json!({ "key": s.as_key(), "title": s.title_zh(), "tapered": s.supports_tapered_branches() }))
                .collect();
            if cli.json {
                println!("{}", serde_json::to_string_pretty(&list)?);
            } else {
                for s in Skeleton::ALL {
                    println!("{:<24} {}", s.as_key(), s.title_zh());
                }
            }
        }
        Commands::Themes => {
            if cli.json {
                println!("{}", serde_json::to_string_pretty(MIND_MAP_THEMES)?);
            } else {
                for t in MIND_MAP_THEMES {
                    println!("{:<12} {} ({})", t.id, t.name_zh, t.name_en);
                }
            }
        }
        Commands::New {
            output,
            title,
            skeleton,
        } => {
            let mut sheet = Sheet::blank_mind_map(&title, &title);
            if let Some(sk) = Skeleton::from_str_loose(&skeleton) {
                sheet.skeleton = sk;
            }
            let wb = Workbook::single_sheet(sheet);
            write_xmind_file(&wb, &output)?;
            if cli.json {
                println!("{}", json!({ "ok": true, "output": output, "title": title }));
            } else {
                println!("Created {}", output.display());
            }
        }
        Commands::Info { file } => {
            let wb = load_any_workbook(&file)?;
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
                println!("{}", serde_json::to_string_pretty(&summary)?);
            } else {
                for s in &wb.sheets {
                    println!(
                        "Sheet '{}' | skeleton={} | topics={} | words={}",
                        s.title,
                        s.skeleton.as_key(),
                        s.topic_count(),
                        s.word_count()
                    );
                }
            }
        }
        Commands::Render {
            input,
            output,
            format,
            theme,
            skeleton,
            dark,
        } => {
            let mut wb = load_any_workbook(&input)?;
            let sheet = wb
                .sheets
                .first_mut()
                .ok_or_else(|| anyhow!("empty workbook"))?;
            sheet.theme = theme;
            if let Some(sk_str) = skeleton {
                if let Some(sk) = Skeleton::from_str_loose(&sk_str) {
                    sheet.skeleton = sk;
                }
            }
            match format.to_ascii_lowercase().as_str() {
                "svg" => {
                    let svg = export_sheet_svg(
                        sheet,
                        &SvgExportOptions {
                            dark_mode: dark,
                            ..Default::default()
                        },
                    );
                    std::fs::write(&output, svg)?;
                }
                "xmind" => write_xmind_file(&wb, &output)?,
                "md" | "markdown" => {
                    std::fs::write(
                        &output,
                        serialize_live_code(sheet, LiveCodeFormat::Markdown),
                    )?;
                }
                "mmd" | "mermaid" => {
                    std::fs::write(
                        &output,
                        serialize_live_code(sheet, LiveCodeFormat::Mermaid),
                    )?;
                }
                "json" => {
                    let layout = compute_sheet_layout(sheet, dark);
                    std::fs::write(&output, serde_json::to_string_pretty(&layout)?)?;
                }
                other => return Err(anyhow!("unsupported format: {other}")),
            }
            if cli.json {
                println!("{}", json!({ "ok": true, "output": output, "format": format }));
            } else {
                println!("Rendered {} -> {}", input.display(), output.display());
            }
        }
        Commands::Study {
            study_id,
            db,
            action,
        } => {
            let db_path = db.unwrap_or_else(AexusDatabase::default_db_path);
            let database = AexusDatabase::open(&db_path)?;
            match action {
                StudyMindAction::Status => {
                    let (rev, wb) = database
                        .get_study_workbook(&study_id)?
                        .ok_or_else(|| anyhow!("study workbook not found: {study_id}"))?;
                    let payload = json!({
                        "studySetId": study_id,
                        "revision": rev,
                        "sheetCount": wb.sheets.len(),
                        "topics": wb.sheets.iter().map(|s| s.topic_count()).sum::<usize>()
                    });
                    if cli.json {
                        println!("{}", serde_json::to_string_pretty(&payload)?);
                    } else {
                        println!(
                            "Study {} | rev={} | sheets={} | topics={}",
                            study_id,
                            rev,
                            wb.sheets.len(),
                            payload["topics"]
                        );
                    }
                }
                StudyMindAction::Layout { dark } => {
                    let (_, wb) = database
                        .get_study_workbook(&study_id)?
                        .ok_or_else(|| anyhow!("study workbook not found"))?;
                    let sheet = wb.sheets.first().ok_or_else(|| anyhow!("empty workbook"))?;
                    let layout = compute_sheet_layout(sheet, dark);
                    println!("{}", serde_json::to_string_pretty(&layout)?);
                }
                StudyMindAction::Export { format, output } => {
                    let (_, wb) = database
                        .get_study_workbook(&study_id)?
                        .ok_or_else(|| anyhow!("study workbook not found"))?;
                    let sheet = wb.sheets.first().ok_or_else(|| anyhow!("empty workbook"))?;
                    match format.to_ascii_lowercase().as_str() {
                        "xmind" => write_xmind_file(&wb, &output)?,
                        "svg" => {
                            let svg = export_sheet_svg(sheet, &SvgExportOptions::default());
                            std::fs::write(&output, svg)?;
                        }
                        "md" | "markdown" => {
                            std::fs::write(
                                &output,
                                serialize_live_code(sheet, LiveCodeFormat::Markdown),
                            )?;
                        }
                        "mmd" | "mermaid" => {
                            std::fs::write(
                                &output,
                                serialize_live_code(sheet, LiveCodeFormat::Mermaid),
                            )?;
                        }
                        other => return Err(anyhow!("unsupported format: {other}")),
                    }
                    if cli.json {
                        println!("{}", json!({ "ok": true, "output": output }));
                    } else {
                        println!("Exported study mind map to {}", output.display());
                    }
                }
                StudyMindAction::Add {
                    title,
                    parent,
                    if_revision,
                } => {
                    let (rev, mut wb) = database
                        .get_study_workbook(&study_id)?
                        .ok_or_else(|| anyhow!("study workbook not found"))?;
                    let topic = Topic::new(title);
                    let tid = topic.id.clone();
                    if let Some(sheet) = wb.sheets.first_mut() {
                        let pid = parent.unwrap_or_else(|| sheet.root.id.clone());
                        if !sheet.add_child(&pid, topic) {
                            return Err(anyhow!("parent topic not found: {pid}"));
                        }
                    }
                    let next_rev = database.save_study_workbook(
                        &study_id,
                        &wb,
                        if_revision.or(Some(rev)),
                    )?;
                    if cli.json {
                        println!(
                            "{}",
                            json!({ "ok": true, "topicId": tid, "revision": next_rev })
                        );
                    } else {
                        println!("Added topic {tid} (rev {next_rev})");
                    }
                }
            }
        }
    }
    Ok(())
}

fn load_any_workbook(path: &PathBuf) -> Result<Workbook> {
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    match ext.as_str() {
        "xmind" => read_xmind_file(path),
        "md" | "markdown" | "txt" => {
            let code = std::fs::read_to_string(path)?;
            let res = parse_live_code(&code, LiveCodeFormat::Markdown, None);
            Ok(Workbook::single_sheet(res.sheet))
        }
        "mmd" | "mermaid" => {
            let code = std::fs::read_to_string(path)?;
            let res = parse_live_code(&code, LiveCodeFormat::Mermaid, None);
            Ok(Workbook::single_sheet(res.sheet))
        }
        "json" => {
            let s = std::fs::read_to_string(path)?;
            Ok(serde_json::from_str(&s)?)
        }
        _ => read_xmind_file(path),
    }
}
