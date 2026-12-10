//! Native annotation collision grid and deterministic callout placement.
//! Small queries visit local cells and strip buckets; only broad queries scan all bounds.

use super::geometry::{curve_point, Rect};
use crate::model::Point2D;
use std::collections::{HashMap, HashSet};
use std::ops::RangeInclusive;

const CELL_SIZE: f64 = 256.0;
const MAX_AXIS_CELLS: i64 = 32;
const MAX_RECT_CELLS: i64 = 128;
const CLEARANCE: f64 = 4.0;
const PATH_CLEARANCE: f64 = 3.0;
const CUBIC_STEPS: usize = 6;
const MAX_PATH_PIECES: usize = 6;
const PATH_PIECE_LENGTH: f64 = 64.0;
const MAX_END_TRIM_FRACTION: f64 = 0.35;
const CALLOUT_DISTANCES: [f64; 6] = [16.0, 32.0, 52.0, 76.0, 104.0, 140.0];
const BODY_DISTANCES: [f64; 5] = [16.0, 32.0, 56.0, 88.0, 128.0];
const OUTER_SEARCH_DISTANCES: [f64; 3] = [24.0, 48.0, 96.0];
const OUTER_LANE_GAP: f64 = 8.0;
const DIRECTIONS: [(f64, f64); 8] = [
    (0.0, -1.0), (0.0, 1.0), (1.0, 0.0), (-1.0, 0.0),
    (1.0, -1.0), (-1.0, -1.0), (1.0, 1.0), (-1.0, 1.0),
];

struct Span {
    x: RangeInclusive<i64>,
    y: RangeInclusive<i64>,
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
struct Perimeter([u64; 4]);

impl Perimeter {
    fn new(rect: Rect) -> Self {
        // CGFloat equality treats both signs of zero as equal.
        let bits = |value: f64| if value == 0.0 { 0 } else { value.to_bits() };
        Self([bits(rect.left), bits(rect.top), bits(rect.width()), bits(rect.height())])
    }
}

#[derive(Clone, Default)]
pub(super) struct AnnotationGrid {
    cells: HashMap<(i64, i64), Vec<usize>>,
    horizontal_strips: HashMap<i64, Vec<usize>>,
    vertical_strips: HashMap<i64, Vec<usize>>,
    perimeters: HashSet<Perimeter>,
    rectangles: Vec<Rect>,
    wide: Vec<usize>,
    // Rect stores exact edges, avoiding width reconstruction that can round an
    // accumulated maximum inward in CGRect.
    extent: Option<Rect>,
}

fn valid_rect(rect: Rect) -> bool {
    rect.left.is_finite() && rect.top.is_finite()
        && rect.right.is_finite() && rect.bottom.is_finite()
        && rect.width().is_finite() && rect.width() > 0.0
        && rect.height().is_finite() && rect.height() > 0.0
}

fn rectangle(x: f64, y: f64, width: f64, height: f64) -> Rect {
    Rect { left: x, top: y, right: x + width, bottom: y + height }
}

fn overlaps(a: Rect, b: Rect) -> bool {
    // CGRect intersection is non-null even when its shared edge has zero area.
    a.left <= b.right && b.left <= a.right && a.top <= b.bottom && b.top <= a.bottom
}

fn cell_index(value: f64) -> Option<i64> {
    // i64::MAX rounds up to 2^63 as f64; use an exclusive upper bound so the
    // float-to-integer cast never saturates. The caller supplies an integral floor.
    let lower = i64::MIN as f64;
    if value.is_finite() && (lower..-lower).contains(&value) {
        Some(value as i64)
    } else {
        None
    }
}

fn axis_range(minimum: f64, maximum: f64) -> Option<RangeInclusive<i64>> {
    let first = (minimum / CELL_SIZE).floor();
    let last = (maximum / CELL_SIZE).floor();
    // Reject excessive spans in floating point before any integer subtraction.
    if !first.is_finite() || !last.is_finite() || first > last
        || last - first >= MAX_AXIS_CELLS as f64
    {
        return None;
    }
    Some(cell_index(first)?..=cell_index(last)?)
}

fn span(rect: Rect) -> Option<Span> {
    if !valid_rect(rect) {
        return None;
    }
    let x = axis_range(rect.left, rect.right)?;
    let y = axis_range(rect.top, rect.bottom)?;
    let columns = x.end().checked_sub(*x.start())?.checked_add(1)?;
    let rows = y.end().checked_sub(*y.start())?.checked_add(1)?;
    if columns.checked_mul(rows)? > MAX_RECT_CELLS {
        return None;
    }
    Some(Span { x, y })
}

impl AnnotationGrid {
    pub(super) fn insert(&mut self, rect: Rect) {
        if !valid_rect(rect) {
            return;
        }
        let index = self.rectangles.len();
        self.rectangles.push(rect);
        self.extent = Some(self.extent.map_or(rect, |extent| extent.union(rect)));
        if let Some(span) = span(rect) {
            for y in span.y {
                for x in span.x.clone() {
                    self.cells.entry((x, y)).or_default().push(index);
                }
            }
        } else if let Some(rows) = axis_range(rect.top, rect.bottom) {
            for y in rows {
                self.horizontal_strips.entry(y).or_default().push(index);
            }
        } else if let Some(columns) = axis_range(rect.left, rect.right) {
            for x in columns {
                self.vertical_strips.entry(x).or_default().push(index);
            }
        } else {
            self.wide.push(index);
        }
    }

    pub(super) fn insert_perimeter(&mut self, rect: Rect) {
        if !valid_rect(rect) || !self.perimeters.insert(Perimeter::new(rect)) {
            return;
        }
        let thickness = CLEARANCE * 2.0;
        let left = rect.left - CLEARANCE;
        let top = rect.top - CLEARANCE;
        self.insert(rectangle(left, top, rect.width() + thickness, thickness));
        self.insert(rectangle(
            left, rect.bottom - CLEARANCE, rect.width() + thickness, thickness,
        ));
        self.insert(rectangle(left, top, thickness, rect.height() + thickness));
        self.insert(rectangle(
            rect.right - CLEARANCE, top, thickness, rect.height() + thickness,
        ));
    }

    fn intersects_indices(&self, rect: Rect, indices: &[usize]) -> bool {
        indices.iter().filter_map(|&index| self.rectangles.get(index))
            .any(|&existing| overlaps(existing, rect))
    }

    fn intersects(&self, rect: Rect) -> bool {
        if !valid_rect(rect) {
            return true;
        }
        let Some(span) = span(rect) else {
            return self.rectangles.iter().any(|&existing| overlaps(existing, rect));
        };
        for y in span.y.clone() {
            for x in span.x.clone() {
                if self.intersects_indices(
                    rect, self.cells.get(&(x, y)).map_or(&[], Vec::as_slice),
                ) {
                    return true;
                }
            }
        }
        for y in span.y {
            if self.intersects_indices(
                rect, self.horizontal_strips.get(&y).map_or(&[], Vec::as_slice),
            ) {
                return true;
            }
        }
        for x in span.x {
            if self.intersects_indices(
                rect, self.vertical_strips.get(&x).map_or(&[], Vec::as_slice),
            ) {
                return true;
            }
        }
        self.intersects_indices(rect, &self.wide)
    }

    pub(super) fn insert_path(&mut self, points: &[Point2D], cubic: bool, trim_ends: f64) {
        if points.len() < 2 {
            return;
        }
        let sampled: Option<[Point2D; CUBIC_STEPS + 1]> = match points {
            [a, b, c, d] if cubic => Some(std::array::from_fn(|index| {
                curve_point(&[*a, *b, *c, *d], index as f64 / CUBIC_STEPS as f64)
            })),
            _ => None,
        };
        let samples = sampled.as_ref().map_or(points, |points| points.as_slice());
        let last_segment = samples.len().saturating_sub(2);
        for (index, pair) in samples.windows(2).enumerate() {
            let [start, end] = pair else { continue; };
            let (mut a, mut b) = (*start, *end);
            let dx = b.x - a.x;
            let dy = b.y - a.y;
            let length = dx.hypot(dy);
            if !length.is_finite() || length <= 1.0 {
                continue;
            }
            if trim_ends > 0.0 {
                let start_trim = if index == 0 {
                    trim_ends.min(length * MAX_END_TRIM_FRACTION)
                } else {
                    0.0
                };
                let end_trim = if index == last_segment {
                    trim_ends.min(length * MAX_END_TRIM_FRACTION)
                } else {
                    0.0
                };
                if start_trim + end_trim >= length {
                    continue;
                }
                let ux = dx / length;
                let uy = dy / length;
                a = Point2D::new(a.x + ux * start_trim, a.y + uy * start_trim);
                b = Point2D::new(b.x - ux * end_trim, b.y - uy * end_trim);
            }
            let dx = b.x - a.x;
            let dy = b.y - a.y;
            let sub_length = dx.hypot(dy);
            if !sub_length.is_finite() {
                continue;
            }
            // Clamp before converting, including for paths beyond the index domain.
            let pieces = (sub_length / PATH_PIECE_LENGTH).ceil()
                .clamp(1.0, MAX_PATH_PIECES as f64) as usize;
            for piece in 0..pieces {
                let t0 = piece as f64 / pieces as f64;
                let t1 = (piece + 1) as f64 / pieces as f64;
                let p0 = Point2D::new(a.x + dx * t0, a.y + dy * t0);
                let p1 = Point2D::new(a.x + dx * t1, a.y + dy * t1);
                self.insert(rectangle(
                    p0.x.min(p1.x) - PATH_CLEARANCE,
                    p0.y.min(p1.y) - PATH_CLEARANCE,
                    (p1.x - p0.x).abs() + PATH_CLEARANCE * 2.0,
                    (p1.y - p0.y).abs() + PATH_CLEARANCE * 2.0,
                ));
            }
        }
    }

    fn find_clear(
        &self,
        candidates: &[Rect],
        distances: &[f64],
        directions: &[(f64, f64)],
    ) -> Option<Rect> {
        for &rect in candidates {
            if !self.intersects(rect) {
                return Some(rect);
            }
        }
        for &distance in distances {
            for &base in candidates {
                for &(dx, dy) in directions {
                    let rect = base.offset(Point2D::new(dx * distance, dy * distance));
                    if !self.intersects(rect) {
                        return Some(rect);
                    }
                }
            }
        }
        None
    }

    fn reserve(&mut self, rect: Rect) -> Rect {
        self.insert(rect.pad(CLEARANCE));
        rect
    }

    pub(super) fn place_callout(
        &mut self,
        candidates: &[Rect],
        fallback_grid: &AnnotationGrid,
    ) -> Option<Rect> {
        let local = self.find_clear(candidates, &CALLOUT_DISTANCES, &DIRECTIONS)
            .or_else(|| fallback_grid.find_clear(candidates, &BODY_DISTANCES, &DIRECTIONS));
        if let Some(rect) = local {
            return Some(self.reserve(rect));
        }
        self.place(candidates)
    }

    fn place(&mut self, candidates: &[Rect]) -> Option<Rect> {
        if let Some(rect) = self.find_clear(candidates, &OUTER_SEARCH_DISTANCES, &DIRECTIONS[..4]) {
            return Some(self.reserve(rect));
        }
        let preferred = candidates.iter().copied().find(|&rect| valid_rect(rect))?;
        let Some(extent) = self.extent.filter(|&rect| valid_rect(rect)) else {
            return Some(self.reserve(preferred));
        };
        let width = preferred.width();
        let height = preferred.height();
        let gap = OUTER_LANE_GAP;
        let alternatives = [
            rectangle(extent.right + gap, preferred.top, width, height),
            rectangle(extent.left - width - gap, preferred.top, width, height),
            rectangle(preferred.left, extent.top - height - gap, width, height),
            rectangle(preferred.left, extent.bottom + gap, width, height),
        ];
        // Origin + half-size avoids overflowing the sum of two finite edges.
        let center_x = preferred.left + width * 0.5;
        let center_y = preferred.top + height * 0.5;
        let mut alternatives: Vec<_> = alternatives.into_iter().enumerate()
            .filter(|(_, rect)| valid_rect(*rect))
            .map(|(index, rect)| {
                let dx = rect.left + rect.width() * 0.5 - center_x;
                let dy = rect.top + rect.height() * 0.5 - center_y;
                (index, rect, dx.hypot(dy))
            })
            .collect();
        alternatives.sort_by(|a, b| a.2.total_cmp(&b.2).then_with(|| a.0.cmp(&b.0)));
        for (_, rect, _) in alternatives {
            if !self.intersects(rect) {
                return Some(self.reserve(rect));
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn edges(rect: Rect) -> (f64, f64, f64, f64) {
        (rect.left, rect.top, rect.right, rect.bottom)
    }

    #[test]
    fn long_perimeters_use_both_strip_axes_and_deduplicate_signed_zero() {
        let mut grid = AnnotationGrid::default();
        grid.insert_perimeter(rectangle(-0.0, -0.0, 100_000.0, 100_000.0));
        grid.insert_perimeter(rectangle(0.0, 0.0, 100_000.0, 100_000.0));
        assert_eq!(grid.rectangles.len(), 4);
        assert!(grid.intersects(rectangle(50_000.0, -3.0, 10.0, 2.0)));
        assert!(grid.intersects(rectangle(99_999.0, 50_000.0, 2.0, 10.0)));
        assert!(grid.intersects(rectangle(50_000.0, 4.0, 10.0, 2.0)));
        assert!(!grid.intersects(rectangle(50_000.0, 50_000.0, 10.0, 10.0)));
    }

    #[test]
    fn body_only_fallback_keeps_a_callout_near_its_owner() {
        let mut obstacles = AnnotationGrid::default();
        obstacles.insert(rectangle(-1_000.0, -1_000.0, 2_000.0, 2_000.0));
        let candidate = rectangle(0.0, 0.0, 60.0, 28.0);
        let placed = obstacles.place_callout(&[candidate], &AnnotationGrid::default());
        assert_eq!(placed.map(edges), Some(edges(candidate)));
    }

    #[test]
    fn equal_distance_outer_lanes_keep_the_native_right_first_order() {
        let mut obstacles = AnnotationGrid::default();
        obstacles.insert(rectangle(-512.0, -512.0, 1_024.0, 1_024.0));
        let bodies = obstacles.clone();
        let placed = obstacles.place_callout(&[rectangle(-30.0, -30.0, 60.0, 60.0)], &bodies);
        assert_eq!(placed.map(edges), Some((520.0, -30.0, 580.0, 30.0)));
    }

    #[test]
    fn large_finite_paths_and_out_of_range_cells_remain_bounded() {
        assert_eq!(cell_index(-(i64::MIN as f64)), None);
        assert_eq!(cell_index(i64::MIN as f64), Some(i64::MIN));
        let mut grid = AnnotationGrid::default();
        grid.insert(rectangle(1.0e30, 0.0, 1.0e16, 64.0));
        assert!(grid.intersects(rectangle(1.0e30, 1.0, 1.0e15, 1.0)));
        grid.insert_path(
            &[Point2D::new(0.0, 0.0), Point2D::new(1.0e308, 0.0)],
            false,
            0.0,
        );
        assert!(grid.intersects(rectangle(100.0, -1.0, 1.0, 2.0)));
    }
}
