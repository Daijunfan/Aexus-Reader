use super::{document, study_set, Output};
use aexus_core::{
    fold_export::{self as service, FoldExportControl, FoldExportRequest},
    models::DocumentFormat,
    AexusDatabase,
};
use anyhow::{ensure, Context, Result};
use std::path::PathBuf;

#[derive(clap::Args)]
pub(super) struct Args {
    document: String,
    fold: Option<uuid::Uuid>,
    #[arg(long, short = 'o', alias = "output")]
    out: PathBuf,
    #[arg(long,short='s',aliases=["studyset-id","study-set"])]
    studyset: Option<String>,
    #[arg(long, default_value_t = 2.)]
    scale: f64,
}

pub(super) fn run(db: &AexusDatabase, out: &Output, args: Args) -> Result<()> {
    service::validate_options(&args.out, args.scale)?;
    let doc = document(db, &args.document, false)?;
    ensure!(doc.format == DocumentFormat::Pdf, "Folds require a PDF");
    let study = args
        .studyset
        .as_deref()
        .map(|id| study_set(db, id, false))
        .transpose()?;
    if let Some(study) = &study {
        ensure!(
            study.document_ids.contains(&doc.id),
            "Study does not contain this document"
        );
    }
    if let Some(id) = args.fold {
        doc.pdf_reading_folds
            .as_deref()
            .unwrap_or_default()
            .iter()
            .find(|fold| uuid::Uuid::parse_str(&fold.id).ok() == Some(id))
            .context("Selected fold not found")?;
    }
    let request = FoldExportRequest {
        document_id: doc.id,
        study_set_id: study.map(|study| study.id),
        fold_id: args.fold,
        output_path: args.out,
        scale: args.scale,
    };
    let control = FoldExportControl::new();
    let summary = service::export(db, &request, &control)?;
    if out.quiet {
        out.emit(&summary.output_path.to_string_lossy().as_ref(), String::new)
    } else {
        let record = serde_json::to_value(&summary)?;
        out.emit(&record, || {
            format!(
                "{} pages exported to {}",
                summary.page_count,
                summary.output_path.display()
            )
        })
    }
}

pub(super) fn notes(
    db: &AexusDatabase,
    out: &Output,
    document: String,
    studyset: Option<String>,
    path: PathBuf,
    scale: f64,
) -> Result<()> {
    run(
        db,
        out,
        Args {
            document,
            fold: None,
            out: path,
            studyset,
            scale,
        },
    )
}
