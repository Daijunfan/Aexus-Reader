use super::*;
use crate::fold_export::types::{FoldExportError, FoldExportErrorKind};
use crate::pdf_engine::PdfPageGeometry;
use anyhow::Context;
use lopdf::{dictionary, content::Content, Object};
use std::sync::{atomic::{AtomicBool, Ordering}, Arc};

fn fixture() -> Result<(Document, Page)> {
    let mut doc = Document::with_version("1.5");
    let id = doc.add_object(dictionary! {
        "Type" => "Page", "MediaBox" => vec![0.into(), 0.into(), 100.into(), 100.into()]
    });
    let geometry = PdfPageGeometry::read(&doc, id)?;
    Ok((doc, Page { orig: 0, geometry, bands: vec![(0.0, 20.0), (70.0, 100.0)], height: 50.0 }))
}

fn span(text: &str, y: f64, height: f64) -> PdfTextSpan {
    PdfTextSpan {
        text: text.into(), line_bounds: None, writing_direction: None,
        x: 0.1, y, width: 0.3, height,
    }
}

fn cmap<'a>(doc: &'a Document, fonts: &Dictionary, name: &[u8]) -> Result<&'a [u8]> {
    let font = doc.get_dictionary(fonts.get(name)?.as_reference()?)?;
    let stream = doc.get_object(font.get(b"ToUnicode")?.as_reference()?)?.as_stream()?;
    Ok(&stream.content)
}

#[test]
fn partial_bands_keep_selectable_unicode_without_duplicate_or_removed_glyphs() -> Result<()> {
    let (mut doc, page) = fixture()?;
    let work = PdfExportWork::default();
    let selected = select_spans(&page,
        vec![span("A中😀", 0.05, 0.1), span("crossing line", 0.15, 0.2)], &work,
        || Ok(vec![
            span("duplicate", 0.06, 0.04), span("B", 0.16, 0.03),
            span("C", 0.25, 0.02), span("D", 0.75, 0.1),
        ]),
    )?;
    assert_eq!(selected.iter().map(|span| span.text.as_str()).collect::<Vec<_>>(), ["A中😀", "B", "D"]);
    let (bytes, fonts) = encode_spans(&mut doc, &page, &selected, &work)?;
    let source = std::str::from_utf8(&bytes)?;
    assert!(source.contains("/ActualText <FEFF00414E2DD83DDE00>"));
    assert!(!source.contains("crossing line"));
    let operations = Content::decode(&bytes)?.operations;
    assert!(operations.iter().filter(|op| op.operator == "Tr")
        .all(|op| op.operands.first().and_then(|value| value.as_i64().ok()) == Some(3)));
    let matrices: Vec<_> = operations.iter().filter(|op| op.operator == "Tm").collect();
    assert_eq!(matrices.len(), 3);
    for (matrix, expected_y) in matrices.iter().zip([35.0, 31.0, 15.0]) {
        let y = f64::from(matrix.operands.get(5).context("text origin")?.as_float()?);
        assert!((y - expected_y).abs() < 0.0001);
    }
    let mapping = std::str::from_utf8(cmap(&doc, &fonts, b"T0")?)?;
    assert!(mapping.contains("<03> <D83DDE00>"));
    let font = doc.get_dictionary(fonts.get(b"T0")?.as_reference()?)?;
    assert_eq!(font.get(b"Subtype")?.as_name()?, b"Type3");
    assert!(font.get(b"Widths")?.as_array()?.iter()
        .all(|width| matches!(width, Object::Integer(1000))));
    Ok(())
}

#[test]
fn font_pages_preserve_supplementary_unicode_at_the_single_byte_boundary() -> Result<()> {
    let mut alphabet = (0x100..0x1FA).map(char::from_u32)
        .collect::<Option<Vec<_>>>().context("test characters")?;
    alphabet.push('😀');
    let mut doc = Document::with_version("1.5");
    let fonts = fonts::build(&mut doc, &alphabet, &PdfExportWork::default())?;
    assert_eq!(fonts.len(), 2);
    let first = doc.get_dictionary(fonts.get(b"T0")?.as_reference()?)?;
    let second = doc.get_dictionary(fonts.get(b"T1")?.as_reference()?)?;
    assert_eq!(first.get(b"LastChar")?.as_i64()?, 250);
    assert_eq!(second.get(b"LastChar")?.as_i64()?, 1);
    assert!(std::str::from_utf8(cmap(&doc, &fonts, b"T1")?)?.contains("<01> <D83DDE00>"));
    Ok(())
}

#[test]
fn cancelled_text_work_stops_before_io_and_during_glyph_fallback() -> Result<()> {
    let (mut doc, page) = fixture()?;
    let work = PdfExportWork::background(|| Err(FoldExportError::cancelled().into()));
    let before = doc.objects.len();
    let error = retained_text(&mut doc, &page, Path::new("not-opened.pdf"), &work)
        .err().context("expected cancellation")?;
    assert_eq!(error.downcast_ref::<FoldExportError>().context("typed cancellation")?.kind,
        FoldExportErrorKind::Cancelled);
    assert_eq!(doc.objects.len(), before);

    let cancelled = Arc::new(AtomicBool::new(false));
    let observed = Arc::clone(&cancelled);
    let work = PdfExportWork::background(move || {
        if observed.load(Ordering::Acquire) { Err(FoldExportError::cancelled().into()) } else { Ok(()) }
    });
    let error = select_spans(&page, vec![span("partial", 0.15, 0.2)], &work, || {
        cancelled.store(true, Ordering::Release);
        Ok(vec![span("remaining", 0.16, 0.02)])
    }).err().context("expected glyph cancellation")?;
    assert_eq!(error.downcast_ref::<FoldExportError>().context("typed glyph cancellation")?.kind,
        FoldExportErrorKind::Cancelled);
    Ok(())
}
