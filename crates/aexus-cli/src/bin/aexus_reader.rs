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
#[path = "../reader_commands/fold_export.rs"]
mod fold_export;
#[path = "../reader_commands/graph_actions.rs"]
mod graph_actions;
#[path = "../reader_commands/graph_annotations.rs"]
mod graph_annotations;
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
use clap::{error::ErrorKind, Parser, Subcommand};
use serde_json::json;
use std::collections::{BTreeMap, HashSet};
use std::io::{self, Write};
use std::path::PathBuf;

#[derive(Parser)]
#[command(
    name = "aexus-reader",
    version = APP_VERSION,
    about = "Aexus-Reader-cross CLI for macOS and Windows"
)]
struct Cli {
    #[arg(
        long,
        visible_alias = "database",
        global = true,
        help = "Path to reader.sqlite database"
    )]
    db: Option<PathBuf>,
    #[arg(
        long,
        visible_alias = "socket",
        global = true,
        value_name = "NAME",
        help = "Select a named desktop host (or AEXUS_READER_SOCK)."
    )]
    sock: Option<PathBuf>,
    #[arg(
        short = 'j',
        long,
        global = true,
        conflicts_with = "quiet",
        help = "Machine-readable JSON output"
    )]
    json: bool,
    #[arg(short = 'q', long, global = true, help = "Quiet output (IDs only)")]
    quiet: bool,
    #[arg(long, global = true, conflicts_with_all = ["json", "quiet"], help = "Write one compact JSON value per line")]
    jsonl: bool,
    #[arg(long,global=true,conflicts_with_all=["json","jsonl","quiet"],help="Emit block YAML")]
    yaml: bool,
    /// Restrict the command to the on-disk library; live UI operations will be rejected.
    #[arg(long, global = true)]
    offline: bool,
    /// Read a supported command payload from standard input.
    #[arg(long, global = true)]
    stdin: bool,
    /// Disable colored help and diagnostics.
    #[arg(long, global = true)]
    no_color: bool,
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    #[command(visible_aliases=["benchmark"])]
    Bench(bench_cli::Args),
    #[command(visible_aliases=["snapshot","snap"])]
    UiSnapshot(scene_cli::Args),
    #[command(visible_aliases=["lib","shelf"])]
    Library {
        #[command(subcommand)]
        action: LibraryAction,
    },
    #[command(visible_aliases=["document","book","books","docs"])]
    Doc {
        #[command(subcommand)]
        action: DocAction,
    },
    #[command(visible_aliases=["folders"])]
    Folder {
        #[command(subcommand)]
        action: FolderAction,
    },
    #[command(visible_aliases=["studyset","studysets","ss"])]
    Study {
        #[command(subcommand)]
        action: StudyAction,
    },
    #[command(visible_aliases=["ex","excerpts"])]
    Excerpt {
        #[command(subcommand)]
        action: ExcerptAction,
    },
    #[command(visible_aliases=["node","nodes","map","card"])]
    Mindmap {
        #[command(subcommand)]
        action: MindmapAction,
    },
    #[command(visible_aliases=["srs","flashcard"])]
    Review {
        #[command(subcommand)]
        action: ReviewAction,
    },
    #[command(visible_aliases=["find"])]
    Search(search::Args),
    Export {
        #[command(subcommand)]
        action: ExportAction,
    },
    Import(ImportFile),
    #[command(visible_aliases=["version-library"])]
    Versions {
        #[command(subcommand)]
        action: VersionsAction,
    },
    Backup {
        #[command(subcommand)]
        action: BackupAction,
    },
    #[command(visible_aliases=["prefs"])]
    Settings {
        #[command(subcommand)]
        action: SettingsAction,
    },
    /// Control the mounted reader, or address its persisted preferences explicitly.
    #[command(visible_aliases=["reading"])]
    Reader(live::ReaderArgs),
    /// Display or edit the native study workbook's outline.
    #[command(visible_aliases=["outlines"])]
    Outline {
        #[arg(long, global = true)]
        studyset: Option<String>,
        #[command(subcommand)]
        action: OutlineAction,
    },
    #[command(visible_aliases=["app","live","ipc","gui"])]
    Ui {
        #[command(subcommand)]
        action: UiAction,
    },
    #[command(visible_aliases=["categories"])]
    Category {
        #[command(subcommand)]
        action: categories::Action,
    },
    #[command(visible_aliases=["frames"])]
    Frame {
        #[arg(long, global = true)]
        studyset: Option<String>,
        #[command(subcommand)]
        action: FrameAction,
    },
    #[command(visible_aliases=["links"])]
    Link {
        #[arg(long, global = true)]
        studyset: Option<String>,
        #[command(subcommand)]
        action: LinkAction,
    },
    Undo,
    Redo,
    #[command(alias = "history")]
    UndoStatus,
    #[command(alias = "completions")]
    Completion {
        #[arg(value_parser=["bash","zsh","fish"],ignore_case=true,conflicts_with="explicit_shell")]
        shell: Option<String>,
        #[arg(long="shell",value_parser=["bash","zsh","fish"],ignore_case=true)]
        explicit_shell: Option<String>,
    },
    #[command(name = "__complete", hide = true)]
    Complete {
        #[arg(num_args=1..,allow_hyphen_values=true)]
        words: Vec<std::ffi::OsString>,
    },
    Version,
    #[command(visible_aliases=["diagnose","diagnostics"])]
    Selftest(selftest_cli::Options),
}

#[derive(clap::Args)]
struct ImportFile {
    /// Source path or explicit package/outline format followed by the source path.
    first: PathBuf,
    source: Option<PathBuf>,
    #[arg(long, visible_alias = "folder-id")]
    folder: Option<String>,
    #[arg(long)]
    title: Option<String>,
}
impl ImportFile {
    fn run(self, db: &AexusDatabase, out: &Output) -> Result<()> {
        let (path, kind) = if let Some(source) = self.source {
            let raw = self
                .first
                .to_str()
                .context("invalid import format")?
                .to_ascii_lowercase();
            let kind = match raw.as_str() {
                "opml" | "import-opml" => "opml",
                "md" | "markdown" | "import-md" => "markdown",
                "mn4" | "marginnotes" | "import-mn4" => "marginnotes",
                "anki" | "apkg" | "import-anki" | "import-apkg" => "apkg",
                "pkg" | "opkg" | "import-pkg" | "import-opkg" => "package",
                _ => anyhow::bail!("unknown import format {raw}"),
            };
            (source, Some(kind))
        } else {
            (self.first, None)
        };
        import_file(
            db,
            out,
            anki_commands::ImportArgs {
                path,
                folder: self.folder,
                title: self.title,
            },
            kind,
        )
    }
}

#[derive(Subcommand)]
enum UiAction {
    #[command(flatten)]
    Extended(route_cli::Action),
    #[command(flatten)]
    Live(live::UiCommands),
    Present(PresentationTarget),
    #[command(alias = "close")]
    Dismiss(PresentationTarget),
}

#[derive(clap::Args)]
struct PresentationTarget {
    surface: String,
    #[arg(long)]
    studyset: Option<String>,
    #[arg(long)]
    doc: Option<String>,
    #[arg(long)]
    node: Option<String>,
    #[arg(long)]
    folder: Option<String>,
}

#[derive(Subcommand)]
enum LibraryAction {
    #[command(alias = "find")]
    Search(search::Args),
    Stats,
    List(collections::DocumentList),
    Folders {
        #[arg(long)]
        tree: bool,
    },
    Studysets {
        #[arg(long)]
        folder: Option<String>,
        #[arg(long)]
        trash: bool,
    },
    Trash,
    #[command(visible_aliases=["purge-trash","clean-trash"])]
    EmptyTrash,
    RestoreTrash,
    SeedDemo,
    Tags,
}

#[derive(Subcommand)]
enum DocAction {
    Formats,
    Convert {
        source: PathBuf,
        #[arg(short, long, visible_alias = "output")]
        out: PathBuf,
    },
    #[command(flatten)]
    Tags(library_ops::Tags),
    #[command(flatten)]
    Pdf(pdf_commands::Doc),
    #[command(alias = "find")]
    Search(search::Args),
    Note {
        #[arg(long, global = true)]
        studyset: Option<String>,
        #[arg(long, global = true)]
        if_revision: Option<i32>,
        #[command(subcommand)]
        action: notes::Action,
    },
    Annotation {
        #[arg(long, global = true)]
        studyset: Option<String>,
        #[command(subcommand)]
        action: annotations::AnnotationAction,
    },
    Fold {
        #[command(subcommand)]
        action: documents::FoldAction,
    },
    Reorg {
        #[command(subcommand)]
        action: documents::ReorgAction,
    },
    TocAdd {
        id: String,
        #[arg(long)]
        title: String,
        #[arg(long)]
        page: i32,
        #[arg(long)]
        parent: Option<String>,
    },
    TocRename {
        id: String,
        item: String,
        #[arg(long)]
        title: String,
    },
    TocDelete {
        id: String,
        item: String,
    },
    TocIndent {
        id: String,
        item: String,
    },
    TocOutdent {
        id: String,
        item: String,
    },
    TocReset {
        id: String,
    },
    Bookmarks {
        id: String,
    },
    Bookmark {
        id: String,
        #[arg(long)]
        page: Option<i32>,
        #[arg(long)]
        remove: bool,
    },
    Toc {
        id: String,
        #[arg(long, visible_alias = "import-map", requires = "studyset")]
        import_to_mindmap: bool,
        #[arg(long)]
        studyset: Option<String>,
    },
    Rename {
        id: String,
        #[arg(
            required_unless_present = "explicit_title",
            conflicts_with = "explicit_title"
        )]
        title: Option<String>,
        #[arg(long = "title", alias = "name")]
        explicit_title: Option<String>,
    },
    Pin {
        id: String,
        #[arg(long, alias = "pinned")]
        pin: Option<bool>,
    },
    Unpin {
        id: String,
    },
    #[command(alias = "crop")]
    SmartCrop {
        id: String,
        #[arg(long, alias = "enabled")]
        enable: Option<bool>,
    },
    Move {
        id: String,
        #[arg(long)]
        to: String,
    },
    Restore {
        id: String,
    },
    #[command(visible_alias = "add")]
    Import(document_import::Args),
    List(collections::DocumentList),
    Info {
        id: String,
    },
    Notebook {
        #[arg(long)]
        title: String,
        #[arg(long)]
        folder: Option<String>,
        #[arg(long, value_delimiter = ',')]
        tags: Vec<String>,
        #[arg(long, default_value = "ruled")]
        paper: String,
        #[arg(long, default_value_t = 12)]
        pages: usize,
    },
    #[command(name = "ocr-image")]
    Ocr {
        image: PathBuf,
    },
    Delete {
        id: String,
        #[arg(long, alias = "direct")]
        permanent: bool,
    },
}

#[derive(Subcommand)]
enum FolderAction {
    Rename {
        id: String,
        #[arg(
            conflicts_with = "explicit_name",
            required_unless_present = "explicit_name"
        )]
        name: Option<String>,
        #[arg(long = "name", alias = "title")]
        explicit_name: Option<String>,
    },
    Move {
        id: String,
        #[arg(long)]
        to: String,
        #[arg(long = "type")]
        kind: Option<String>,
    },
    List {
        #[arg(long)]
        tree: bool,
    },
    Create {
        #[arg(
            conflicts_with = "explicit_name",
            required_unless_present = "explicit_name"
        )]
        name: Option<String>,
        #[arg(long = "name", alias = "title")]
        explicit_name: Option<String>,
        #[arg(long)]
        icon: Option<String>,
        #[arg(long)]
        order: Option<i32>,
        #[arg(long)]
        parent: Option<String>,
    },
    Delete {
        id: String,
    },
}

#[derive(Subcommand)]
enum StudyAction {
    #[command(flatten)]
    Workspace(study_workspace::Action),
    #[command(flatten)]
    Tags(library_ops::Tags),
    #[command(visible_alias = "set-title")]
    Rename(library_ops::Rename),
    Layout(study_layout::Args),
    #[command(alias = "duplicate")]
    Clone {
        studyset: String,
        #[arg(long, alias = "name")]
        title: Option<String>,
    },
    Merge {
        studies: Vec<String>,
        #[arg(long, aliases = ["studysets", "studyset"], value_delimiter = ',')]
        sources: Vec<String>,
        #[arg(long, alias = "name")]
        title: Option<String>,
    },
    AutoAdd {
        id: Option<String>,
        value: Option<String>,
        #[arg(long, alias = "studyset-id")]
        studyset: Option<String>,
    },
    VerifyLinkage {
        #[arg(long)]
        studyset: Option<String>,
    },
    Restore {
        id: String,
    },
    AttachDoc {
        id: String,
        #[arg(long = "doc", aliases = ["docs", "document"], required = true, value_delimiter = ',')]
        docs: Vec<String>,
        #[arg(long)]
        active: Option<String>,
    },
    DetachDoc {
        id: String,
        #[arg(long = "doc", aliases = ["docs", "document"], required = true, value_delimiter = ',')]
        docs: Vec<String>,
    },
    Move {
        id: String,
        #[arg(long)]
        to: String,
    },
    List {
        #[arg(long)]
        folder: Option<String>,
        #[arg(long, alias = "trashed")]
        trash: bool,
    },
    Create {
        #[arg(long)]
        title: String,
        #[arg(long = "doc", alias = "docs", value_delimiter = ',')]
        docs: Vec<String>,
        #[arg(long)]
        folder: Option<String>,
        #[arg(long)]
        layout: Option<String>,
    },
    Info {
        id: String,
    },
    Delete {
        id: String,
        #[arg(long, alias = "direct")]
        permanent: bool,
    },
}

#[derive(Subcommand)]
enum ExcerptAction {
    CommentAdd(graph_actions::CommentArgs),
    #[command(visible_aliases=["source","locate","goto-source"])]
    JumpSource(source_jump::Args),
    Merge(excerpt_merge::MergeArgs),
    #[command(flatten)]
    Pdf(pdf_commands::ExcerptCmd),
    Cloze(excerpt_text::Cloze),
    Get {
        id: String,
    },
    Color {
        id: String,
        #[arg(
            conflicts_with = "explicit_color",
            required_unless_present = "explicit_color"
        )]
        color: Option<i32>,
        #[arg(long = "color")]
        explicit_color: Option<i32>,
    },
    CreateClip {
        #[arg(long)]
        doc: String,
        #[arg(long)]
        studyset: Option<String>,
        #[arg(long)]
        start_ms: i64,
        #[arg(long)]
        end_ms: i64,
        #[arg(long)]
        text: Option<String>,
        #[arg(long, default_value_t = 0)]
        color: i32,
    },
    ExportClip {
        id: String,
        #[arg(long)]
        out: PathBuf,
    },
    List {
        #[arg(long)]
        studyset: Option<String>,
        #[arg(long)]
        doc: Option<String>,
        #[arg(long)]
        all_scopes: bool,
        #[arg(long,value_parser=clap::value_parser!(i32).range(0..))]
        page: Option<i32>,
        #[arg(long,value_parser=clap::value_parser!(i32).range(0..=15))]
        color: Option<i32>,
        #[arg(long)]
        tag: Option<String>,
        #[arg(long)]
        kind: Option<String>,
    },
    #[command(alias = "create-text")]
    Create {
        #[arg(long)]
        studyset: Option<String>,
        #[arg(long)]
        doc: String,
        #[arg(long, default_value_t = 0)]
        page: i32,
        #[arg(long)]
        text: Option<String>,
        #[arg(
            long,
            help = "Repeat to highlight multiple top-left normalized rectangles"
        )]
        rect: Vec<String>,
        #[arg(long)]
        cloze: Option<String>,
        #[arg(long)]
        add_to_map: Option<bool>,
        #[arg(long, conflicts_with = "add_to_map")]
        auto_node: bool,
        #[arg(long, default_value_t = 0)]
        sheet: usize,
        #[arg(long)]
        parent: Option<String>,
        #[arg(long, default_value_t = 1)]
        color: i32,
    },
    Delete {
        id: String,
    },
}

#[derive(Subcommand)]
enum OutlineAction {
    #[command(flatten)]
    Extended(graph_actions::GraphExtras),
    Get {
        id: String,
    },
    Rename {
        id: String,
        title: String,
    },
    Collapse {
        id: String,
    },
    #[command(visible_alias = "unfold")]
    Expand {
        id: String,
    },
}

#[derive(Subcommand)]
enum FrameAction {
    #[command(visible_alias = "ls")]
    List,
    #[command(visible_alias = "add")]
    Create(graph_annotations::FrameCreate),
    #[command(visible_alias = "rm")]
    Delete { id: String },
}
#[derive(Subcommand)]
enum LinkAction {
    #[command(visible_alias = "ls")]
    List,
    #[command(visible_alias = "add")]
    Create(graph_annotations::LinkCreate),
    #[command(visible_alias = "rm")]
    Delete { id: String },
}

#[derive(Subcommand)]
enum MindmapAction {
    #[command(flatten)]
    Annotation(graph_annotations::Flat),
    #[command(flatten)]
    Extended(graph_actions::GraphExtras),
    #[command(visible_alias = "layout")]
    LayoutMode(study_layout::Args),
    #[command(visible_alias = "node-get")]
    Get {
        id: String,
        #[arg(long)]
        studyset: Option<String>,
    },
    Rename {
        id: String,
        title: String,
        #[arg(long)]
        studyset: Option<String>,
    },
    Collapse {
        id: String,
        #[arg(long)]
        studyset: Option<String>,
    },
    Expand {
        id: String,
        #[arg(long)]
        studyset: Option<String>,
    },
    VerifyLinkage {
        #[arg(long)]
        studyset: Option<String>,
    },
}

#[derive(Subcommand)]
enum ReviewAction {
    #[command(flatten)]
    Extended(review_cli::Action),
    Undo {
        log_id: String,
    },
    Preview {
        card_id: String,
    },
    #[command(visible_alias = "clozes")]
    ClozeList {
        #[arg(long)]
        studyset: Option<String>,
        #[arg(long, short = 'd', visible_alias = "document")]
        doc: Option<String>,
    },
}

#[derive(Subcommand)]
enum ExportAction {
    Verify {
        path: PathBuf,
    },
    #[command(alias = "annotated-pdf")]
    Pdf {
        #[arg(long)]
        doc: Option<String>,
        #[arg(long)]
        studyset: Option<String>,
        #[arg(long, value_parser=["flattened","editable","source"], default_value="flattened")]
        pdf_mode: String,
        #[arg(long, aliases=["page-range", "pdf-range"], default_value="all")]
        pages: String,
        #[arg(long, conflicts_with = "no_margin_column")]
        margin_column: bool,
        #[arg(long)]
        no_margin_column: bool,
        #[arg(long)]
        margin_width: Option<f64>,
        #[arg(long)]
        theme: Option<String>,
        #[arg(long)]
        out: PathBuf,
    },
    #[command(visible_alias = "md")]
    Markdown(scoped_export::Text),
    #[command(visible_alias = "obsidian-md")]
    Obsidian(scoped_export::Text),
    Opml(scoped_export::Text),
    Svg(scoped_export::Image),
    Png(scoped_export::Image),
    Pkg {
        #[arg(long, conflicts_with = "doc", required_unless_present = "doc")]
        studyset: Option<String>,
        #[arg(long)]
        doc: Option<String>,
        #[arg(long)]
        include_docs: bool,
        #[arg(long, conflicts_with = "no_include_history")]
        include_history: bool,
        #[arg(long)]
        no_include_history: bool,
        #[arg(long)]
        out: PathBuf,
    },
    #[command(alias = "import-opkg")]
    ImportPkg(anki_commands::ImportArgs),
    ImportMn4(anki_commands::ImportArgs),
    ImportOpml(anki_commands::ImportArgs),
    #[command(name = "import-md", visible_alias = "import-markdown")]
    ImportMd(anki_commands::ImportArgs),
    #[command(visible_alias = "apkg")]
    Anki(anki_commands::ExportArgs),
    #[command(visible_alias = "import-apkg")]
    ImportAnki(anki_commands::ImportArgs),
    #[command(visible_alias = "openpkg")]
    Opkg(anki_commands::OpkgArgs),
}

#[derive(Subcommand)]
enum VersionsAction {
    Auto {
        value: Option<String>,
    },
    List {
        #[arg(long, conflicts_with = "doc")]
        studyset: Option<String>,
        #[arg(long)]
        doc: Option<String>,
    },
    #[command(visible_alias = "create")]
    Save {
        #[command(flatten)]
        owner: version_ops::Owner,
        #[arg(long, visible_alias = "label", default_value = "")]
        note: String,
    },
    Preview {
        version_id: String,
    },
    Restore {
        version_id: String,
        #[arg(long)]
        if_current: Option<String>,
    },
    #[command(visible_aliases=["remove","clear"])]
    Delete {
        #[command(flatten)]
        owner: version_ops::Owner,
        #[arg(required_unless_present = "all", conflicts_with = "all")]
        version_ids: Vec<String>,
        #[arg(long)]
        all: bool,
    },
    #[command(visible_alias = "usage")]
    Storage(version_ops::Owner),
    Compact,
}

#[derive(clap::Args)]
struct ActiveRestoreArgs {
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
enum BackupAction {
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

#[derive(Subcommand)]
enum SettingsAction {
    List {
        #[arg(long, visible_alias = "group")]
        category: Option<String>,
    },
    Get {
        key: String,
    },
    Set {
        key: String,
        value: Option<String>,
        #[arg(long = "value", conflicts_with = "value")]
        explicit_value: Option<String>,
    },
    Reset {
        key: Option<String>,
        #[arg(long, conflicts_with = "key")]
        all: bool,
    },
}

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
                let record = json!({"ok":false,"exitCode":2,"error":error.to_string()});
                if yaml {
                    let _ = output::yaml(&mut io::stderr().lock(), &record);
                } else {
                    eprintln!("{record}");
                }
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
        if err
            .downcast_ref::<io::Error>()
            .is_some_and(|e| e.kind() == io::ErrorKind::BrokenPipe)
        {
            return;
        }
        let detail = format!("{err:#}");
        if yaml || structured {
            let record = json!({"ok": false, "exitCode": 1, "error": detail});
            if yaml {
                let _ = output::yaml(&mut io::stderr().lock(), &record);
            } else {
                eprintln!("{record}");
            }
        } else {
            eprintln!("aexus-reader: {detail}");
        }
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Result<()> {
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
                    return output.emit(&env["AEXUS_READER_DB"], || String::new());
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
    let layout_selects_host = matches!(
        &cli.command,
        Commands::Study {
            action: StudyAction::Layout(_) | StudyAction::Workspace(_)
        } | Commands::Excerpt {
            action: ExcerptAction::JumpSource(_)
        } | Commands::Library {
            action: LibraryAction::EmptyTrash
        }
    ) || matches!(&cli.command, Commands::Review{action:ReviewAction::Extended(a)} if a.uses_host())
        || matches!(
            &cli.command,
            Commands::Ui {
                action: UiAction::Extended(
                    route_cli::Action::Mode { .. } | route_cli::Action::Split { .. }
                )
            }
        );
    let layout_selects_host = layout_selects_host && !cli.offline && native_socket::is_explicit();
    if let Commands::Study {
        action: StudyAction::Layout(args),
    } = &cli.command
    {
        anyhow::ensure!(
            !cli.offline || !args.needs_live_host(),
            "offline layout requires a study set"
        );
    }
    if layout_selects_host {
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
            Commands::Excerpt {
                action: ExcerptAction::JumpSource(_),
            }
            | Commands::Library {
                action: LibraryAction::EmptyTrash,
            } => layout_selects_host,
            Commands::Review {
                action: ReviewAction::Extended(action),
            } => action.uses_host(),
            Commands::Study {
                action: StudyAction::Layout(_) | StudyAction::Workspace(_),
            } => layout_selects_host,
            _ => false,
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
        Commands::Library { action } => match action {
            LibraryAction::Search(args) => search::run(&db, &output, args)?,
            LibraryAction::Stats => {
                let stats = db.library_stats()?;
                output.emit(&stats, || {
                    format!(
                        "Documents: {} | StudySets: {} | Excerpts: {} | Flashcards: {} (Due: {}) | Versions: {}",
                        stats.document_count,
                        stats.study_set_count,
                        stats.excerpt_count,
                        stats.flashcard_count,
                        stats.due_flashcard_count,
                        stats.version_count
                    )
                })?;
            }
            LibraryAction::EmptyTrash => {
                let (docs, studies) = db.empty_trash()?;
                let n = docs.len() + studies.len();
                let live = if n > 0 {
                    study_workspace::optional_live(&db, cli.offline, "app.reload", json!({}))
                        .ok()
                        .flatten()
                        .is_some()
                } else {
                    false
                };
                let rec = json!({"purgedDocumentIDs":docs,"purgedStudySetIDs":studies,"purgedDocumentCount":docs.len(),"purgedStudySetCount":studies.len(),"ipcSynced":live});
                if output.quiet {
                    output.emit(&n, || n.to_string())?
                } else {
                    output.emit(&rec, || format!("Purged {n} trashed items"))?
                }
            }
            LibraryAction::Trash => collections::trash(&db, &output)?,
            LibraryAction::RestoreTrash => collections::restore(&db, &output)?,
            LibraryAction::Folders { tree } => collections::folders(&db, &output, tree)?,
            LibraryAction::Studysets { folder, trash } => {
                let target = folder.as_deref().map(|f| destination(&db, f)).transpose()?;
                let mut studies = db.list_study_sets(trash)?;
                studies.retain(|study| {
                    study.is_trashed == trash
                        && target.as_ref().is_none_or(|f| &study.folder_id == f)
                });
                output.emit(&studies, || {
                    studies
                        .iter()
                        .map(|s| format!("{}  {}", s.id, s.title))
                        .collect::<Vec<_>>()
                        .join("\n")
                })?;
            }
            LibraryAction::List(args) => {
                let docs = collections::documents(&db, &args)?;
                let studies = db.list_study_sets(false)?;
                output.emit(&json!({ "documents": docs, "studySets": studies }), || {
                    format!("{} documents, {} study sets", docs.len(), studies.len())
                })?;
            }
            LibraryAction::Tags => {
                let docs = db.list_documents(false)?;
                let studies = db.list_study_sets(false)?;
                let doc_ids: HashSet<_> = docs.iter().map(|doc| doc.id.as_str()).collect();
                let study_ids: HashSet<_> = studies.iter().map(|study| study.id.as_str()).collect();
                let excerpts = db.list_excerpts(None, None)?;
                let live = excerpts.iter().filter(|e| {
                    doc_ids.contains(e.document_id.as_str())
                        && (e.study_set_id.is_empty()
                            || study_ids.contains(e.study_set_id.as_str()))
                });
                let mut counts = BTreeMap::<&str, usize>::new();
                for tags in docs
                    .iter()
                    .map(|d| &d.tags)
                    .chain(studies.iter().map(|s| &s.tags))
                    .chain(live.map(|e| &e.tags))
                {
                    for tag in tags.iter().collect::<HashSet<_>>() {
                        *counts.entry(tag.as_str()).or_default() += 1;
                    }
                }
                let rows: Vec<_> = counts
                    .iter()
                    .map(|(tag, count)| json!({"tag":tag, "count":count}))
                    .collect();
                output.emit(&rows, || {
                    counts
                        .iter()
                        .map(|(tag, count)| format!("{tag}  {count}"))
                        .collect::<Vec<_>>()
                        .join("\n")
                })?;
            }
            LibraryAction::SeedDemo => {
                let seeded = seed_demo_workspace_if_empty(&db)?;
                output.emit(&json!({ "seeded": seeded }), || {
                    if seeded {
                        "Seeded demo workspace".into()
                    } else {
                        "Database not empty; skipped demo seeding".into()
                    }
                })?;
            }
        },
        Commands::Doc { action } => match action {
            DocAction::Formats | DocAction::Convert { .. } => unreachable!(),
            DocAction::Tags(action) => library_ops::tags(&db, &output, false, action)?,
            DocAction::Pdf(action) => pdf_commands::doc(&db, &output, action)?,
            DocAction::Search(args) => search::run(&db, &output, args)?,
            DocAction::Note {
                studyset,
                if_revision,
                action,
            } => notes::run(&db, &output, studyset.as_deref(), if_revision, action)?,
            DocAction::Annotation { studyset, action } => {
                annotations::run(&db, &output, studyset.as_deref(), action)?
            }
            DocAction::Fold { action } => documents::fold(&db, &output, action)?,
            DocAction::Reorg { action } => documents::reorg(&db, &output, action, cli.stdin)?,
            DocAction::TocAdd {
                id,
                title,
                page,
                parent,
            } => documents::toc(
                &db,
                &output,
                &id,
                documents::TocEdit::Add {
                    title,
                    page,
                    parent,
                },
            )?,
            DocAction::TocRename { id, item, title } => documents::toc(
                &db,
                &output,
                &id,
                documents::TocEdit::Rename { item, title },
            )?,
            DocAction::TocDelete { id, item } => {
                documents::toc(&db, &output, &id, documents::TocEdit::Delete(item))?
            }
            DocAction::TocIndent { id, item } => {
                documents::toc(&db, &output, &id, documents::TocEdit::Indent(item))?
            }
            DocAction::TocOutdent { id, item } => {
                documents::toc(&db, &output, &id, documents::TocEdit::Outdent(item))?
            }
            DocAction::TocReset { id } => {
                documents::toc(&db, &output, &id, documents::TocEdit::Reset)?
            }
            DocAction::Bookmarks { id } => {
                let doc = document(&db, &id, false)?;
                let mut pages = doc.bookmarks.clone();
                pages.sort_unstable();
                let items: Vec<_> = pages
                    .iter()
                    .map(|p| json!({"documentID":doc.id,"pageIndex":p,"pageNumber":p+1}))
                    .collect();
                output.emit(&items, || {
                    pages
                        .iter()
                        .map(i32::to_string)
                        .collect::<Vec<_>>()
                        .join("\n")
                })?;
            }
            DocAction::Bookmark { id, page, remove } => {
                let doc = document(&db, &id, false)?;
                let page = page.unwrap_or(doc.current_page);
                check_page(&doc, page)?;
                let mut pages = doc.bookmarks.clone();
                if remove {
                    pages.retain(|p| *p != page);
                } else if !pages.contains(&page) {
                    pages.push(page);
                    pages.sort_unstable();
                }
                let changed = pages != doc.bookmarks;
                if changed {
                    patch_document(&db, &doc, json!({"bookmarks":pages}))?;
                }
                let updated = db
                    .get_document(&doc.id)?
                    .ok_or_else(|| anyhow!("document disappeared"))?;
                output.emit(&updated, || format!("{}: {pages:?}", doc.title))?;
            }
            DocAction::Toc {
                id,
                import_to_mindmap,
                studyset,
            } => toc_view::run(
                &db,
                &output,
                &id,
                studyset.as_deref().filter(|_| import_to_mindmap),
            )?,
            DocAction::Pin { id, pin } => {
                let doc = document(&db, &id, false)?;
                let pin = pin.unwrap_or(!doc.is_pinned);
                patch_document(&db, &doc, json!({"isPinned":pin}))?;
                output.emit(&db.get_document(&doc.id)?, || {
                    format!("{} pinned={pin}", doc.title)
                })?;
            }
            DocAction::Unpin { id } => {
                let doc = document(&db, &id, false)?;
                patch_document(&db, &doc, json!({"isPinned":false}))?;
                output.emit(&db.get_document(&doc.id)?, || {
                    format!("{} unpinned", doc.title)
                })?;
            }
            DocAction::SmartCrop { id, enable } => {
                let doc = document(&db, &id, false)?;
                let enabled = enable.unwrap_or(!doc.smart_crop_enabled);
                patch_document(&db, &doc, json!({"smartCropEnabled":enabled}))?;
                output.emit(&db.get_document(&doc.id)?, || {
                    format!("Smart crop {enabled}")
                })?;
            }
            DocAction::Rename {
                id,
                title,
                explicit_title,
            } => {
                let doc = document(&db, &id, false)?;
                let value = explicit_title.or(title).unwrap_or_default();
                let title = nonempty(&value, "title")?;
                patch_document(&db, &doc, json!({"title":title}))?;
                output.emit(&json!({"id":doc.id, "title":title}), || title.to_string())?;
            }
            DocAction::Move { id, to } => {
                let doc = document(&db, &id, false)?;
                let dest = destination(&db, &to)?;
                patch_document(&db, &doc, json!({"folderID":dest}))?;
                output.emit(&json!({"id":doc.id, "folderID":dest}), || doc.title.clone())?;
            }
            DocAction::Restore { id } => {
                let doc = document(&db, &id, true)?;
                anyhow::ensure!(doc.is_trashed, "document is not in trash");
                patch_document(&db, &doc, json!({"isTrashed":false}))?;
                output.emit(&json!({"id":doc.id,"restored":true}), || doc.title.clone())?;
            }
            DocAction::Import(a) => document_import::run(&db, &output, a)?,
            DocAction::List(args) => {
                let docs = collections::documents(&db, &args)?;
                output.emit(&docs, || {
                    docs.iter()
                        .map(|d| format!("{}  [{}]  {}", d.id, d.format.as_str(), d.title))
                        .collect::<Vec<_>>()
                        .join("\n")
                })?;
            }
            DocAction::Info { id } => {
                let doc = document(&db, &id, true)?;
                output.emit(&doc, || {
                    format!("{} ({}) · {} pages", doc.title, doc.id, doc.page_count)
                })?;
            }
            DocAction::Notebook {
                title,
                folder,
                tags,
                paper,
                pages,
            } => {
                nonempty(&title, "title")?;
                anyhow::ensure!(
                    matches!(paper.as_str(), "blank" | "dotted" | "grid" | "ruled"),
                    "unknown paper style: {paper}"
                );
                anyhow::ensure!((1..=500).contains(&pages), "pages must be 1..=500");
                let staging = tempfile::tempdir()?;
                let tmp = staging.path().join("notebook.pdf");
                generate_blank_notebook_pdf(&tmp, &paper, pages)?;
                let folder = folder
                    .as_deref()
                    .map(|id| destination(&db, id))
                    .transpose()?
                    .flatten();
                let doc = aexus_core::import::import_local_document_with_options(
                    &db,
                    &tmp,
                    folder,
                    Some(&title),
                    &tags,
                    None,
                )?;
                output.emit(&doc, || {
                    format!(
                        "Created notebook '{}' ({}) [{} pages]",
                        doc.title, doc.id, doc.page_count
                    )
                })?;
            }
            DocAction::Ocr { image } => {
                let res = run_offline_ocr(&image)?;
                output.emit(&res, || res.text.clone())?;
            }
            DocAction::Delete { id, permanent } => {
                let doc = document(&db, &id, true)?;
                let id = doc.id.clone();
                if permanent {
                    db.delete_document_permanently(&id)?;
                } else {
                    patch_document(&db, &doc, json!({"isTrashed":true}))?;
                }
                output.emit(
                    &json!({ "ok": true, "id": id, "permanent": permanent }),
                    || format!("Deleted document {id}"),
                )?;
            }
        },
        Commands::Folder { action } => match action {
            FolderAction::Rename {
                id,
                name,
                explicit_name,
            } => {
                let name = explicit_name.or(name).unwrap_or_default();
                let mut folder = find_folder(&db, &id)?;
                folder.name = nonempty(&name, "folder name")?.to_string();
                db.upsert_folder(&folder)?;
                output.emit(&folder, || folder.name.clone())?;
            }
            FolderAction::Move { id, to, kind } => {
                let moved = move_item(&db, &id, &to, kind.as_deref())?;
                output.emit(&moved, || format!("Moved {}", moved["id"]))?;
            }
            FolderAction::List { tree } => collections::folders(&db, &output, tree)?,
            FolderAction::Create {
                name,
                explicit_name,
                icon,
                order,
                parent,
            } => {
                let name = explicit_name.or(name).unwrap_or_default();
                let parent = parent.map(|p| destination(&db, &p)).transpose()?.flatten();
                let mut f = CategoryFolder::new(nonempty(&name, "folder name")?, parent);
                if let Some(icon) = icon {
                    f.icon_name = nonempty(&icon, "folder icon")?.to_owned();
                }
                f.sort_order = match order {
                    Some(value) => value,
                    None => i32::try_from(db.list_folders()?.len())?,
                };
                db.upsert_folder(&f)?;
                output.emit(&f, || {
                    if cli.quiet {
                        f.id.clone()
                    } else {
                        format!("Created folder '{}' ({})", f.name, f.id)
                    }
                })?;
            }
            FolderAction::Delete { id } => {
                let id = find_folder(&db, &id)?.id;
                db.delete_folder(&id)?;
                output.emit(&json!({ "ok": true, "id": id }), || {
                    format!("Deleted folder {id}")
                })?;
            }
        },
        Commands::Study { action } => match action {
            StudyAction::Workspace(action) => {
                study_workspace::run(&db, &output, action, cli.offline)?
            }
            StudyAction::Tags(action) => library_ops::tags(&db, &output, true, action)?,
            StudyAction::Rename(args) => library_ops::rename(&db, &output, args)?,
            StudyAction::Layout(args) => study_layout::run(&db, &output, args, !cli.offline)?,
            StudyAction::Clone { studyset, title } => {
                let result = study_copy::copy_studies(&db, &[studyset], title.as_deref(), true)?;
                output.emit(&result, || {
                    format!("Created {}", result["studySet"]["title"])
                })?;
            }
            StudyAction::Merge {
                mut studies,
                sources,
                title,
            } => {
                studies.extend(sources);
                let result = study_copy::copy_studies(&db, &studies, title.as_deref(), false)?;
                output.emit(&result, || {
                    format!(
                        "Merged {} source studies into {}",
                        studies.len(),
                        result["studySet"]["title"]
                    )
                })?;
            }
            StudyAction::Restore { id } => {
                let study = study_set(&db, &id, true)?;
                anyhow::ensure!(study.is_trashed, "study set is not in trash");
                patch_study(&db, &study, json!({"isTrashed":false}))?;
                output.emit(&json!({"id":study.id,"restored":true}), || {
                    study.title.clone()
                })?;
            }
            StudyAction::VerifyLinkage { studyset } => {
                verify_linkage(&db, &output, &selected_study(&db, studyset.as_deref())?)?;
            }
            StudyAction::AutoAdd {
                id,
                mut value,
                studyset,
            } => {
                let first_is_action = id
                    .as_deref()
                    .is_some_and(|s| matches!(s, "toggle" | "on" | "off" | "true" | "false"));
                anyhow::ensure!(
                    !(first_is_action && value.is_some()),
                    "multiple auto-add states"
                );
                let positional = if first_is_action {
                    value = id;
                    None
                } else {
                    id
                };
                anyhow::ensure!(
                    positional.is_none() || studyset.is_none(),
                    "choose one study set"
                );
                let study = selected_study(&db, studyset.as_deref().or(positional.as_deref()))?;
                let enabled = match value.as_deref() {
                    None => study.auto_add_to_mind_map,
                    Some("toggle") => !study.auto_add_to_mind_map,
                    Some("on" | "true") => true,
                    Some("off" | "false") => false,
                    Some(_) => anyhow::bail!("auto-add accepts on, off or toggle"),
                };
                if value.is_some() {
                    patch_study(&db, &study, json!({"autoAddToMindMap":enabled}))?;
                }
                output.emit(&json!({"id":study.id,"autoAddToMindMap":enabled}), || {
                    enabled.to_string()
                })?;
            }
            StudyAction::AttachDoc { id, docs, active } => {
                let study = study_set(&db, &id, false)?;
                let mut ids = study.document_ids.clone();
                for token in docs {
                    let doc = document(&db, &token, false)?;
                    if !ids.contains(&doc.id) {
                        ids.push(doc.id);
                    }
                }
                let active = match active {
                    Some(token) => {
                        let doc = document(&db, &token, false)?;
                        anyhow::ensure!(
                            ids.contains(&doc.id),
                            "active document must belong to the study"
                        );
                        Some(doc.id)
                    }
                    None => study
                        .active_document_id
                        .clone()
                        .or_else(|| ids.first().cloned()),
                };
                patch_study(
                    &db,
                    &study,
                    json!({"documentIDs":ids, "activeDocumentID":active}),
                )?;
                output.emit(&db.get_study_set(&study.id)?, || {
                    format!("{} documents", ids.len())
                })?;
            }
            StudyAction::DetachDoc { id, docs } => {
                let study = study_set(&db, &id, false)?;
                let documents = db.list_documents(true)?;
                let mut removed = HashSet::new();
                for token in docs {
                    let index = select(
                        &token,
                        study.document_ids.iter().map(|id| {
                            let title = documents
                                .iter()
                                .find(|d| &d.id == id)
                                .map(|d| d.title.as_str())
                                .unwrap_or("");
                            (id.as_str(), title)
                        }),
                        "mounted document",
                    )?;
                    removed.insert(study.document_ids[index].clone());
                }
                let ids: Vec<_> = study
                    .document_ids
                    .iter()
                    .filter(|id| !removed.contains(*id))
                    .collect();
                let active = study
                    .active_document_id
                    .as_ref()
                    .filter(|id| !removed.contains(*id))
                    .or_else(|| ids.first().copied());
                patch_study(
                    &db,
                    &study,
                    json!({"documentIDs":ids, "activeDocumentID":active}),
                )?;
                output.emit(&db.get_study_set(&study.id)?, || {
                    format!("{} documents", ids.len())
                })?;
            }
            StudyAction::Move { id, to } => {
                let row = move_item(&db, &id, &to, Some("studyset"))?;
                output.emit(&row, || row.to_string())?;
            }
            StudyAction::List { folder, trash } => {
                let wanted_folder = folder.map(|token| destination(&db, &token)).transpose()?;
                let mut list = db.list_study_sets(trash)?;
                list.retain(|s| {
                    s.is_trashed == trash
                        && wanted_folder.as_ref().is_none_or(|id| &s.folder_id == id)
                });
                output.emit(&list, || {
                    list.iter()
                        .map(|s| format!("{}  {} ({} docs)", s.id, s.title, s.document_ids.len()))
                        .collect::<Vec<_>>()
                        .join("\n")
                })?;
            }
            StudyAction::Create {
                title,
                docs,
                folder,
                layout,
            } => {
                nonempty(&title, "study title")?;
                let mut ids = Vec::new();
                for token in docs {
                    let id = document(&db, &token, false)?.id;
                    if !ids.contains(&id) {
                        ids.push(id);
                    }
                }
                let mut study = StudySet::new(title.clone(), ids);
                study.folder_id = folder
                    .map(|token| destination(&db, &token))
                    .transpose()?
                    .flatten();
                if let Some(layout) = layout {
                    study.layout_style = serde_json::from_value(json!(layout))?;
                }
                let mut sheet = Sheet::new(&title, Topic::new(&title));
                sheet.skeleton = match study.layout_style {
                    MindMapLayoutStyle::TreeRight => aexus_mind::Skeleton::Tree,
                    MindMapLayoutStyle::Framework => aexus_mind::Skeleton::Logic,
                    MindMapLayoutStyle::TreeDown => aexus_mind::Skeleton::Organization,
                    _ => aexus_mind::Skeleton::Mindmap,
                };
                db.create_study_with_workbook(&study, &Workbook::single_sheet(sheet))?;
                output.emit(&study, || {
                    if cli.quiet {
                        study.id.clone()
                    } else {
                        format!("Created study set '{}' ({})", study.title, study.id)
                    }
                })?;
            }
            StudyAction::Info { id } => {
                let study = study_set(&db, &id, true)?;
                output.emit(&study, || {
                    format!(
                        "{} ({}) · {} docs",
                        study.title,
                        study.id,
                        study.document_ids.len()
                    )
                })?;
            }
            StudyAction::Delete { id, permanent } => {
                let study = study_set(&db, &id, true)?;
                let id = study.id.clone();
                if permanent {
                    db.delete_study_set_permanently(&id)?;
                } else {
                    patch_study(&db, &study, json!({"isTrashed":true}))?;
                }
                output.emit(
                    &json!({ "ok": true, "id": id, "permanent": permanent }),
                    || format!("Deleted study set {id}"),
                )?;
            }
        },
        Commands::Excerpt { action } => match action {
            ExcerptAction::CommentAdd(args) => {
                let rec = graph_actions::excerpt_comment(&db, args)?;
                output.emit(&rec, || rec.to_string())?;
            }
            ExcerptAction::JumpSource(args) => source_jump::run(&db, &output, args, cli.offline)?,
            ExcerptAction::Merge(args) => {
                let result = excerpt_merge::run(&db, args)?;
                output.emit(&result, || format!("Merged excerpts into {}", result["id"]))?;
            }
            ExcerptAction::Pdf(action) => pdf_commands::excerpt(&db, &output, action)?,
            ExcerptAction::Cloze(args) => excerpt_text::cloze(&db, &output, args)?,
            ExcerptAction::Get { id } => {
                let ex = excerpt(&db, &id)?;
                output.emit(&ex, || format!("{}  {}", ex.id, ex.text))?;
            }
            ExcerptAction::Color {
                id,
                color,
                explicit_color,
            } => {
                let color = explicit_color
                    .or(color)
                    .ok_or_else(|| anyhow!("color is required"))?;
                anyhow::ensure!((0..=15).contains(&color), "color must be 0..=15");
                let old = excerpt(&db, &id)?;
                let mut ex = old.clone();
                ex.color_index = color;
                ex.updated_at = now_millis();
                db.edit_excerpt_if_current(&old, &ex)?;
                output.emit(&ex, || format!("{}  {}", ex.id, color))?;
            }
            ExcerptAction::CreateClip {
                doc,
                studyset,
                start_ms,
                end_ms,
                text,
                color,
            } => {
                let doc = document(&db, &doc, false)?;
                anyhow::ensure!(
                    doc.format == DocumentFormat::Media,
                    "select a local media document"
                );
                let info = doc
                    .media_info
                    .as_ref()
                    .ok_or_else(|| anyhow!("missing media metadata"))?;
                anyhow::ensure!(
                    start_ms >= 0 && end_ms > start_ms && end_ms <= info.duration_ms,
                    "clip outside the media duration"
                );
                anyhow::ensure!((0..=15).contains(&color), "color must be 0..=15");
                let owner = studyset
                    .map(|id| study_set(&db, &id, false).map(|s| s.id))
                    .transpose()?
                    .unwrap_or_default();
                let body = text
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or_else(|| format!("{start_ms}–{end_ms} ms"));
                let mut ex = Excerpt::new(owner, doc.id, 0, body, color);
                ex.kind = ExcerptKind::MediaClip;
                ex.media_range = Some(MediaTimeRange { start_ms, end_ms });
                let saved = db.capture_excerpt(ex, None, 0, None)?;
                output.emit(&saved, || format!("{}  {}", saved.id, saved.text))?;
            }
            ExcerptAction::ExportClip { id, out } => {
                let ex = excerpt(&db, &id)?;
                let doc = document(&db, &ex.document_id, false)?;
                let range = ex
                    .media_range
                    .as_ref()
                    .ok_or_else(|| anyhow!("excerpt has no media time range"))?;
                anyhow::ensure!(
                    doc.format == DocumentFormat::Media
                        && ex.kind == ExcerptKind::MediaClip
                        && range.start_ms >= 0
                        && range.end_ms > range.start_ms,
                    "invalid media excerpt"
                );
                let parent = out
                    .parent()
                    .filter(|p| !p.as_os_str().is_empty())
                    .unwrap_or(std::path::Path::new("."));
                let ext = out
                    .extension()
                    .and_then(|e| e.to_str())
                    .unwrap_or("")
                    .to_ascii_lowercase();
                anyhow::ensure!(
                    matches!(
                        ext.as_str(),
                        "m4a" | "mp3" | "wav" | "flac" | "mp4" | "mov" | "webm" | "mkv"
                    ),
                    "select a supported audio/video output extension"
                );
                anyhow::ensure!(!out.exists(), "output already exists");
                let stage = tempfile::Builder::new()
                    .prefix("aexus-clip-")
                    .suffix(&format!(".{ext}"))
                    .tempfile_in(parent)?;
                let file = stage.into_temp_path();
                let mut command = std::process::Command::new("ffmpeg");
                command
                    .args(["-nostdin", "-v", "error", "-y", "-i"])
                    .arg(&doc.file_path)
                    .args([
                        "-ss",
                        &format!("{:.3}", range.start_ms as f64 / 1000.0),
                        "-t",
                        &format!("{:.3}", (range.end_ms - range.start_ms) as f64 / 1000.0),
                    ]);
                if matches!(ext.as_str(), "m4a" | "mp3" | "wav" | "flac") {
                    command.arg("-vn");
                }
                let result = command
                    .arg(&*file)
                    .output()
                    .map_err(|e| anyhow!("could not start the local FFmpeg encoder: {e}"))?;
                anyhow::ensure!(
                    result.status.success(),
                    "FFmpeg: {}",
                    String::from_utf8_lossy(&result.stderr).trim()
                );
                anyhow::ensure!(
                    std::fs::metadata(&file)?.len() > 0,
                    "encoder returned an empty file"
                );
                file.persist_noclobber(&out)?;
                output.emit(
                    &json!({"id":ex.id,"out":out,"startMs":range.start_ms,"endMs":range.end_ms}),
                    || format!("Exported {}", out.display()),
                )?;
            }
            ExcerptAction::List {
                studyset,
                doc,
                all_scopes,
                page,
                color,
                tag,
                kind,
            } => {
                let studyset = studyset
                    .map(|s| study_set(&db, &s, false).map(|s| s.id))
                    .transpose()?;
                let doc = doc
                    .map(|d| document(&db, &d, false).map(|d| d.id))
                    .transpose()?;
                let owner = studyset
                    .as_deref()
                    .or_else(|| (doc.is_some() && !all_scopes).then_some(""));
                let documents: HashSet<_> = db
                    .list_documents(false)?
                    .into_iter()
                    .map(|d| d.id)
                    .collect();
                let studies: HashSet<_> = db
                    .list_study_sets(false)?
                    .into_iter()
                    .map(|s| s.id)
                    .collect();
                let kind = kind
                    .map(|s| serde_json::from_value::<ExcerptKind>(json!(s)))
                    .transpose()?;
                let mut list = db.list_excerpts(owner, doc.as_deref())?;
                list.retain(|ex| {
                    documents.contains(&ex.document_id)
                        && (ex.study_set_id.is_empty() || studies.contains(&ex.study_set_id))
                        && page.is_none_or(|value| ex.page_index == value)
                        && color.is_none_or(|value| ex.color_index == value)
                        && kind.is_none_or(|value| ex.kind == value)
                        && tag.as_ref().is_none_or(|value| {
                            ex.tags.iter().any(|t| t == value.trim_start_matches('#'))
                        })
                });
                output.emit(&list, || {
                    list.iter()
                        .map(|e| format!("{}  [P.{}] {}", e.id, e.page_index + 1, e.text))
                        .collect::<Vec<_>>()
                        .join("\n")
                })?;
            }
            ExcerptAction::Create {
                studyset,
                doc,
                page,
                text,
                color,
                rect,
                cloze,
                add_to_map,
                auto_node,
                sheet,
                parent,
            } => {
                let add_to_map = add_to_map.or(auto_node.then_some(true));
                let study = studyset.map(|id| study_set(&db, &id, false)).transpose()?;
                let doc = document(&db, &doc, false)?;
                check_page(&doc, page)?;
                let text = if let Some(text) = text {
                    text
                } else {
                    use std::io::{IsTerminal, Read};
                    anyhow::ensure!(
                        !io::stdin().is_terminal(),
                        "supply --text or pipe excerpt text on stdin"
                    );
                    let mut text = String::new();
                    io::stdin().read_to_string(&mut text)?;
                    text
                };
                nonempty(&text, "excerpt text")?;
                anyhow::ensure!((0..=15).contains(&color), "color must be 0..=15");
                if let Some(s) = &study {
                    anyhow::ensure!(
                        s.document_ids.contains(&doc.id),
                        "document is outside the chosen study set"
                    );
                } else {
                    anyhow::ensure!(
                        add_to_map != Some(true) && parent.is_none() && sheet == 0,
                        "a map target requires a study set"
                    );
                }
                let mut ex = Excerpt::new(
                    study.map(|s| s.id).unwrap_or_default(),
                    doc.id,
                    page,
                    text,
                    color,
                );
                ex.rects = rect
                    .iter()
                    .map(|raw| annotations::rect(raw))
                    .collect::<Result<_>>()?;
                if let Some(answer) = cloze {
                    nonempty(&answer, "cloze answer")?;
                    let start = ex
                        .text
                        .find(&answer)
                        .ok_or_else(|| anyhow!("cloze answer is absent from excerpt"))?;
                    let span = ClozeSpan {
                        id: uuid::Uuid::new_v4().to_string().to_uppercase(),
                        cloze_index: 1,
                        location: i32::try_from(ex.text[..start].encode_utf16().count())?,
                        length: i32::try_from(answer.encode_utf16().count())?,
                        answer_text: answer,
                        hint: None,
                    };
                    ex.cloze_spans.push(span);
                }
                let ex = db.capture_excerpt(ex, add_to_map, sheet, parent.as_deref())?;
                output.emit(&ex, || {
                    if cli.quiet {
                        ex.id.clone()
                    } else {
                        format!("Created excerpt {}", ex.id)
                    }
                })?;
            }
            ExcerptAction::Delete { id } => {
                let id = excerpt(&db, &id)?.id;
                db.delete_excerpt(&id)?;
                output.emit(&json!({ "ok": true, "id": id }), || {
                    format!("Deleted excerpt {id}")
                })?;
            }
        },
        Commands::Mindmap { action } => match action {
            MindmapAction::Annotation(a) => a.run(&db, &output)?,
            MindmapAction::Extended(action) => {
                let rec = action.run(&db, None, false)?;
                output.emit(&rec, || rec.to_string())?;
            }
            MindmapAction::LayoutMode(args) => study_layout::run(&db, &output, args, !cli.offline)?,
            MindmapAction::Get { id, studyset } => graph_action(
                &db,
                &output,
                studyset.as_deref(),
                GraphAction::Outline(OutlineAction::Get { id }),
            )?,
            MindmapAction::Rename {
                id,
                title,
                studyset,
            } => graph_action(
                &db,
                &output,
                studyset.as_deref(),
                GraphAction::Outline(OutlineAction::Rename { id, title }),
            )?,
            MindmapAction::Collapse { id, studyset } => graph_action(
                &db,
                &output,
                studyset.as_deref(),
                GraphAction::Outline(OutlineAction::Collapse { id }),
            )?,
            MindmapAction::Expand { id, studyset } => graph_action(
                &db,
                &output,
                studyset.as_deref(),
                GraphAction::Outline(OutlineAction::Expand { id }),
            )?,
            MindmapAction::VerifyLinkage { studyset } => {
                verify_linkage(&db, &output, &selected_study(&db, studyset.as_deref())?)?;
            }
        },
        Commands::Review { action } => match action {
            ReviewAction::Extended(action) => review_cli::run(&db, &output, action, cli.offline)?,
            ReviewAction::Undo { log_id } => {
                let card = db.undo_flashcard_rating(&log_id)?;
                output.emit(&card, || format!("Restored {}", card.id))?;
            }
            ReviewAction::Preview { card_id } => {
                let card = db
                    .get_flashcard(&card_id)?
                    .ok_or_else(|| anyhow!("review card not found: {card_id}"))?;
                let algorithm = PreferenceCatalog::get(&db, "review.algorithm")?
                    .and_then(|s| ReviewAlgorithm::from_str_opt(&s))
                    .unwrap_or(ReviewAlgorithm::Fsrs);
                let retention = PreferenceCatalog::get(&db, "review.desired-retention")?
                    .and_then(|s| s.parse::<f64>().ok())
                    .unwrap_or(0.90);
                let ratings = FSRSv5Scheduler::new(algorithm, retention).preview_all_ratings(
                    &card,
                    None,
                    now_millis(),
                );
                output.emit(&ratings, || {
                    ratings
                        .iter()
                        .map(|r| r.formatted_interval.as_str())
                        .collect::<Vec<_>>()
                        .join("  ")
                })?;
            }
            ReviewAction::ClozeList { studyset, doc } => {
                let study = studyset.map(|s| study_set(&db, &s, false)).transpose()?;
                let doc = doc.map(|s| document(&db, &s, false)).transpose()?;
                let live_docs: HashSet<_> = db
                    .list_documents(false)?
                    .into_iter()
                    .map(|d| d.id)
                    .collect();
                let live_studies: HashSet<_> = db
                    .list_study_sets(false)?
                    .into_iter()
                    .map(|s| s.id)
                    .collect();
                let records: Vec<_> = db
                    .list_excerpts(
                        study.as_ref().map(|s| s.id.as_str()),
                        doc.as_ref().map(|d| d.id.as_str()),
                    )?
                    .into_iter()
                    .filter(|e| {
                        live_docs.contains(&e.document_id)
                            && (e.study_set_id.is_empty() || live_studies.contains(&e.study_set_id))
                    })
                    .filter(|e| {
                        !e.cloze_spans.is_empty() || aexus_review::cloze::has_cloze_markup(&e.text)
                    })
                    .collect();
                output.emit(&records, || {
                    records
                        .iter()
                        .map(|e| format!("{}  {}", e.id, e.text))
                        .collect::<Vec<_>>()
                        .join("\n")
                })?;
            }
        },
        Commands::Bench(args) => bench_cli::run(&db, &output, args)?,
        Commands::UiSnapshot(_) => unreachable!(),
        Commands::Search(args) => search::run(&db, &output, args)?,
        Commands::Export { action } => match action {
            ExportAction::Verify { .. } => unreachable!(),
            ExportAction::Pkg {
                studyset,
                doc,
                include_docs,
                include_history,
                no_include_history,
                out,
            } => {
                let study = studyset
                    .as_deref()
                    .map(|id| study_set(&db, id, false).map(|s| s.id))
                    .transpose()?;
                let doc = doc
                    .as_deref()
                    .map(|id| document(&db, id, false).map(|d| d.id))
                    .transpose()?;
                let history = include_history || (include_docs && !no_include_history);
                aexus_core::exporters::export_notebook_package(
                    &db,
                    study.as_deref(),
                    doc.as_deref(),
                    include_docs,
                    history,
                    &out,
                )?;
                output.emit(&json!({"studySetID":study,"documentID":doc,"includeDocuments":include_docs,"includeHistory":history,"out":out}), || format!("Exported {}",out.display()))?;
            }
            ExportAction::ImportPkg(args) => import_file(&db, &output, args, Some("package"))?,
            ExportAction::ImportMn4(args) => import_file(&db, &output, args, Some("marginnotes"))?,
            ExportAction::ImportMd(args) => import_file(&db, &output, args, Some("markdown"))?,
            ExportAction::ImportOpml(args) => import_file(&db, &output, args, Some("opml"))?,
            ExportAction::Pdf {
                doc,
                studyset,
                pdf_mode,
                pages,
                margin_column,
                no_margin_column,
                margin_width,
                theme,
                out,
            } => {
                use aexus_core::pdf_engine::{
                    export_document_pdf, PdfExportMode, PdfExportOptions,
                };
                let doc = doc
                    .as_deref()
                    .map(|id| document(&db, id, false).map(|d| d.id))
                    .transpose()?;
                let study = studyset
                    .as_deref()
                    .map(|id| study_set(&db, id, false).map(|s| s.id))
                    .transpose()?;
                let mut options = PdfExportOptions {
                    mode: match pdf_mode.as_str() {
                        "source" => PdfExportMode::Source,
                        "editable" => PdfExportMode::Editable,
                        _ => PdfExportMode::Flattened,
                    },
                    pages,
                    ..Default::default()
                };
                if margin_column || no_margin_column {
                    options.margin_column = margin_column;
                }
                if let Some(width) = margin_width {
                    anyhow::ensure!(
                        width.is_finite() && width >= 0.0,
                        "margin width must be finite and nonnegative"
                    );
                    options.margin_width = width;
                }
                if let Some(theme) = theme.or(PreferenceCatalog::get(&db, "theme")?) {
                    options.theme = theme;
                }
                let result =
                    export_document_pdf(&db, doc.as_deref(), study.as_deref(), &out, &options)?;
                output.emit(&result, || {
                    format!(
                        "Exported {} pages to {}",
                        result.exported_page_count,
                        out.display()
                    )
                })?;
            }
            ExportAction::Markdown(a) => scoped_export::text(&db, &output, a, "markdown")?,
            ExportAction::Obsidian(a) => scoped_export::text(&db, &output, a, "obsidian")?,
            ExportAction::Opml(a) => scoped_export::text(&db, &output, a, "opml")?,
            ExportAction::Svg(a) => scoped_export::image(&db, &output, a, "svg")?,
            ExportAction::Png(a) => scoped_export::image(&db, &output, a, "png")?,
            ExportAction::Anki(args) => anki_commands::export(&db, &output, args, cli.stdin)?,
            ExportAction::ImportAnki(args) => anki_commands::import(&db, &output, args)?,
            ExportAction::Opkg(args) => anki_commands::opkg(&db, &output, args, cli.stdin)?,
        },
        Commands::Import(args) => args.run(&db, &output)?,
        Commands::Versions { action } => match action {
            VersionsAction::Auto { value } => {
                let key = "history.auto-versions";
                if let Some(value) = value {
                    let normalized = match value.as_str() {
                        "on" | "true" => "true",
                        "off" | "false" => "false",
                        _ => anyhow::bail!("auto accepts on or off"),
                    };
                    PreferenceCatalog::set(&db, key, normalized)?;
                }
                let val = PreferenceCatalog::get(&db, key)?.unwrap_or_else(|| {
                    PreferenceCatalog::default_for(key).unwrap_or("true").into()
                });
                output.emit(&json!({"key":key,"value":val}), || val.clone())?;
            }
            VersionsAction::List { studyset, doc } => {
                let owner = if let Some(d) = doc {
                    Some(document(&db, &d, true)?.id)
                } else {
                    studyset
                        .map(|s| study_set(&db, &s, true).map(|s| s.id))
                        .transpose()?
                };
                let list = list_versions(&db, owner.as_deref())?;
                output.emit(&list, || {
                    list.iter()
                        .map(|v| format!("{}  [{}] {} — {}", v.id, v.reason, v.owner_title, v.note))
                        .collect::<Vec<_>>()
                        .join("\n")
                })?;
            }
            VersionsAction::Save { owner, note } => version_ops::save(&db, &output, owner, &note)?,
            VersionsAction::Preview { version_id } => {
                let diff = preview_version_restore(&db, &version_id)?;
                output.emit(&diff, || diff.summary.clone())?;
            }
            VersionsAction::Restore {
                version_id,
                if_current,
            } => {
                let info = restore_version_if_current(&db, &version_id, if_current.as_deref())?;
                output.emit(&info, || format!("Restored version {}", info.id))?;
            }
            VersionsAction::Delete {
                owner,
                version_ids,
                all,
            } => version_ops::remove(&db, &output, owner, &version_ids, all)?,
            VersionsAction::Storage(owner) => version_ops::storage(&db, &output, owner)?,
            VersionsAction::Compact => {
                let st = compact_versions(&db)?;
                output.emit(&st, || {
                    format!(
                        "Compacted: {} unique objects · {} bytes",
                        st.unique_object_count, st.deduped_bytes
                    )
                })?;
            }
        },
        Commands::Backup { action } => match action {
            BackupAction::Merge(args) => active_restore(
                &db,
                &output,
                args,
                aexus_core::backup::ActiveRestoreMode::Merge,
            )?,
            BackupAction::Replace(args) => active_restore(
                &db,
                &output,
                args,
                aexus_core::backup::ActiveRestoreMode::Replace,
            )?,
            action @ (BackupAction::Now | BackupAction::RunDue) => {
                let run = run_due_backup(&db, matches!(action, BackupAction::Now))?;
                output.emit(&run, || run.outcome.clone())?;
            }
            BackupAction::Export { mode, out } => {
                let m = LibraryBackupMode::from_str_opt(&mode)
                    .ok_or_else(|| anyhow!("invalid backup mode: {mode}"))?;
                let manifest = export_library_backup(&db, m, &out)?;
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
                let cfg = load_backup_schedule(&db)?;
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
                let mut cfg = load_backup_schedule(&db)?;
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
                    save_backup_schedule(&db, &cfg)?;
                }
                output.emit(&cfg, || {
                    format!("Backup schedule: {} -> {}", cfg.frequency, cfg.folder)
                })?;
            }
        },
        Commands::Settings { action } => library_ops::settings(&db, &output, action, cli.stdin)?,
        Commands::Ui { action } => present_surface(&db, &output, action, cli.offline)?,
        Commands::Category { action } => categories::run(&db, &output, action)?,
        Commands::Frame { studyset, action } => graph_action(
            &db,
            &output,
            studyset.as_deref(),
            GraphAction::Frame(action),
        )?,
        Commands::Link { studyset, action } => {
            graph_action(&db, &output, studyset.as_deref(), GraphAction::Link(action))?
        }
        Commands::Outline { studyset, action } => graph_action(
            &db,
            &output,
            studyset.as_deref(),
            GraphAction::Outline(action),
        )?,
        Commands::Reader(args) => live::reader(&db, &output, args, cli.offline)?,
        Commands::Completion { .. }
        | Commands::Complete { .. }
        | Commands::Selftest(_)
        | Commands::Version => unreachable!(),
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

fn import_file(
    db: &AexusDatabase,
    output: &Output,
    args: anki_commands::ImportArgs,
    kind: Option<&str>,
) -> Result<()> {
    let ext = args
        .path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    let format = match kind {
        Some("package") => {
            anyhow::ensure!(
                matches!(
                    ext.as_str(),
                    "opkg" | "marginpkg" | "apkg" | "marginnotes" | "mn4"
                ),
                "expected a notebook, deck or MarginNotes package"
            );
            ext.as_str()
        }
        Some(kind) => kind,
        None => ext.as_str(),
    };
    if format == "apkg" {
        return anki_commands::import(db, output, args);
    }
    let folder = args
        .folder
        .as_deref()
        .map(|f| find_folder(db, f).map(|f| f.id))
        .transpose()?;
    let title = args
        .title
        .as_deref()
        .map(|t| nonempty(t, "title"))
        .transpose()?;
    let path = &args.path;
    match format {
        "marginpkg" | "opkg" => import_notebook(db, output, path, folder.as_deref(), title),
        "marginnotes" | "mn4" => {
            let study = aexus_core::exporters::import_legacy_marginnotes_sqlite_with_options(
                db,
                path,
                folder.as_deref(),
                title,
            )?;
            output.emit(&study, || {
                format!("Imported {} ({})", study.title, study.id)
            })
        }
        "markdown" | "md" | "opml" | "xmind" => {
            let wb = if format == "opml" {
                aexus_mind::import_outline(&std::fs::read_to_string(path)?, "opml")?
            } else if matches!(format, "md" | "markdown") {
                aexus_mind::parse_markdown_workbook(&std::fs::read_to_string(path)?)?
            } else {
                aexus_mind::read_xmind_file(path)?
            };
            let derived = wb
                .sheets
                .first()
                .map(|s| s.root.title.trim())
                .filter(|s| !s.is_empty())
                .or_else(|| path.file_stem().and_then(|s| s.to_str()))
                .unwrap_or("Imported outline");
            let mut study = StudySet::new(title.unwrap_or(derived).to_owned(), Vec::new());
            study.folder_id = folder;
            db.create_study_with_workbook(&study, &wb)?;
            let mut report = serde_json::to_value(&study)?;
            report["studySetID"] = json!(study.id);
            report["nodeCount"] = json!(all_topics(&wb).len());
            output.emit(&report, || {
                format!("Imported {} ({})", study.title, study.id)
            })
        }
        _ => {
            anyhow::ensure!(
                title.is_none(),
                "--title is supported for study and notebook imports"
            );
            let doc = import_local_document(db, path, folder)?;
            output.emit(&doc, || format!("Imported {} ({})", doc.title, doc.id))
        }
    }
}

fn import_notebook(
    db: &AexusDatabase,
    output: &Output,
    path: &std::path::Path,
    folder: Option<&str>,
    title: Option<&str>,
) -> Result<()> {
    match aexus_core::exporters::import_notebook_package_with_options(db, path, folder, title)? {
        ImportedNotebookPackage::Document(doc) => output.emit(&doc, || {
            format!("Imported document {} ({})", doc.title, doc.id)
        }),
        ImportedNotebookPackage::Study(study) => output.emit(&study, || {
            format!("Imported study {} ({})", study.title, study.id)
        }),
    }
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

struct Output {
    yaml: bool,
    json: bool,
    jsonl: bool,
    quiet: bool,
}

impl Output {
    fn emit<T: serde::Serialize>(&self, record: &T, human: impl FnOnce() -> String) -> Result<()> {
        let mut writer = io::stdout().lock();
        if self.yaml {
            output::yaml(&mut writer, &serde_json::to_value(record)?)?;
        } else if self.json {
            if std::io::IsTerminal::is_terminal(&writer) {
                serde_json::to_writer_pretty(&mut writer, record)?;
            } else {
                serde_json::to_writer(&mut writer, record)?;
            }
            writeln!(writer)?;
        } else if self.jsonl || self.quiet {
            let value = serde_json::to_value(record)?;
            let rows = value
                .as_array()
                .map(Vec::as_slice)
                .unwrap_or_else(|| std::slice::from_ref(&value));
            for row in rows {
                if self.jsonl {
                    serde_json::to_writer(&mut writer, row)?;
                    writeln!(writer)?;
                } else {
                    let id = [
                        "id",
                        "topicId",
                        "fileExtension",
                        "studySetID",
                        "excerptID",
                        "entityID",
                        "key",
                        "tag",
                        "name",
                        "out",
                        "outputPath",
                        "database",
                        "snapshotID",
                        "snapshotId",
                        "path",
                    ]
                    .iter()
                    .find_map(|k| row.get(*k).and_then(|v| v.as_str()))
                    .or_else(|| row.pointer("/studySet/id").and_then(|v| v.as_str()))
                    .or_else(|| row.as_str());
                    if let Some(id) = id {
                        writeln!(writer, "{id}")?;
                    } else if let Some(page) = row.get("pageIndex").and_then(|v| v.as_i64()) {
                        writeln!(writer, "{page}")?;
                    } else if row.is_number() {
                        writeln!(writer, "{row}")?;
                    }
                }
            }
        } else {
            let body = human();
            if !body.is_empty() {
                writeln!(writer, "{body}")?;
            }
        }
        Ok(())
    }
}

fn nonempty<'a>(text: &'a str, label: &str) -> Result<&'a str> {
    let text = text.trim();
    anyhow::ensure!(!text.is_empty(), "{label} cannot be empty");
    Ok(text)
}

fn check_page(doc: &AexusDocument, page: i32) -> Result<()> {
    anyhow::ensure!(
        (0..doc.page_count).contains(&page),
        "page {page} outside document ({} pages, indexed from zero)",
        doc.page_count
    );
    Ok(())
}

// Prefer an exact identifier to a title or abbreviated identifier. No mutation may
// pick an arbitrary record when more than one object matches the selector.
fn select<'a>(
    raw: &str,
    rows: impl Iterator<Item = (&'a str, &'a str)>,
    kind: &str,
) -> Result<usize> {
    let text = nonempty(raw, kind)?;
    let folded = text.to_lowercase();
    let mut candidates = Vec::new();
    let mut exact = Vec::new();
    for (index, (id, title)) in rows.enumerate() {
        if id.eq_ignore_ascii_case(text) {
            exact.push(index);
        } else if title.to_lowercase() == folded || id.to_ascii_lowercase().starts_with(&folded) {
            candidates.push(index);
        }
    }
    let matches = if exact.is_empty() { candidates } else { exact };
    match matches.as_slice() {
        [index] => Ok(*index),
        [] => anyhow::bail!("{kind} not found: {text}"),
        _ => anyhow::bail!("ambiguous {kind}: {text}; use its complete ID"),
    }
}

fn document(db: &AexusDatabase, raw: &str, trashed: bool) -> Result<AexusDocument> {
    let mut docs = db.list_documents(trashed)?;
    let index = select(
        raw,
        docs.iter().map(|d| (d.id.as_str(), d.title.as_str())),
        "document",
    )?;
    Ok(docs.swap_remove(index))
}

fn study_set(db: &AexusDatabase, raw: &str, trashed: bool) -> Result<StudySet> {
    let mut studies = db.list_study_sets(trashed)?;
    let index = select(
        raw,
        studies.iter().map(|s| (s.id.as_str(), s.title.as_str())),
        "study set",
    )?;
    Ok(studies.swap_remove(index))
}

fn find_folder(db: &AexusDatabase, raw: &str) -> Result<CategoryFolder> {
    let mut folders = db.list_folders()?;
    let index = select(
        raw,
        folders.iter().map(|f| (f.id.as_str(), f.name.as_str())),
        "folder",
    )?;
    Ok(folders.swap_remove(index))
}

fn destination(db: &AexusDatabase, raw: &str) -> Result<Option<String>> {
    if ["root", "none", "uncategorized"]
        .iter()
        .any(|value| raw.eq_ignore_ascii_case(value))
    {
        Ok(None)
    } else {
        Ok(Some(find_folder(db, raw)?.id))
    }
}

fn patch_document(
    db: &AexusDatabase,
    old: &AexusDocument,
    mut patch: serde_json::Value,
) -> Result<()> {
    patch["updatedAt"] = json!(now_millis());
    db.with_conn(|conn| {
        let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let current:String = tx.query_row("SELECT payload_json FROM documents WHERE id=?1",[&old.id],|r|r.get(0))?;
        anyhow::ensure!(serde_json::from_str::<AexusDocument>(&current)? == *old,"document changed; retry");
        let payload:String = tx.query_row("SELECT json_patch(?1,?2)",rusqlite::params![current,patch.to_string()],|r|r.get(0))?;
        let doc:AexusDocument = serde_json::from_str(&payload)?;
        tx.execute("UPDATE documents SET title=?2,folder_id=?3,is_trashed=?4,updated_at=?5,payload_json=?6 WHERE id=?1",
            rusqlite::params![doc.id,doc.title,doc.folder_id,doc.is_trashed,doc.updated_at,payload])?;
        tx.commit()?;
        Ok(())
    })
}

fn patch_study(db: &AexusDatabase, old: &StudySet, mut patch: serde_json::Value) -> Result<()> {
    patch["updatedAt"] = json!(now_millis());
    db.with_conn(|conn| {
        let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let current:String = tx.query_row("SELECT payload_json FROM study_sets WHERE id=?1",[&old.id],|r|r.get(0))?;
        anyhow::ensure!(serde_json::from_str::<StudySet>(&current)? == *old,"study changed; retry");
        let payload:String = tx.query_row("SELECT json_patch(?1,?2)",rusqlite::params![current,patch.to_string()],|r|r.get(0))?;
        let study:StudySet = serde_json::from_str(&payload)?;
        tx.execute("UPDATE study_sets SET folder_id=?2,is_trashed=?3,updated_at=?4,payload_json=?5 WHERE id=?1",
            rusqlite::params![study.id,study.folder_id,study.is_trashed,study.updated_at,payload])?;
        tx.commit()?;
        Ok(())
    })
}

fn move_item(
    db: &AexusDatabase,
    raw: &str,
    to: &str,
    kind: Option<&str>,
) -> Result<serde_json::Value> {
    anyhow::ensure!(
        matches!(kind, None | Some("doc" | "studyset" | "folder")),
        "type must be doc, studyset or folder"
    );
    let dest = destination(db, to)?;
    let docs = db.list_documents(false)?;
    let studies = db.list_study_sets(false)?;
    let folders = db.list_folders()?;
    let mut entries = Vec::new();
    if kind.is_none() || kind == Some("doc") {
        entries.extend(
            docs.iter()
                .enumerate()
                .map(|(i, d)| ("doc", i, d.id.as_str(), d.title.as_str())),
        );
    }
    if kind.is_none() || kind == Some("studyset") {
        entries.extend(
            studies
                .iter()
                .enumerate()
                .map(|(i, s)| ("studyset", i, s.id.as_str(), s.title.as_str())),
        );
    }
    if kind.is_none() || kind == Some("folder") {
        entries.extend(
            folders
                .iter()
                .enumerate()
                .map(|(i, f)| ("folder", i, f.id.as_str(), f.name.as_str())),
        );
    }
    let index = select(
        raw,
        entries.iter().map(|(_, _, id, title)| (*id, *title)),
        "item",
    )?;
    let (kind, i, id, _) = entries[index];
    match kind {
        "doc" => patch_document(db,&docs[i],json!({"folderID":dest}))?,
        "studyset" => patch_study(db,&studies[i],json!({"folderID":dest}))?,
        _ => db.with_conn(|conn| {
            let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            let mut cursor = dest.clone();
            let mut seen = HashSet::new();
            while let Some(parent) = cursor {
                anyhow::ensure!(parent != id && seen.insert(parent.clone()),"folder move would create a cycle");
                cursor = tx.query_row("SELECT parent_id FROM folders WHERE id=?1",[parent],|r| r.get(0))?;
            }
            let changed = tx.execute("UPDATE folders SET parent_id=?2,payload_json=json_set(payload_json,'$.parentID',?2) WHERE id=?1",
                rusqlite::params![id,dest])?;
            anyhow::ensure!(changed==1,"folder disappeared");
            tx.commit()?;
            Ok(())
        })?,
    }
    Ok(json!({"id":id,"type":kind,"folderID":dest}))
}

fn all_topics(workbook: &Workbook) -> Vec<(usize, &Topic)> {
    fn visit<'a>(sheet: usize, topic: &'a Topic, out: &mut Vec<(usize, &'a Topic)>) {
        out.push((sheet, topic));
        for child in &topic.children {
            visit(sheet, child, out);
        }
    }
    let mut out = Vec::new();
    for (i, sheet) in workbook.sheets.iter().enumerate() {
        visit(i, &sheet.root, &mut out);
        for topic in &sheet.floating {
            visit(i, topic, &mut out);
        }
    }
    out
}

fn verify_linkage(db: &AexusDatabase, output: &Output, study: &StudySet) -> Result<()> {
    let (revision, workbook) = db
        .get_study_workbook(&study.id)?
        .ok_or_else(|| anyhow!("study has no workbook"))?;
    let excerpts = db.list_excerpts(Some(&study.id), None)?;
    let topics = all_topics(&workbook);
    let records: BTreeMap<_, _> = excerpts.iter().map(|e| (e.id.as_str(), e)).collect();
    let mut found = HashSet::new();
    let mut issues = Vec::new();
    for (_, topic) in topics {
        let mut sources = std::collections::BTreeSet::new();
        if let Some(id) = topic.excerpt_id() {
            sources.insert(id);
        }
        for key in [
            "aexus.margin.excerptIDs",
            "aexusMergedExcerptIDs",
            "mergedExcerptIDs",
        ] {
            if let Some(ids) = topic.extras.get(key).and_then(|v| v.as_array()) {
                sources.extend(ids.iter().filter_map(|v| v.as_str()));
            }
        }
        let addresses = topic.extras.get("aexusSources").and_then(|v| v.as_array());
        if let Some(addresses) = addresses {
            for address in addresses {
                let get = |key: &str, alias: &str| address.get(key).or_else(|| address.get(alias));
                let Some(source) = get("excerptID", "aexusExcerptID").and_then(|v| v.as_str())
                else {
                    continue;
                };
                sources.insert(source);
                if let Some(record) = records.get(source) {
                    let number = |key: &str, alias: &str| {
                        get(key, alias)
                            .and_then(|v| v.as_i64().or_else(|| v.as_str()?.parse().ok()))
                    };
                    if get("documentID", "aexusDocumentID")
                        .is_some_and(|v| v.as_str() != Some(record.document_id.as_str()))
                        || (get("pageIndex", "aexusPageIndex").is_some()
                            && number("pageIndex", "aexusPageIndex")
                                != Some(i64::from(record.page_index)))
                        || (get("colorIndex", "aexusColorIndex").is_some()
                            && number("colorIndex", "aexusColorIndex")
                                != Some(i64::from(record.color_index)))
                    {
                        issues.push(format!(
                            "merged source address mismatch: {source} / {}",
                            topic.id
                        ));
                    }
                }
            }
        }
        let legacy = topic
            .extras
            .get("aexus.margin.legacyNodeID")
            .and_then(|v| v.as_str());
        for source in sources {
            if !found.insert(source) {
                issues.push(format!("excerpt {source} belongs to multiple nodes"));
            }
            let Some(excerpt) = records.get(source) else {
                issues.push(format!("{} references missing excerpt {source}", topic.id));
                continue;
            };
            let symmetric = excerpt.linked_node_id.as_deref().is_some_and(|id| {
                [Some(topic.id.as_str()), topic.foreign_id.as_deref(), legacy]
                    .into_iter()
                    .flatten()
                    .any(|owner| owner.eq_ignore_ascii_case(id))
            });
            if !symmetric {
                issues.push(format!("{source} does not link back to {}", topic.id));
            }
            if topic.excerpt_id() == Some(source)
                && (topic.color_index() != Some(excerpt.color_index)
                    || topic.document_id() != Some(excerpt.document_id.as_str())
                    || topic.page_index() != Some(excerpt.page_index))
            {
                issues.push(format!("source metadata mismatch: {source} / {}", topic.id));
            }
        }
    }
    for excerpt in &excerpts {
        if excerpt.linked_node_id.is_some() && !found.contains(excerpt.id.as_str()) {
            issues.push(format!(
                "{} references a missing or asymmetric node",
                excerpt.id
            ));
        }
    }
    let ok = issues.is_empty();
    let report = json!({"ok":ok,"studySetID":study.id,"revision":revision,"linkedExcerpts":found.len(),"issues":issues});
    output.emit(&report, || format!("{}", report))?;
    anyhow::ensure!(ok, "linkage verification failed");
    Ok(())
}

fn reader_preference(
    db: &AexusDatabase,
    output: &Output,
    control: &str,
    value: Option<&str>,
    persisted: bool,
) -> Result<()> {
    let key = match control {
        "mode" => "reader.display-mode".into(),
        "tool" => "reader.tool-mode".into(),
        "progress" => "reader.shows-progress".into(),
        "annotations" => "reader.shows-annotations".into(),
        "sidebar" => "reader.navigator-visible".into(),
        "inspector" => "reader.inspector-visible".into(),
        "library" => "reader.library-visible".into(),
        "tabs" => "reader.shows-tabs".into(),
        "link-mode" => "study.link-mode".into(),
        other => format!("reader.{other}"),
    };
    let default = PreferenceCatalog::default_for(&key).context("unknown reader preference")?;
    if let Some(raw) = value {
        anyhow::ensure!(
            persisted,
            "use --persisted to change the library preference"
        );
        let changes = db.with_conn(|c| {
            let tx = c.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            let mut changes = BTreeMap::new();
            let input = raw.trim();
            let lower = input.to_ascii_lowercase();
            let tab = (control == "sidebar")
                .then(|| PreferenceCatalog::validate("reader.navigator-tab", input).ok())
                .flatten();
            let updated = if let Some(tab) = tab {
                let tab = PreferenceCatalog::set_in(&tx, "reader.navigator-tab", &tab)?;
                changes.insert("reader.navigator-tab".to_owned(), tab);
                "true".to_owned()
            } else if matches!(default, "true" | "false") {
                match lower.as_str() {
                    "toggle" => {
                        let before = PreferenceCatalog::get_in(&tx, &key)?
                            .context("reader preference unavailable")?;
                        (!before.parse::<bool>()?).to_string()
                    }
                    "show" | "visible" | "enable" | "enabled" => "true".into(),
                    "hide" | "hidden" | "disable" | "disabled" => "false".into(),
                    _ => PreferenceCatalog::validate(&key, input)?,
                }
            } else {
                PreferenceCatalog::validate(&key, input)?
            };
            let updated = PreferenceCatalog::set_in(&tx, &key, &updated)?;
            changes.insert(key.clone(), updated);
            tx.commit()?;
            Ok(changes)
        })?;
        let result = changes
            .get(&key)
            .context("reader preference was not saved")?;
        output.emit(&json!({"key":key,"value":result,"source":"persisted","command":control,"preferences":changes,"ipcSynced":false}),||result.clone())
    } else {
        let value = PreferenceCatalog::get(db, &key)?.unwrap_or_else(|| default.to_owned());
        output.emit(
            &json!({"key":key,"value":value,"source":"persisted"}),
            || value.clone(),
        )
    }
}

fn resolve_topic(workbook: &Workbook, token: &str) -> Result<(usize, String)> {
    let topics = all_topics(workbook);
    let token = nonempty(token, "topic")?;
    let best = topics
        .iter()
        .filter_map(|(i, t)| {
            let aliases: Vec<_> = excerpt_merge::aliases(t).collect();
            let rank = if aliases.iter().any(|id| id.eq_ignore_ascii_case(token)) {
                0
            } else if t.title.eq_ignore_ascii_case(token) {
                1
            } else if aliases.iter().any(|id| {
                id.to_ascii_lowercase()
                    .starts_with(&token.to_ascii_lowercase())
            }) {
                2
            } else {
                return None;
            };
            Some((rank, *i, *t))
        })
        .collect::<Vec<_>>();
    let rank = best.iter().map(|v| v.0).min().context("topic not found")?;
    let mut hits = best.iter().filter(|v| v.0 == rank);
    let &(_, sheet, topic) = hits.next().context("topic not found")?;
    anyhow::ensure!(hits.next().is_none(), "ambiguous topic {token}");
    Ok((sheet, topic.id.clone()))
}

enum GraphAction {
    Outline(OutlineAction),
    Frame(FrameAction),
    Link(LinkAction),
}

fn selected_study(db: &AexusDatabase, token: Option<&str>) -> Result<StudySet> {
    if let Some(token) = token {
        return study_set(db, token, false);
    }
    if let Some(id) = db.get_kv("active_studyset_id")? {
        if let Some(study) = db.get_study_set(&id)?.filter(|s| !s.is_trashed) {
            return Ok(study);
        }
    }
    let mut studies = db.list_study_sets(false)?;
    anyhow::ensure!(studies.len() == 1, "choose the study set with --studyset");
    Ok(studies.remove(0))
}

fn graph_action(
    db: &AexusDatabase,
    output: &Output,
    study: Option<&str>,
    action: GraphAction,
) -> Result<()> {
    if !matches!(&action, GraphAction::Outline(_)) {
        return graph_annotations::run(db, output, study, action);
    }
    if let GraphAction::Outline(OutlineAction::Extended(a)) = action {
        let rec = a.run(db, study, true)?;
        return output.emit(&rec, || rec.to_string());
    }
    let study = selected_study(db, study)?;
    let (revision, mut wb) = db.load_or_create_workbook(&study.id)?;
    let result = match action {
        GraphAction::Outline(OutlineAction::Extended(_)) => unreachable!(),
        GraphAction::Outline(OutlineAction::Get { id }) => {
            let (i, id) = resolve_topic(&wb, &id)?;
            let topic = wb.sheets[i]
                .find(&id)
                .ok_or_else(|| anyhow!("topic disappeared"))?;
            return output.emit(topic, || format!("{}  {}", topic.id, topic.title));
        }
        GraphAction::Outline(OutlineAction::Rename { id, title }) => {
            let (i, id) = resolve_topic(&wb, &id)?;
            let topic = wb.sheets[i]
                .find_mut(&id)
                .ok_or_else(|| anyhow!("topic disappeared"))?;
            topic.title = nonempty(&title, "title")?.into();
            json!({"id":id,"title":topic.title})
        }
        GraphAction::Outline(
            action @ (OutlineAction::Collapse { .. } | OutlineAction::Expand { .. }),
        ) => {
            let (token, collapsed) = match action {
                OutlineAction::Collapse { id } => (id, true),
                OutlineAction::Expand { id } => (id, false),
                _ => unreachable!(),
            };
            let (i, id) = resolve_topic(&wb, &token)?;
            wb.sheets[i]
                .find_mut(&id)
                .ok_or_else(|| anyhow!("topic disappeared"))?
                .collapsed = collapsed;
            json!({"id":id,"collapsed":collapsed})
        }
        GraphAction::Frame(_) | GraphAction::Link(_) => unreachable!(),
    };
    let next = db.save_study_workbook(&study.id, &wb, Some(revision))?;
    let mut result = result;
    result["revision"] = json!(next);
    output.emit(&result, || result.to_string())
}

fn present_surface(
    db: &AexusDatabase,
    output: &Output,
    action: UiAction,
    offline: bool,
) -> Result<()> {
    use aexus_core::presentation::PresentationRequest;
    use native_socket::request_presentation;
    let (target, visible) = match action {
        UiAction::Extended(action) => return route_cli::ui(db, output, action, offline),
        UiAction::Live(live::UiCommands::Status) => {
            let result = live::status(db, offline)?;
            return output.emit(&result, || result.to_string());
        }
        UiAction::Live(live::UiCommands::VerifyLinkage { studyset }) if offline => {
            let study = selected_study(db, studyset.as_deref())?;
            return verify_linkage(db, output, &study);
        }
        UiAction::Live(action) => {
            let result = live::ui(db, action)?;
            return output.emit(&result, || result.to_string());
        }
        UiAction::Present(target) => (target, true),
        UiAction::Dismiss(target) => (target, false),
    };
    let mut request = PresentationRequest::new(&target.surface, visible)?;
    request.study_set_id = target
        .studyset
        .as_deref()
        .map(|s| study_set(db, s, false).map(|s| s.id))
        .transpose()?;
    request.document_id = target
        .doc
        .as_deref()
        .map(|s| document(db, s, false).map(|d| d.id))
        .transpose()?;
    request.folder_id = target
        .folder
        .as_deref()
        .map(|s| find_folder(db, s).map(|f| f.id))
        .transpose()?;
    request.node_id = if let (Some(study), Some(node)) =
        (request.study_set_id.as_deref(), target.node.as_deref())
    {
        let (_, wb) = db.load_or_create_workbook(study)?;
        Some(resolve_topic(&wb, node)?.1)
    } else {
        target.node
    };
    let ack = request_presentation(db, &request, std::time::Duration::from_secs(5))?;
    output.emit(&ack, || {
        format!(
            "{} {}",
            if visible { "Opened" } else { "Dismissed" },
            target.surface
        )
    })
}

fn merge_known_fields<T: serde::Serialize>(raw: &str, before: &T, after: &T) -> Result<String> {
    let mut target: serde_json::Value = serde_json::from_str(raw)?;
    let before = serde_json::to_value(before)?;
    let after = serde_json::to_value(after)?;
    for (key, value) in after
        .as_object()
        .ok_or_else(|| anyhow!("record is not an object"))?
    {
        if before.get(key) != Some(value) {
            target[key] = value.clone();
        }
    }
    Ok(serde_json::to_string(&target)?)
}

fn excerpt(db: &AexusDatabase, raw: &str) -> Result<Excerpt> {
    if let Some(ex) = db.get_excerpt(raw)? {
        return Ok(ex);
    }
    let mut rows = db.list_excerpts(None, None)?;
    let i = select(
        raw,
        rows.iter().map(|e| (e.id.as_str(), e.text.as_str())),
        "excerpt",
    )?;
    Ok(rows.swap_remove(i))
}
