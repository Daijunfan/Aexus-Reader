//! Boundary, summary, and relationship geometry over the visible subtree index.

use super::geometry::{curve_point, finite, Rect};
use super::callout_placement::{place_callouts, task_pills, MAX_PATH_OBSTACLE_NODES};
use super::callout_text::topic_size;
use super::callouts;
use super::measure::{relationship_label_size, text_width};
use super::paint::rgb;
use super::relationship_routing;
use super::solver::{is_horizontal_skeleton, summary_group_is_left};
use super::topology::Node;
use super::{
    LayoutBoundary, LayoutCallout, LayoutRelationship, LayoutSummary, SheetLayout,
    SummaryOrientation,
};
use crate::model::{Point2D, RelationshipControlSpace, Sheet, Skeleton};
use crate::themes::{self, ResolvedCanvas};
use std::collections::HashMap;

fn path_bounds(points: &[Point2D]) -> Option<Rect> {
    let mut r = points
        .iter()
        .map(|p| Rect {
            left: p.x,
            top: p.y,
            right: p.x,
            bottom: p.y,
        })
        .reduce(Rect::union)?;
    r.right = r.right.max(r.left + 1.);
    r.bottom = r.bottom.max(r.top + 1.);
    Some(r)
}

fn anchor_on_face(frame: Rect, toward: Point2D) -> Point2D {
    let dx = toward.x - frame.mid_x();
    let dy = toward.y - frame.mid_y();
    if dy.abs() > dx.abs() {
        Point2D::new(frame.mid_x(), if dy >= 0.0 { frame.bottom } else { frame.top })
    } else {
        Point2D::new(if dx >= 0.0 { frame.right } else { frame.left }, frame.mid_y())
    }
}

fn manual_relative_relationship_curve(
    a: Rect,
    b: Rect,
    rel_c1: Option<Point2D>,
    rel_c2: Option<Point2D>,
) -> [Point2D; 4] {
    let center_a = Point2D::new(a.mid_x(), a.mid_y());
    let center_b = Point2D::new(b.mid_x(), b.mid_y());
    let p0 = match rel_c1 {
        Some(delta) if delta.x.abs() + delta.y.abs() > 1.0 => {
            anchor_on_face(a, Point2D::new(center_a.x + delta.x, center_a.y + delta.y))
        }
        _ => anchor_on_face(a, center_b),
    };
    let p3 = match rel_c2 {
        Some(delta) if delta.x.abs() + delta.y.abs() > 1.0 => {
            anchor_on_face(b, Point2D::new(center_b.x + delta.x, center_b.y + delta.y))
        }
        _ => anchor_on_face(b, center_a),
    };
    let dx = p3.x - p0.x;
    let dy = p3.y - p0.y;
    let c1 = rel_c1
        .map(|d| Point2D::new(center_a.x + d.x, center_a.y + d.y))
        .unwrap_or_else(|| Point2D::new(p0.x + dx * 0.33, p0.y + dy * 0.33));
    let c2 = rel_c2
        .map(|d| Point2D::new(center_b.x + d.x, center_b.y + d.y))
        .unwrap_or_else(|| Point2D::new(p3.x - dx * 0.33, p3.y - dy * 0.33));
    [p0, c1, c2, p3]
}

fn relationship_obstacles<'a>(
    scene: Option<crate::structure_geometry::Scene>,
    frames: &'a [Rect],
    by_id: &HashMap<&str, usize>,
    boundaries: &[LayoutBoundary],
    summaries: &[LayoutSummary],
    pills: &[Option<Rect>],
    callouts: &[LayoutCallout],
) -> relationship_routing::Obstacles<'a> {
    let (matrix, branches) = match scene {
        Some(scene) => {
            let matrix = scene
                .decorations
                .into_iter()
                .filter(|d| matches!(d.kind, "matrixCell" | "matrixHeader"))
                .filter_map(|d| {
                    d.rect
                        .map(|r| Rect {
                            left: r.x,
                            top: r.y,
                            right: r.x + r.width,
                            bottom: r.y + r.height,
                        })
                        .or_else(|| path_bounds(&d.points))
                })
                .collect();
            let branches = scene
                .connections
                .into_iter()
                .filter_map(|e| {
                    Some(relationship_routing::Branch {
                        from: *by_id.get(e.parent.as_str())?,
                        to: *by_id.get(e.child.as_str())?,
                        bounds: path_bounds(&e.points)?,
                        points: e.points,
                    })
                })
                .collect();
            (matrix, branches)
        }
        None => (Vec::new(), Vec::new()),
    };
    let mut braces = Vec::with_capacity(summaries.len());
    let mut labels = Vec::with_capacity(summaries.len());
    for s in summaries {
        if s.is_horizontal() {
            let top = s.brace_x - if s.label_y < s.brace_x { 23. } else { 1. };
            braces.push(Rect {
                left: s.brace_y1,
                right: s.brace_y2,
                top,
                bottom: top + 24.,
            });
        } else {
            // Brace origins correspond to group.minX - 39 or group.maxX + 15.
            let left = s.brace_x - if s.label_x < s.brace_x { 23. } else { 1. };
            braces.push(Rect {
                left,
                right: left + 24.,
                top: s.brace_y1,
                bottom: s.brace_y2,
            });
        }
        labels.push(
            Rect::centered(text_width(&s.title, 13.) + 18., 24.)
                .offset(Point2D::new(s.label_x, s.label_y)),
        );
    }
    relationship_routing::Obstacles::from_inputs(relationship_routing::ObstacleInputs {
        frames,
        boundaries: boundaries
            .iter()
            .map(|b| Rect {
                left: b.x,
                top: b.y,
                right: b.x + b.width,
                bottom: b.y + b.height,
            })
            .collect(),
        braces,
        labels,
        callouts: callouts.iter().map(|callout| callout.body.into()).collect(),
        pills: pills.iter().flatten().copied().collect(),
        matrix,
        branches,
    })
}

pub(super) fn add_annotations(
    layout: &mut SheetLayout,
    sheet: &Sheet,
    work: &[Node<'_>],
    canvas: &ResolvedCanvas,
    mut bounds: Rect,
    has_callouts: bool,
) -> Rect {
    let frames: Vec<_> = work.iter().map(|n| n.frame.offset(n.center)).collect();
    let pills = task_pills(work, &frames);
    let by_id: HashMap<_, _> = work.iter().enumerate().map(|(i, n)| (n.topic.id.as_str(), i)).collect();
    // Groups follow visible descendants, including manual positions and floating trees.
    let mut subtrees = Vec::new();
    if !sheet.summaries.is_empty() || sheet.boundaries.iter().any(|b| b.fixed_rect().is_none()) {
        subtrees.clone_from(&frames);
        for (frame, pill) in subtrees.iter_mut().zip(&pills) {
            if pill.is_some() {
                frame.bottom += 20.;
            }
        }
        for i in (0..work.len()).rev() {
            if let Some(p) = work[i].parent {
                subtrees[p] = subtrees[p].union(subtrees[i]);
            }
        }
    }
    let group = |ids: &[String]| {
        ids.iter()
            .filter_map(|id| by_id.get(id.as_str()).map(|&j| subtrees[j]))
            .reduce(Rect::union)
    };
    let [boundary_color, relationship_color, summary_color] =
        themes::annotation_colors(&sheet.theme, canvas.adapted);
    let mut boundaries = Vec::new();
    for b in &sheet.boundaries {
        let r = match b.fixed_rect() {
            Some([x, y, width, height]) => Rect {
                left: x,
                top: y,
                right: x + width,
                bottom: y + height,
            },
            None => match group(&b.topics) {
                Some(area) => area.pad(14.0),
                None => continue,
            },
        };
        bounds = bounds.union(r);
        if !b.title.trim().is_empty() {
            let lines: Vec<&str> = b.title.trim().split('\n').map(|l| l.trim_end_matches('\r')).collect();
            let max_w = lines
                .iter()
                .map(|line| text_width(line, 12.0))
                .fold(0.0_f64, f64::max);
            let tag_h = (lines.len() as f64 * 14.0 + 5.0).max(19.0);
            let tag = Rect {
                left: r.left + 12.0,
                right: r.left + 26.0 + max_w,
                top: r.top - tag_h - 6.0,
                bottom: r.top - 6.0,
            };
            bounds = bounds.union(tag);
        }
        let border = b.border_color.as_deref().unwrap_or(&boundary_color);
        boundaries.push(LayoutBoundary {
            id: b.id.clone(),
            title: b.title.clone(),
            x: r.left,
            y: r.top,
            width: r.width(),
            height: r.height(),
            shape: b.shape.clone().unwrap_or_else(|| "rounded".into()),
            line_style: b.line_style.clone().unwrap_or_else(|| "dashed".into()),
            fill_color: {
                let fill = b.fill_color.as_deref().unwrap_or(border);
                match rgb(fill) {
                    Some([red, green, blue]) => {
                        let alpha = if canvas.dark { 0.14 } else { 0.08 };
                        format!("rgba({red},{green},{blue},{alpha})")
                    }
                    None => fill.to_owned(),
                }
            },
            border_color: border.to_owned(),
            border_width: b.border_width.unwrap_or(1.5),
        });
    }
    let mut summaries = Vec::new();
    for s in &sheet.summaries {
        let member_indices: Vec<usize> = s
            .topics
            .iter()
            .filter_map(|id| by_id.get(id.as_str()).copied())
            .collect();
        let Some(r) = group(&s.topics) else { continue };
        let parent_mode = member_indices
            .first()
            .and_then(|&idx| work[idx].parent)
            .map(|p| work[p].mode)
            .unwrap_or(sheet.skeleton);
        let horizontal = is_horizontal_skeleton(parent_mode);
        let w = text_width(&s.title, 13.0) + 18.0;
        let base_shape = s.brace_shape.clone().unwrap_or_else(|| "curly".into());
        if horizontal {
            let above = matches!(parent_mode, Skeleton::OrganizationUp | Skeleton::TimelineHorizontalUp);
            let sign = if above { -1.0 } else { 1.0 };
            let y = if above { r.top - 16.0 } else { r.bottom + 16.0 };
            let label_y = y + sign * (22.0 + 14.0);
            bounds = bounds
                .union(Rect {
                    left: r.left,
                    right: r.right,
                    top: y.min(y + sign * 24.0),
                    bottom: y.max(y + sign * 24.0),
                })
                .union(Rect::centered(w, 24.0).offset(Point2D::new(r.mid_x(), label_y)));
            summaries.push(LayoutSummary {
                id: s.id.clone(),
                title: s.title.clone(),
                brace_x: y,
                brace_y1: r.left,
                brace_y2: r.right,
                label_x: r.mid_x(),
                label_y,
                brace_shape: format!("{base_shape}:h"),
                orientation: SummaryOrientation::Horizontal,
                line_color: s
                    .line_color
                    .clone()
                    .unwrap_or_else(|| summary_color.clone()),
            });
        } else {
            let left = summary_group_is_left(
                work,
                &member_indices,
                r.mid_x(),
                work[0].center.x,
                sheet.options.free_position,
            );
            let sign = if left { -1.0 } else { 1.0 };
            let x = if left { r.left - 16.0 } else { r.right + 16.0 };
            let label = x + sign * (22.0 + w / 2.0);
            bounds = bounds.union(Rect::centered(w, 24.0).offset(Point2D::new(label, r.mid_y())));
            summaries.push(LayoutSummary {
                id: s.id.clone(),
                title: s.title.clone(),
                brace_x: x,
                brace_y1: r.top,
                brace_y2: r.bottom,
                label_x: label,
                label_y: r.mid_y(),
                brace_shape: base_shape,
                orientation: SummaryOrientation::Vertical,
                line_color: s
                    .line_color
                    .clone()
                    .unwrap_or_else(|| summary_color.clone()),
            });
        }
    }
    // A folded endpoint hides its relationship. Do not construct a complete
    // branch scene for links that cannot be drawn in this layout.
    let mut visible_links = sheet.relationships.iter().filter_map(|r| {
        Some((r, *by_id.get(r.source.as_str())?, *by_id.get(r.target.as_str())?))
    }).peekable();
    let has_links = visible_links.peek().is_some();
    let scene = ((has_links || has_callouts) && work.len() <= MAX_PATH_OBSTACLE_NODES)
        .then(|| crate::structure_geometry::compute_parts(&layout.nodes, &layout.edges, sheet.options.compact));
    if has_callouts {
        let sizes: Vec<_> = work.iter().enumerate()
            .filter_map(|(index, node)| topic_size(node.topic).map(|size| (index, size)))
            .collect();
        let placed = place_callouts(work, &frames, &pills, &boundaries, &summaries, scene.as_ref(), &sizes);
        layout.callouts = callouts::build(work, &frames, placed);
        for callout in &layout.callouts {
            bounds = bounds.union(callout.bounds.into());
        }
    }
    let mut obstacles = has_links.then(|| {
        relationship_obstacles(scene, &frames, &by_id, &boundaries, &summaries, &pills, &layout.callouts)
    });
    let mut relationships = Vec::new();
    for (r, a, b) in visible_links {
        let Some(obstacles) = obstacles.as_mut() else {
            continue;
        };
        let label = relationship_label_size(&r.title);
        let ctrl_c1 = finite(r.control1);
        let ctrl_c2 = finite(r.control2);
        let curve = if (ctrl_c1.is_some() || ctrl_c2.is_some())
            && r.control_space == Some(RelationshipControlSpace::Relative)
        {
            manual_relative_relationship_curve(frames[a], frames[b], ctrl_c1, ctrl_c2)
        } else {
            let mut routed = relationship_routing::route(a, b, label, obstacles);
            if let Some(c) = ctrl_c1 {
                routed[1] = c;
            }
            if let Some(c) = ctrl_c2 {
                routed[2] = c;
            }
            routed
        };
        for p in curve {
            bounds = bounds.union(Rect::centered(1.0, 1.0).offset(p));
        }
        if let Some((w, h)) = label {
            bounds =
                bounds.union(Rect::centered(w + 18., h + 10.).offset(curve_point(&curve, 0.5)));
        }
        let [p0, c1, c2, p3] = curve;
        relationships.push(LayoutRelationship {
            id: r.id.clone(),
            source_id: r.source.clone(),
            target_id: r.target.clone(),
            title: r.title.clone(),
            p0,
            c1,
            c2,
            p3,
            line_style: r.line_style.clone().unwrap_or_else(|| "dashed".into()),
            line_color: r
                .line_color
                .clone()
                .unwrap_or_else(|| relationship_color.clone()),
            line_width: r.line_width.unwrap_or(1.6),
            start_arrow: r.start_arrow.clone().unwrap_or_else(|| "none".into()),
            end_arrow: r.end_arrow.clone().unwrap_or_else(|| "arrow".into()),
        });
    }
    layout.boundaries = boundaries;
    layout.summaries = summaries;
    layout.relationships = relationships;
    bounds
}

