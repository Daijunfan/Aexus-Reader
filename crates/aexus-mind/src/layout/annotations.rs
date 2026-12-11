//! Boundary, summary, and relationship geometry over the visible subtree index.

use super::geometry::{curve_point, finite, Rect};
use super::callout_placement::{place_callouts, task_pills, MAX_PATH_OBSTACLE_NODES};
use super::callout_text::topic_size;
use super::callouts;
use super::measure::{relationship_label_size, text_width};
use super::paint::rgb;
use super::relationship_routing;
use super::topology::Node;
use super::{LayoutBoundary, LayoutCallout, LayoutRelationship, LayoutSummary, SheetLayout};
use crate::model::{Point2D, Sheet};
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

fn relationship_obstacles<'a>(
    scene: crate::structure_geometry::Scene,
    frames: &'a [Rect],
    by_id: &HashMap<&str, usize>,
    boundaries: &[LayoutBoundary],
    summaries: &[LayoutSummary],
    pills: &[Option<Rect>],
    callouts: &[LayoutCallout],
) -> relationship_routing::Obstacles<'a> {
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
    let mut braces = Vec::with_capacity(summaries.len());
    let mut labels = Vec::with_capacity(summaries.len());
    for s in summaries {
        // Brace origins correspond to group.minX - 39 or group.maxX + 15.
        let left = s.brace_x - if s.label_x < s.brace_x { 23. } else { 1. };
        braces.push(Rect {
            left,
            right: left + 24.,
            top: s.brace_y1,
            bottom: s.brace_y2,
        });
        labels.push(
            Rect::centered(text_width(&s.title, 13.) + 18., 24.)
                .offset(Point2D::new(s.label_x, s.label_y)),
        );
    }
    relationship_routing::Obstacles {
        frames,
        matrix,
        branches,
        braces,
        labels,
        pills: pills.iter().flatten().copied().collect(),
        boundaries: boundaries
            .iter()
            .map(|b| Rect {
                left: b.x,
                top: b.y,
                right: b.x + b.width,
                bottom: b.y + b.height,
            })
            .collect(),
        callouts: callouts.iter().map(|callout| callout.body.into()).collect(),
    }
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
            let tag = Rect {
                left: r.left + 12.0,
                right: r.left + 26.0 + text_width(&b.title, 12.0),
                top: r.top - 25.0,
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
        let Some(r) = group(&s.topics) else { continue };
        let left = r.mid_x() < work[0].center.x;
        let sign = if left { -1.0 } else { 1.0 };
        let x = if left { r.left - 16.0 } else { r.right + 16.0 };
        let w = text_width(&s.title, 13.0) + 18.0;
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
            brace_shape: s.brace_shape.clone().unwrap_or_else(|| "curly".into()),
            line_color: s
                .line_color
                .clone()
                .unwrap_or_else(|| summary_color.clone()),
        });
    }
    // A folded endpoint hides its relationship. Do not construct a complete
    // branch scene for links that cannot be drawn in this layout.
    let mut visible_links = sheet.relationships.iter().filter_map(|r| {
        Some((r, *by_id.get(r.source.as_str())?, *by_id.get(r.target.as_str())?))
    }).peekable();
    let has_links = visible_links.peek().is_some();
    let scene = (has_links || (has_callouts && work.len() <= MAX_PATH_OBSTACLE_NODES))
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
    let obstacles = scene.filter(|_| has_links).map(|scene| {
        relationship_obstacles(scene, &frames, &by_id, &boundaries, &summaries, &pills, &layout.callouts)
    });
    let mut relationships = Vec::new();
    for (r, a, b) in visible_links {
        let Some(obstacles) = &obstacles else {
            continue;
        };
        let label = relationship_label_size(&r.title);
        let mut curve = relationship_routing::route(a, b, label, obstacles);
        if let Some(c) = finite(r.control1) {
            curve[1] = c;
        }
        if let Some(c) = finite(r.control2) {
            curve[2] = c;
        }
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

