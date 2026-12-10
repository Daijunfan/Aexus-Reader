use super::*;
use crate::models::{AexusDocument, DocumentFormat};
use anyhow::Result;
use serde_json::json;

#[test]
fn pure_option_validation_preserves_cli_order_and_display_messages() {
    let extension = validate_options(std::path::Path::new("out.txt"), f64::NAN).expect_err("extension first");
    assert_eq!(extension.kind, FoldExportErrorKind::InvalidRequest);
    assert_eq!(extension.to_string(), "Select .pdf or .png as output");
    let scale = validate_options(std::path::Path::new("out.pdf"), 0.).expect_err("invalid scale");
    assert_eq!(scale.to_string(), "Scale must be positive and finite");
    assert!(validate_options(std::path::Path::new("out.PNG"), 0.01).is_ok());
    assert!(validate_options(std::path::Path::new("out.pdf"), f64::MAX).is_err());
}

#[test]
fn cancelled_request_does_not_resolve_missing_inputs_or_reuse_control() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let request = fixtures::request("missing", "out.pdf");
    let control = FoldExportControl::new();
    control.request_cancel();
    assert_eq!(export(&db, &request, &control).expect_err("cancelled").kind, FoldExportErrorKind::Cancelled);
    assert_eq!(control.publication(), FoldExportPublication::NotPublished);
    assert_eq!(export(&db, &request, &control).expect_err("already used").kind, FoldExportErrorKind::AlreadyStarted);
    assert_eq!(control.state(), FoldExportState::Cancelled);
    Ok(())
}

#[test]
fn plain_pdf_export_uses_private_snapshot_and_returns_existing_wire_receipt() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let db = AexusDatabase::open(directory.path().join("reader.sqlite"))?;
    let source = directory.path().join("input.pdf");
    fixtures::pdf(100, 200, 2).save(&source)?;
    let document = AexusDocument::new("book", source.to_string_lossy(), DocumentFormat::Pdf, 2, 0);
    db.upsert_document(&document)?;
    let original_bytes = std::fs::read(&source)?;
    let original_document = serde_json::to_value(db.get_document(&document.id)?)?;
    let request = fixtures::request(&document.id, directory.path().join("export/result.pdf"));
    let control = FoldExportControl::new();
    let summary = export(&db, &request, &control)?;
    assert_eq!(summary.page_count, 2);
    assert_eq!((summary.pixel_width, summary.pixel_height, summary.included_note_count), (None, None, 0));
    assert!(summary.byte_size > 0);
    assert_eq!(control.state(), FoldExportState::Committed);
    assert_eq!(control.publication(), FoldExportPublication::Committed);
    assert_eq!(std::fs::read(&source)?, original_bytes);
    assert_eq!(serde_json::to_value(db.get_document(&document.id)?)?, original_document);
    assert_eq!(lopdf::Document::load(&summary.output_path)?.get_pages().len(), 2);
    let wire = serde_json::to_value(&summary)?;
    assert_eq!(wire.as_object().map(|value| value.len()), Some(9));
    assert_eq!(wire["documentID"], json!(document.id));
    assert!(wire["studySetID"].is_null() && wire["foldID"].is_null());
    assert!(wire["pixelWidth"].is_null() && wire["pixelHeight"].is_null());
    assert_eq!(serde_json::to_value(FoldExportCancelResult::Finished { state: FoldExportState::Committed })?,
        json!({"status":"finished","state":"committed"}));
    Ok(())
}

#[cfg(unix)]
#[test]
fn non_utf8_output_is_rejected_before_any_publication() {
    use std::os::unix::ffi::OsStringExt;
    let output = std::path::PathBuf::from(std::ffi::OsString::from_vec(b"bad-\xff.pdf".to_vec()));
    let error = validate_options(&output, 2.).expect_err("non UTF-8 path");
    assert_eq!(error.kind, FoldExportErrorKind::InvalidRequest);
}
