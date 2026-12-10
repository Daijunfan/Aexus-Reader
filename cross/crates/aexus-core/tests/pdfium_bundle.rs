use std::path::Path;

use aexus_core::pdf_engine::{extract_pdf_page_spans, pdfium_available, render_pdf_page_png};
use base64::Engine;

// CI provisions PDFium on both operating systems before running this integration test.
#[test]
#[ignore = "requires the platform PDFium dynamic library"]
fn native_pdfium_rasterizes_and_selects_two_chinese_pages() {
    assert!(
        pdfium_available(),
        "cannot load the platform PDFium library"
    );
    let file =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("src/showcase/01_主动精读与认知重构指南.pdf");
    let mut previous = None;
    for index in 0..2 {
        let page = render_pdf_page_png(&file, index, 2.0, false, None).unwrap();
        assert_eq!(page.page_index, index);
        assert_eq!((page.width_px, page.height_px), (1190, 1684));
        let bytes = base64::engine::general_purpose::STANDARD
            .decode(page.png_base64)
            .unwrap();
        let image = image::load_from_memory(&bytes).unwrap().into_rgb8();
        assert!(image.pixels().any(|pixel| pixel.0.iter().all(|v| *v < 85)));
        assert!(image.pixels().any(|pixel| pixel.0.iter().all(|v| *v > 240)));
        if let Some(prior) = previous {
            assert!(bytes != prior, "duplicate page raster");
        }
        previous = Some(bytes);
        let spans = extract_pdf_page_spans(&file, index).unwrap();
        assert!(spans.iter().any(|span| span.text.contains("FSRS")));
        assert!(spans
            .iter()
            .any(|span| span.width > 0.0 && span.height > 0.0));
    }
}

#[test]
#[ignore = "requires the platform PDFium dynamic library"]
fn note_anchor_uses_inherited_boxes_on_a_rotated_page() {
    use aexus_core::models::CodablePoint;
    use aexus_core::pdf_engine::native_anchor_from_viewport;
    use lopdf::{dictionary, Document, Object};

    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("inherited.pdf");
    let mut pdf = Document::with_version("1.5");
    let pages = pdf.new_object_id();
    let media = pdf.add_object(Object::Array(vec![
        (-40).into(),
        (-70).into(),
        200.into(),
        260.into(),
    ]));
    let crop = pdf.add_object(Object::Array(vec![
        20.into(),
        60.into(),
        140.into(),
        240.into(),
    ]));
    let page = pdf.add_object(dictionary! {
        "Type" => "Page", "Parent" => pages, "Resources" => dictionary! {}
    });
    pdf.objects.insert(
        pages,
        dictionary! {
            "Type" => "Pages", "Count" => 1, "Kids" => vec![Object::Reference(page)],
            "MediaBox" => media, "CropBox" => crop, "Rotate" => 90
        }
        .into(),
    );
    let root = pdf.add_object(dictionary! {"Type" => "Catalog", "Pages" => pages});
    pdf.trailer.set("Root", root);
    pdf.save(&path).unwrap();

    // The center of the cropped viewport is (80, 150) in the inherited MediaBox.
    let anchor = native_anchor_from_viewport(&path, 0, CodablePoint { x: 0.5, y: 0.5 }).unwrap();
    assert!((anchor.x - 0.5).abs() < 0.0001, "x = {}", anchor.x);
    assert!((anchor.y - 2.0 / 3.0).abs() < 0.0001, "y = {}", anchor.y);
}

#[test]
#[ignore = "requires the platform PDFium dynamic library"]
fn mixed_font_pdf_selection_preserves_the_native_line_overlap() {
    use aexus_core::models::CodableRect;
    use aexus_core::pdf_engine::pdfium_selection_lines;

    let source =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("src/showcase/01_主动精读与认知重构指南.pdf");
    let region = |y| CodableRect {
        x: 64.0,
        y,
        width: 465.0,
        height: 42.0,
        is_normalized: false,
    };
    let groups = pdfium_selection_lines(&source, 0, &[region(552.0), region(444.0)]).unwrap();
    assert_eq!(groups.len(), 2);
    assert_eq!(
        groups[0].len(),
        2,
        "separate original selection lines: {:?}",
        groups[0]
    );
    assert_eq!(
        groups[1].len(),
        2,
        "mixed-font selection lines: {:?}",
        groups[1]
    );
    let overlap = |lines: &[CodableRect]| {
        let (first, second) = (&lines[0], &lines[1]);
        assert!(first.is_normalized && second.is_normalized);
        ((first.y + first.height).min(second.y + second.height) - first.y.max(second.y)) * 842.0
    };
    // The two original PDFKit selections have a 5.8 pt gap and a 13.84 pt overlap respectively.
    // The latter contains an isolated, unmapped glyph in a separate PDF text object.
    let ordinary = overlap(&groups[0]);
    let mixed = overlap(&groups[1]);
    assert!(
        ordinary < -2.0,
        "an ordinary selection acquired a spurious overlap: {ordinary} pt"
    );
    assert!(
        (mixed - 13.8375).abs() < 2.0,
        "mixed-font line overlap: {mixed} pt, {:?}",
        groups[1]
    );
}
