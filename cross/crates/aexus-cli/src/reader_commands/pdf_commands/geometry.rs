//! Native PDF rectangles and persisted top-left geometry in normalized page coordinates.
use super::page_source::ReaderPage;
use aexus_core::{models::{CodableRect, DocumentFormat}, pdf_engine as pdf};
use anyhow::{ensure, Result};

pub(super) fn area(x: f64, y: f64, width: f64, height: f64) -> CodableRect {
    CodableRect {
        x,
        y,
        width,
        height,
        is_normalized: true,
    }
}
pub(super) fn viewport(
    reader: &ReaderPage,
    page: i32,
    rect: CodableRect,
    w: f64,
    h: f64,
) -> Result<CodableRect> {
    let mut r = if reader.doc.format == DocumentFormat::Pdf {
        pdf::normalize_native_pdf_rect(&reader.path, page, rect)?
    } else if rect.is_normalized {
        area(rect.x, 1.0 - rect.y - rect.height, rect.width, rect.height)
    } else {
        area(
            rect.x / w,
            1.0 - (rect.y + rect.height) / h,
            rect.width / w,
            rect.height / h,
        )
    };
    let right = (r.x + r.width).clamp(0., 1.);
    let bottom = (r.y + r.height).clamp(0., 1.);
    r.x = r.x.clamp(0., 1.);
    r.y = r.y.clamp(0., 1.);
    r.width = right - r.x;
    r.height = bottom - r.y;
    ensure!(
        r.width > 0. && r.height > 0.,
        "Crop does not intersect the page"
    );
    Ok(r)
}

// Core migration and the reader canvas store normalized top-left geometry. Absolute PDF
// records still use PDFKit points and require the page's crop/rotation transform.
pub(super) fn stored_rect(
    reader: &ReaderPage,
    page: i32,
    r: CodableRect,
    w: f64,
    h: f64,
) -> Result<CodableRect> {
    if r.is_normalized {
        Ok(r)
    } else {
        viewport(reader, page, r, w, h)
    }
}
