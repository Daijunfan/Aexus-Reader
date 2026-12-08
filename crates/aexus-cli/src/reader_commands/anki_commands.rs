use super::*;
use anyhow::{ensure, Context};
use serde_json::Value;
use std::io::Read;
use std::path::Path;

#[derive(clap::Args)]
pub(super) struct ImportArgs {
    pub(super) path: PathBuf,
    #[arg(long)]
    pub(super) folder: Option<String>,
    #[arg(long)]
    pub(super) title: Option<String>,
}

pub(super) fn import(db: &AexusDatabase, output: &Output, args: ImportArgs) -> Result<()> {
    let folder = args
        .folder
        .as_deref()
        .map(|raw| destination(db, raw))
        .transpose()?
        .flatten();
    if let Some(t) = args.title.as_deref() {
        nonempty(t, "study title")?;
    }
    let summary = aexus_core::anki_import::import_apkg(
        db,
        &args.path,
        folder.as_deref(),
        args.title.as_deref(),
    )?;
    if output.quiet {
        return output.emit(&[&summary.study_set_id], String::new);
    }
    output.emit(&summary, || {
        format!(
            "{}  {} cards, {} review logs, {} media",
            summary.study_set_title,
            summary.imported_card_count,
            summary.imported_revlog_count,
            summary.imported_media_count
        )
    })
}

#[derive(clap::Args)]
pub(super) struct ExportArgs {
    #[arg(long,short='s',aliases=["studyset-id","study-set"])]
    studyset: Option<String>,
    #[arg(long, short = 'o', alias = "output")]
    out: PathBuf,
    #[arg(long)]
    deck: Option<String>,
    #[arg(long, alias = "source-deck")]
    filter_deck: Option<String>,
    #[arg(long, alias = "branch")]
    root: Option<String>,
    #[arg(long, alias = "nodes", value_delimiter = ',')]
    selected: Vec<String>,
    #[arg(long,num_args=0..=1,default_missing_value="true",conflicts_with="no_include_scheduling_progress")]
    include_scheduling_progress: Option<bool>,
    #[arg(long)]
    no_include_scheduling_progress: bool,
    #[arg(long,num_args=0..=1,default_missing_value="true",conflicts_with="no_include_review_history")]
    include_review_history: Option<bool>,
    #[arg(long)]
    no_include_review_history: bool,
    #[arg(long,num_args=0..=1,default_missing_value="true",conflicts_with="no_include_media_images")]
    include_media_images: Option<bool>,
    #[arg(long)]
    no_include_media_images: bool,
}

fn piped_study() -> Result<String> {
    fn id(value: &Value) -> Result<&str> {
        match value {
            Value::String(s) => Ok(s),
            Value::Object(map) => ["studyset", "studySetID", "studyset-id", "s", "id"]
                .iter()
                .find_map(|k| map.get(*k).and_then(Value::as_str))
                .context("Input object contains no study set ID"),
            Value::Array(rows) if rows.len() == 1 => id(&rows[0]),
            _ => Err(anyhow!("Expected a single study set ID on stdin")),
        }
    }
    let mut text = String::new();
    std::io::stdin().lock().read_to_string(&mut text)?;
    let s = text.trim();
    ensure!(!s.is_empty(), "No study set ID on stdin");
    let raw = if s.starts_with(['[', '{', '"']) {
        id(&serde_json::from_str(s)?)?.to_owned()
    } else {
        ensure!(
            s.lines().count() == 1,
            "Expected exactly one study set on stdin"
        );
        s.to_owned()
    };
    Ok(nonempty(&raw, "study set ID")?.into())
}

fn scoped_topic(book: &Workbook, raw: &str) -> Result<String> {
    let topics = all_topics(book);
    let aliases = |t: &Topic| {
        [
            Some(t.id.as_str()),
            t.foreign_id.as_deref(),
            t.extras
                .get("aexus.margin.legacyNodeID")
                .and_then(Value::as_str),
        ]
        .into_iter()
        .flatten()
        .map(str::to_owned)
        .collect::<Vec<_>>()
    };
    let source = |t: &Topic| {
        t.extras
            .get("aexus.margin.legacyNodeID")
            .and_then(Value::as_str)
            .unwrap_or(&t.id)
            .to_owned()
    };
    let raw = nonempty(raw, "node selector")?;
    let exact = topics
        .iter()
        .filter(|(_, t)| aliases(t).iter().any(|id| id.eq_ignore_ascii_case(raw)))
        .collect::<Vec<_>>();
    if exact.len() == 1 {
        return Ok(source(exact[0].1));
    }
    ensure!(exact.is_empty(), "Ambiguous node {raw}");
    let lower = raw.to_lowercase();
    let by_prefix = topics
        .iter()
        .filter(|(_, t)| {
            aliases(t)
                .iter()
                .any(|id| id.to_lowercase().starts_with(&lower))
        })
        .collect::<Vec<_>>();
    let hits = if by_prefix.is_empty() {
        topics
            .iter()
            .filter(|(_, t)| t.title.eq_ignore_ascii_case(raw))
            .collect()
    } else {
        by_prefix
    };
    ensure!(hits.len() == 1, "Missing or ambiguous node {raw}");
    Ok(source(hits[0].1))
}

#[derive(clap::Args)]
pub(super) struct OpkgArgs {
    #[command(flatten)]
    export: ExportArgs,
    #[arg(long, num_args=0..=1, default_missing_value="true", conflicts_with="no_include_docs")]
    include_docs: Option<bool>,
    #[arg(long)]
    no_include_docs: bool,
}

#[derive(Clone, Copy)]
enum Package {
    Anki,
    OpenStudy { include_documents: bool },
}

pub(super) fn export(
    db: &AexusDatabase,
    output: &Output,
    args: ExportArgs,
    stdin: bool,
) -> Result<()> {
    export_package(db, output, args, stdin, Package::Anki)
}

pub(super) fn opkg(db: &AexusDatabase, output: &Output, args: OpkgArgs, stdin: bool) -> Result<()> {
    let include_documents = args.include_docs.unwrap_or(false) && !args.no_include_docs;
    export_package(
        db,
        output,
        args.export,
        stdin,
        Package::OpenStudy { include_documents },
    )
}

fn export_package(
    db: &AexusDatabase,
    output: &Output,
    args: ExportArgs,
    stdin: bool,
    package: Package,
) -> Result<()> {
    let key = match (args.studyset, stdin) {
        (Some(k), _) => Some(k),
        (None, true) => Some(piped_study()?),
        (None, false) => None,
    };
    let study = selected_study(db, key.as_deref())?;
    let (root, selected) = if args.root.is_some() || !args.selected.is_empty() {
        let book = db.with_conn(|conn| aexus_core::db::snapshot_study_workbook(conn, &study))?;
        let root = args
            .root
            .as_deref()
            .map(|r| scoped_topic(&book, r))
            .transpose()?;
        let mut selected = std::collections::BTreeSet::new();
        for key in &args.selected {
            selected.insert(scoped_topic(&book, key)?);
        }
        (root, (!selected.is_empty()).then_some(selected))
    } else {
        (None, None)
    };
    let options = aexus_core::exporters::AnkiStudyExportOptions {
        deck_name: args.deck,
        filter_deck_name: args.filter_deck,
        root_node_id: root,
        selected_node_ids: selected.map(|set| set.into_iter().collect()),
        include_scheduling_progress: args
            .include_scheduling_progress
            .unwrap_or(!args.no_include_scheduling_progress),
        include_review_history: args
            .include_review_history
            .unwrap_or(!args.no_include_review_history),
        include_media_images: args
            .include_media_images
            .unwrap_or(!args.no_include_media_images),
        ..Default::default()
    };
    let destination = std::path::absolute(&args.out)?;
    ensure!(
        destination.file_name().is_some(),
        "Missing package file name"
    );
    let dir = destination.parent().unwrap_or(Path::new("."));
    std::fs::create_dir_all(dir)?;
    let resolved = dir
        .canonicalize()?
        .join(destination.file_name().context("Missing file name")?);
    let protected = db
        .db_path
        .canonicalize()
        .unwrap_or_else(|_| db.db_path.clone());
    ensure!(
        resolved != protected && destination.canonicalize().ok().as_ref() != Some(&protected),
        "Cannot replace the open library"
    );
    let (format, mut report, published) = match package {
        Package::Anki => {
            let stage = tempfile::Builder::new()
                .suffix(".apkg")
                .tempfile_in(dir)?
                .into_temp_path();
            let report = aexus_core::exporters::export_study_apkg_with_options(
                db, &study.id, &stage, &options,
            )?;
            let count = report["cardCount"]
                .as_u64()
                .context("Missing Anki card count")?;
            ensure!(count > 0, "No cards available to export");
            std::fs::OpenOptions::new()
                .write(true)
                .open(&stage)?
                .sync_all()?;
            stage.persist(&destination)?;
            ("anki", report, destination)
        }
        Package::OpenStudy { include_documents } => {
            // Core verifies ZIP contents and compares the final destination against every
            // bundled source before it atomically publishes the checked notebook.
            let report = aexus_core::exporters::export_study_opkg_with_options(
                db,
                &study.id,
                &destination,
                include_documents,
                &options,
            )?;
            let published = PathBuf::from(
                report["outputPath"]
                    .as_str()
                    .context("Missing published OPKG path")?,
            );
            ("opkg", report, published)
        }
    };
    let count = report
        .get("cardCount")
        .or_else(|| report.get("ankiCardCount"))
        .and_then(Value::as_u64)
        .context("Missing Anki card count")?;
    if output.quiet {
        return output.emit(&[&published], String::new);
    }
    report["format"] = json!(format);
    report["studySetID"] = json!(study.id);
    report["studySetTitle"] = json!(study.title);
    report["path"] = json!(published);
    report["outputPath"] = json!(published);
    report["cards"] = json!(count);
    if report["itemCount"].is_null() {
        report["itemCount"] = json!(count);
    }
    output.emit(&report, || {
        format!("{count} cards → {}", published.display())
    })
}
