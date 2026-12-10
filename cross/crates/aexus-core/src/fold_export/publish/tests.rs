use super::*;
use crate::fold_export::{fixtures, FoldExportError, FoldExportPublication, FoldExportState};
use crate::models::{AexusDocument, DocumentFormat};
use std::io::Write;

#[test]
fn accepted_cancellation_leaves_existing_destination_untouched() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let db = AexusDatabase::open(directory.path().join("reader.sqlite"))?;
    let document = AexusDocument::new("source", "source.pdf", DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&document)?;
    let output = directory.path().join("result.pdf");
    std::fs::write(&output, b"original destination")?;
    let snapshot = crate::fold_export::snapshot::Snapshot::capture(
        &db, &fixtures::request(&document.id, &output), &PdfExportWork::default(),
    )?;
    let destination = Destination::prepare(&db, &snapshot, &output)?;
    let mut staged = NamedTempFile::new_in(destination.parent())?;
    staged.write_all(b"replacement")?;
    let summary = FoldExportSummary {
        document_id: document.id, study_set_id: None, fold_id: None, output_path: output.clone(),
        page_count: 1, pixel_width: None, pixel_height: None, byte_size: 0, included_note_count: 0,
    };
    let control = FoldExportControl::new();
    let guard = control.begin()?;
    let check = control.clone();
    let work = PdfExportWork::background(move || check.check().map_err(anyhow::Error::from));
    control.request_cancel();
    let result = commit(&db, staged, &destination, &SourceFiles::default(), summary, &work, &control)
        .map_err(FoldExportError::from_anyhow);
    assert_eq!(guard.finish(result).expect_err("cancel before rename").kind, FoldExportErrorKind::Cancelled);
    assert_eq!(std::fs::read(&output)?, b"original destination");
    assert_eq!(control.state(), FoldExportState::Cancelled);
    assert_eq!(control.publication(), FoldExportPublication::NotPublished);
    Ok(())
}
