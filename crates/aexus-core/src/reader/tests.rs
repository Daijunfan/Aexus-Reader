use super::{
    create_blank_notebook, create_virtual_pdf, get_markdown_content, run_ocr_on_region, ReaderError,
};
use crate::models::{AexusDocument, CodableRect, DocumentFormat, VirtualPdfLayout};
use crate::AexusDatabase;
use anyhow::Result;

struct Fixture {
    db: AexusDatabase,
    directory: tempfile::TempDir,
}

impl Fixture {
    fn new() -> Result<Self> {
        let directory = tempfile::tempdir()?;
        let db = AexusDatabase::open(directory.path().join("reader.sqlite"))?;
        Ok(Self { db, directory })
    }

    fn document(&self, name: &str, format: DocumentFormat) -> Result<AexusDocument> {
        let document = AexusDocument::new(
            name,
            self.directory.path().join(name).to_string_lossy(),
            format,
            1,
            0,
        );
        self.db.upsert_document(&document)?;
        Ok(document)
    }
}

#[test]
fn text_reader_preserves_decoder_and_missing_document_contract() -> Result<()> {
    let fixture = Fixture::new()?;
    let document = fixture.document("notes.MD", DocumentFormat::Markdown)?;
    let text = "# 笔记\n保留 𠮷 与换行\n";
    std::fs::write(&document.file_path, format!("\u{feff}{text}"))?;
    assert_eq!(get_markdown_content(&fixture.db, &document.id)?, text);
    let error = get_markdown_content(&fixture.db, "missing").expect_err("missing document");
    assert!(matches!(&error, ReaderError::DocumentNotFound));
    assert_eq!(error.to_string(), "document not found");
    Ok(())
}

#[test]
fn ocr_rejects_invalid_inputs_before_starting_native_recognition() -> Result<()> {
    let fixture = Fixture::new()?;
    let document = fixture.document("unavailable.png", DocumentFormat::Image)?;
    let selection = CodableRect {
        x: 0.1,
        y: 0.2,
        width: 0.3,
        height: 0.4,
        is_normalized: true,
    };
    let error = run_ocr_on_region(&fixture.db, "missing", 0, selection).expect_err("missing document");
    assert!(matches!(&error, ReaderError::OcrDocumentNotFound));
    assert_eq!(error.to_string(), "找不到文档");
    let error = run_ocr_on_region(&fixture.db, &document.id, 1, selection).expect_err("invalid page");
    assert!(matches!(&error, ReaderError::PageOutOfRange));
    assert_eq!(error.to_string(), "页码超出范围");
    let invalid = CodableRect {
        width: f64::NAN,
        ..selection
    };
    let error = run_ocr_on_region(&fixture.db, &document.id, 0, invalid).expect_err("invalid region");
    assert!(matches!(&error, ReaderError::InvalidOcrRegion));
    assert_eq!(error.to_string(), "请选择有效的 OCR 区域");

    let text = fixture.document("notes.md", DocumentFormat::Markdown)?;
    let error = run_ocr_on_region(&fixture.db, &text.id, 0, selection).expect_err("unsupported format");
    assert!(matches!(&error, ReaderError::UnsupportedOcrDocument));
    assert_eq!(error.to_string(), "当前文档格式没有可框选的 OCR 页面");

    image::RgbaImage::from_pixel(2, 2, image::Rgba([255, 255, 255, 255])).save(&document.file_path)?;
    let outside = CodableRect {
        x: 1.0,
        ..selection
    };
    let error = run_ocr_on_region(&fixture.db, &document.id, 0, outside).expect_err("outside region");
    assert!(matches!(&error, ReaderError::OcrRegionOutsidePage));
    assert_eq!(error.to_string(), "OCR 区域在页面之外");
    Ok(())
}

#[test]
fn invalid_notebooks_keep_existing_pdf_errors_and_publish_no_document() -> Result<()> {
    let fixture = Fixture::new()?;
    let error = create_blank_notebook(&fixture.db, "blank".into(), "grid", 0, None)
        .expect_err("invalid page count");
    assert_eq!(error.to_string(), "笔记本页数必须为 1–100000");
    let error = create_virtual_pdf(
        &fixture.db,
        "virtual".into(),
        VirtualPdfLayout { pages: Vec::new() },
    )
    .expect_err("empty virtual layout");
    assert_eq!(error.to_string(), "virtual PDF layout has no pages");
    assert!(fixture.db.list_documents(true)?.is_empty());
    Ok(())
}

#[test]
fn markdown_keeps_local_images_without_indexing_binary_data_or_changing_source() -> Result<()> {
    let fixture = Fixture::new()?;
    let dir = fixture.directory.path().join("texts");
    std::fs::create_dir_all(dir.join("images"))?;
    let chart = dir.join("images/图 1.png");
    image::RgbImage::new(3, 2).save(&chart)?;
    std::fs::copy(&chart, dir.parent().unwrap().join("outside.png"))?;
    let file = dir.join("note.md");
    let source = "# Note\r\n![图](images/图%201.png)\r\n```\n![code](images/图%201.png)\n```\n![ignore](../outside.png)";
    std::fs::write(&file, source)?;
    let doc = crate::import::import_local_document(&fixture.db, &file, None)?;
    std::fs::remove_dir_all(dir)?;
    let rendered = get_markdown_content(&fixture.db, &doc.id)?;
    assert!(rendered.starts_with("# Note\r\n![图](data:image/png;base64,"));
    assert_eq!(rendered.matches("data:image").count(), 1);
    assert!(rendered.ends_with("![ignore](../outside.png)"));
    assert_eq!(
        std::fs::read_to_string(doc.original_file_path.unwrap())?,
        source
    );
    assert!(fixture.db.search_full_text("base64", 20)?.is_empty());
    Ok(())
}
