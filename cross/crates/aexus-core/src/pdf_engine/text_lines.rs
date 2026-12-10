//! Assemble physically adjacent text segments on a shared baseline.
//!
//! PDFium can synthesize a newline between independently painted pieces of one
//! heading. PageLines supplies ascent/descent cells from the actual glyphs; their
//! overlap and a bounded inline gap distinguish a shared line from another row
//! or column. The rules apply to every page and do not recognize title strings.

use super::{text_boxes, PdfSpanBounds, PdfTextSpan, PdfWritingDirection};
use crate::toc::heuristic::source_lines;
use anyhow::Result;
use pdfium_render::prelude::{PdfPage, PdfPageText};

// Ratios are relative to the physical line cell, so crop/rotation and page aspect
// ratio do not turn the grouping tolerance into a fixed number of PDF pixels.
const MIN_CELL_OVERLAP: f64 = 0.5;
const MAX_BASELINE_OFFSET: f64 = 0.5;
const MAX_INLINE_GAP: f64 = 1.5;
const MIN_WORD_GAP: f64 = 0.15;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Axis { Horizontal, Vertical }

#[derive(Clone, Copy)]
struct Bounds {
    start: f64,
    end: f64,
    low: f64,
    high: f64,
}

impl Bounds {
    fn thickness(self) -> f64 { self.high - self.low }
    fn center(self) -> f64 { (self.low + self.high) / 2.0 }
    fn union(self, other: Self) -> Self {
        Self { start: self.start.min(other.start), end: self.end.max(other.end),
            low: self.low.min(other.low), high: self.high.max(other.high) }
    }

    fn distance(self, other: Self) -> Option<f64> {
        let thickness = self.thickness().max(other.thickness());
        let overlap = self.high.min(other.high) - self.low.max(other.low);
        let baseline = (self.center() - other.center()).abs();
        let gap = (self.start.max(other.start) - self.end.min(other.end)).max(0.0);
        (overlap >= self.thickness().min(other.thickness()) * MIN_CELL_OVERLAP
            && baseline <= thickness * MAX_BASELINE_OFFSET
            && gap <= thickness * MAX_INLINE_GAP)
            .then_some(baseline + gap)
    }
}

struct Fragment {
    text: String,
    axis: Axis,
    bounds: Bounds,
    ordinal: usize,
}

impl Fragment {
    fn new(span: PdfTextSpan, ordinal: usize, width: f64, height: f64) -> Option<Self> {
        let axis = match span.writing_direction {
            Some(PdfWritingDirection::Vertical) => Axis::Vertical,
            _ => Axis::Horizontal,
        };
        let cell = span.line_bounds.unwrap_or(PdfSpanBounds {
            x: span.x, y: span.y, width: span.width, height: span.height,
        });
        let bounds = match axis {
            Axis::Horizontal => Bounds { start: span.x * width, end: (span.x + span.width) * width,
                low: cell.y * height, high: (cell.y + cell.height) * height },
            Axis::Vertical => Bounds { start: span.y * height, end: (span.y + span.height) * height,
                low: cell.x * width, high: (cell.x + cell.width) * width },
        };
        if ![bounds.start, bounds.end, bounds.low, bounds.high].iter().all(|value| value.is_finite())
            || bounds.end <= bounds.start || bounds.high <= bounds.low
        {
            return None;
        }
        // Each PDFium segment is on one baseline; breaks inside it are synthetic.
        let text = source_lines(&span.text).collect::<String>();
        (!text.trim().is_empty()).then_some(Self { text, axis, bounds, ordinal })
    }
}

struct Line {
    axis: Axis,
    bounds: Bounds,
    ordinal: usize,
    fragments: Vec<Fragment>,
}

impl Line {
    fn new(fragment: Fragment) -> Self {
        Self { axis: fragment.axis, bounds: fragment.bounds, ordinal: fragment.ordinal,
            fragments: vec![fragment] }
    }

    fn append(&mut self, fragment: Fragment) {
        self.bounds = self.bounds.union(fragment.bounds);
        self.ordinal = self.ordinal.min(fragment.ordinal);
        self.fragments.push(fragment);
    }

    fn text(mut self) -> String {
        self.fragments.sort_by(|a, b| a.bounds.start.total_cmp(&b.bounds.start)
            .then(a.ordinal.cmp(&b.ordinal)));
        let mut value = String::new();
        let mut previous_end = None;
        for fragment in self.fragments {
            if let (Some(end), Some(last), Some(first)) =
                (previous_end, value.chars().next_back(), fragment.text.chars().next())
            {
                // Existing spaces remain intact. Insert an omitted visible word
                // gap only between Latin/digit runs; CJK punctuation is adjacent.
                if last.is_ascii_alphanumeric() && first.is_ascii_alphanumeric()
                    && fragment.bounds.start - end > fragment.bounds.thickness() * MIN_WORD_GAP
                {
                    value.push(' ');
                }
            }
            value.push_str(&fragment.text);
            previous_end = Some(fragment.bounds.end);
        }
        value.trim().to_owned()
    }
}

fn group_spans(spans: Vec<PdfTextSpan>, width: f64, height: f64) -> Vec<String> {
    let mut lines: Vec<Line> = Vec::new();
    for (ordinal, span) in spans.into_iter().enumerate() {
        let Some(fragment) = Fragment::new(span, ordinal, width, height) else { continue };
        let index = lines.iter().enumerate().filter(|(_, line)| line.axis == fragment.axis)
            .filter_map(|(index, line)| line.bounds.distance(fragment.bounds).map(|gap| (index, gap)))
            .min_by(|a, b| a.1.total_cmp(&b.1)).map(|(index, _)| index);
        if let Some(index) = index {
            lines[index].append(fragment);
        } else {
            lines.push(Line::new(fragment));
        }
    }
    // Keep PDF text order between lines. Only fragments of the same physical
    // line are reordered along their writing axis.
    lines.sort_by_key(|line| line.ordinal);
    lines.into_iter().map(Line::text).filter(|text| !text.is_empty()).collect()
}

pub(super) fn page_lines(page: &PdfPage<'_>, text: &PdfPageText<'_>) -> Result<Vec<String>> {
    let spans = text_boxes::page_text_boxes(page, text, false)?;
    Ok(group_spans(spans, f64::from(page.width().value), f64::from(page.height().value)))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn span(text: &str, x: f64, y: f64, width: f64) -> PdfTextSpan {
        PdfTextSpan { text: text.into(), x, y, width, height: 0.02,
            line_bounds: Some(PdfSpanBounds { x, y, width, height: 0.02 }),
            writing_direction: Some(PdfWritingDirection::Horizontal) }
    }

    #[test]
    fn independently_painted_prefixes_join_by_geometry_not_text_pattern() {
        let lines = group_spans(vec![
            span("、标题", 0.122, 0.1, 0.1), span("一", 0.1, 0.1, 0.02),
            span("1.2", 0.1, 0.2, 0.04), span("Scope", 0.15, 0.2, 0.1),
            span("Body on another row", 0.1, 0.3, 0.4),
        ], 600.0, 800.0);
        assert_eq!(lines, ["一、标题", "1.2 Scope", "Body on another row"]);
    }

    #[test]
    fn columns_and_different_rows_do_not_merge_and_word_spaces_survive() {
        let lines = group_spans(vec![
            span("Chapter", 0.1, 0.1, 0.1), span("2 Methods", 0.21, 0.1, 0.2),
            span("Other column", 0.7, 0.1, 0.2), span("Next line", 0.1, 0.14, 0.2),
            span("第\n一章", 0.1, 0.2, 0.1),
        ], 600.0, 800.0);
        assert_eq!(lines, ["Chapter 2 Methods", "Other column", "Next line", "第一章"]);
    }
}
