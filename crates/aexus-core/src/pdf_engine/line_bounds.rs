use super::{PdfSpanBounds, PdfWritingDirection};
use pdfium_render::prelude::*;

#[derive(Clone, Copy)]
struct Bounds {
    left: f32,
    bottom: f32,
    right: f32,
    top: f32,
}
impl Bounds {
    fn from(r: PdfRect) -> Option<Self> {
        let b = Self {
            left: r.left().value,
            bottom: r.bottom().value,
            right: r.right().value,
            top: r.top().value,
        };
        ([b.left, b.bottom, b.right, b.top]
            .iter()
            .all(|x| x.is_finite())
            && b.right > b.left
            && b.top > b.bottom)
            .then_some(b)
    }
    fn center_x(self) -> f32 {
        self.left + (self.right - self.left) * 0.5
    }
    fn center_y(self) -> f32 {
        self.bottom + (self.top - self.bottom) * 0.5
    }
    fn contains(self, g: Self) -> bool {
        // PDFium returns character and segment rectangles through API types of different precision.
        let tolerance = [self.left, self.bottom, self.right, self.top]
            .into_iter()
            .map(f32::abs)
            .fold(1., f32::max)
            * f32::EPSILON
            * 8.;
        g.left >= self.left - tolerance
            && g.right <= self.right + tolerance
            && g.bottom >= self.bottom - tolerance
            && g.top <= self.top + tolerance
    }
    fn union(self, b: Self) -> Self {
        Self {
            left: self.left.min(b.left),
            right: self.right.max(b.right),
            top: self.top.max(b.top),
            bottom: self.bottom.min(b.bottom),
        }
    }
    fn pdf(self) -> PdfRect {
        PdfRect::new_from_values(self.bottom, self.left, self.top, self.right)
    }
}
struct Character {
    ink: Bounds,
    loose: Option<Bounds>,
    origin: Option<(PdfPoints, PdfPoints)>,
    angle: Option<f32>,
}
pub(super) struct PageLines {
    glyphs: Vec<Character>,
    by_x: Vec<usize>,
    by_y: Vec<usize>,
}
/// A font that cannot report a loose cell can still supply real ascent/descent.
fn font_line_cell(
    glyph: &PdfPageTextChar<'_>,
    ink: Bounds,
    origin: Option<(PdfPoints, PdfPoints)>,
) -> Option<Bounds> {
    let (x, y) = origin?;
    let matrix = glyph.matrix().ok()?;
    let object = glyph.text_object().ok()?;
    let font = object.font();
    let size = glyph.unscaled_font_size();
    let ascent = font.ascent(size).ok()?.value;
    let descent = font.descent(size).ok()?.value;
    if !ascent.is_finite() || !descent.is_finite() || ascent <= descent {
        return None;
    }
    let mut bounds = ink;
    for offset in [ascent, descent] {
        let (px, py) = (x.value + matrix.c() * offset, y.value + matrix.d() * offset);
        if !px.is_finite() || !py.is_finite() {
            return None;
        }
        bounds.left = bounds.left.min(px);
        bounds.right = bounds.right.max(px);
        bounds.bottom = bounds.bottom.min(py);
        bounds.top = bounds.top.max(py);
    }
    Some(bounds)
}
impl PageLines {
    pub(super) fn new(text: &PdfPageText<'_>) -> Self {
        let mut glyphs = Vec::new();
        for glyph in text.chars().iter() {
            if glyph
                .unicode_char()
                .is_some_and(|c| c.is_control() || c.is_whitespace())
            {
                continue;
            }
            let Some(ink) = glyph.tight_bounds().ok().and_then(Bounds::from) else {
                continue;
            };
            let origin = glyph
                .origin()
                .ok()
                .filter(|(x, y)| x.value.is_finite() && y.value.is_finite());
            glyphs.push(Character {
                ink,
                loose: glyph
                    .loose_bounds()
                    .ok()
                    .and_then(Bounds::from)
                    .or_else(|| font_line_cell(&glyph, ink, origin)),
                origin,
                angle: glyph.angle_radians().ok().filter(|v| v.is_finite()),
            });
        }
        let mut by_x: Vec<_> = (0..glyphs.len()).collect();
        let mut by_y = by_x.clone();
        by_x.sort_unstable_by(|&a, &b| {
            glyphs[a]
                .ink
                .center_x()
                .total_cmp(&glyphs[b].ink.center_x())
        });
        by_y.sort_unstable_by(|&a, &b| {
            glyphs[a]
                .ink
                .center_y()
                .total_cmp(&glyphs[b].ink.center_y())
        });
        Self { glyphs, by_x, by_y }
    }

    pub(super) fn measure(
        &self,
        segment: PdfRect,
        page: &PdfPage<'_>,
        config: &PdfRenderConfig,
        width: i32,
        height: i32,
    ) -> (Option<PdfSpanBounds>, Option<PdfWritingDirection>) {
        let Some(box_) = Bounds::from(segment) else {
            return (None, None);
        };
        // A PdfPageTextSegment contains glyphs on one baseline with matching font settings.
        // chars_inside_rect() estimates contiguous text indices from the two sides; it can cross lines
        // for RTL, vertical and noncontiguous source-order text. Match their actual ink bounds once.
        let ix = self
            .by_x
            .partition_point(|&i| self.glyphs[i].ink.center_x() < box_.left)
            ..self
                .by_x
                .partition_point(|&i| self.glyphs[i].ink.center_x() <= box_.right);
        let iy = self
            .by_y
            .partition_point(|&i| self.glyphs[i].ink.center_y() < box_.bottom)
            ..self
                .by_y
                .partition_point(|&i| self.glyphs[i].ink.center_y() <= box_.top);
        let possible = if ix.len() < iy.len() {
            &self.by_x[ix]
        } else {
            &self.by_y[iy]
        };
        let mut loose = None::<Bounds>;
        let mut first = None::<usize>;
        let mut last = None::<usize>;
        let mut angle = None;
        for &i in possible {
            let g = &self.glyphs[i];
            if !box_.contains(g.ink) {
                continue;
            }
            if let Some(cell) = g.loose {
                loose = Some(loose.map_or(cell, |b| b.union(cell)));
            }
            if g.origin.is_some() {
                first = Some(first.map_or(i, |n| n.min(i)));
                last = Some(last.map_or(i, |n| n.max(i)));
            }
            if angle.is_none() {
                angle = g.angle;
            }
        }
        let loose =
            loose.and_then(|l| display_box(l.union(box_).pdf(), page, config, width, height));
        let direction = (|| {
            let start = self.glyphs[first?].origin?;
            let finish = self.glyphs[last?].origin?;
            let end = if (finish.0.value - start.0.value).abs()
                + (finish.1.value - start.1.value).abs()
                > f32::EPSILON
            {
                finish
            } else {
                let theta = angle?;
                (
                    PdfPoints::new(start.0.value + theta.cos()),
                    PdfPoints::new(start.1.value + theta.sin()),
                )
            };
            let (x1, y1) = page.points_to_pixels(start.0, start.1, config).ok()?;
            let (x2, y2) = page.points_to_pixels(end.0, end.1, config).ok()?;
            let (dx, dy) = (i64::from(x2) - i64::from(x1), i64::from(y2) - i64::from(y1));
            match dx.abs().cmp(&dy.abs()) {
                std::cmp::Ordering::Greater => Some(PdfWritingDirection::Horizontal),
                std::cmp::Ordering::Less => Some(PdfWritingDirection::Vertical),
                std::cmp::Ordering::Equal => None,
            }
        })();
        (loose, direction)
    }
}
fn display_box(
    box_: PdfRect,
    page: &PdfPage<'_>,
    config: &PdfRenderConfig,
    width: i32,
    height: i32,
) -> Option<PdfSpanBounds> {
    let mut min_x = width;
    let mut max_x = 0;
    let mut min_y = height;
    let mut max_y = 0;
    for (x, y) in [
        (box_.left(), box_.bottom()),
        (box_.left(), box_.top()),
        (box_.right(), box_.top()),
        (box_.right(), box_.bottom()),
    ] {
        let (x, y) = page.points_to_pixels(x, y, config).ok()?;
        let x = x.clamp(0, width);
        let y = y.clamp(0, height);
        min_x = min_x.min(x);
        max_x = max_x.max(x);
        min_y = min_y.min(y);
        max_y = max_y.max(y);
    }
    (min_x < max_x && min_y < max_y).then(|| PdfSpanBounds {
        x: f64::from(min_x) / f64::from(width),
        y: f64::from(min_y) / f64::from(height),
        width: f64::from(max_x - min_x) / f64::from(width),
        height: f64::from(max_y - min_y) / f64::from(height),
    })
}
