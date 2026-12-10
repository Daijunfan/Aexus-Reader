//! Invisible, selectable text over retained raster bands.
use super::plan::{Page, MIN_BAND_POINTS};
use crate::pdf_engine::{
    extract_pdf_page_glyphs_for_export, extract_pdf_page_spans_for_export,
    PdfExportWork, PdfTextSpan,
};
use anyhow::Result;
use lopdf::{Dictionary, Document};
use std::collections::HashMap;
use std::fmt::Write as _;
use std::path::Path;

mod fonts;
#[cfg(test)]
mod tests;

const MAX_NORMALIZED_X: f64 = 1.000001;
const GLYPH_BATCH_SIZE: usize = 256;

fn contains(page: &Page, span: &PdfTextSpan, work: &PdfExportWork) -> Result<bool> {
    if !(span.x >= 0.0 && span.x + span.width <= MAX_NORMALIZED_X) { return Ok(false); }
    let top = span.y * page.geometry.h;
    let bottom = (span.y + span.height) * page.geometry.h;
    for &(start, end) in &page.bands {
        work.check()?;
        if top >= start - MIN_BAND_POINTS && bottom <= end + MIN_BAND_POINTS { return Ok(true); }
    }
    Ok(false)
}

fn intersects(page: &Page, span: &PdfTextSpan, work: &PdfExportWork) -> Result<bool> {
    for &(start, end) in &page.bands {
        work.check()?;
        if span.y * page.geometry.h < end && (span.y + span.height) * page.geometry.h > start {
            return Ok(true);
        }
    }
    Ok(false)
}

fn select_spans(
    page: &Page, all: Vec<PdfTextSpan>, work: &PdfExportWork,
    glyphs: impl FnOnce() -> Result<Vec<PdfTextSpan>>,
) -> Result<Vec<PdfTextSpan>> {
    let mut spans = Vec::new();
    let mut partial = false;
    for (index, span) in all.into_iter().enumerate() {
        if index % GLYPH_BATCH_SIZE == 0 { work.check()?; }
        if contains(page, &span, work)? {
            spans.push(span);
        } else if !partial && intersects(page, &span, work)? {
            partial = true;
        }
    }
    if partial {
        let lines: Vec<_> = spans.iter()
            .map(|span| (span.x, span.y, span.x + span.width, span.y + span.height)).collect();
        for (index, glyph) in glyphs()?.into_iter().enumerate() {
            if index % GLYPH_BATCH_SIZE == 0 { work.check()?; }
            if !contains(page, &glyph, work)? { continue; }
            let x = glyph.x + glyph.width / 2.0;
            let y = glyph.y + glyph.height / 2.0;
            let mut covered = false;
            for (line_index, &(left, top, right, bottom)) in lines.iter().enumerate() {
                if line_index % GLYPH_BATCH_SIZE == 0 { work.check()?; }
                if x >= left && x <= right && y >= top && y <= bottom { covered = true; break; }
            }
            if !covered { spans.push(glyph); }
        }
        work.check()?;
        spans.sort_by(|left, right| left.y.total_cmp(&right.y).then(left.x.total_cmp(&right.x)));
    }
    work.check()?;
    Ok(spans)
}

fn encode_spans(
    doc: &mut Document, page: &Page, spans: &[PdfTextSpan], work: &PdfExportWork,
) -> Result<(Vec<u8>, Dictionary)> {
    let mut ops = String::new();
    let mut alphabet = Vec::new();
    let mut lookup = HashMap::new();
    for span in spans {
        work.check()?;
        let top = span.y * page.geometry.h;
        let bottom = (span.y + span.height) * page.geometry.h;
        if span.x < 0.0 || span.x + span.width > MAX_NORMALIZED_X || bottom <= top || span.width <= 0.0 {
            continue;
        }
        let mut offset = 0.0;
        let mut placement = None;
        for &(start, end) in &page.bands {
            work.check()?;
            if top >= start - MIN_BAND_POINTS && bottom <= end + MIN_BAND_POINTS {
                placement = Some(page.height - offset - (bottom - start));
                break;
            }
            offset += end - start;
        }
        let Some(y) = placement else { continue; };
        let mut chars = Vec::new();
        for (index, character) in span.text.chars().enumerate() {
            if index % GLYPH_BATCH_SIZE == 0 { work.check()?; }
            if !character.is_control() { chars.push(character); }
        }
        if chars.is_empty() { continue; }
        let advance = span.width * page.geometry.w / chars.len() as f64;
        let x = span.x * page.geometry.w;
        ops.push_str("/Span << /ActualText <FEFF");
        for chunk in chars.chunks(GLYPH_BATCH_SIZE) {
            work.check()?;
            for character in chunk {
                for unit in character.encode_utf16(&mut [0; 2]) { write!(ops, "{unit:04X}")?; }
            }
        }
        writeln!(ops, "> >> BDC\nBT 3 Tr {advance} 0 0 {} {x} {y} Tm", bottom - top)?;
        let mut last = None;
        for chunk in chars.chunks(GLYPH_BATCH_SIZE) {
            work.check()?;
            for &character in chunk {
                let index = *lookup.entry(character).or_insert_with(|| {
                    let index = alphabet.len();
                    alphabet.push(character);
                    index
                });
                let font = index / fonts::CHARACTERS_PER_FONT;
                if Some(font) != last {
                    if last.is_some() { ops.push_str("> Tj\n"); }
                    write!(ops, "/T{font} 1 Tf <")?;
                    last = Some(font);
                }
                write!(ops, "{:02X}", index % fonts::CHARACTERS_PER_FONT + 1)?;
            }
        }
        ops.push_str("> Tj ET\nEMC\n");
    }
    let fonts = fonts::build(doc, &alphabet, work)?;
    work.check()?;
    Ok((ops.into_bytes(), fonts))
}

/// Return only the searchable text operations; the caller prepends its image operations.
pub(super) fn retained_text(
    doc: &mut Document, page: &Page, source: &Path, work: &PdfExportWork,
) -> Result<(Vec<u8>, Dictionary)> {
    work.check()?;
    let all = extract_pdf_page_spans_for_export(source, page.orig, work)?;
    let spans = select_spans(page, all, work, || {
        extract_pdf_page_glyphs_for_export(source, page.orig, work)
    })?;
    encode_spans(doc, page, &spans, work)
}
