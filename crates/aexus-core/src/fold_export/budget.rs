//! Cross-platform engineering budgets; these are not native PDFKit limits.
use super::plan::Page;
use super::types::{require, FoldExportError, FoldExportErrorKind};
use crate::pdf_engine::{export_raster_dimensions, PdfExportWork};
use anyhow::Result;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;

pub(super) const MAX_PNG_WIDTH: u64 = 32_768;
pub(super) const MAX_PNG_HEIGHT: u64 = 262_144;
pub(super) const MAX_PNG_PIXELS: u64 = 128_000_000;
pub(super) const MAX_RASTER_PIXELS: u64 = 256_000_000;
pub(super) const MAX_RETAINED_RGB_BYTES: u64 = 256 * 1024 * 1024;
pub(super) const RGB_CHANNELS: u64 = 3;
pub(super) const IO_CHECKPOINT_BYTES: usize = PdfExportWork::IO_CHECKPOINT_BYTES;

pub(super) fn limit(label: &str, actual: u64, maximum: u64) -> Result<()> {
    require(actual <= maximum, FoldExportErrorKind::LimitExceeded,
        format!("{label}: {actual} exceeds limit {maximum}"))
}

pub(super) fn sum(label: &str, a: u64, b: u64) -> Result<u64> {
    a.checked_add(b).ok_or_else(|| FoldExportError::new(
        FoldExportErrorKind::LimitExceeded, format!("{label} exceeds integer range ({a} + {b})"),
    ).into())
}

pub(super) fn product(label: &str, a: u64, b: u64) -> Result<u64> {
    a.checked_mul(b).ok_or_else(|| FoldExportError::new(
        FoldExportErrorKind::LimitExceeded, format!("{label} exceeds integer range ({a} × {b})"),
    ).into())
}

pub(super) fn dimensions(scale: f64, width: f64, height: f64) -> Result<(u32, u32)> {
    export_raster_dimensions(scale as f32, width, height).ok_or_else(|| FoldExportError::new(
        FoldExportErrorKind::Pdf, "PDF page cannot fit the raster bounds",
    ).into())
}

#[derive(Default)]
pub(super) struct Budget {
    raster_pixels: Arc<AtomicU64>,
    retained_rgb_bytes: u64,
}

impl Budget {
    pub(super) fn charge(&self) -> impl Fn(u32, u32) -> Result<()> + Send + Sync + 'static {
        let counter = self.raster_pixels.clone();
        move |width, height| {
            let pixels = product("Raster pixels", u64::from(width), u64::from(height))?;
            loop {
                let previous = counter.load(Ordering::Acquire);
                let next = sum("Raster work pixels", previous, pixels)?;
                limit("Raster work pixels", next, MAX_RASTER_PIXELS)?;
                if counter.compare_exchange(previous, next, Ordering::AcqRel, Ordering::Acquire).is_ok() {
                    return Ok(());
                }
            }
        }
    }

    pub(super) fn check_additional_raster(&self, pixels: u64) -> Result<()> {
        limit("Raster work pixels",
            sum("Raster work pixels", self.raster_pixels.load(Ordering::Acquire), pixels)?,
            MAX_RASTER_PIXELS)
    }

    pub(super) fn reserve_rgb(&mut self, width: u32, rows: u64) -> Result<usize> {
        let bytes = product("Retained RGB bytes", product("Retained raster pixels", u64::from(width), rows)?, RGB_CHANNELS)?;
        let next = sum("Retained RGB bytes", self.retained_rgb_bytes, bytes)?;
        limit("Retained RGB bytes", next, MAX_RETAINED_RGB_BYTES)?;
        self.retained_rgb_bytes = next;
        Ok(usize::try_from(bytes)?)
    }

    pub(super) fn reserve_crops(&self, pages: &[Page], scale: f64, work: &PdfExportWork) -> Result<()> {
        let mut predicted_pixels = 0;
        let mut retained_bytes = self.retained_rgb_bytes;
        for page in pages.iter().filter(|page| page.needs_raster()) {
            work.check()?;
            let (width, height) = dimensions(scale, page.geometry.w, page.geometry.h)?;
            predicted_pixels = sum("Planned raster pixels", predicted_pixels,
                product("Raster pixels", u64::from(width), u64::from(height))?)?;
            let mut rows = 0;
            for (top, bottom) in page.pixel_bands(height)? {
                rows = sum("Retained raster rows", rows, u64::from(bottom - top))?;
            }
            let bytes = product("Retained RGB bytes",
                product("Retained raster pixels", u64::from(width), rows)?, RGB_CHANNELS)?;
            retained_bytes = sum("Retained RGB bytes", retained_bytes, bytes)?;
            limit("Retained RGB bytes", retained_bytes, MAX_RETAINED_RGB_BYTES)?;
        }
        // Planning does not charge; the shared PDF work charges each actual tile or paper raster once.
        self.check_additional_raster(predicted_pixels)
    }
}

#[cfg(test)]
mod tests;
