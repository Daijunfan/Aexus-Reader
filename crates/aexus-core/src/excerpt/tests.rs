use super::{create_excerpt, CreateExcerptError, CreateExcerptInput};
use crate::models::{AexusDocument, CodableRect, DocumentFormat, ExcerptKind, MediaTimeRange, StudySet};
use crate::AexusDatabase;
use aexus_mind::{Sheet, Topic, Workbook};
use anyhow::{Context, Result};
use base64::Engine as _;
use std::io::Cursor;
use std::path::PathBuf;

struct Fixture {
    // Close the SQLite handles before TempDir removes their directory on Windows.
    db: AexusDatabase,
    document: AexusDocument,
    study: StudySet,
    _directory: tempfile::TempDir,
}

impl Fixture {
    fn new() -> Result<Self> {
        let directory = tempfile::tempdir()?;
        let db = AexusDatabase::open(directory.path().join("reader.sqlite"))?;
        let document = AexusDocument::new(
            "source",
            directory.path().join("source.pdf").to_string_lossy(),
            DocumentFormat::Pdf,
            2,
            0,
        );
        db.upsert_document(&document)?;
        let study = StudySet::new("study", vec![document.id.clone()]);
        let workbook = Workbook::single_sheet(Sheet::new("sheet", Topic::new("root")));
        db.create_study_with_workbook(&study, &workbook)?;
        Ok(Self { db, document, study, _directory: directory })
    }

    fn input(&self, image_png_base64: String) -> CreateExcerptInput {
        CreateExcerptInput {
            study_set_id: self.study.id.clone(),
            document_id: self.document.id.clone(),
            page_index: 1,
            text: "保留原文与 𠮷".into(),
            color_index: 3,
            rects: vec![CodableRect {
                x: 0.1,
                y: 0.2,
                width: 0.3,
                height: 0.4,
                is_normalized: true,
            }],
            kind: Some(ExcerptKind::RectImage),
            text_geometry_anchor: None,
            media_range: None,
            auto_add_to_mind_map: Some(true),
            image_png_base64: Some(image_png_base64),
            target_parent_topic_id: None,
            sheet_index: Some(0),
        }
    }

    fn media_paths(&self) -> Result<Vec<PathBuf>> {
        let mut paths = std::fs::read_dir(self.db.media_dir())?
            .map(|entry| entry.map(|entry| entry.path()))
            .collect::<std::io::Result<Vec<_>>>()?;
        paths.sort();
        Ok(paths)
    }

    fn indexed_row_count(&self) -> Result<i64> {
        self.db.with_conn(|conn| {
            Ok(conn.query_row("SELECT count(*) FROM aexus_fts", [], |row| row.get(0))?)
        })
    }
}

fn png_data_url() -> Result<String> {
    let pixels = image::RgbaImage::from_pixel(2, 3, image::Rgba([20, 40, 60, 255]));
    let mut bytes = Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(pixels).write_to(&mut bytes, image::ImageFormat::Png)?;
    Ok(format!(
        "data:image/png;base64,{}",
        base64::engine::general_purpose::STANDARD.encode(bytes.into_inner()),
    ))
}

#[test]
fn text_capture_keeps_the_selected_occurrence_across_reload_and_recolor() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let book = AexusDocument::new("Book", "/book.epub", DocumentFormat::Epub, 1, 0);
    db.upsert_document(&book)?;
    let anchor = serde_json::json!({
        "schemaVersion": 1, "sectionIndex": 0, "utf16Length": 9, "sourceTextDigest": "chapter",
        "points": [{"utf16Offset": 6, "dxInLineHeights": 0.0, "dyInLineHeights": 0.0}],
        "rectCorners": []
    });
    let input = serde_json::from_value(serde_json::json!({
        "studySetId": "", "documentId": book.id, "pageIndex": 0, "text": "abc",
        "kind": "text", "colorIndex": 1, "rects": [], "textGeometryAnchor": anchor
    }))?;
    let mut quote = create_excerpt(&db, input)?.excerpt;
    quote.color_index = 2;
    db.save_excerpt_changes(&quote, None)?;
    let saved = db.get_excerpt(&quote.id)?.unwrap();
    assert_eq!(serde_json::to_value(saved.text_geometry_anchor)?, anchor);
    Ok(())
}

#[test]
fn png_capture_preserves_pixels_source_and_ipc_contract() -> Result<()> {
    let fixture = Fixture::new()?;
    let input: CreateExcerptInput = serde_json::from_value(serde_json::json!({
        "studySetId": fixture.study.id.clone(),
        "documentId": fixture.document.id.clone(),
        "pageIndex": 1,
        "text": "保留原文与 𠮷",
        "colorIndex": 3,
        "rects": [{"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.4, "isNormalized": true}],
        "kind": "rectImage",
        "imagePngBase64": png_data_url()?,
        "sheetIndex": 0
    }))?;
    let expected_rects = input.rects.clone();
    let output = create_excerpt(&fixture.db, input)?;

    assert_eq!(output.excerpt.study_set_id, fixture.study.id);
    assert_eq!(output.excerpt.document_id, fixture.document.id);
    assert_eq!(output.excerpt.page_index, 1);
    assert_eq!(output.excerpt.color_index, 3);
    assert_eq!(output.excerpt.kind, ExcerptKind::RectImage);
    assert_eq!(output.excerpt.text, "保留原文与 𠮷");
    assert_eq!(output.excerpt.rects, expected_rects);
    assert_eq!(output.excerpt.media_range, None);
    assert_eq!(output.linked_topic_id, output.excerpt.linked_node_id);
    assert_eq!(
        fixture.db.get_excerpt(&output.excerpt.id)?.as_ref(),
        Some(&output.excerpt),
    );

    let path = PathBuf::from(output.excerpt.image_path.as_deref().context("missing published PNG")?);
    assert_eq!(path.parent(), Some(fixture.db.media_dir().as_path()));
    assert_eq!(fixture.media_paths()?, vec![path.clone()]);
    let saved = image::load_from_memory_with_format(&std::fs::read(&path)?, image::ImageFormat::Png)?;
    assert_eq!((saved.width(), saved.height()), (2, 3));
    assert_eq!(saved.to_rgba8().into_raw(), [20_u8, 40, 60, 255].repeat(6));

    let linked = output.linked_topic_id.as_deref().context("missing linked topic")?;
    let (_, workbook) = fixture.db.get_study_workbook(&fixture.study.id)?.context("missing workbook")?;
    let topic = workbook.topics().find(|(_, topic)| topic.id == linked).context("linked topic not saved")?.1;
    assert_eq!(topic.notes, output.excerpt.text);
    let wire = serde_json::to_value(&output)?;
    assert_eq!(wire["linkedTopicId"].as_str(), Some(linked));
    assert_eq!(wire["excerpt"]["studySetID"].as_str(), Some(fixture.study.id.as_str()));
    assert_eq!(wire.as_object().context("output must be an object")?.len(), 2);
    Ok(())
}

#[test]
fn failed_capture_removes_new_media_and_rolls_back_database() -> Result<()> {
    enum Failure {
        MissingParent,
        OutOfBoundsPage,
        ExcerptWrite,
    }

    for failure in [Failure::MissingParent, Failure::OutOfBoundsPage, Failure::ExcerptWrite] {
        let fixture = Fixture::new()?;
        let preserved = fixture.db.media_dir().join("existing.png");
        std::fs::write(&preserved, b"pre-existing asset")?;
        let before_media = fixture.media_paths()?;
        let before_workbook = fixture.db.get_study_workbook(&fixture.study.id)?;
        let before_index = fixture.indexed_row_count()?;
        let mut input = fixture.input(png_data_url()?);
        let expected = match failure {
            Failure::MissingParent => {
                input.target_parent_topic_id = Some("missing-parent".into());
                "选中的父主题已移除"
            }
            Failure::OutOfBoundsPage => {
                input.page_index = fixture.document.page_count;
                "来源页码超出范围"
            }
            Failure::ExcerptWrite => {
                fixture.db.with_conn(|conn| {
                    conn.execute_batch(
                        "CREATE TRIGGER reject_captured_excerpt BEFORE INSERT ON excerpts
                         BEGIN SELECT RAISE(ABORT, 'excerpt storage rejected'); END;",
                    )?;
                    Ok(())
                })?;
                "excerpt storage rejected"
            }
        };
        let error = create_excerpt(&fixture.db, input).expect_err("capture should fail");
        assert!(matches!(&error, CreateExcerptError::Database(_)));
        assert!(error.to_string().contains(expected), "unexpected error: {error}");
        assert_eq!(fixture.media_paths()?, before_media);
        assert_eq!(std::fs::read(&preserved)?, b"pre-existing asset");
        assert!(fixture.db.list_excerpts(Some(&fixture.study.id), None)?.is_empty());
        assert_eq!(fixture.db.get_study_workbook(&fixture.study.id)?, before_workbook);
        assert_eq!(fixture.indexed_row_count()?, before_index);
    }
    Ok(())
}

#[test]
fn input_validation_precedes_image_publication() -> Result<()> {
    let fixture = Fixture::new()?;
    // A valid PNG would fail to publish here. Parameter errors must still win.
    let media_dir = fixture.db.media_dir();
    std::fs::remove_dir(&media_dir)?;
    let before_workbook = fixture.db.get_study_workbook(&fixture.study.id)?;
    let image = png_data_url()?;
    let cases = [
        (-1, 3, None, "页码或摘录颜色无效"),
        (1, -1, None, "页码或摘录颜色无效"),
        (1, 16, None, "页码或摘录颜色无效"),
        (1, 3, Some(MediaTimeRange { start_ms: -1, end_ms: 10 }), "无效媒体时间范围"),
        (1, 3, Some(MediaTimeRange { start_ms: 10, end_ms: 10 }), "无效媒体时间范围"),
    ];
    for (page_index, color_index, media_range, expected) in cases {
        let mut input = fixture.input(image.clone());
        input.page_index = page_index;
        input.color_index = color_index;
        input.media_range = media_range;
        let error = create_excerpt(&fixture.db, input).expect_err("input should be rejected");
        assert!(matches!(
            &error,
            CreateExcerptError::InvalidLocationOrColor | CreateExcerptError::InvalidMediaRange,
        ));
        assert_eq!(error.to_string(), expected);
        assert!(!media_dir.exists());
    }
    assert!(fixture.db.list_excerpts(Some(&fixture.study.id), None)?.is_empty());
    assert_eq!(fixture.db.get_study_workbook(&fixture.study.id)?, before_workbook);
    Ok(())
}
