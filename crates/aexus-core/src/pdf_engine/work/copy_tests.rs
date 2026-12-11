use super::PdfExportWork;
use crate::models::{AexusDocument, DocumentFormat};
use crate::pdf_engine::{
    export_document_pdf, export_document_pdf_with_work, PdfExportMode, PdfExportOptions,
};
use crate::AexusDatabase;
use anyhow::Result;
use lopdf::{dictionary, Document, Object, Stream};
use std::fs;
use std::path::Path;
use std::sync::{atomic::{AtomicU64, Ordering}, Arc};

#[derive(Debug)]
struct CopyCancelled;

impl std::fmt::Display for CopyCancelled {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("cancelled during source copy")
    }
}

impl std::error::Error for CopyCancelled {}

fn large_source(path: &Path) -> Result<()> {
    let mut document = Document::new();
    let tree = document.new_object_id();
    let content = document.add_object(
        Stream::new(dictionary! {}, vec![b' '; PdfExportWork::IO_CHECKPOINT_BYTES * 3])
            .with_compression(false),
    );
    let page = document.add_object(dictionary! {
        "Type" => "Page", "Parent" => tree,
        "MediaBox" => vec![0.into(), 0.into(), 100.into(), 200.into()],
        "Resources" => dictionary! {}, "Contents" => content,
    });
    document.objects.insert(tree, dictionary! {
        "Type" => "Pages", "Count" => 1, "Kids" => vec![Object::Reference(page)],
    }.into());
    let root = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => tree });
    document.trailer.set("Root", root);
    document.save(path)?;
    Ok(())
}

#[test]
fn source_copy_cancels_within_first_chunk_and_preserves_existing_target() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let source = directory.path().join("source.pdf");
    large_source(&source)?;
    let chunk = u64::try_from(PdfExportWork::IO_CHECKPOINT_BYTES)?;
    assert!(fs::metadata(&source)?.len() > chunk * 3);
    let output_directory = directory.path().join("outputs");
    fs::create_dir(&output_directory)?;
    let output = output_directory.join("result.pdf");
    fs::write(&output, b"previous valid target bytes")?;

    let db = AexusDatabase::open_in_memory()?;
    let document = AexusDocument::new("Source", source.to_string_lossy(), DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&document)?;
    let options = PdfExportOptions { mode: PdfExportMode::Source, ..Default::default() };
    let observed = Arc::new(AtomicU64::new(0));
    let measured = Arc::clone(&observed);
    let watched_directory = output_directory.clone();
    let existing_target = output.clone();
    let work = PdfExportWork::background(move || {
        for entry in fs::read_dir(&watched_directory)? {
            let entry = entry?;
            if entry.path() == existing_target { continue; }
            let metadata = fs::metadata(entry.path())?;
            if metadata.is_file() {
                measured.fetch_max(metadata.len(), Ordering::AcqRel);
                if metadata.len() > 0 { return Err(CopyCancelled.into()); }
            }
        }
        Ok(())
    });
    let error = export_document_pdf_with_work(
        &db, Some(&document.id), None, &output, &options, &work,
    ).expect_err("source copy must stop at its first completed batch");
    assert!(error.is::<CopyCancelled>());
    let source_len = fs::metadata(&source)?.len();
    assert!((1..source_len).contains(&observed.load(Ordering::Acquire)));
    assert_eq!(fs::read(&output)?, b"previous valid target bytes");
    let remaining = fs::read_dir(&output_directory)?
        .map(|entry| entry.map(|entry| entry.path()))
        .collect::<std::io::Result<Vec<_>>>()?;
    assert_eq!(remaining, vec![output.clone()]);

    let summary = export_document_pdf(&db, Some(&document.id), None, &output, &options)?;
    assert_eq!(summary.exported_page_count, 1);
    assert_eq!(summary.byte_size, fs::metadata(&source)?.len());
    assert_eq!(fs::read(&output)?, fs::read(&source)?);
    Ok(())
}
