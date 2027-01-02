//! Native callout obstacle reservations and stable owner-relative placement.
//! Frames, task pills, measured body sizes, and the structural scene are shared inputs.

use super::annotation_grid::AnnotationGrid;
use super::geometry::{finite, Rect};
use super::measure::text_width;
use super::topology::Node;
use super::{LayoutBoundary, LayoutSummary};
use crate::model::{Point2D, Skeleton};
use crate::structure_geometry::Scene;

const CLEARANCE: f64 = 4.0;
pub(super) const MAX_PATH_OBSTACLE_NODES: usize = 2_000;
const MAX_MANUAL_OFFSET: f64 = 4_000.0;
const COLLAPSE_BADGE_CLEARANCE: f64 = 10.0;
const SUMMARY_BRACE_WIDTH: f64 = 24.0;
const DETAILS_FONT_SIZE: f64 = 10.0;
const DETAILS_ROW_HEIGHT: f64 = 17.0;
const TOP_GAP: f64 = 10.0;
const BOTTOM_GAP: f64 = 12.0;
const DETAILS_GAP: f64 = 24.0;
const DIAGONAL_GAP: f64 = 8.0;
const SIDE_GAP: f64 = 12.0;

fn rectangle(x: f64, y: f64, width: f64, height: f64) -> Rect {
    Rect { left: x, top: y, right: x + width, bottom: y + height }
}

fn valid_rect(rect: Rect) -> bool {
    rect.left.is_finite() && rect.top.is_finite()
        && rect.right.is_finite() && rect.bottom.is_finite()
        && rect.width().is_finite() && rect.width() > 0.0
        && rect.height().is_finite() && rect.height() > 0.0
}

/// Index-aligned below-title task metadata, including tasks hidden by collapsed nodes.
pub(super) fn task_pills(work: &[Node<'_>], frames: &[Rect]) -> Vec<Option<Rect>> {
    let mut counts = vec![0usize; work.len()];
    let mut pills = vec![None; work.len()];
    let mut hidden = Vec::new();
    for (index, node) in work.iter().enumerate().rev() {
        let topic = node.topic;
        if topic.collapsed {
            hidden.extend(topic.children.iter());
            while let Some(child) = hidden.pop() {
                counts[index] += usize::from(child.task.is_some());
                hidden.extend(child.children.iter());
            }
        }
        let descendants = counts[index];
        let total = descendants + usize::from(topic.task.is_some());
        if let Some(parent) = node.parent {
            counts[parent] += total;
        }
        let mut width = 0.0;
        let mut count = 0usize;
        if descendants > 0 {
            // The rollup is total/total; total is positive in this branch.
            let characters = (total.ilog10() as usize + 1) * 2 + 1;
            width += characters as f64 * 6.5 + 12.0;
            count += 1;
        }
        if let Some(task) = &topic.task {
            if let Some(due) = task.due.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                width += due.chars().count() as f64 * 6.2 + 12.0;
                count += 1;
            }
            let assignee = task.assignee.trim();
            if !assignee.is_empty() {
                width += (assignee.chars().count() + 1) as f64 * 6.2 + 12.0;
                count += 1;
            }
        }
        if count > 0 {
            if let Some(&frame) = frames.get(index).filter(|&&frame| valid_rect(frame)) {
                width += (count - 1) as f64 * 4.0;
                pills[index] = Some(rectangle(
                    frame.left + 4.0, frame.bottom + 2.0, width.max(36.0), 18.0,
                ));
            }
        }
    }
    pills
}

fn insert_topic(
    obstacles: &mut AnnotationGrid,
    node: &Node<'_>,
    frame: Rect,
    pill: Option<Rect>,
) {
    obstacles.insert(frame.pad(CLEARANCE));
    if !node.topic.children.is_empty() {
        let badge_y = match node.mode {
            Skeleton::Tree | Skeleton::TreeLeft | Skeleton::Organization => Some(frame.bottom - 2.0),
            Skeleton::OrganizationUp => Some(frame.top - COLLAPSE_BADGE_CLEARANCE),
            _ => None,
        };
        if let Some(y) = badge_y {
            // Native 20x12 badge, expanded by 3pt horizontally and 2pt vertically.
            obstacles.insert(rectangle(
                frame.mid_x() - 13.0, y - 2.0, 26.0, COLLAPSE_BADGE_CLEARANCE + 6.0,
            ));
        }
    }
    if let Some(pill) = pill {
        obstacles.insert(pill.pad(CLEARANCE));
    }
    let notes = !node.topic.notes.is_empty();
    let link = node.topic.link.is_some();
    let (badge, count) = match (notes, link) {
        (true, true) => ("≡  ↗", 2),
        (true, false) => ("≡", 1),
        (false, true) => ("↗", 1),
        (false, false) => return,
    };
    // Reserve both the native 14pt icons at an 18pt stride and the export text.
    // Badge text uses the existing portable approximation; body sizes are supplied.
    let measured_width = (text_width(badge, DETAILS_FONT_SIZE).ceil() + 2.0).clamp(1.0, 80.0);
    let width = measured_width.max(f64::from(count - 1) * 18.0 + 14.0);
    obstacles.insert(rectangle(
        frame.left + 3.0, frame.bottom + 1.0, width, DETAILS_ROW_HEIGHT,
    ).pad(CLEARANCE));
    obstacles.insert(rectangle(
        frame.right - width - 4.0, frame.top - DETAILS_ROW_HEIGHT - 1.0,
        width, DETAILS_ROW_HEIGHT,
    ).pad(CLEARANCE));
}

fn candidates(frame: Rect, size: Rect, details: bool) -> [Rect; 8] {
    let width = size.width();
    let height = size.height();
    let above = frame.top - height - if details { DETAILS_GAP } else { TOP_GAP };
    let below = frame.bottom + if details { DETAILS_GAP } else { BOTTOM_GAP };
    [
        rectangle(frame.mid_x() + DIAGONAL_GAP, above, width, height),
        rectangle(frame.mid_x() - width - DIAGONAL_GAP, above, width, height),
        rectangle(frame.mid_x() - width / 2.0, above, width, height),
        rectangle(frame.right + SIDE_GAP, frame.mid_y() - height / 2.0, width, height),
        rectangle(frame.left - width - SIDE_GAP, frame.mid_y() - height / 2.0, width, height),
        rectangle(frame.mid_x() + DIAGONAL_GAP, below, width, height),
        rectangle(frame.mid_x() - width - DIAGONAL_GAP, below, width, height),
        rectangle(frame.mid_x() - width / 2.0, below, width, height),
    ]
}

/// Return placements in supplied size order. Manual positions remain authoritative;
/// automatic bodies avoid earlier bodies before group text is placed by the caller.
pub(super) fn place_callouts(
    work: &[Node<'_>],
    frames: &[Rect],
    pills: &[Option<Rect>],
    boundaries: &[LayoutBoundary],
    summaries: &[LayoutSummary],
    scene: Option<&Scene>,
    sizes: &[(usize, Rect)],
) -> Vec<(usize, Rect)> {
    if sizes.is_empty() {
        return Vec::new();
    }
    let mut obstacles = AnnotationGrid::default();
    for (index, node) in work.iter().enumerate() {
        if let Some(&frame) = frames.get(index).filter(|&&frame| valid_rect(frame)) {
            insert_topic(&mut obstacles, node, frame, pills.get(index).copied().flatten());
        }
    }
    for boundary in boundaries {
        // LayoutBoundary is already padded outward from the subtree envelope.
        obstacles.insert_perimeter(rectangle(
            boundary.x, boundary.y, boundary.width, boundary.height,
        ));
    }
    for node in work {
        if let Some(cell) = node.cell {
            obstacles.insert_perimeter(cell.offset(node.center));
        }
    }
    if let Some(scene) = scene {
        for decoration in &scene.decorations {
            if matches!(decoration.kind, "matrixCell" | "matrixHeader") {
                if let Some(rect) = decoration.rect {
                    // Shared outer slots and nested table cells can both exist.
                    // AnnotationGrid deduplicates identical perimeters.
                    obstacles.insert_perimeter(rectangle(rect.x, rect.y, rect.width, rect.height));
                }
            }
        }
    }
    for summary in summaries {
        if summary.is_horizontal() {
            let top = summary.brace_x - if summary.label_y < summary.brace_x { 23.0 } else { 1.0 };
            obstacles.insert(rectangle(
                summary.brace_y1, top, summary.brace_y2 - summary.brace_y1, SUMMARY_BRACE_WIDTH,
            ).pad(CLEARANCE));
        } else {
            let left = summary.brace_x - if summary.label_x < summary.brace_x { 23.0 } else { 1.0 };
            obstacles.insert(rectangle(
                left, summary.brace_y1, SUMMARY_BRACE_WIDTH, summary.brace_y2 - summary.brace_y1,
            ).pad(CLEARANCE));
        }
    }
    let mut body_obstacles = obstacles.clone();
    if work.len() <= MAX_PATH_OBSTACLE_NODES {
        if let Some(scene) = scene {
            for connection in &scene.connections {
                obstacles.insert_path(&connection.points, connection.kind == "cubic", 6.0);
            }
            for decoration in &scene.decorations {
                if !matches!(decoration.kind, "matrixCell" | "matrixHeader") {
                    obstacles.insert_path(&decoration.points, false, 2.0);
                }
            }
        }
    }
    let mut placements = Vec::with_capacity(sizes.len());
    for &(index, size) in sizes {
        let (Some(node), Some(&frame)) = (work.get(index), frames.get(index)) else {
            continue;
        };
        if !valid_rect(frame) || !valid_rect(size) {
            continue;
        }
        let manual = finite(node.topic.callout_offset).map(|offset| {
            let center = Point2D::new(
                frame.mid_x() + offset.x.clamp(-MAX_MANUAL_OFFSET, MAX_MANUAL_OFFSET),
                frame.mid_y() + offset.y.clamp(-MAX_MANUAL_OFFSET, MAX_MANUAL_OFFSET),
            );
            Rect::centered(size.width(), size.height()).offset(center)
        }).filter(|&rect| valid_rect(rect));
        if let Some(rect) = manual {
            obstacles.insert(rect.pad(CLEARANCE));
            body_obstacles.insert(rect.pad(CLEARANCE));
            placements.push((index, rect));
            continue;
        }
        let details = !node.topic.notes.is_empty() || node.topic.link.is_some();
        if let Some(rect) = obstacles.place_callout(&candidates(frame, size, details), &body_obstacles) {
            // place_callout already reserves the same padded body in the main grid.
            body_obstacles.insert(rect.pad(CLEARANCE));
            placements.push((index, rect));
        }
    }
    placements
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::topology::collect;
    use crate::model::{Sheet, TaskInfo, Topic};

    fn task() -> TaskInfo {
        TaskInfo::default()
    }

    fn edges(rect: Rect) -> (f64, f64, f64, f64) {
        (rect.left, rect.top, rect.right, rect.bottom)
    }

    #[test]
    fn task_pills_include_hidden_tasks_and_keep_visible_indices() {
        let mut hidden = Topic::new("Hidden task");
        hidden.task = Some(task());
        let mut nested = Topic::new("Nested task");
        nested.task = Some(task());
        hidden.children.push(nested);
        let mut collapsed = Topic::with_children("Collapsed", vec![hidden]);
        collapsed.collapsed = true;
        collapsed.task = Some(TaskInfo {
            due: Some(" 2026-12-10 ".into()),
            assignee: " Ada ".into(),
            ..TaskInfo::default()
        });
        let mut sheet = Sheet::new("Tasks", Topic::with_children("Root", vec![collapsed]));
        let mut floating = Topic::new("Progress only");
        floating.task = Some(TaskInfo { progress: 50, ..TaskInfo::default() });
        sheet.floating.push(floating);
        let work = collect(&sheet, None);
        let frames = [
            rectangle(0.0, 0.0, 100.0, 40.0),
            rectangle(200.0, 100.0, 100.0, 40.0),
            rectangle(0.0, 200.0, 100.0, 40.0),
        ];
        let pills = task_pills(&work, &frames);
        assert_eq!(pills.len(), 3);
        assert_eq!(pills[0].map(edges), Some((4.0, 42.0, 40.0, 60.0)));
        let pill = pills[1].expect("collapsed descendants must contribute to the rollup");
        assert_eq!((pill.left, pill.top, pill.bottom), (204.0, 142.0, 160.0));
        assert!((pill.width() - 150.3).abs() < 1e-9);
        assert!(pills[2].is_none());
    }

    #[test]
    fn automatic_callouts_use_stable_native_candidate_order() {
        let mut root = Topic::with_children("Root", vec![Topic::new("Child")]);
        root.callout = Some("First".into());
        root.children[0].callout = Some("Second".into());
        let mut sheet = Sheet::new("Order", root);
        sheet.skeleton = Skeleton::Right;
        let work = collect(&sheet, None);
        let frames = [rectangle(0.0, 0.0, 100.0, 40.0); 2];
        let sizes = [(1, Rect::centered(60.0, 28.0)), (0, Rect::centered(60.0, 28.0))];
        let result = place_callouts(&work, &frames, &[None; 2], &[], &[], None, &sizes);
        let positions: Vec<_> = result.into_iter().map(|(index, rect)| (index, edges(rect))).collect();
        assert_eq!(positions, vec![
            (1, (58.0, -38.0, 118.0, -10.0)),
            (0, (-18.0, -38.0, 42.0, -10.0)),
        ]);
    }

    #[test]
    fn manual_offset_is_applied_once_and_nonfinite_offsets_use_automatic_placement() {
        let mut root = Topic::new("Owner");
        root.callout = Some("Manual".into());
        root.callout_offset = Some(Point2D::new(5_000.0, -5_000.0));
        let mut sheet = Sheet::new("Manual", root);
        let frames = [rectangle(0.0, 0.0, 100.0, 40.0)];
        let sizes = [(0, Rect::centered(60.0, 28.0))];
        {
            let work = collect(&sheet, None);
            let result = place_callouts(&work, &frames, &[None], &[], &[], None, &sizes);
            assert_eq!(result.into_iter().map(|(_, rect)| edges(rect)).collect::<Vec<_>>(),
                vec![(4020.0, -3994.0, 4080.0, -3966.0)]);
        }
        sheet.root.callout_offset = Some(Point2D::new(f64::NAN, 1.0));
        let work = collect(&sheet, None);
        let result = place_callouts(&work, &frames, &[None], &[], &[], None, &sizes);
        assert_eq!(result.into_iter().map(|(_, rect)| edges(rect)).collect::<Vec<_>>(),
            vec![(58.0, -38.0, 118.0, -10.0)]);
    }

    #[test]
    fn empty_link_still_reserves_badges_and_untitled_summary_reserves_its_brace() {
        let mut root = Topic::new("Owner");
        root.callout = Some("Body".into());
        root.link = Some(String::new());
        let sheet = Sheet::new("Brace", root);
        let work = collect(&sheet, None);
        let frames = [rectangle(0.0, 0.0, 100.0, 40.0)];
        let sizes = [(0, Rect::centered(60.0, 28.0))];
        let plain = place_callouts(&work, &frames, &[None], &[], &[], None, &sizes);
        assert_eq!(plain.into_iter().map(|(_, rect)| edges(rect)).collect::<Vec<_>>(),
            vec![(58.0, -52.0, 118.0, -24.0)]);
        let summary = LayoutSummary {
            id: "summary".into(),
            title: String::new(),
            brace_x: 59.0,
            brace_y1: -56.0,
            brace_y2: -20.0,
            label_x: 100.0,
            label_y: -38.0,
            brace_shape: "curly".into(),
            orientation: Default::default(),
            line_color: "#000000".into(),
        };
        let result = place_callouts(&work, &frames, &[None], &[], &[summary], None, &sizes);
        assert_eq!(result.into_iter().map(|(_, rect)| edges(rect)).collect::<Vec<_>>(),
            vec![(-18.0, -52.0, 42.0, -24.0)]);
    }
}
