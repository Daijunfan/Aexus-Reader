//! Graph and excerpt command schemas shared by the existing domain dispatchers.
use super::{
    excerpt_merge, excerpt_text, graph_actions, graph_annotations, pdf_commands,
    source_jump, study_layout,
};
use clap::Subcommand;
use std::path::PathBuf;

#[derive(Subcommand)]
pub(super) enum ExcerptAction {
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
        #[arg(long)]
        sheet: Option<usize>,
        #[arg(long)]
        parent: Option<String>,
        #[arg(long, default_value_t = 1)]
        color: i32,
    },
    Update {
        id: String,
        #[arg(long)]
        text: Option<String>,
        #[arg(long, value_parser = clap::value_parser!(i32).range(0..=15))]
        color: Option<i32>,
        #[arg(long, value_delimiter = ',')]
        tag_add: Vec<String>,
        #[arg(long, value_delimiter = ',')]
        tag_remove: Vec<String>,
        #[arg(long, value_delimiter = ',')]
        tags: Option<Vec<String>>,
    },
    Attach {
        id: String,
        #[arg(long, default_value_t = 0)]
        sheet: usize,
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        mode: Option<String>,
    },
    Delete {
        id: String,
    },
}

#[derive(Subcommand)]
pub(super) enum OutlineAction {
    #[command(flatten)]
    Extended(Box<graph_actions::GraphExtras>),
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
pub(super) enum FrameAction {
    #[command(visible_alias = "ls")]
    List,
    #[command(visible_alias = "add")]
    Create(graph_annotations::FrameCreate),
    Update(graph_annotations::FrameUpdate),
    #[command(visible_alias = "rm")]
    Delete { id: String },
}
#[derive(Subcommand)]
pub(super) enum LinkAction {
    #[command(visible_alias = "ls")]
    List,
    #[command(visible_alias = "add")]
    Create(graph_annotations::LinkCreate),
    Update(graph_annotations::LinkUpdate),
    #[command(visible_alias = "rm")]
    Delete { id: String },
}

#[derive(Subcommand)]
pub(super) enum MindmapAction {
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

pub(super) enum GraphAction {
    Frame(FrameAction),
    Link(LinkAction),
}
