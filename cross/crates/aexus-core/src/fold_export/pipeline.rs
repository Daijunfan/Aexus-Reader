use super::budget::Budget;
use super::control::FoldExportControl;
use super::destination::Destination;
use super::files::{self, SourceFiles};
use super::options::{self, Format};
use super::snapshot::{self, Snapshot};
use super::{notes, plan, png, publish, raster, FoldExportRequest, FoldExportSummary};
use crate::db::AexusDatabase;
use crate::pdf_engine::{self as pdf, PdfExportMode, PdfExportOptions, PdfExportWork};
use anyhow::Result;
use lopdf::Document;
use std::fs::File;
use tempfile::NamedTempFile;

fn layer_options(mode: PdfExportMode) -> PdfExportOptions {
    PdfExportOptions { mode, margin_column: false, include_popup_notes: false, ..Default::default() }
}

pub(super) fn run(
    db: &AexusDatabase, request: &FoldExportRequest, control: &FoldExportControl,
) -> Result<FoldExportSummary> {
    options::validate_options(&request.output_path, request.scale)?;
    let format = options::format(&request.output_path)?;
    let check = control.clone();
    let mut budget = Budget::default();
    let work = PdfExportWork::background(move || check.check().map_err(anyhow::Error::from))
        .with_raster_charge(budget.charge());
    let mut snapshot = Snapshot::capture(db, request, &work)?;
    work.check()?;
    let destination = Destination::prepare(db, &snapshot, &request.output_path)?;
    let directory = tempfile::tempdir()?;
    let stage = AexusDatabase::open(directory.path().join("reader.sqlite"))?;
    let mut sources = SourceFiles::default();
    snapshot.install(&stage, directory.path(), &mut sources, &work)?;
    let study_id = snapshot.study.as_ref().map(|study| study.id.clone());
    let study = study_id.as_deref();
    let source = directory.path().join("original.pdf");
    pdf::export_document_pdf_with_work(&stage, Some(&snapshot.document.id), study,
        &source, &layer_options(PdfExportMode::Source), &work)?;
    sources.verify(&work)?;
    work.check()?;
    let (pages, original_page_count) = {
        let document = Document::load(&source)?;
        let pages = plan::build(&document, &snapshot.folds, request.fold_id.is_some(), &work)?;
        (pages, document.get_pages().len())
    };
    budget.reserve_crops(&pages, request.scale, &work)?;
    snapshot::stage_source(&stage, &snapshot.document, &source, original_page_count)?;
    let marked = directory.path().join("marked.pdf");
    pdf::export_document_pdf_with_work(&stage, Some(&snapshot.document.id), study,
        &marked, &layer_options(PdfExportMode::Flattened), &work)?;
    let folded = directory.path().join("folded.pdf");
    raster::fold(&marked, &folded, &pages, original_page_count, request.scale, &mut budget, &work)?;
    snapshot::stage_source(&stage, &snapshot.document, &folded, pages.len())?;
    let notes = snapshot.take_notes();
    let included_note_count = notes::retain(&snapshot, &stage, &pages, notes, &mut sources, &work)?;
    let mut options = layer_options(PdfExportMode::Flattened);
    options.include_excerpts = false;
    options.include_annotations = false;
    let final_pdf = directory.path().join("with-paper.pdf");
    let report = pdf::export_document_pdf_with_work(&stage, Some(&snapshot.document.id), study,
        &final_pdf, &options, &work)?;
    work.check()?;
    let mut staged = NamedTempFile::new_in(destination.parent())?;
    let (pixel_width, pixel_height) = match format {
        Format::Pdf => {
            files::copy(&mut File::open(&final_pdf)?, staged.as_file_mut(), &work)?;
            (None, None)
        }
        Format::Png => {
            let (width, height) = png::write(staged.as_file_mut(), &final_pdf, request.scale, &budget, &work)?;
            (Some(width), Some(height))
        }
    };
    let summary = FoldExportSummary {
        document_id: snapshot.document.id, study_set_id: study_id, fold_id: request.fold_id,
        output_path: destination.path.clone(), page_count: report.exported_page_count,
        pixel_width, pixel_height, byte_size: 0, included_note_count,
    };
    publish::commit(db, staged, &destination, &sources, summary, &work, control)
}
