use super::super::budget::{
    self, Budget, MAX_PNG_HEIGHT, MAX_PNG_PIXELS, MAX_PNG_WIDTH,
};
use super::super::types::{require, FoldExportErrorKind};
use crate::pdf_engine::{PdfExportWork, PdfPageGeometry};
use anyhow::Result;
use lopdf::Document;

#[derive(Clone, Copy)]
pub(super) struct PageSize {
    pub width: u32,
    pub height: u32,
}

pub(super) struct Layout {
    pub width: u32,
    pub height: u32,
    pub pages: Vec<PageSize>,
}

fn pixels(points: f64, scale: f64, label: &str, maximum: u64) -> Result<u32> {
    let pixels = (points * scale).ceil();
    require(pixels.is_finite() && pixels >= 1.0 && pixels <= maximum as f64,
        FoldExportErrorKind::LimitExceeded,
        format!("{label}: {pixels} pixels outside supported range 1..={maximum}"))?;
    Ok(pixels as u32)
}

pub(super) fn build(
    doc: &Document, scale: f64, budget: &Budget, work: &PdfExportWork,
) -> Result<Layout> {
    let mut pages = Vec::new();
    let mut width = 0_u32;
    let mut height = 0_u64;
    let mut raster_pixels = 0_u64;
    for (_, id) in doc.get_pages() {
        work.check()?;
        let geometry = PdfPageGeometry::read(doc, id)?;
        // Keep requested output scale even when the renderer clamps its source tile.
        let page_width = pixels(geometry.w, scale, "Folded PNG width", MAX_PNG_WIDTH)?;
        let page_height = pixels(geometry.h, scale, "Folded PNG page height", MAX_PNG_HEIGHT)?;
        width = width.max(page_width);
        height = budget::sum("PNG height", height, u64::from(page_height))?;
        budget::limit("Folded PNG height", height, MAX_PNG_HEIGHT)?;
        budget::limit("Folded PNG pixels",
            budget::product("PNG pixels", u64::from(width), height)?, MAX_PNG_PIXELS)?;
        let (raster_width, raster_height) = budget::dimensions(scale, geometry.w, geometry.h)?;
        raster_pixels = budget::sum("Planned PNG raster pixels", raster_pixels,
            budget::product("PNG raster pixels", u64::from(raster_width), u64::from(raster_height))?)?;
        pages.push(PageSize { width: page_width, height: page_height });
    }
    require(!pages.is_empty(), FoldExportErrorKind::InvalidRequest, "Empty folded output")?;
    budget.check_additional_raster(raster_pixels)?;
    work.check()?;
    Ok(Layout { width, height: u32::try_from(height)?, pages })
}
