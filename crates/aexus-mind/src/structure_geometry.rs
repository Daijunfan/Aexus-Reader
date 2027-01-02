//! Renderer-independent shared branches, table cells and timeline decorations.
use crate::layout::{LayoutEdge, LayoutNode, LayoutRect, SheetLayout};
use crate::{Point2D as P, Skeleton};
use serde::Serialize;
use std::collections::{HashMap, HashSet};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Connection {
    pub parent: String,
    pub child: String,
    pub kind: &'static str,
    pub skeleton: Skeleton,
    pub is_structural: bool,
    pub points: Vec<P>,
    #[serde(skip)]
    pub edge_index: usize,
}
#[derive(Serialize)]
pub struct Decoration {
    pub owner: String,
    pub kind: &'static str,
    pub points: Vec<P>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rect: Option<LayoutRect>,
}
pub struct Scene {
    pub connections: Vec<Connection>,
    pub decorations: Vec<Decoration>,
    pub bounds: LayoutRect,
}
impl Scene {
    fn line(&mut self, owner: &str, kind: &'static str, points: Vec<P>) {
        if points.len() > 1 {
            self.decorations.push(Decoration {
                owner: owner.into(),
                kind,
                points,
                rect: None,
            });
        }
    }
    fn cell(&mut self, owner: &str, kind: &'static str, rect: LayoutRect) {
        self.decorations.push(Decoration {
            owner: owner.into(),
            kind,
            points: vec![],
            rect: Some(rect),
        });
    }
}
#[derive(Clone, Copy)]
struct Axis {
    horizontal: bool,
    sign: f64,
}
impl Axis {
    fn point(self, a: f64, c: f64) -> P {
        if self.horizontal {
            P::new(a, c)
        } else {
            P::new(c, a)
        }
    }
    fn along(self, p: P) -> f64 {
        if self.horizontal {
            p.x
        } else {
            p.y
        }
    }
    fn cross(self, p: P) -> f64 {
        if self.horizontal {
            p.y
        } else {
            p.x
        }
    }
    fn face(self, r: LayoutRect, out: bool) -> P {
        let hi = (self.sign > 0.) == out;
        if self.horizontal {
            P::new(if hi { r.x + r.width } else { r.x }, r.y + r.height / 2.)
        } else {
            P::new(r.x + r.width / 2., if hi { r.y + r.height } else { r.y })
        }
    }
}
fn rect(n: &LayoutNode) -> LayoutRect {
    LayoutRect {
        x: n.x,
        y: n.y,
        width: n.width,
        height: n.height,
    }
}
fn frame(points: &[P]) -> Option<LayoutRect> {
    let first = points.first()?;
    let (mut x, mut y, mut r, mut b) = (first.x, first.y, first.x, first.y);
    for p in points {
        x = x.min(p.x);
        y = y.min(p.y);
        r = r.max(p.x);
        b = b.max(p.y);
    }
    Some(LayoutRect {
        x,
        y,
        width: r - x,
        height: b - y,
    })
}
fn merge(a: LayoutRect, b: LayoutRect) -> LayoutRect {
    let x = a.x.min(b.x);
    let y = a.y.min(b.y);
    LayoutRect {
        x,
        y,
        width: (a.x + a.width).max(b.x + b.width) - x,
        height: (a.y + a.height).max(b.y + b.height) - y,
    }
}
fn boundary(r: LayoutRect, to: P) -> P {
    let center = P::new(r.x + r.width / 2., r.y + r.height / 2.);
    let (dx, dy) = (to.x - center.x, to.y - center.y);
    let factor = (dx.abs() / (r.width / 2.).max(0.001)).max(dy.abs() / (r.height / 2.).max(0.001));
    if factor < 0.001 {
        center
    } else {
        P::new(center.x + dx / factor, center.y + dy / factor)
    }
}
fn brace(axis: Axis, tip: f64, rail: f64, waist: f64, lo: f64, hi: f64, cross: f64) -> Vec<P> {
    let span = (hi - lo).max(1.);
    let mid = cross.clamp(lo + span * 0.15, (hi - span * 0.15).max(lo + span * 0.15));
    let depth = (tip - waist).abs();
    let upper = (depth * 1.1).max(6.).min(((mid - lo).max(0.5)) * 0.48);
    let lower = (depth * 1.1).max(6.).min(((hi - mid).max(0.5)) * 0.48);
    let mut points = Vec::new();
    let mut cubic = |p0: (f64, f64), c1: (f64, f64), c2: (f64, f64), p1: (f64, f64)| {
        let start = axis.point(p0.0, p0.1);
        if points.last() != Some(&start) {
            points.push(start);
        }
        for i in 1..=9 {
            let t = i as f64 / 9.;
            let u = 1. - t;
            let val = |a: f64, b: f64, c: f64, d: f64| {
                u * u * u * a + 3. * u * u * t * b + 3. * u * t * t * c + t * t * t * d
            };
            points.push(axis.point(val(p0.0, c1.0, c2.0, p1.0), val(p0.1, c1.1, c2.1, p1.1)));
        }
    };
    cubic(
        (tip, lo),
        (rail, lo),
        (rail, lo + upper * 0.32),
        (rail, lo + upper),
    );
    cubic(
        (rail, (lo + upper).max(mid - upper)),
        (rail, mid - upper * 0.32),
        (rail, mid),
        (waist, mid),
    );
    cubic(
        (waist, mid),
        (rail, mid),
        (rail, mid + lower * 0.32),
        (rail, mid + lower),
    );
    cubic(
        (rail, (mid + lower).max(hi - lower)),
        (rail, hi - lower * 0.32),
        (rail, hi),
        (tip, hi),
    );
    points
}
type Branch<'a> = (usize, &'a LayoutNode, &'a LayoutEdge);
fn bus(
    scene: &mut Scene,
    n: &LayoutNode,
    children: &[Branch<'_>],
    axis: Axis,
    compact: bool,
    bracket: bool,
) {
    let start = axis.face(rect(n), true);
    let base = axis.along(start);
    let cross = axis.cross(start);
    let mut nearest = f64::INFINITY;
    let (mut lo, mut hi) = (cross, cross);
    let mut regular = Vec::new();
    let mut opposite = Vec::new();
    for &(idx, node, _) in children {
        let r = rect(node);
        let end = axis.face(r, false);
        let d = (axis.along(end) - base) * axis.sign;
        if d <= if bracket { 4. } else { 1. } {
            opposite.push((idx, r));
            continue;
        }
        nearest = nearest.min(d);
        let c = axis.cross(end);
        let pad = if !bracket {
            0.
        } else {
            let half = (if axis.horizontal { r.height } else { r.width }) * 0.5;
            if children.len() == 1 {
                half * 0.65
            } else {
                6f64.min(half * 0.25)
            }
        };
        lo = lo.min(c - pad);
        hi = hi.max(c + pad);
        regular.push((idx, end));
    }
    let parent_rect = rect(n);
    let parent_center = P::new(
        parent_rect.x + parent_rect.width / 2.,
        parent_rect.y + parent_rect.height / 2.,
    );
    for (idx, child_rect) in opposite {
        let child_center = P::new(
            child_rect.x + child_rect.width / 2.,
            child_rect.y + child_rect.height / 2.,
        );
        scene.connections[idx].points = vec![
            boundary(parent_rect, child_center),
            boundary(child_rect, parent_center),
        ];
    }
    if regular.is_empty() {
        return;
    }
    let is_logic = matches!(n.resolved_skeleton, Skeleton::Logic | Skeleton::LogicLeft);
    if is_logic || bracket {
        nearest = nearest.min(crate::layout::band_gap(n.resolved_skeleton, compact));
    }
    let rail = base + axis.sign * nearest * if is_logic || bracket { 0.58 } else { 0.5 };
    let curve = if bracket {
        let cap = (if compact { 7f64 } else { 10f64 }).min((nearest * 0.22).max(4.));
        let waist = rail - axis.sign * cap;
        let curve = brace(axis, rail + axis.sign * cap, rail, waist, lo, hi, cross);
        let middle = curve
            .iter()
            .min_by(|a, b| {
                (axis.along(**a) - waist)
                    .abs()
                    .total_cmp(&(axis.along(**b) - waist).abs())
            })
            .copied()
            .unwrap_or(start);
        scene.line(&n.id, "bracket", curve.clone());
        scene.line(&n.id, "bus", vec![start, middle]);
        curve
    } else {
        scene.line(&n.id, "bus", vec![start, axis.point(rail, cross)]);
        if hi - lo > 0.001 {
            scene.line(
                &n.id,
                "bus",
                vec![axis.point(rail, lo), axis.point(rail, hi)],
            );
        }
        vec![]
    };
    for (i, end) in regular {
        let across = axis.cross(end);
        let a = curve
            .iter()
            .min_by(|a, b| {
                (axis.cross(**a) - across)
                    .abs()
                    .total_cmp(&(axis.cross(**b) - across).abs())
            })
            .map_or(rail, |p| axis.along(*p));
        scene.connections[i].points = vec![axis.point(a, across), end];
    }
}
fn timeline(scene: &mut Scene, n: &LayoutNode, children: &[Branch<'_>], axis: Axis, compact: bool) {
    let start = axis.face(rect(n), true);
    let base = axis.cross(start);
    let far = axis.along(start);
    let near = axis.along(axis.face(rect(n), false));
    let (mut min, mut max) = (near, far);
    let mut blocked = Vec::new();
    let mut ticks = Vec::new();
    let half = if compact { 3. } else { 5. };
    for &(i, child, _) in children {
        let r = rect(child);
        let center = P::new(r.x + r.width / 2., r.y + r.height / 2.);
        let at = axis.along(center);
        let c = axis.cross(center);
        let size = if axis.horizontal { r.height } else { r.width };
        let cov = (c - base).abs() <= size / 2.;
        if cov {
            blocked.push((
                axis.along(axis.face(r, false)),
                axis.along(axis.face(r, true)),
            ));
        }
        if near < at && at < far {
            continue;
        }
        min = min.min(at);
        max = max.max(at);
        if cov {
            continue;
        }
        let joint = axis.point(at, base);
        scene.connections[i].points = vec![joint, boundary(r, joint)];
        let (low, high) = if c < base {
            ((base - half).max(c + size / 2.), base + half)
        } else {
            (base - half, (base + half).min(c - size / 2.))
        };
        ticks.push((at, low, high));
    }
    blocked.sort_by(|a, b| a.0.total_cmp(&b.0));
    ticks.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut i = 0;
    while i < ticks.len() {
        let (at, mut low, mut high) = ticks[i];
        i += 1;
        while i < ticks.len() && ticks[i].0 == at {
            low = low.max(ticks[i].1);
            high = high.min(ticks[i].2);
            i += 1;
        }
        if high > low && !blocked.iter().any(|(l, r)| *l <= at && at <= *r) {
            scene.line(
                &n.id,
                "tick",
                vec![axis.point(at, low), axis.point(at, high)],
            );
        }
    }
    let tail = if compact { 10. } else { 16. };
    for (a, b, arrow) in [(far, max + tail, max > far), (near, min - tail, min < near)] {
        if !arrow {
            continue;
        }
        let mut cursor = a.min(b);
        let limit = a.max(b);
        for &(l, r) in &blocked {
            if r <= cursor || l >= limit {
                continue;
            }
            if l > cursor {
                scene.line(
                    &n.id,
                    "axis",
                    vec![axis.point(cursor, base), axis.point(l, base)],
                );
            }
            cursor = cursor.max(r);
        }
        if cursor < limit {
            scene.line(
                &n.id,
                "axis",
                vec![axis.point(cursor, base), axis.point(limit, base)],
            );
        }
        if b > a {
            scene.line(
                &n.id,
                "axis",
                vec![
                    axis.point(b - 7., base - 4.),
                    axis.point(b, base),
                    axis.point(b - 7., base + 4.),
                ],
            );
        }
    }
}
fn matrix(
    scene: &mut Scene,
    n: &LayoutNode,
    children: &[Branch<'_>],
    axis: Axis,
    table: bool,
    compact: bool,
    seen: &mut HashSet<String>,
) {
    let mut grid = None;
    for &(i, child, e) in children {
        let Some(cell) = frame(&e.points) else {
            continue;
        };
        let own = if table { &child.id } else { &n.id };
        if !table || seen.insert(child.id.clone()) {
            let header = table
                && child.resolved_skeleton == n.resolved_skeleton
                && child.child_count > 0
                && !child.collapsed;
            scene.cell(
                own,
                if header { "matrixHeader" } else { "matrixCell" },
                cell,
            );
        }
        grid = Some(grid.map_or(cell, |r| merge(r, cell)));
        let end = axis.face(rect(child), false);
        let start = axis.point(axis.along(axis.face(cell, false)), axis.cross(end));
        scene.connections[i].points = vec![start, end];
    }
    if table {
        return;
    }
    let Some(grid) = grid else {
        return;
    };
    let start = axis.face(rect(n), true);
    let along = axis.along(axis.face(grid, false));
    let gap = along - axis.along(start);
    if gap > 2. {
        let rail = along - (if compact { 5f64 } else { 9f64 }).min(gap * 0.45);
        let lo = if axis.horizontal { grid.y } else { grid.x };
        let hi = lo
            + if axis.horizontal {
                grid.height
            } else {
                grid.width
            };
        scene.line(
            &n.id,
            "matrixHeader",
            vec![
                axis.point(along, lo),
                axis.point(rail, lo),
                axis.point(rail, hi),
                axis.point(along, hi),
            ],
        );
        let cross = axis.cross(start);
        scene.line(
            &n.id,
            "bus",
            vec![
                start,
                axis.point(rail, cross),
                axis.point(rail, cross.clamp(lo, hi)),
            ],
        );
    }
}

/// Return one connection per visible tree edge. The older layout drawing list
/// also contains self-edges used to paint table headers; these are decorations.
pub fn compute(layout: &SheetLayout, compact: bool) -> Scene {
    compute_parts(&layout.nodes, &layout.edges, compact)
}

pub(super) fn compute_parts(
    layout_nodes: &[LayoutNode],
    layout_edges: &[LayoutEdge],
    compact: bool,
) -> Scene {
    use Skeleton::*;
    let nodes: HashMap<_, _> = layout_nodes.iter().map(|n| (n.id.as_str(), n)).collect();
    let mut scene = Scene {
        connections: vec![],
        decorations: vec![],
        bounds: LayoutRect {
            x: 0.,
            y: 0.,
            width: 0.,
            height: 0.,
        },
    };
    let mut groups: HashMap<&str, Vec<Branch<'_>>> = HashMap::new();
    let mut tables = HashSet::new();
    for (index, e) in layout_edges.iter().enumerate() {
        if e.from_id == e.to_id {
            if e.kind == "matrix" {
                if let Some(cell) = frame(&e.points) {
                    scene.cell(&e.from_id, "matrixHeader", cell);
                    tables.insert(e.from_id.clone());
                }
            } else if e.kind == "ortho" {
                scene.line(&e.from_id, "bus", e.points.clone());
            }
            continue;
        }
        let (Some(parent), Some(child)) =
            (nodes.get(e.from_id.as_str()), nodes.get(e.to_id.as_str()))
        else {
            continue;
        };
        let i = scene.connections.len();
        let sk = parent.resolved_skeleton;
        scene.connections.push(Connection {
            parent: e.from_id.clone(),
            child: e.to_id.clone(),
            kind: if e.kind == "bezier" && e.points.len() == 4 {
                "cubic"
            } else {
                "polyline"
            },
            skeleton: sk,
            is_structural: !matches!(sk, Mindmap | Clockwise | Counterclockwise | Left | Right),
            points: e.points.clone(),
            edge_index: index,
        });
        groups.entry(&e.from_id).or_default().push((i, *child, e));
    }
    for parent in layout_nodes {
        let Some(kids) = groups.get(parent.id.as_str()) else {
            continue;
        };
        let mode = parent.resolved_skeleton;
        let ax = |horizontal, sign| Axis { horizontal, sign };
        let p = P::new;
        match mode {
            Logic | LogicLeft | Organization | OrganizationUp | Bracket | BracketLeft => {
                bus(
                    &mut scene,
                    parent,
                    kids,
                    ax(
                        !matches!(mode, Organization | OrganizationUp),
                        if matches!(mode, LogicLeft | BracketLeft | OrganizationUp) {
                            -1.
                        } else {
                            1.
                        },
                    ),
                    compact,
                    matches!(mode, Bracket | BracketLeft),
                );
            }
            Tree | TreeLeft => {
                let mirrored = mode == TreeLeft;
                let indent = (parent.width * 0.35).min(if compact { 10. } else { 15. });
                let x = if mirrored {
                    parent.x + parent.width - indent
                } else {
                    parent.x + indent
                };
                let start = p(x, parent.y + parent.height);
                let mut last_y = start.y;
                for &(i, child, _) in kids {
                    let end = p(
                        if mirrored {
                            child.x + child.width
                        } else {
                            child.x
                        },
                        child.y + child.height / 2.,
                    );
                    let forward = if mirrored {
                        end.x < x - 1.
                    } else {
                        end.x > x + 1.
                    };
                    if end.y > start.y && forward {
                        last_y = last_y.max(end.y);
                        scene.connections[i].points = vec![p(x, end.y), end];
                    } else {
                        let target_center =
                            p(child.x + child.width / 2., child.y + child.height / 2.);
                        let parent_center =
                            p(parent.x + parent.width / 2., parent.y + parent.height / 2.);
                        scene.connections[i].points = vec![
                            boundary(rect(parent), target_center),
                            boundary(rect(child), parent_center),
                        ];
                    }
                }
                if last_y > start.y {
                    scene.line(&parent.id, "bus", vec![start, p(x, last_y)]);
                }
            }
            FishboneLeft | FishboneRight => {
                let axis = ax(true, if mode == FishboneLeft { 1. } else { -1. });
                let start = axis.face(rect(parent), true);
                let mut tail = start.x;
                for &(i, child, e) in kids {
                    if let Some(mid) = e.points.get(1) {
                        let x = start.x + axis.sign * ((mid.x - start.x) * axis.sign).max(0.);
                        let join = p(x, start.y);
                        scene.connections[i].points = vec![join, boundary(rect(child), join)];
                        tail = start.x
                            + axis.sign
                                * ((x - start.x) * axis.sign).max((tail - start.x) * axis.sign);
                    }
                }
                let end = tail + axis.sign * if compact { 14. } else { 23. };
                let fin = if compact { 5. } else { 8. };
                scene.line(&parent.id, "spine", vec![start, p(end, start.y)]);
                scene.line(
                    &parent.id,
                    "spine",
                    vec![
                        p(end + axis.sign * fin, start.y - fin),
                        p(end, start.y),
                        p(end + axis.sign * fin, start.y + fin),
                    ],
                );
            }
            TimelineHorizontal
            | TimelineHorizontalUp
            | TimelineHorizontalDown
            | TimelineVertical => timeline(
                &mut scene,
                parent,
                kids,
                ax(
                    mode != TimelineVertical,
                    if mode != TimelineVertical && parent.side < 0 {
                        -1.
                    } else {
                        1.
                    },
                ),
                compact,
            ),
            Matrix | MatrixColumn | TreeTable | TreeTableVertical => matrix(
                &mut scene,
                parent,
                kids,
                ax(matches!(mode, MatrixColumn | TreeTable), 1.),
                matches!(mode, TreeTable | TreeTableVertical),
                compact,
                &mut tables,
            ),
            _ => {}
        }
    }
    let mut bounds = layout_nodes.iter().map(rect).reduce(merge);
    for item in &scene.decorations {
        for b in item.rect.into_iter().chain(frame(&item.points)) {
            bounds = Some(bounds.map_or(b, |a| merge(a, b)));
        }
    }
    for path in &scene.connections {
        if let Some(b) = frame(&path.points) {
            bounds = Some(bounds.map_or(b, |a| merge(a, b)));
        }
    }
    if let Some(b) = bounds {
        scene.bounds = b;
    }
    scene
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn outline_bus_uses_native_inset_on_either_side_in_compact_and_normal_modes() {
        for skeleton in [Skeleton::Tree, Skeleton::TreeLeft] {
            for compact in [false, true] {
                let mut sheet = crate::Sheet::blank_mind_map("Outline", "Parent");
                sheet.skeleton = skeleton;
                sheet.options.compact = compact;
                let layout = crate::compute_sheet_layout(&sheet, false);
                let root = &layout.nodes[0];
                let inset = (root.width * 0.35).min(if compact { 10. } else { 15. });
                let trunk = if skeleton == Skeleton::Tree {
                    root.x + inset
                } else {
                    root.x + root.width - inset
                };
                let scene = compute(&layout, compact);
                let bus = scene
                    .decorations
                    .iter()
                    .find(|d| d.owner == root.id && d.kind == "bus")
                    .unwrap();
                assert!(bus.points.iter().all(|p| (p.x - trunk).abs() < 1e-9));
                assert!(scene
                    .connections
                    .iter()
                    .filter(|e| e.parent == root.id)
                    .all(|e| (e.points[0].x - trunk).abs() < 1e-9));
            }
        }
    }

    #[test]
    fn every_visible_child_has_exactly_one_routed_connection() {
        for skel in Skeleton::ALL {
            let mut sheet = crate::Sheet::blank_mind_map("Gallery", "Root");
            sheet.skeleton = skel;
            let layout = crate::compute_sheet_layout(&sheet, false);
            let g = compute(&layout, false);
            let pairs: HashSet<_> = g
                .connections
                .iter()
                .map(|e| (&e.parent, &e.child))
                .collect();
            assert_eq!(pairs.len(), sheet.root.children.len());
            assert_eq!(pairs.len(), g.connections.len());
            assert!(g
                .connections
                .iter()
                .all(|e| e.parent != e.child && e.points.len() >= 2));
            assert!(g.bounds.width > 0. && g.bounds.height > 0.);
            if matches!(skel, Skeleton::FishboneRight | Skeleton::FishboneLeft) {
                assert!(g.decorations.iter().any(|d| d.kind == "spine"));
            }
            if matches!(skel, Skeleton::TreeTable | Skeleton::TreeTableVertical) {
                assert!(g
                    .decorations
                    .iter()
                    .any(|d| d.owner == sheet.root.id && d.kind == "matrixHeader"));
            }
        }
    }

    #[test]
    fn matrix_connector_self_loop_emits_bus_line_not_zero_area_matrix_header() {
        for skel in [Skeleton::Matrix, Skeleton::MatrixColumn] {
            let mut sheet = crate::Sheet::blank_mind_map("Matrix", "Root");
            sheet.skeleton = skel;
            let layout = crate::compute_sheet_layout(&sheet, false);
            let scene = compute(&layout, false);
            assert!(
                scene
                    .decorations
                    .iter()
                    .filter(|d| d.kind == "matrixHeader")
                    .all(|d| d.rect.is_none_or(|r| r.width > 0.0 && r.height > 0.0)),
                "degenerate matrixHeader rect in {skel:?}"
            );
            assert!(
                scene
                    .decorations
                    .iter()
                    .any(|d| d.owner == sheet.root.id && d.kind == "bus" && d.points.len() >= 2),
                "missing bus decoration for {skel:?}"
            );
            let svg = crate::export_sheet_svg(&sheet, &crate::SvgExportOptions::default());
            assert!(!svg.contains("width=\"0\""));
            assert!(!svg.contains("height=\"0\""));
        }
    }
}
