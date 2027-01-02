use super::geometry::{curve_point, Rect};
use crate::model::Point2D;
use std::collections::HashMap;

const GRID_CELL: f64 = 256.0;
const MAX_CELLS: i64 = 64;

#[derive(Default)]
struct RectGrid {
    cells: HashMap<(i64, i64), Vec<usize>>,
    wide: Vec<usize>,
    stamps: Vec<u32>,
    query_stamp: u32,
}

fn safe_cell_index(value: f64) -> Option<i64> {
    let lower = i64::MIN as f64;
    if value.is_finite() && (lower..-lower).contains(&value) {
        Some(value as i64)
    } else {
        None
    }
}

impl RectGrid {
    fn from_rects(rects: &[Rect], pad: f64) -> Self {
        let mut grid = Self {
            stamps: vec![0; rects.len()],
            ..Self::default()
        };
        for (i, &rect) in rects.iter().enumerate() {
            grid.insert(i, rect.pad(pad));
        }
        grid
    }

    fn from_branches(branches: &[Branch]) -> Self {
        let mut grid = Self {
            stamps: vec![0; branches.len()],
            ..Self::default()
        };
        for (i, branch) in branches.iter().enumerate() {
            grid.insert(i, branch.bounds);
        }
        grid
    }

    fn span(rect: Rect) -> Option<(i64, i64, i64, i64)> {
        if !rect.left.is_finite()
            || !rect.right.is_finite()
            || !rect.top.is_finite()
            || !rect.bottom.is_finite()
            || rect.left > rect.right
            || rect.top > rect.bottom
        {
            return None;
        }
        let x0 = (rect.left / GRID_CELL).floor();
        let x1 = (rect.right / GRID_CELL).floor();
        let y0 = (rect.top / GRID_CELL).floor();
        let y1 = (rect.bottom / GRID_CELL).floor();
        if !x0.is_finite()
            || !x1.is_finite()
            || !y0.is_finite()
            || !y1.is_finite()
            || x0 > x1
            || y0 > y1
            || x1 - x0 >= MAX_CELLS as f64
            || y1 - y0 >= MAX_CELLS as f64
        {
            return None;
        }
        Some((
            safe_cell_index(x0)?,
            safe_cell_index(x1)?,
            safe_cell_index(y0)?,
            safe_cell_index(y1)?,
        ))
    }

    fn insert(&mut self, index: usize, rect: Rect) {
        if let Some((x0, x1, y0, y1)) = Self::span(rect) {
            for y in y0..=y1 {
                for x in x0..=x1 {
                    self.cells.entry((x, y)).or_default().push(index);
                }
            }
        } else {
            self.wide.push(index);
        }
    }

    fn query(&mut self, rect: Rect, total: usize, mut visit: impl FnMut(usize)) {
        if total <= 24 {
            for i in 0..total {
                visit(i);
            }
            return;
        }
        let Some((x0, x1, y0, y1)) = Self::span(rect) else {
            for i in 0..total {
                visit(i);
            }
            return;
        };
        if self.stamps.len() < total {
            self.stamps.resize(total, 0);
        }
        self.query_stamp = self.query_stamp.wrapping_add(1);
        if self.query_stamp == 0 {
            self.stamps.fill(0);
            self.query_stamp = 1;
        }
        let stamp = self.query_stamp;
        for y in y0..=y1 {
            for x in x0..=x1 {
                if let Some(bucket) = self.cells.get(&(x, y)) {
                    for &idx in bucket {
                        if let Some(slot) = self.stamps.get_mut(idx) {
                            if *slot != stamp {
                                *slot = stamp;
                                visit(idx);
                            }
                        }
                    }
                }
            }
        }
        for &idx in &self.wide {
            if let Some(slot) = self.stamps.get_mut(idx) {
                if *slot != stamp {
                    *slot = stamp;
                    visit(idx);
                }
            }
        }
    }
}

pub(super) struct Branch {
    pub(super) from: usize,
    pub(super) to: usize,
    pub(super) bounds: Rect,
    pub(super) points: Vec<Point2D>,
}

pub(super) struct ObstacleInputs<'a> {
    pub(super) frames: &'a [Rect],
    pub(super) boundaries: Vec<Rect>,
    pub(super) braces: Vec<Rect>,
    pub(super) labels: Vec<Rect>,
    pub(super) callouts: Vec<Rect>,
    pub(super) pills: Vec<Rect>,
    pub(super) matrix: Vec<Rect>,
    pub(super) branches: Vec<Branch>,
}

pub(super) struct Obstacles<'a> {
    pub(super) frames: &'a [Rect],
    pub(super) boundaries: Vec<Rect>,
    pub(super) braces: Vec<Rect>,
    pub(super) labels: Vec<Rect>,
    pub(super) callouts: Vec<Rect>,
    pub(super) pills: Vec<Rect>,
    pub(super) matrix: Vec<Rect>,
    pub(super) branches: Vec<Branch>,
    frame_grid: RectGrid,
    branch_grid: RectGrid,
}

impl<'a> Obstacles<'a> {
    pub(super) fn from_inputs(inputs: ObstacleInputs<'a>) -> Self {
        let frame_grid = RectGrid::from_rects(inputs.frames, 8.0);
        let branch_grid = RectGrid::from_branches(&inputs.branches);
        Self {
            frames: inputs.frames,
            boundaries: inputs.boundaries,
            braces: inputs.braces,
            labels: inputs.labels,
            callouts: inputs.callouts,
            pills: inputs.pills,
            matrix: inputs.matrix,
            branches: inputs.branches,
            frame_grid,
            branch_grid,
        }
    }
}

type Curve = [Point2D; 4];

fn candidates(a: Rect, b: Rect) -> Vec<Curve> {
    let point = Point2D::new;
    let dx = b.mid_x() - a.mid_x();
    let dy = b.mid_y() - a.mid_y();
    let vertical = dy.abs() > dx.abs();
    let length = dx.hypot(dy);
    let reach = (length * 0.30).clamp(32.0, 112.0);
    let limit = (length * 0.52).clamp(76.0, 196.0);
    let mut paths = Vec::with_capacity(18);

    // Preserve the preference order from AnnotationRouting when costs tie.
    for factor in [0.55, 0.90, 1.30, 1.75, 2.25] {
        let offset = limit.min(reach * factor);
        for positive in [false, true] {
            if vertical {
                let p = point(if positive { a.right } else { a.left }, a.mid_y());
                let q = point(if positive { b.right } else { b.left }, b.mid_y());
                let x = if positive { p.x.max(q.x) + offset } else { p.x.min(q.x) - offset };
                paths.push([p, point(x, p.y), point(x, q.y), q]);
            } else {
                let p = point(a.mid_x(), if positive { a.bottom } else { a.top });
                let q = point(b.mid_x(), if positive { b.bottom } else { b.top });
                let y = if positive { p.y.max(q.y) + offset } else { p.y.min(q.y) - offset };
                paths.push([p, point(p.x, y), point(q.x, y), q]);
            }
        }
    }

    let dir_x = if dx >= 0.0 { 1.0 } else { -1.0 };
    let dir_y = if dy >= 0.0 { 1.0 } else { -1.0 };
    let p_side = point(if dir_x > 0.0 { a.right } else { a.left }, a.mid_y());
    let q_side = point(if dir_x > 0.0 { b.left } else { b.right }, b.mid_y());
    let p_vert = point(a.mid_x(), if dir_y > 0.0 { a.bottom } else { a.top });
    let q_vert = point(b.mid_x(), if dir_y > 0.0 { b.top } else { b.bottom });
    let span_x = q_side.x - p_side.x;
    let span_y = q_vert.y - p_vert.y;
    if !vertical && dx.abs() > 36.0 && span_x * dir_x > 20.0 {
        for sign in [-1.0, 1.0] {
            for factor in [0.35, 0.75, 1.25] {
                let bow = sign * limit.min(reach * factor);
                paths.push([p_side, point(p_side.x + span_x * 0.30, p_side.y + bow),
                    point(q_side.x - span_x * 0.30, q_side.y + bow), q_side]);
            }
        }
    } else if vertical && dy.abs() > 36.0 && span_y * dir_y > 20.0 {
        for sign in [-1.0, 1.0] {
            for factor in [0.35, 0.75, 1.25] {
                let bow = sign * limit.min(reach * factor);
                paths.push([p_vert, point(p_vert.x + bow, p_vert.y + span_y * 0.30),
                    point(q_vert.x + bow, q_vert.y - span_y * 0.30), q_vert]);
            }
        }
    }

    let handle_x = (reach * 1.25).min((dx.abs() * 0.45).max(40.0));
    let handle_y = (reach * 1.25).min((dy.abs() * 0.45).max(40.0));
    paths.push([p_vert, point(p_vert.x, p_vert.y + dir_y * handle_y),
        point(q_side.x - dir_x * handle_x, q_side.y), q_side]);
    paths.push([p_side, point(p_side.x + dir_x * handle_x, p_side.y),
        point(q_vert.x, q_vert.y - dir_y * handle_y), q_vert]);
    paths
}

fn intersects(a: Rect, b: Rect) -> bool {
    a.left <= b.right && b.left <= a.right && a.top <= b.bottom && b.top <= a.bottom
}

fn contains_rect(a: Rect, b: Rect) -> bool {
    a.left <= b.left && a.top <= b.top && a.right >= b.right && a.bottom >= b.bottom
}

fn contains_point(rect: Rect, pt: Point2D) -> bool {
    rect.left <= pt.x && pt.x < rect.right && rect.top <= pt.y && pt.y < rect.bottom
}

fn hits(rect: Rect, points: &[Point2D]) -> u64 {
    points.iter().filter(|&&pt| contains_point(rect, pt)).count() as u64
}

fn sampled_bounds(curve: &Curve) -> Rect {
    let a = curve[0];
    let b = curve[3];
    let mut bounds = Rect { left: a.x.min(b.x), top: a.y.min(b.y),
        right: a.x.max(b.x), bottom: a.y.max(b.y) };
    for step in 1..16 {
        let pt = curve_point(curve, step as f64 / 16.0);
        bounds.left = bounds.left.min(pt.x);
        bounds.right = bounds.right.max(pt.x);
        bounds.top = bounds.top.min(pt.y);
        bounds.bottom = bounds.bottom.max(pt.y);
    }
    bounds
}

fn label_penalty(label: Rect, obs: &mut Obstacles<'_>) -> u64 {
    let mut score = 0;
    let frames = obs.frames;
    obs.frame_grid.query(label, frames.len(), |i| {
        let frame = frames[i];
        let padded = Rect {
            left: frame.left - 6.0,
            right: frame.right + 6.0,
            top: frame.top - 4.0,
            bottom: frame.bottom + 4.0,
        };
        if intersects(padded, label) {
            score += 120;
        }
    });
    for (rects, pad, penalty) in [
        (&obs.matrix, 0.0, 55), (&obs.braces, 6.0, 110), (&obs.callouts, 0.0, 80),
        (&obs.labels, 0.0, 90), (&obs.pills, 0.0, 100),
    ] {
        score += rects.iter().filter(|r| intersects(r.pad(pad), label)).count() as u64 * penalty;
    }
    let mut branch_hits = 0u64;
    let branches = &obs.branches;
    obs.branch_grid.query(label, branches.len(), |i| {
        if intersects(branches[i].bounds, label) {
            branch_hits += 1;
        }
    });
    score + branch_hits * 22
}

fn score(curve: &Curve, index: usize, source: usize, target: usize,
         label: Option<(f64, f64)>, obs: &mut Obstacles<'_>) -> u64 {
    let a = obs.frames[source];
    let b = obs.frames[target];
    let endpoints = a.union(b);
    let bounds = sampled_bounds(curve);
    let outside_x = (endpoints.left - bounds.left).max(0.0) + (bounds.right - endpoints.right).max(0.0);
    let outside_y = (endpoints.top - bounds.top).max(0.0) + (bounds.bottom - endpoints.bottom).max(0.0);
    let mut score = index as u64 + ((outside_x + outside_y) / 28.0) as u64;
    let samples: [Point2D; 27] = std::array::from_fn(|i| curve_point(curve, (i + 1) as f64 * (1.0 / 28.0)));

    let frames = obs.frames;
    obs.frame_grid.query(bounds, frames.len(), |i| {
        if i != source && i != target {
            let padded = frames[i].pad(8.0);
            if intersects(padded, bounds) {
                score += hits(padded, &samples) * 65;
            }
        }
    });
    for (rects, pad, penalty) in [
        (&obs.pills, 4.0, 65), (&obs.braces, 6.0, 85),
        (&obs.callouts, 6.0, 55), (&obs.labels, 6.0, 65),
    ] {
        for &rect in rects.iter().filter(|&&r| intersects(r, bounds)) {
            score += hits(rect.pad(pad), &samples) * penalty;
        }
    }
    for &cell in obs.matrix.iter().filter(|&&r| intersects(r, bounds)) {
        if intersects(cell, a) || intersects(cell, b) {
            score += hits(cell, &samples[2..samples.len()-2]) * 10;
        } else {
            score += hits(cell.pad(3.0), &samples) * 32;
        }
    }
    let branches = &obs.branches;
    obs.branch_grid.query(bounds, branches.len(), |i| {
        let branch = &branches[i];
        if [branch.from, branch.to].iter().any(|&idx| idx == source || idx == target)
            || !intersects(branch.bounds, bounds)
        {
            return;
        }
        for &pt in samples.iter().filter(|&&pt| contains_point(branch.bounds, pt)) {
            if branch.points.is_empty() {
                score += 3;
            } else if branch.points.iter().any(|p| (pt.x - p.x).hypot(pt.y - p.y) < 10.0) {
                score += 6;
            }
        }
    });
    for &boundary in &obs.boundaries {
        if intersects(boundary, bounds) && !contains_rect(boundary, a) && !contains_rect(boundary, b) {
            score += hits(boundary, &samples) * 14;
        }
    }
    if let Some((width, height)) = label.filter(|&(w, h)| w > 0.0 && h > 0.0) {
        let midpoint = curve_point(curve, 0.5);
        score += label_penalty(Rect::centered(width + 18.0, height + 10.0).offset(midpoint), obs);
    }
    score
}

pub(super) fn route(source: usize, target: usize, label: Option<(f64, f64)>,
                    obs: &mut Obstacles<'_>) -> [Point2D; 4] {
    let alternatives = candidates(obs.frames[source], obs.frames[target]);
    let mut best = alternatives[0];
    let mut best_score = score(&best, 0, source, target, label, obs);
    for (i, curve) in alternatives.into_iter().enumerate().skip(1) {
        // Each penalty is nonnegative and i is the candidate's initial cost.
        // Ties keep the earlier path, so no later candidate can improve the result.
        if i as u64 >= best_score {
            break;
        }
        let cost = score(&curve, i, source, target, label, obs);
        if cost < best_score {
            best_score = cost;
            best = curve;
        }
    }
    best
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rect_grid_span_rejects_extreme_and_inverted_rects_and_deduplicates_with_stamp() {
        assert_eq!(
            RectGrid::span(Rect { left: 1.0e30, top: 0.0, right: 1.0e30 + 10.0, bottom: 10.0 }),
            None
        );
        assert_eq!(
            RectGrid::span(Rect { left: -1.0e30, top: 0.0, right: -1.0e30 + 10.0, bottom: 10.0 }),
            None
        );
        assert_eq!(
            RectGrid::span(Rect { left: f64::NAN, top: 0.0, right: 10.0, bottom: 10.0 }),
            None
        );
        assert_eq!(
            RectGrid::span(Rect { left: 50.0, top: 0.0, right: 10.0, bottom: 10.0 }),
            None
        );

        let rects: Vec<Rect> = (0..40)
            .map(|i| Rect {
                left: (i as f64) * 20.0,
                top: 0.0,
                right: (i as f64) * 20.0 + 400.0,
                bottom: 400.0,
            })
            .collect();
        let mut grid = RectGrid::from_rects(&rects, 0.0);
        for _ in 0..3 {
            let mut visited = Vec::new();
            grid.query(
                Rect { left: 0.0, top: 0.0, right: 600.0, bottom: 400.0 },
                rects.len(),
                |idx| visited.push(idx),
            );
            let unique: std::collections::HashSet<_> = visited.iter().copied().collect();
            assert_eq!(visited.len(), unique.len(), "duplicate indices visited");
            assert!(unique.contains(&0) && unique.contains(&15));
        }
    }
}
