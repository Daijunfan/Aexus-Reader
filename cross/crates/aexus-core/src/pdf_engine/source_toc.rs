//! Source extraction caches stamped derived trees; fallbacks read the current file.

use super::{outline, pdfium_available, render_cache::SourceStamp, text_lines, toc_cache, with_pdfium};
use crate::models::TocItem;
use crate::toc::heuristic::{source_lines, PdfHeadings, MAX_SCAN_LINES, MAX_SCAN_PAGES};
use anyhow::{anyhow, Context, Result};
use pdfium_render::prelude::{PdfPage, PdfPageText};
use std::path::Path;

// A cold outline request yields the single PDFium owner between small page
// batches, so queued foreground raster jobs do not wait for all 520 pages.
const PAGES_PER_JOB: u16 = 8;

enum Probe {
    Ready(Vec<TocItem>),
    Scan { count: u16, stamp: Option<SourceStamp> },
}

enum Batch {
    Ready(Vec<TocItem>),
    Lines(Vec<(i32, Vec<String>)>),
}

fn check_source(path: &Path, stamp: Option<&SourceStamp>) -> Result<()> {
    if let Some(stamp) = stamp {
        anyhow::ensure!(SourceStamp::read(path).as_ref() == Some(stamp),
            "PDF source changed while reading its outline");
    }
    Ok(())
}

fn probe(path: &Path, include_heuristic: bool) -> Result<Probe> {
    let path = path.to_owned();
    with_pdfium(move |engine| {
        let stamp = SourceStamp::read(&path);
        if include_heuristic {
            if let Some(items) = toc_cache::get(stamp.as_ref()) {
                return Ok(Probe::Ready(items));
            }
        }
        let document = engine.load_pdf_from_file(&path, None)
            .map_err(|error| anyhow!("open PDF {}: {error}", path.display()))?;
        let native = outline::pdfium_outline(&document)?;
        if !include_heuristic || !native.is_empty() {
            check_source(&path, stamp.as_ref())?;
            if include_heuristic {
                toc_cache::remember(&path, stamp, &native)?;
            }
            return Ok(Probe::Ready(native));
        }
        check_source(&path, stamp.as_ref())?;
        Ok(Probe::Scan { count: document.pages().len(), stamp })
    })
}

fn read_batch(path: &Path, stamp: Option<SourceStamp>, start: u16, end: u16) -> Result<Batch> {
    let path = path.to_owned();
    with_pdfium(move |engine| {
        check_source(&path, stamp.as_ref())?;
        // Another queued outline/import request may already have finished.
        if let Some(items) = toc_cache::get(stamp.as_ref()) {
            return Ok(Batch::Ready(items));
        }
        let document = engine.load_pdf_from_file(&path, None)
            .map_err(|error| anyhow!("open PDF {}: {error}", path.display()))?;
        let mut pages = Vec::with_capacity(usize::from(end - start));
        for index in start..end {
            let Ok(page) = document.pages().get(index) else { continue };
            let Ok(text) = page.text() else { continue };
            let raw = text.all();
            pages.push((i32::from(index), heading_lines(&page, &text, &raw)));
        }
        check_source(&path, stamp.as_ref())?;
        Ok(Batch::Lines(pages))
    })
}

/// PDFium jobs receive owned paths/stamps and return owned lines. Source reads
/// never call back into the database. Native-only Reset bypasses heuristic caches.
pub(crate) fn source_pdf_toc(path: &Path, include_heuristic: bool) -> Result<Vec<TocItem>> {
    if include_heuristic {
        let stamp = SourceStamp::read(path);
        if let Some(items) = toc_cache::get(stamp.as_ref()) {
            return Ok(items);
        }
    }
    if pdfium_available() {
        let (count, stamp) = match probe(path, include_heuristic)? {
            Probe::Ready(items) => return Ok(items),
            Probe::Scan { count, stamp } => (count, stamp),
        };
        let mut headings = PdfHeadings::new()?;
        let limit = count.min(MAX_SCAN_PAGES as u16);
        for start in (0..limit).step_by(usize::from(PAGES_PER_JOB)) {
            let end = start.saturating_add(PAGES_PER_JOB).min(limit);
            match read_batch(path, stamp.clone(), start, end)? {
                Batch::Ready(items) => return Ok(items),
                Batch::Lines(pages) => {
                    for (index, lines) in pages {
                        headings.push_page(index, lines.iter().map(String::as_str));
                    }
                }
            }
        }
        let items = headings.finish();
        toc_cache::remember(path, stamp, &items)?;
        return Ok(items);
    }
    source_lopdf(path, include_heuristic)
}

fn source_lopdf(path: &Path, include_heuristic: bool) -> Result<Vec<TocItem>> {
    let stamp = SourceStamp::read(path);
    let document = lopdf::Document::load(path)
        .with_context(|| format!("open PDF {}", path.display()))?;
    anyhow::ensure!(!document.is_encrypted(), "encrypted PDF requires a password");
    let native = outline::lopdf_outline(&document)?;
    if !include_heuristic || !native.is_empty() {
        check_source(path, stamp.as_ref())?;
        return Ok(native);
    }
    let mut headings = PdfHeadings::new()?;
    for number in document.get_pages().into_keys().take(MAX_SCAN_PAGES as usize) {
        let index = i32::try_from(number - 1)?;
        // The persisted text index has no source stamp. It cannot safely provide
        // headings after an external file replacement, so read this file snapshot.
        let raw = document.extract_text(&[number]).unwrap_or_default();
        headings.push_page(index, source_lines(&raw));
    }
    check_source(path, stamp.as_ref())?;
    // Do not cache raw-text fallbacks as geometry-derived results: installing
    // PDFium later must still improve independently painted physical lines.
    Ok(headings.finish())
}

fn heading_lines(page: &PdfPage<'_>, text: &PdfPageText<'_>, raw: &str) -> Vec<String> {
    match text_lines::page_lines(page, text) {
        Ok(lines) if !lines.is_empty() => lines.into_iter().take(MAX_SCAN_LINES).collect(),
        _ => source_lines(raw).map(str::trim).filter(|line| !line.is_empty())
            .take(MAX_SCAN_LINES).map(str::to_owned).collect(),
    }
}

pub(super) fn push_page(
    headings: &mut PdfHeadings,
    page_index: i32,
    page: &PdfPage<'_>,
    text: &PdfPageText<'_>,
    raw: &str,
) {
    if (0..MAX_SCAN_PAGES).contains(&page_index) {
        let lines = heading_lines(page, text, raw);
        headings.push_page(page_index, lines.iter().map(String::as_str));
    }
}

#[cfg(test)]
mod tests;
