use super::geometry::{curve_point, Rect};
use crate::model::Point2D;

pub(super) struct Branch {
    pub(super) from: usize,
    pub(super) to: usize,
    pub(super) bounds: Rect,
    pub(super) points: Vec<Point2D>,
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

fn label_penalty(label: Rect, obs: &Obstacles<'_>) -> u64 {
    let mut score = 0;
    for &frame in obs.frames {
        let padded = Rect { left: frame.left - 6.0, right: frame.right + 6.0,
            top: frame.top - 4.0, bottom: frame.bottom + 4.0 };
        if intersects(padded, label) { score += 120; }
    }
    for (rects, pad, penalty) in [
        (&obs.matrix, 0.0, 55), (&obs.braces, 6.0, 110), (&obs.callouts, 0.0, 80),
        (&obs.labels, 0.0, 90), (&obs.pills, 0.0, 100),
    ] {
        score += rects.iter().filter(|r| intersects(r.pad(pad), label)).count() as u64 * penalty;
    }
    score + obs.branches.iter().filter(|edge| intersects(edge.bounds, label)).count() as u64 * 22
}

fn score(curve: &Curve, index: usize, source: usize, target: usize,
         label: Option<(f64, f64)>, obs: &Obstacles<'_>) -> u64 {
    let a = obs.frames[source];
    let b = obs.frames[target];
    let endpoints = a.union(b);
    let bounds = sampled_bounds(curve);
    let outside_x = (endpoints.left - bounds.left).max(0.0) + (bounds.right - endpoints.right).max(0.0);
    let outside_y = (endpoints.top - bounds.top).max(0.0) + (bounds.bottom - endpoints.bottom).max(0.0);
    let mut score = index as u64 + ((outside_x + outside_y) / 28.0) as u64;
    let samples: [Point2D; 27] = std::array::from_fn(|i| curve_point(curve, (i + 1) as f64 * (1.0 / 28.0)));

    for (i, frame) in obs.frames.iter().enumerate() {
        if i != source && i != target {
            let padded = frame.pad(8.0);
            if intersects(padded, bounds) { score += hits(padded, &samples) * 65; }
        }
    }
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
    for branch in &obs.branches {
        if [branch.from, branch.to].iter().any(|&i| i == source || i == target)
            || !intersects(branch.bounds, bounds) { continue; }
        for &pt in samples.iter().filter(|&&pt| contains_point(branch.bounds, pt)) {
            if branch.points.is_empty() {
                score += 3;
            } else if branch.points.iter().any(|p| (pt.x - p.x).hypot(pt.y - p.y) < 10.0) {
                score += 6;
            }
        }
    }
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
                    obs: &Obstacles<'_>) -> [Point2D; 4] {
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
