//! PDF and reader-page command schema with domain-specific implementations.
#[path = "pdf_commands/capture.rs"]
mod capture;
#[path = "pdf_commands/documents.rs"]
mod documents;
#[path = "pdf_commands/geometry.rs"]
mod geometry;
#[path = "pdf_commands/ink.rs"]
mod ink;
#[path = "pdf_commands/page_source.rs"]
mod page_source;
#[path = "pdf_commands/render.rs"]
mod render;
#[path = "pdf_commands/text.rs"]
mod text;

pub(super) use capture::excerpt;
pub(super) use documents::doc;
pub(super) use page_source::ReaderPage;
pub(super) use text::ocr_page;

use crate::{study_set, Output};
use aexus_core::{models::{AexusDocument, CodableRect, StudySet}, AexusDatabase};
use anyhow::{ensure, Context, Result};
use clap::Subcommand;
use serde_json::Value;
use std::path::PathBuf;

#[derive(clap::Args)]
pub(super) struct Target {
    #[arg(value_name = "DOCUMENT")]
    id: Option<String>,
    #[arg(long="doc", aliases=["document","id"], short='d')]
    document: Option<String>,
}
impl Target {
    fn selector(&self) -> Result<&str> {
        ensure!(
            self.id.is_none() || self.document.is_none(),
            "Choose a single document selector"
        );
        self.document
            .as_deref()
            .or(self.id.as_deref())
            .context("A document ID is required")
    }
}
#[derive(clap::Args)]
pub(super) struct Selection {
    #[command(flatten)]
    target: Target,
    #[arg(value_name = "PAGE-RANGE")]
    range: Option<String>,
    #[arg(long, alias = "page", short = 'p', conflicts_with = "all")]
    pages: Option<String>,
    #[arg(long)]
    all: bool,
    #[arg(long = "lang", alias = "languages", value_delimiter = ',')]
    languages: Vec<String>,
}

#[derive(clap::Args)]
pub(super) struct Region {
    #[arg(long="rect",aliases=["bounds","crop"],allow_hyphen_values=true)]
    rect: Option<String>,
    #[arg(long,num_args=0..=1,default_missing_value="true",require_equals=true)]
    normalized: Option<bool>,
    #[arg(long, conflicts_with = "normalized")]
    no_normalized: bool,
}
impl Region {
    fn rect(&self) -> Result<Option<CodableRect>> {
        self.rect
            .as_deref()
            .map(|s| {
                let n = s
                    .split(',')
                    .map(|p| p.trim().parse::<f64>())
                    .collect::<std::result::Result<Vec<_>, _>>()?;
                ensure!(
                    n.len() == 4 && n.iter().all(|n| n.is_finite()) && n[2] > 0.0 && n[3] > 0.0,
                    "Expected a finite x,y,width,height rectangle with positive dimensions"
                );
                Ok(CodableRect {
                    x: n[0],
                    y: n[1],
                    width: n[2],
                    height: n[3],
                    is_normalized: !self.no_normalized
                        && self
                            .normalized
                            .unwrap_or_else(|| n.iter().all(|n| (0.0..=1.0).contains(n))),
                })
            })
            .transpose()
    }
}
#[derive(Subcommand)]
pub(super) enum Doc {
    Cover {
        #[command(flatten)]
        target: Target,
        #[arg(value_name = "OUTPUT")]
        destination: Option<PathBuf>,
        #[arg(long,aliases=["from","replace","input","image"],conflicts_with="regenerate")]
        set: Option<PathBuf>,
        #[arg(long, alias = "refresh")]
        regenerate: bool,
        #[arg(long, alias = "output", conflicts_with = "destination")]
        out: Option<PathBuf>,
        #[arg(long, short = 'p', default_value_t = 0)]
        page: i32,
        #[arg(long, alias = "size", default_value_t = 640.0)]
        max_dim: f64,
    },
    #[command(aliases=["text","pages"])]
    PageText {
        #[command(flatten)]
        selection: Selection,
        #[arg(long, alias = "ocr")]
        run_ocr: bool,
    },
    #[command(aliases=["render","rasterize"])]
    RenderPage {
        #[command(flatten)]
        target: Target,
        #[arg(long, short = 'p', default_value_t = 0)]
        page: i32,
        #[arg(long, default_value_t = 2.0)]
        scale: f64,
        #[arg(long, alias = "preset", default_value = "lightWhite")]
        theme: String,
        #[arg(long, alias = "annotations")]
        with_annotations: bool,
        #[arg(long,aliases=["study-set","studyset-id"],short='s')]
        studyset: Option<String>,
        #[command(flatten)]
        region: Region,
        #[arg(long, alias = "output", short = 'o')]
        out: Option<PathBuf>,
    },
    Ocr {
        #[command(flatten)]
        selection: Selection,
    },
}
impl Doc {
    pub(super) fn mutates_history(&self) -> bool {
        !matches!(self, Self::RenderPage { .. })
    }
}

#[derive(clap::Args)]
pub(super) struct Capture {
    #[arg(long = "doc", alias = "document", short = 'd')]
    document: Option<String>,
    #[arg(long, short = 'p', default_value_t = 0)]
    page: i32,
    #[arg(long,aliases=["study-set","studyset-id"],short='s')]
    studyset: Option<String>,
    #[command(flatten)]
    region: Region,
    #[arg(long,short='c',default_value_t=0,value_parser=clap::value_parser!(i32).range(0..=15))]
    color: i32,
    #[arg(long = "lang", alias = "languages", value_delimiter = ',')]
    languages: Vec<String>,
    #[arg(long, visible_aliases = ["auto-node", "add-to-map"], conflicts_with = "no_node")]
    add_node: bool,
    #[arg(long, alias = "no-add-to-map")]
    no_node: bool,
    #[arg(long, alias = "parent-id")]
    parent: Option<String>,
    #[arg(long = "tag", alias = "tags", value_delimiter = ',')]
    tags: Vec<String>,
}
#[derive(clap::Args)]
pub(super) struct OcrArgs {
    #[arg(value_name = "EXCERPT-OR-DOCUMENT")]
    id: Option<String>,
    #[arg(long, alias = "id")]
    excerpt: Option<String>,
    #[command(flatten)]
    capture: Capture,
    #[arg(long)]
    replace_text: bool,
    #[arg(long)]
    create_excerpt: bool,
}
#[derive(Subcommand)]
pub(super) enum ExcerptCmd {
    #[command(aliases=["rect","crop"])]
    CreateRect {
        #[arg(value_name = "DOCUMENT")]
        id: Option<String>,
        #[command(flatten)]
        capture: Capture,
        #[arg(long,aliases=["content","quote"])]
        text: Option<String>,
        #[arg(long, alias = "run-ocr")]
        ocr: bool,
    },
    Ocr(OcrArgs),
    OcrRect(OcrArgs),
}
impl ExcerptCmd {
    pub(super) fn uses_host(&self) -> bool {
        let capture = match self {
            Self::CreateRect { capture, .. } => capture,
            Self::Ocr(a) | Self::OcrRect(a) => &a.capture,
        };
        capture.studyset.is_some()
    }

    pub(super) fn mutates_history(&self) -> bool {
        match self {
            Self::CreateRect { .. } => true,
            Self::Ocr(a) | Self::OcrRect(a) => {
                a.create_excerpt
                    || a.capture.studyset.is_some()
                    || a.excerpt.is_some()
                    || (a.id.is_some() && a.capture.document.is_none())
            }
        }
    }
}

fn scoped(db: &AexusDatabase, d: &AexusDocument, sid: Option<&str>) -> Result<Option<StudySet>> {
    let s = sid.map(|id| study_set(db, id, false)).transpose()?;
    if let Some(s) = &s {
        ensure!(
            s.document_ids.contains(&d.id),
            "Document is outside the selected study set"
        );
    }
    Ok(s)
}

fn output(out: &Output, data: Value, quiet: Vec<String>, human: String) -> Result<()> {
    if out.quiet {
        out.emit(&quiet, String::new)
    } else {
        out.emit(&data, || human)
    }
}
