//! Top-level command tree and process-wide options.
use super::{
    bench_cli, categories, live, review_cli, scene_cli, search, selftest_cli,
    BackupAction, DocAction, ExcerptAction, ExportAction, FolderAction, FrameAction,
    ImportFile, LibraryAction, LinkAction, MindmapAction, OutlineAction, SettingsAction,
    StudyAction, UiAction, VersionsAction, APP_VERSION,
};
use clap::{Parser, Subcommand};
use std::path::PathBuf;

#[derive(Parser)]
#[command(
    name = "aexus-reader",
    version = APP_VERSION,
    about = "Aexus-Reader-cross CLI for macOS and Windows"
)]
pub(super) struct Cli {
    #[arg(
        long,
        visible_alias = "database",
        global = true,
        help = "Path to reader.sqlite database"
    )]
    pub(super) db: Option<PathBuf>,
    #[arg(
        long,
        visible_alias = "socket",
        global = true,
        value_name = "NAME",
        help = "Select a named desktop host (or AEXUS_READER_SOCK)."
    )]
    pub(super) sock: Option<PathBuf>,
    #[arg(
        short = 'j',
        long,
        global = true,
        conflicts_with = "quiet",
        help = "Machine-readable JSON output"
    )]
    pub(super) json: bool,
    #[arg(short = 'q', long, global = true, help = "Quiet output (IDs only)")]
    pub(super) quiet: bool,
    #[arg(long, global = true, conflicts_with_all = ["json", "quiet"], help = "Write one compact JSON value per line")]
    pub(super) jsonl: bool,
    #[arg(long,global=true,conflicts_with_all=["json","jsonl","quiet"],help="Emit block YAML")]
    pub(super) yaml: bool,
    /// Restrict the command to the on-disk library; live UI operations will be rejected.
    #[arg(long, global = true)]
    pub(super) offline: bool,
    /// Read a supported command payload from standard input.
    #[arg(long, global = true)]
    pub(super) stdin: bool,
    /// Disable colored help and diagnostics.
    #[arg(long, global = true)]
    pub(super) no_color: bool,
    #[command(subcommand)]
    pub(super) command: Commands,
}

#[derive(Subcommand)]
pub(super) enum Commands {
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
        action: review_cli::Action,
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

#[test]
fn command_tree_has_valid_argument_groups() {
    use clap::CommandFactory;

    Cli::command().debug_assert();
}
