use super::types::{require, FoldExportErrorKind};
use crate::models::PdfReadingFold;
use crate::pdf_engine::{PdfExportWork, PdfPageGeometry as Geometry};
use anyhow::{Context, Result};
use lopdf::Document;
use std::collections::BTreeMap;

pub(super) const MIN_BAND_POINTS: f64 = 1e-5;

pub(super) struct Page {
    pub orig: i32,
    pub geometry: Geometry,
    pub bands: Vec<(f64, f64)>,
    pub height: f64,
}

impl Page {
    pub(super) fn needs_raster(&self) -> bool {
        let (media, crop, _) = self.geometry.page_boxes();
        crop != media || self.bands.len() != 1 || self.bands.first().is_none_or(|band|
            band.0 > MIN_BAND_POINTS || (band.1 - self.geometry.h).abs() > MIN_BAND_POINTS)
    }

    pub(super) fn pixel_bands(&self, height: u32) -> Result<Vec<(u32, u32)>> {
        require(height > 0, FoldExportErrorKind::Pdf, "Empty raster page")?;
        Ok(self.bands.iter().map(|&(a, b)| {
            let top = (a / self.geometry.h * f64::from(height)).round()
                .clamp(0.0, f64::from(height - 1)) as u32;
            let bottom = (b / self.geometry.h * f64::from(height)).round()
                .clamp(f64::from(top + 1), f64::from(height)) as u32;
            (top, bottom)
        }).collect())
    }
}

pub(super) fn build(
    doc: &Document, folds: &[PdfReadingFold], selected: bool, work: &PdfExportWork,
) -> Result<Vec<Page>> {
    let pages = doc.get_pages();
    let mut map = BTreeMap::<i32, Vec<(f64, f64)>>::new();
    for fold in folds {
        work.check()?;
        for band in &fold.bands {
            work.check()?;
            require(
                band.from.is_finite() && band.to.is_finite()
                    && band.from >= 0.0 && band.to <= 1.0 && band.from < band.to
                    && usize::try_from(band.page_index).is_ok_and(|page| page < pages.len()),
                FoldExportErrorKind::Conflict, "PDF or folds changed; retry export",
            )?;
            map.entry(band.page_index).or_default().push((band.from, band.to));
        }
    }
    let mut result = Vec::new();
    for (page, id) in pages {
        work.check()?;
        let orig = i32::try_from(page.checked_sub(1).context("Invalid source page number")?)?;
        let geometry = Geometry::read(doc, id)?;
        let (media, crop, rotation) = geometry.page_boxes();
        let (offset, extent) = match rotation {
            90 => (crop[0] - media[0], media[2] - media[0]),
            180 => (crop[1] - media[1], media[3] - media[1]),
            270 => (media[2] - crop[2], media[2] - media[0]),
            _ => (media[3] - crop[3], media[3] - media[1]),
        };
        let mut parts = map.remove(&orig).unwrap_or_default();
        parts.sort_by(|a, b| a.0.total_cmp(&b.0));
        let mut union = Vec::<(f64, f64)>::new();
        for (start, end) in parts {
            work.check()?;
            let a = (start * extent - offset).clamp(0.0, geometry.h);
            let b = (end * extent - offset).clamp(0.0, geometry.h);
            if b - a <= MIN_BAND_POINTS { continue; }
            if let Some(last) = union.last_mut().filter(|last| a <= last.1) {
                last.1 = last.1.max(b);
                continue;
            }
            union.push((a, b));
        }
        let bands = if selected {
            union
        } else {
            let mut from = 0.0;
            let mut keep = Vec::new();
            for (a, b) in union {
                if a > from { keep.push((from, a)); }
                from = b;
            }
            if from < geometry.h { keep.push((from, geometry.h)); }
            keep
        };
        let height = bands.iter().map(|(a, b)| b - a).sum();
        if height > MIN_BAND_POINTS { result.push(Page { orig, geometry, bands, height }); }
    }
    require(!result.is_empty(), FoldExportErrorKind::InvalidRequest, "No source region remains for export")?;
    work.check()?;
    Ok(result)
}

#[cfg(test)]
mod tests;
