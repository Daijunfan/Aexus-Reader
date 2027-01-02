//! Parent-child connectors and table outlines share the same resolved geometry.

use super::geometry::{curve_point, Rect};
use super::topology::Node;
use super::{LayoutEdge, LayoutNode};
use crate::model::{Point2D, Sheet, Skeleton};

fn frame_points(cell: Rect) -> Vec<Point2D> {
    let point = Point2D::new;
    vec![
        point(cell.left, cell.top),
        point(cell.right, cell.top),
        point(cell.right, cell.bottom),
        point(cell.left, cell.bottom),
        point(cell.left, cell.top),
    ]
}

fn horizontal(
    mode: Skeleton,
    child: &Node<'_>,
    a: Rect,
    b: Rect,
    compact: bool,
    free_position: bool,
) -> (&'static str, Vec<Point2D>) {
    use Skeleton::*;
    let right = if free_position && child.topic.position.is_some() {
        b.mid_x() >= a.mid_x()
    } else {
        child.side >= 0
    };
    let dir = if right { 1. } else { -1. };
    let p = Point2D::new(if right { a.right } else { a.left }, a.mid_y());
    let q = Point2D::new(if right { b.left } else { b.right }, b.mid_y());
    let env = child.envelope.offset(child.center);
    let near = if right { env.left } else { env.right };
    let mut gap = (near - p.x) * dir;
    let kind = match mode {
        Bracket | BracketLeft => "brace",
        Logic | LogicLeft => "ortho",
        _ => "bezier",
    };
    // Aligned siblings share the clearance of the widest overhang in their band.
    if matches!(mode, Logic | LogicLeft | Bracket | BracketLeft) {
        gap = gap.min(super::band_gap(mode, compact));
    }
    let bend = gap > 0. && (q.x - p.x) * dir > gap + 1.;
    let end = if bend { p.x + dir * gap } else { q.x };
    let m = (p.x + end) * 0.5;
    let c1 = Point2D::new(m, p.y);
    let c2 = Point2D::new(m, q.y);
    if !bend || kind == "ortho" || p.y == q.y {
        return (kind, vec![p, c1, c2, q]);
    }
    // A single cubic ending at q would still turn inside the subtree. Sample
    // the turn at the canvas taper resolution, then enter on a flat tangent.
    let curve = [p, c1, c2, Point2D::new(end, q.y)];
    const STEPS: usize = 24;
    let mut points = Vec::with_capacity(STEPS + 2);
    points.extend((0..=STEPS).map(|i| curve_point(&curve, i as f64 / STEPS as f64)));
    points.push(q);
    (kind, points)
}

pub(super) fn edge(parent: &Node<'_>, child: &Node<'_>, paint: &LayoutNode, sheet: &Sheet) -> LayoutEdge {
    use Skeleton::*;
    let a = parent.frame.offset(parent.center);
    let b = child.frame.offset(child.center);
    let mode = parent.mode;
    let point = Point2D::new;
    let (kind, points) = match mode {
        Matrix | MatrixColumn | TreeTable | TreeTableVertical => {
            let c = child.cell.unwrap_or(child.frame).offset(child.center);
            ("matrix", frame_points(c))
        }
        Tree | TreeLeft => {
            let indent = (a.width() * 0.35).min(if sheet.options.compact { 10. } else { 15. });
            let x = if mode == Tree {
                a.left + indent
            } else {
                a.right - indent
            };
            (
                "tree",
                vec![
                    point(x, a.bottom),
                    point(x, b.mid_y()),
                    point(if mode == Tree { b.left } else { b.right }, b.mid_y()),
                ],
            )
        }
        Organization | OrganizationUp => {
            let up = mode == OrganizationUp;
            let p = point(a.mid_x(), if up { a.top } else { a.bottom });
            let q = point(b.mid_x(), if up { b.bottom } else { b.top });
            let m = (p.y + q.y) * 0.5;
            ("ortho", vec![p, point(p.x, m), point(q.x, m), q])
        }
        TimelineHorizontal | TimelineHorizontalDown | TimelineHorizontalUp => {
            let left_dir = parent.side < 0;
            (
                "timeline",
                vec![
                    point(if left_dir { a.left } else { a.right }, a.mid_y()),
                    point(b.mid_x(), a.mid_y()),
                    point(
                        b.mid_x(),
                        if b.mid_y() > a.mid_y() {
                            b.top
                        } else {
                            b.bottom
                        },
                    ),
                ],
            )
        }
        TimelineVertical => (
            "timeline",
            vec![
                point(a.mid_x(), a.bottom),
                point(a.mid_x(), b.mid_y()),
                point(
                    if b.mid_x() > a.mid_x() {
                        b.left
                    } else {
                        b.right
                    },
                    b.mid_y(),
                ),
            ],
        ),
        FishboneLeft | FishboneRight => {
            let dir = if mode == FishboneLeft { 1.0 } else { -1.0 };
            let rib = b.mid_x() - dir * (b.mid_y() - a.mid_y()).abs() * 0.65;
            let y = if b.mid_y() > a.mid_y() {
                b.top
            } else {
                b.bottom
            };
            (
                "fishbone",
                vec![
                    point(if dir > 0.0 { a.right } else { a.left }, a.mid_y()),
                    point(rib, a.mid_y()),
                    point(b.mid_x() - dir * (b.mid_y() - y).abs() * 0.65, y),
                ],
            )
        }
        _ => horizontal(mode, child, a, b, sheet.options.compact, sheet.options.free_position),
    };
    let style = &child.topic.style;
    LayoutEdge {
        from_id: parent.topic.id.clone(),
        to_id: child.topic.id.clone(),
        kind: kind.into(),
        points,
        color: paint.branch_color.clone(),
        width: style.line_width.clamp(0.0, 20.0),
        dash: style.branch_dash.clone().unwrap_or_else(|| "solid".into()),
        tapered: mode.supports_tapered_branches()
            && (style.tapered || sheet.tapered_default && parent.depth == 0),
    }
}

pub(super) fn table_frame(
    node: &Node<'_>,
    parent: Option<&Node<'_>>,
    paint: &LayoutNode,
) -> Option<LayoutEdge> {
    if !matches!(node.mode, Skeleton::TreeTable | Skeleton::TreeTableVertical)
        || parent.is_some_and(|parent| parent.mode == node.mode)
    {
        return None;
    }
    let cell = node.cell?.offset(node.center);
    Some(LayoutEdge {
        from_id: node.topic.id.clone(),
        to_id: node.topic.id.clone(),
        kind: "matrix".into(),
        points: frame_points(cell),
        color: paint.branch_color.clone(),
        width: 1.0,
        dash: "solid".into(),
        tapered: false,
    })
}

pub(super) fn matrix_connector(
    node: &Node<'_>,
    work: &[Node<'_>],
    paint: &LayoutNode,
) -> Option<LayoutEdge> {
    if !matches!(node.mode, Skeleton::Matrix | Skeleton::MatrixColumn) || node.children.is_empty() {
        return None;
    }
    let grid = node
        .children
        .iter()
        .map(|&idx| {
            let child = &work[idx];
            child.cell.unwrap_or(child.frame).offset(child.center)
        })
        .reduce(Rect::union)?;
    let frame = node.frame.offset(node.center);
    let points = if node.mode == Skeleton::MatrixColumn {
        vec![
            Point2D::new(frame.right, frame.mid_y()),
            Point2D::new(grid.left, frame.mid_y()),
        ]
    } else {
        vec![
            Point2D::new(frame.mid_x(), frame.bottom),
            Point2D::new(frame.mid_x(), grid.top),
        ]
    };
    Some(LayoutEdge {
        from_id: node.topic.id.clone(),
        to_id: node.topic.id.clone(),
        kind: "ortho".into(),
        points,
        color: paint.branch_color.clone(),
        width: node.topic.style.line_width.clamp(1.0, 20.0),
        dash: node
            .topic
            .style
            .branch_dash
            .clone()
            .unwrap_or_else(|| "solid".into()),
        tapered: false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{compute_sheet_layout, structure_geometry, Topic};

    fn branch(mode: Skeleton) -> Topic {
        let mut first = Topic::new("Data");
        if matches!(mode, Skeleton::Organization | Skeleton::OrganizationUp) {
            for title in ["Review", "Notes", "Books", "Library", "Office", "North", "Region"] {
                first = Topic::with_children(title, vec![first]);
            }
            first.skeleton = Some(Skeleton::Tree);
        }
        let mut head = Topic::with_children("Team", vec![first, Topic::new("Models"), Topic::new("Metrics")]);
        head.skeleton = Some(mode);
        head
    }

    fn assert_clear(sheet: &Sheet) {
        let layout = compute_sheet_layout(sheet, false);
        let scene = structure_geometry::compute(&layout, sheet.options.compact);
        let mut obstacles: Vec<_> = layout.nodes.iter().filter(|n| n.depth >= 2)
            .map(|n| Rect { left: n.x, top: n.y, right: n.x + n.width, bottom: n.y + n.height })
            .collect();
        obstacles.extend(scene.decorations.iter().filter(|d| d.kind == "matrixCell")
            .filter_map(|d| d.rect.map(Rect::from)));

        let check = |path: &[Point2D]| {
            for pair in path.windows(2) {
                let (a, b) = (pair[0], pair[1]);
                for r in &obstacles {
                    assert!(a.x.max(b.x) < r.left || a.x.min(b.x) > r.right
                        || a.y.max(b.y) < r.top || a.y.min(b.y) > r.bottom,
                        "{:?} -> {}: {a:?}..{b:?} crosses {r:?}", sheet.skeleton, sheet.title);
                }
            }
        };
        for edge in layout.edges.iter().filter(|e| e.from_id == sheet.root.id) {
            match edge.points.as_slice() {
                [a, b, c, d] if edge.kind != "ortho" => {
                    let curve: [_; 97] = std::array::from_fn(|i|
                        curve_point(&[*a, *b, *c, *d], i as f64 / 96.));
                    check(&curve);
                }
                points => check(points),
            }
        }
        for d in scene.decorations.iter().filter(|d| d.owner == sheet.root.id) {
            check(&d.points);
        }
        for e in scene.connections.iter().filter(|e| e.parent == sheet.root.id && e.is_structural) {
            check(&e.points);
        }
    }

    #[test]
    fn horizontal_branches_clear_nested_labels_and_cells() {
        use Skeleton::*;
        for mode in [Mindmap, Clockwise, Counterclockwise, Right, Left, Logic, LogicLeft, Bracket, BracketLeft] {
            for nested in [Organization, OrganizationUp, Matrix, TreeTableVertical] {
                let children = (0..4).map(|_| branch(nested)).collect();
                let mut sheet = Sheet::new(nested.as_key(), Topic::with_children("Central Topic", children));
                sheet.skeleton = mode;
                for compact in [false, true] {
                    sheet.options.compact = compact;
                    assert_clear(&sheet);
                }
            }
        }
    }

    #[test]
    fn mixed_radial_branches_turn_before_entering_their_subtrees() {
        use Skeleton::*;
        let children = [Organization, FishboneRight, TimelineHorizontal, Matrix]
            .into_iter().map(branch).collect();
        let mut sheet = Sheet::new("Mixed", Topic::with_children("Central Topic", children));
        sheet.options.auto_balance = false;
        assert_clear(&sheet);
    }
}
