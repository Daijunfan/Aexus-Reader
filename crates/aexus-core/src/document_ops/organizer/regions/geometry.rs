use super::{CodableRect, OrganizerResult, Page, PageAnnotation};

#[cfg(test)]
mod tests;

pub(super) fn finite_edges(r: &CodableRect) -> bool {
    [r.x, r.y, r.x + r.width, r.y + r.height].iter().all(|v| v.is_finite())
}

pub(super) fn annotation_bounds(annotation: &PageAnnotation) -> Option<CodableRect> {
    let rect = annotation.rect;
    if rect.width != 0. && rect.height != 0. && finite_edges(&rect) {
        // The PDF adapter standardizes both axes. Even a tiny real box wins over ink.
        return Some(rect);
    }
    let mut points = annotation.points.iter().filter(|p| p.x.is_finite() && p.y.is_finite());
    let first = points.next()?;
    let (mut x, mut y, mut right, mut bottom) = (first.x, first.y, first.x, first.y);
    for point in points {
        x = x.min(point.x);
        y = y.min(point.y);
        right = right.max(point.x);
        bottom = bottom.max(point.y);
    }
    let minimum = if rect.is_normalized { 0.005 } else { 2.0 };
    Some(CodableRect {
        x, y,
        width: (right - x).max(minimum),
        height: (bottom - y).max(minimum),
        is_normalized: rect.is_normalized,
    })
}

// Work directly on matching coordinate systems. A shared edge or a gap between
// two text lines must never add an excerpt ID to the pending selection.
fn overlaps(a: &CodableRect, b: &CodableRect) -> bool {
    let axis = |x: f64, w: f64, y: f64, h: f64| {
        let start = x.min(x + w).max(y.min(y + h)).max(0.);
        let end = x.max(x + w).min(y.max(y + h)).min(1.);
        start < end
    };
    axis(a.x, a.width, b.x, b.width) && axis(a.y, a.height, b.y, b.height)
}

impl Page<'_> {
    pub(super) fn intersects(
        &self,
        excerpt: &[CodableRect],
        viewport: &[CodableRect],
        media: &[CodableRect],
    ) -> OrganizerResult<bool> {
        if excerpt.iter().filter(|r| r.is_normalized).any(|r| viewport.iter().any(|v| overlaps(r, v))) {
            return Ok(true);
        }
        // Older unmigrated absolute PDFKit points can coexist with viewport entries.
        let absolute: Vec<_> = excerpt.iter().filter(|r| !r.is_normalized).copied().collect();
        Ok(self.media(&absolute)?.iter().any(|r| media.iter().any(|v| overlaps(r, v))))
    }
}
