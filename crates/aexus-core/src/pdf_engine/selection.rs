use super::{checked_page_index, with_pdfium};
use crate::models::CodableRect;
use anyhow::{anyhow, ensure, Context, Result};
use pdfium_render::prelude::*;
use std::path::Path;

#[derive(Clone, Copy)]
struct Box2 {
    left: f64,
    bottom: f64,
    right: f64,
    top: f64,
}
impl Box2 {
    fn from_edges(left: f64, bottom: f64, right: f64, top: f64) -> Option<Self> {
        ([left, bottom, right, top].iter().all(|v| v.is_finite()) && right > left && top > bottom)
            .then_some(Self {
                left,
                bottom,
                right,
                top,
            })
    }
    fn intersection(self, b: Self) -> Option<Self> {
        Self::from_edges(
            self.left.max(b.left),
            self.bottom.max(b.bottom),
            self.right.min(b.right),
            self.top.min(b.top),
        )
    }
    fn union(self, b: Self) -> Self {
        Self {
            left: self.left.min(b.left),
            bottom: self.bottom.min(b.bottom),
            right: self.right.max(b.right),
            top: self.top.max(b.top),
        }
    }
    fn expanded(self, pt: f64) -> Self {
        Self {
            left: self.left - pt,
            bottom: self.bottom - pt,
            right: self.right + pt,
            top: self.top + pt,
        }
    }
    fn map(self, f: impl Fn(f64, f64) -> (f64, f64)) -> Option<Self> {
        let p = [
            (self.left, self.bottom),
            (self.right, self.bottom),
            (self.left, self.top),
            (self.right, self.top),
        ]
        .map(|(x, y)| f(x, y));
        Self::from_edges(
            p.iter().map(|p| p.0).fold(f64::INFINITY, f64::min),
            p.iter().map(|p| p.1).fold(f64::INFINITY, f64::min),
            p.iter().map(|p| p.0).fold(f64::NEG_INFINITY, f64::max),
            p.iter().map(|p| p.1).fold(f64::NEG_INFINITY, f64::max),
        )
    }
}

struct View {
    a: f64,
    b: f64,
    c: f64,
    d: f64,
    e: f64,
    f: f64,
    det: f64,
}
impl View {
    fn from_page(page: &PdfPage<'_>) -> Result<Self> {
        let (pw, ph) = (
            f64::from(page.width().value),
            f64::from(page.height().value),
        );
        ensure!(
            pw.is_finite() && ph.is_finite() && pw > 0. && ph > 0.,
            "invalid PDF viewport"
        );
        let factor = 1_000_000. / pw.max(ph);
        let (w, h) = (
            (pw * factor).round().max(1.) as i32,
            (ph * factor).round().max(1.) as i32,
        );
        let config = PdfRenderConfig::new().set_target_size(w, h);
        let point = |x, y| -> Result<(f64, f64)> {
            let (px, py) = page
                .pixels_to_points(x, y, &config)
                .map_err(|e| anyhow!("map PDF selection geometry: {e}"))?;
            Ok((f64::from(px.value), f64::from(py.value)))
        };
        let (e, f) = point(0, 0)?;
        let (rx, ry) = point(w, 0)?;
        let (bx, by) = point(0, h)?;
        let (a, b, c, d) = (rx - e, ry - f, bx - e, by - f);
        let det = a * d - b * c;
        ensure!(det.is_finite() && det != 0., "singular PDF viewport");
        Ok(Self {
            a,
            b,
            c,
            d,
            e,
            f,
            det,
        })
    }
    fn native(&self, r: CodableRect) -> Option<Box2> {
        let r0 = Box2::from_edges(r.x, r.y, r.x + r.width, r.y + r.height)?;
        if !r.is_normalized {
            return Some(r0);
        }
        r0.map(|x, y| {
            (
                self.a * x + self.c * y + self.e,
                self.b * x + self.d * y + self.f,
            )
        })
    }
    fn display(&self, r: Box2) -> Option<CodableRect> {
        let n = r
            .map(|x, y| {
                let (x, y) = (x - self.e, y - self.f);
                (
                    (self.d * x - self.c * y) / self.det,
                    (self.a * y - self.b * x) / self.det,
                )
            })?
            .intersection(Box2 {
                left: 0.,
                bottom: 0.,
                right: 1.,
                top: 1.,
            })?;
        Some(CodableRect {
            x: n.left,
            y: n.bottom,
            width: n.right - n.left,
            height: n.top - n.bottom,
            is_normalized: true,
        })
    }
}

struct TextPage<'a> {
    api: &'a dyn PdfiumLibraryBindings,
    handle: FPDF_TEXTPAGE,
}
impl Drop for TextPage<'_> {
    fn drop(&mut self) {
        self.api.FPDFText_ClosePage(self.handle);
    }
}
#[derive(Clone, Copy)]
struct Glyph {
    index: i32,
    ink: Box2,
    cell: Box2,
    object: FPDF_PAGEOBJECT,
    missing_mapping: bool,
    space: bool,
    normal_x: f64,
    normal_y: f64,
}
impl Glyph {
    fn selected(self, source: Box2) -> bool {
        // A descender or an accent can enter an adjacent selection while its text line
        // remains outside it. Hit-test the unexpanded selection across the writing axis.
        if self.ink.intersection(source).is_none() {
            return false;
        }
        let Some(overlap) = self.cell.intersection(source) else {
            return false;
        };
        let extent = |r: Box2| {
            self.normal_x.abs() * (r.right - r.left) + self.normal_y.abs() * (r.top - r.bottom)
        };
        // Short drag bands can be smaller than the text cell, including at high zoom.
        extent(overlap) * 2. >= extent(self.cell).min(extent(source))
    }
}
struct Row {
    glyphs: Vec<Glyph>,
    synthetic_break: bool,
}

impl TextPage<'_> {
    fn glyph(&self, index: i32, unicode: u32, generated: bool) -> Option<Glyph> {
        let api = self.api;
        let handle = self.handle;
        let (mut left, mut right, mut bottom, mut top) = (0., 0., 0., 0.);
        let ink =
            (api.FPDFText_GetCharBox(handle, index, &mut left, &mut right, &mut bottom, &mut top)
                != 0)
                .then(|| Box2::from_edges(left, bottom, right, top))
                .flatten();
        let mut loose = FS_RECTF {
            left: 0.,
            right: 0.,
            bottom: 0.,
            top: 0.,
        };
        let loose = (api.FPDFText_GetLooseCharBox(handle, index, &mut loose) != 0)
            .then(|| {
                Box2::from_edges(
                    loose.left.into(),
                    loose.bottom.into(),
                    loose.right.into(),
                    loose.top.into(),
                )
            })
            .flatten();
        let ink = ink.or(loose)?;
        let object = api.FPDFText_GetTextObject(handle, index);
        let mut cell = loose.unwrap_or(ink);
        if !object.is_null() {
            // Font ascent/descent describe the typographic line; preserve the loose inline advance.
            // Some Type 3 fonts have real metrics even when a painted code has no Unicode mapping.
            let font = api.FPDFTextObj_GetFont(object);
            let mut matrix = FS_MATRIX {
                a: 0.,
                b: 0.,
                c: 0.,
                d: 0.,
                e: 0.,
                f: 0.,
            };
            let (mut x, mut y, mut asc, mut desc) = (0f64, 0f64, 0f32, 0f32);
            let size = api.FPDFText_GetFontSize(handle, index) as f32;
            if !font.is_null()
                && size.is_finite()
                && size > 0.
                && api.FPDFText_GetMatrix(handle, index, &mut matrix) != 0
                && api.FPDFText_GetCharOrigin(handle, index, &mut x, &mut y) != 0
                && api.FPDFFont_GetAscent(font, size, &mut asc) != 0
                && api.FPDFFont_GetDescent(font, size, &mut desc) != 0
                && asc > desc
            {
                let asc = f64::from(asc);
                let desc = f64::from(desc);
                let (cx, cy) = (f64::from(matrix.c), f64::from(matrix.d));
                // For oblique axes the native loose box already encloses the transformed advance.
                let measured = if matrix.b.abs() <= f32::EPSILON * matrix.a.abs()
                    && cx.abs() <= f64::from(f32::EPSILON) * cy.abs()
                {
                    Box2::from_edges(
                        cell.left.min(x),
                        y + (cy * asc).min(cy * desc),
                        cell.right.max(x),
                        y + (cy * asc).max(cy * desc),
                    )
                } else if matrix.a.abs() <= f32::EPSILON * matrix.b.abs()
                    && cy.abs() <= f64::from(f32::EPSILON) * cx.abs()
                {
                    Box2::from_edges(
                        x + (cx * asc).min(cx * desc),
                        cell.bottom.min(y),
                        x + (cx * asc).max(cx * desc),
                        cell.top.max(y),
                    )
                } else {
                    None
                };
                if let Some(m) = measured {
                    cell = m.union(ink);
                }
            }
        }
        let missing_mapping = !generated
            && !object.is_null()
            && (unicode == 0 || api.FPDFText_HasUnicodeMapError(handle, index) == 1);
        let angle = api.FPDFText_GetCharAngle(handle, index);
        let (normal_x, normal_y) = if angle.is_finite() && angle >= 0. {
            let (sin, cos) = f64::from(angle).sin_cos();
            (-sin, cos)
        } else {
            (0., 1.)
        };
        Some(Glyph {
            index,
            normal_x,
            normal_y,
            ink,
            cell,
            object,
            missing_mapping,
            space: char::from_u32(unicode).is_some_and(char::is_whitespace),
        })
    }
    fn rows(&self) -> Result<Vec<Row>> {
        let count = self.api.FPDFText_CountChars(self.handle);
        ensure!(count >= 0, "could not read PDF text characters");
        let mut rows = Vec::new();
        let mut glyphs = Vec::new();
        let mut synthetic_break = false;
        let mut last_cr = false;
        for i in 0..count {
            let u = self.api.FPDFText_GetUnicode(self.handle, i);
            let generated = self.api.FPDFText_IsGenerated(self.handle, i) == 1;
            if matches!(u, 10 | 13 | 0x85 | 0x2028 | 0x2029) {
                if u == 10 && last_cr {
                    last_cr = false;
                    continue;
                }
                last_cr = u == 13;
                let saw_text = !glyphs.is_empty();
                if saw_text {
                    rows.push(Row {
                        glyphs: std::mem::take(&mut glyphs),
                        synthetic_break,
                    });
                }
                synthetic_break = generated && saw_text;
                continue;
            }
            last_cr = false;
            if u != 0 && char::from_u32(u).is_some_and(char::is_control) {
                continue;
            }
            if let Some(g) = self.glyph(i, u, generated) {
                glyphs.push(g);
            }
        }
        if !glyphs.is_empty() {
            rows.push(Row {
                glyphs,
                synthetic_break,
            });
        }
        for i in 1..rows.len() {
            let (before, after) = rows.split_at_mut(i);
            let prior = &mut before[i - 1];
            let next = &mut after[0];
            if !next.synthetic_break {
                continue;
            }
            let prefix = next
                .glyphs
                .iter()
                .take_while(|g| g.missing_mapping && !g.space)
                .count();
            let Some(first) = next.glyphs.first().copied() else {
                continue;
            };
            let Some(mapped) = next.glyphs.get(prefix) else {
                continue;
            };
            // An independently painted, unmapped prefix has no character at the start of the
            // next logical range. Retain its painted bounds at the preceding range boundary.
            // A wholly unencoded line, an explicit paragraph break or a shared text object
            // has no such evidence and keeps its own source geometry.
            if prefix == 0
                || mapped.missing_mapping
                || mapped.space
                || mapped.object.is_null()
                || mapped.object == first.object
                || !next.glyphs[..prefix]
                    .iter()
                    .all(|g| g.object == first.object)
                || !prior.glyphs.iter().any(|g| !g.space && !g.missing_mapping)
            {
                continue;
            }
            let previous = prior.glyphs.iter().map(|g| g.cell).reduce(Box2::union);
            let advance =
                (first.cell.right - first.cell.left).max(first.cell.top - first.cell.bottom);
            if previous
                .and_then(|b| b.expanded(advance).intersection(first.cell))
                .is_some()
            {
                prior.glyphs.extend(next.glyphs.drain(..prefix));
            }
        }
        Ok(rows)
    }
    fn rectangles(&self, start: i32, end: i32) -> Option<Box2> {
        let n = self
            .api
            .FPDFText_CountRects(self.handle, start, end - start + 1);
        let mut result = None::<Box2>;
        for i in 0..n {
            let (mut l, mut t, mut r, mut b) = (0., 0., 0., 0.);
            if self
                .api
                .FPDFText_GetRect(self.handle, i, &mut l, &mut t, &mut r, &mut b)
                != 0
            {
                if let Some(rect) = Box2::from_edges(l, b, r, t) {
                    result = Some(result.map_or(rect, |x| x.union(rect)));
                }
            }
        }
        result
    }
    fn selection(&self, source: Box2, rows: &[Row], view: &View) -> Vec<CodableRect> {
        let mut result = Vec::new();
        let tolerance = source.expanded(2.);
        for row in rows {
            let mut start = None::<i32>;
            let mut end = 0;
            let mut cells = None::<Box2>;
            let mut has_mapped = false;
            let mut finish =
                |start: &mut Option<i32>, end: i32, cells: &mut Option<Box2>, mapped: &mut bool| {
                    let has_text = std::mem::take(mapped);
                    let (Some(begin), Some(mut box_)) = (start.take(), cells.take()) else {
                        return;
                    };
                    if !has_text {
                        return;
                    }
                    if let Some(region) = self.rectangles(begin, end) {
                        box_ = box_.union(region);
                    }
                    if let Some(clipped) = box_.intersection(tolerance) {
                        if clipped.right - clipped.left > 1. && clipped.top - clipped.bottom > 1. {
                            if let Some(r) = view.display(clipped) {
                                result.push(r);
                            }
                        }
                    }
                };
            for g in &row.glyphs {
                if g.space {
                    continue;
                }
                if g.selected(source) {
                    has_mapped |= !g.missing_mapping;
                    start.get_or_insert(g.index);
                    end = g.index;
                    cells = Some(cells.map_or(g.cell, |c| c.union(g.cell)));
                } else {
                    finish(&mut start, end, &mut cells, &mut has_mapped);
                }
            }
            finish(&mut start, end, &mut cells, &mut has_mapped);
        }
        if result.is_empty() {
            result.extend(view.display(source));
        }
        result
    }
}

/// Refines one batch of native-point or display-normalized selections on the same source page.
/// Output stays in input order, in normalized upper-left crop/rotation display coordinates.
pub fn pdfium_selection_lines(
    path: &Path,
    page_index: i32,
    rects: &[CodableRect],
) -> Result<Vec<Vec<CodableRect>>> {
    if rects.is_empty() {
        return Ok(Vec::new());
    }
    let path = path.to_owned();
    let rects = rects.to_vec();
    with_pdfium(move |engine| {
        let doc = engine
            .load_pdf_from_file(&path, None)
            .map_err(|e| anyhow!("open PDF selection source: {e}"))?;
        let page = doc
            .pages()
            .get(checked_page_index(page_index, doc.pages().len())?)
            .map_err(|e| anyhow!("open PDF selection page: {e}"))?;
        let view = View::from_page(&page)?;
        let api = page.bindings();
        let handle = api.FPDFText_LoadPage(api.get_handle_from_page(&page));
        ensure!(!handle.is_null(), "could not load PDF text selection page");
        let text = TextPage { api, handle };
        let rows = text.rows()?;
        rects
            .into_iter()
            .map(|r| {
                let source = view.native(r).context("invalid PDF selection rectangle")?;
                Ok(text.selection(source, &rows, &view))
            })
            .collect()
    })
}
