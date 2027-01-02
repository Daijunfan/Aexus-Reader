//! Mind-map layout contracts and the collect, solve, paint, and annotate pipeline.

mod annotation_grid;
mod annotations;
mod branch_routing;
mod callout_placement;
mod callout_text;
mod callouts;
mod geometry;
mod measure;
mod paint;
mod relationship_routing;
mod solver;
mod topology;

use annotations::add_annotations;
use branch_routing::{edge, matrix_connector, table_frame};
use paint::{mix, render_node, rgb, PaintTarget};
use solver::solve;
pub(crate) use solver::band_gap;
use topology::collect;

pub(crate) use callout_text::{lines as callout_lines, LINE_HEIGHT as CALLOUT_LINE_HEIGHT};

use crate::model::{Point2D, Sheet, Skeleton};
use crate::themes::{self, CanvasPalette, ResolvedCanvas};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct LayoutRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LayoutNode {
    pub id: String,
    pub parent_id: Option<String>,
    pub depth: usize,
    pub branch_index: usize,
    pub side: i32, // -1 left/up, 0 root, +1 right/down
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub resolved_skeleton: Skeleton,
    pub effective_fill: String,
    pub effective_border: String,
    pub effective_text: String,
    pub branch_color: String,
    pub collapsed: bool,
    pub child_count: usize,
    pub has_source: bool,
    pub title: String,
    pub labels: Vec<String>,
    pub markers: Vec<String>,
    pub notes_preview: String,
    pub equation: Option<String>,
    pub shape: String,
    pub font_size: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title_width_scale: Option<f64>,
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
    pub strikethrough: bool,
    pub text_alignment: String,
    pub border_width: f64,
    pub border_dash: String,
    pub fill_opacity: f64,
    pub task_progress: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image_rect: Option<LayoutRect>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text_content_rect: Option<LayoutRect>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LayoutEdge {
    pub from_id: String,
    pub to_id: String,
    pub kind: String, // "bezier" | "ortho" | "brace" | "fishbone" | "timeline" | "tree" | "matrix"
    pub points: Vec<Point2D>,
    pub color: String,
    pub width: f64,
    pub dash: String,
    pub tapered: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LayoutBoundary {
    pub id: String,
    pub title: String,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub shape: String,
    pub line_style: String,
    pub fill_color: String,
    pub border_color: String,
    pub border_width: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LayoutSummary {
    pub id: String,
    pub title: String,
    pub brace_x: f64,
    pub brace_y1: f64,
    pub brace_y2: f64,
    pub label_x: f64,
    pub label_y: f64,
    pub brace_shape: String,
    pub line_color: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LayoutRelationship {
    pub id: String,
    pub source_id: String,
    pub target_id: String,
    pub title: String,
    pub p0: Point2D,
    pub c1: Point2D,
    pub c2: Point2D,
    pub p3: Point2D,
    pub line_style: String,
    pub line_color: String,
    pub line_width: f64,
    pub start_arrow: String,
    pub end_arrow: String,
}

/// Final callout geometry in top-down world coordinates. The stored offset is
/// already applied to body and text_rect; tail is empty or a closed triangle.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LayoutCallout {
    pub topic_id: String,
    pub text: String,
    pub body: LayoutRect,
    pub text_rect: LayoutRect,
    pub tail: Vec<Point2D>,
    pub bounds: LayoutRect,
    pub corner_radius: f64,
    pub font_size: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SheetLayout {
    pub sheet_id: String,
    #[serde(default)]
    pub canvas_palette: CanvasPalette,
    pub skeleton: Skeleton,
    pub nodes: Vec<LayoutNode>,
    pub edges: Vec<LayoutEdge>,
    pub boundaries: Vec<LayoutBoundary>,
    pub summaries: Vec<LayoutSummary>,
    pub relationships: Vec<LayoutRelationship>,
    #[serde(default)]
    pub callouts: Vec<LayoutCallout>,
    pub bounds_min_x: f64,
    pub bounds_min_y: f64,
    pub bounds_max_x: f64,
    pub bounds_max_y: f64,
    pub topic_count: usize,
    pub word_count: usize,
}

pub fn compute_sheet_layout(sheet: &Sheet, is_dark_host: bool) -> SheetLayout {
    layout_with_assets(sheet, is_dark_host, None)
}

pub fn compute_sheet_layout_with_resources(
    sheet: &Sheet,
    is_dark_host: bool,
    resources: &HashMap<String, String>,
) -> SheetLayout {
    layout_with_assets(sheet, is_dark_host, Some(resources))
}

pub(crate) fn layout_with_assets(
    sheet: &Sheet,
    is_dark_host: bool,
    resources: Option<&HashMap<String, String>>,
) -> SheetLayout {
    compute_sheet_layout_for_surface(sheet, is_dark_host, resources, None, None)
}

/// Supply measured host colors when the sheet is embedded in a Reader surface.
/// The serialized canvas palette still carries the independent workbook fallback.
pub fn compute_sheet_layout_for_surface(
    sheet: &Sheet,
    dark_appearance: bool,
    resources: Option<&HashMap<String, String>>,
    host_paper: Option<&str>,
    host_ink: Option<&str>,
) -> SheetLayout {
    let mut canvas = themes::resolve_canvas(&sheet.theme, sheet.options.background.as_deref(), dark_appearance);
    let palette = canvas.palette.clone();
    canvas.apply_host(host_paper, host_ink);
    // MapCanvasTopics.defaultFloatingTopicFill always adopts a supplied host surface,
    // even when a dark workbook or custom background owns the ordinary canvas paper.
    let floating_fill = host_paper.zip(host_ink).and_then(|(paper, ink)| {
        let [r, g, b] = rgb(paper)?;
        rgb(ink)?;
        let dark = 0.2126 * f64::from(r) + 0.7152 * f64::from(g) + 0.0722 * f64::from(b) < 102.0;
        Some(mix(paper, ink, if dark { 0.11 } else { 0.045 }))
    });
    layout_with_palette(sheet, resources, &canvas, palette, PaintTarget::Canvas { floating_fill })
}

pub(crate) fn layout_with_assets_for_export(
    sheet: &Sheet,
    dark: bool,
    resources: Option<&HashMap<String, String>>,
) -> SheetLayout {
    let canvas = themes::resolve_export(&sheet.theme, sheet.options.background.as_deref(), dark);
    layout_with_palette(sheet, resources, &canvas, canvas.palette.clone(), PaintTarget::Export)
}

fn layout_with_palette(
    sheet: &Sheet,
    resources: Option<&HashMap<String, String>>,
    canvas: &ResolvedCanvas,
    palette: CanvasPalette,
    target: PaintTarget,
) -> SheetLayout {
    let mut work = collect(sheet, resources);
    solve(&mut work, sheet);

    let branch_count = if sheet.options.rainbow { canvas.theme.rainbow.len() } else { 1 };
    let branch_colors: Vec<_> = (0..branch_count).map(|i| canvas.resolved_branch(i)).collect();
    let mut nodes = Vec::with_capacity(work.len());
    let mut edges = Vec::with_capacity(work.len().saturating_sub(1));
    let paper_ink = paint::readable_ink(&canvas.palette.paper, &canvas.palette.ink, true);
    let mut has_callouts = false;
    let mut bounds = work[0].frame.offset(work[0].center);
    for n in &work {
        has_callouts |= n.topic.callout.as_deref().is_some_and(|text| text.chars().any(|c| !c.is_whitespace()));
        let frame = n.frame.offset(n.center);
        bounds = bounds.union(frame);
        let mut paint = render_node(n, sheet, canvas, &target, &branch_colors[n.branch % branch_count], &paper_ink);
        if let Some(parent) = n.parent {
            paint.parent_id = Some(work[parent].topic.id.clone());
            edges.push(edge(&work[parent], n, &paint, sheet));
        }
        if let Some(frame_edge) = table_frame(n, n.parent.map(|parent| &work[parent]), &paint) {
            edges.push(frame_edge);
        }
        if let Some(connector) = matrix_connector(n, &work, &paint) {
            edges.push(connector);
        }
        if let Some(cell) = n.cell {
            bounds = bounds.union(cell.offset(n.center));
        }
        nodes.push(paint);
    }
    let mut layout = SheetLayout {
        sheet_id: sheet.id.clone(),
        canvas_palette: palette,
        skeleton: sheet.skeleton,
        nodes,
        edges,
        boundaries: Vec::new(),
        summaries: Vec::new(),
        relationships: Vec::new(),
        callouts: Vec::new(),
        bounds_min_x: bounds.left,
        bounds_min_y: bounds.top,
        bounds_max_x: bounds.right,
        bounds_max_y: bounds.bottom,
        topic_count: sheet.topic_count(),
        word_count: sheet.word_count(),
    };
    if has_callouts || !sheet.boundaries.is_empty() || !sheet.summaries.is_empty() || !sheet.relationships.is_empty() {
        bounds = add_annotations(&mut layout, sheet, &work, canvas, bounds, has_callouts);
    }
    let outer = bounds.pad(42.);
    layout.bounds_min_x = outer.left;
    layout.bounds_min_y = outer.top;
    layout.bounds_max_x = outer.right;
    layout.bounds_max_y = outer.bottom;
    layout
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::geometry::{curve_point, Rect};
    use super::measure::measure;
    use crate::model::Topic;

    #[test]
    fn screen_host_colors_are_separate_from_the_stored_and_exported_paper() {
        let mut sheet = Sheet::blank_mind_map("Paint", "Root");
        sheet.theme = "aurora".into();
        sheet.options.background = Some("#fff".into());
        let subtopic = Topic::new("Leaf");
        let leaf_id = subtopic.id.clone();
        sheet.root.children[0].children.push(subtopic);
        let screen = compute_sheet_layout_for_surface(&sheet, false, None, Some("#F2F2F2"), Some("#202020"));
        let leaf = screen.nodes.iter().find(|node| node.id == leaf_id).unwrap();
        assert_eq!(screen.canvas_palette.paper, "#F8F9FC");
        assert_eq!(leaf.effective_fill, "#F2F2F2");
        assert_eq!(leaf.effective_text, "#202020");
        let file = layout_with_assets_for_export(&sheet, false, None);
        assert_eq!(file.canvas_palette.paper, "#FFFFFF");
        assert_eq!(file.nodes.iter().find(|node| node.id == leaf_id).unwrap().effective_fill, "#FFFFFF");

        sheet.theme = "midnight".into();
        let floating = Topic::new("Loose");
        let loose_id = floating.id.clone();
        sheet.floating.push(floating);
        let screen = compute_sheet_layout_for_surface(&sheet, false, None, Some("#FFFFFF"), Some("#000000"));
        assert_eq!(screen.canvas_palette.paper, "#191D27");
        assert_eq!(screen.nodes.iter().find(|node| node.id == leaf_id).unwrap().effective_fill, "#191D27");
        assert_eq!(screen.nodes.iter().find(|node| node.id == loose_id).unwrap().effective_fill, "#F4F4F4");
    }

    #[test]
    fn measured_branch_titles_round_before_padding_and_ignore_label_length() {
        // Independent 15 pt system-font frames captured from the native CLI.
        for (title, depth, details, expected) in [
            ("认知科学与主动精读体系", 1, false, 200.),
            ("一、流畅性错觉与主动学习实证", 2, true, 263.),
            ("二、合意困难与 FSRS 稳定性演化", 2, true, 278.),
            ("四档评分动态校准下次复习", 3, true, 233.),
            ("三、卡片树状重构与跨源综合", 2, true, 248.),
        ] {
            let mut topic = Topic::new(title);
            if details {
                topic.notes = "note".into();
            }
            topic
                .labels
                .push("A label that should never widen the title column".into());
            let (frame, _, _) = measure(&topic, title, false, depth, None, None);
            assert_eq!(frame.width(), expected, "{title}");
        }
    }

    #[test]
    fn relationship_label_has_clearance_from_both_adjacent_cards() {
        let frames = [
            Rect {
                left: 0.,
                top: 0.,
                right: 263.,
                bottom: 57.,
            },
            Rect {
                left: 0.,
                top: 81.,
                right: 278.,
                bottom: 138.,
            },
        ];
        let obstacles = relationship_routing::Obstacles::from_inputs(
            relationship_routing::ObstacleInputs {
                frames: &frames,
                boundaries: vec![frames[0].union(frames[1]).pad(14.)],
                braces: vec![],
                labels: vec![],
                callouts: vec![],
                pills: vec![],
                matrix: vec![],
                branches: vec![],
            },
        );
        let curve = relationship_routing::route(0, 1, Some((48., 15.)), &obstacles);
        // The narrower arches put the pill over the nodes. The native
        // candidate order picks the first arch with full topic clearance.
        assert_eq!(curve[1].x, -56.);
        assert_eq!(curve_point(&curve, 0.5).x, -42.);
    }

    #[test]
    fn fixed_empty_frame_preserves_geometry_and_world_bounds() {
        let mut sheet = Sheet::blank_mind_map("Frames", "Root");
        let mut frame = crate::Boundary::new(Vec::new(), "Empty frame");
        frame.native_fields.insert(
            "aexus.margin.frameRect".into(),
            serde_json::json!({"x":-1300,"y":-900,"width":420,"height":260}),
        );
        sheet.boundaries.push(frame);
        let layout = compute_sheet_layout(&sheet, false);
        let b = &layout.boundaries[0];
        assert_eq!((b.x, b.y, b.width, b.height), (-1300., -900., 420., 260.));
        assert!(layout.bounds_min_x <= b.x && layout.bounds_min_y < b.y);
        let child = sheet.root.children[0].id.clone();
        assert!(sheet.remove_topic(&child).is_some());
        assert_eq!(sheet.boundaries.len(), 1);
    }

    #[test]
    fn asymmetric_single_branch_aligns_parent_and_child_anchors() {
        let mut child = Topic::new("Child");
        child.skeleton = Some(Skeleton::Tree);
        child.children.push(Topic::new("Grandchild"));
        let mut sheet = Sheet::new("Alignment", Topic::new("Root"));
        sheet.root.children.push(child);
        for mode in [Skeleton::Mindmap, Skeleton::Clockwise, Skeleton::Counterclockwise,
                     Skeleton::Right, Skeleton::Left, Skeleton::Logic, Skeleton::LogicLeft] {
            sheet.skeleton = mode;
            let layout = compute_sheet_layout(&sheet, false);
            let center = |node: &LayoutNode| node.y + node.height * 0.5;
            assert!((center(&layout.nodes[0]) - center(&layout.nodes[1])).abs() < 1e-8);
        }
    }

    #[test]
    fn numbered_titles_apply_case_after_prefix_and_keep_nested_levels_lowercase() {
        let mut sheet = Sheet::new("Numbers", Topic::new("Root"));
        sheet.options.numbering = true;
        sheet.numbering_style = Some(" A ".into());
        let mut one = Topic::new("First");
        one.style.text_case = Some("lowercase".into());
        let mut two = Topic::new("Second");
        two.children.push(Topic::new("Third"));
        one.children.push(two);
        sheet.root.children.push(one);
        let layout = compute_sheet_layout(&sheet, false);
        assert_eq!(layout.nodes[1].title, "a  first");
        assert_eq!(layout.nodes[3].title, "A.a.a  Third");
        sheet.numbering_style = Some("I.i".into());
        assert_eq!(compute_sheet_layout(&sheet, false).nodes[3].title, "I.i.i  Third");
    }

    #[test]
    fn radial_boundary_keeps_outside_siblings_clear_on_both_bands() {
        let mut sheet = Sheet::new("Grouped", Topic::new("Root"));
        sheet.options.auto_balance = false;
        sheet.root.children = (0..6).map(|i| Topic::new(format!("Branch {i}"))).collect();
        // Clockwise order is [0, 1, 2] on the right and [5, 4, 3] on the left.
        sheet.root.children[1].skeleton = Some(Skeleton::Tree);
        sheet.root.children[1].children = (0..5).map(|i| Topic::new(format!("Note {i}"))).collect();
        let members = [1, 4].map(|i| sheet.root.children[i].id.clone());
        sheet.boundaries.push(crate::Boundary::new(members.to_vec(), "Group"));
        for mode in [Skeleton::Mindmap, Skeleton::Clockwise, Skeleton::Counterclockwise] {
            sheet.skeleton = mode;
            let layout = compute_sheet_layout(&sheet, false);
            let frame = &layout.boundaries[0];
            for i in [0, 5, 2, 3] {
                let id = &sheet.root.children[i].id;
                let node = layout.nodes.iter().find(|n| &n.id == id).unwrap();
                if i == 0 || i == 5 {
                    assert!(node.y + node.height <= frame.y - 30.0 + 1e-8);
                } else {
                    assert!(node.y >= frame.y + frame.height + 12.0 - 1e-8);
                }
            }
        }
    }

    #[test]
    fn folded_link_omits_geometry_without_losing_topic_count_or_host_ink() {
        let mut sheet = Sheet::new("Large", Topic::new("Root"));
        let mut branch = Topic::new("Parent");
        branch.children = (0..997).map(|n| Topic::new(format!("Leaf {n}"))).collect();
        branch.children[0].style.text_color = Some("#AABBCC".into());
        let link = crate::Relationship::new(&branch.children[0].id, &sheet.root.id, "Source");
        sheet.root.children.push(branch);
        sheet.floating.push(Topic::new("Loose"));
        let full = compute_sheet_layout_for_surface(&sheet, false, None, Some("#FFFFFF"), Some("#FFFFFF"));
        assert_eq!(full.nodes.len(), 1000);
        assert_eq!(full.nodes[2].effective_text, "#AABBCC");
        assert_eq!(full.nodes[3].effective_text, "#172033");
        sheet.root.children[0].collapsed = true;
        let folded = compute_sheet_layout(&sheet, false);
        assert_eq!((folded.topic_count, folded.nodes.len()), (1000, 3));
        sheet.relationships.push(link);
        assert_eq!(compute_sheet_layout(&sheet, false), folded);
    }

    #[test]
    fn computes_all_23_skeletons_without_nan() {
        for skel in Skeleton::ALL {
            let mut sheet = Sheet::blank_mind_map("Test", "Root");
            sheet.skeleton = skel;
            sheet.root.children[0].skeleton = Some(Skeleton::FishboneRight);
            sheet.root.children[0].children.push(Topic::new("Sub A"));
            let layout = compute_sheet_layout(&sheet, false);
            assert_eq!(layout.nodes.len(), 6);
            for n in &layout.nodes {
                assert!(n.x.is_finite() && n.y.is_finite() && n.width > 0.0 && n.height > 0.0);
            }
        }
    }

    #[test]
    fn adaptive_dark_canvas_guarantees_readable_contrast_across_all_30_official_themes() {
        use crate::color::{contrast_ratio, relative_luminance, MIN_TEXT_CONTRAST};
        use crate::themes::MIND_MAP_THEMES;

        let lum = |hex: &str| {
            let rgb = paint::rgb(hex).expect("valid hex color");
            relative_luminance(rgb.map(|c| f64::from(c) / 255.0))
        };

        let official: Vec<_> = MIND_MAP_THEMES.iter().filter(|t| !t.is_legacy).collect();
        assert_eq!(official.len(), 30);

        for theme in official {
            let mut sheet = Sheet::new("Contrast", Topic::new("Root"));
            sheet.theme = theme.id.to_owned();
            let mut main = Topic::new("Main Topic");
            let default_sub = Topic::new("Default Underlined Sub");
            let mut excerpt_sub = Topic::new("Excerpt Yellow Underlined Sub");
            excerpt_sub.style.shape = "underline".into();
            excerpt_sub.style.fill = Some("#F9E4A0".into());
            excerpt_sub.style.border = Some("#D6B024".into());
            excerpt_sub.style.text_color = Some("#101820".into());

            let mut classic_rounded_excerpt = Topic::new("Classic Rounded Excerpt Sub");
            classic_rounded_excerpt.style.fill = Some("#CBEAC8".into());
            classic_rounded_excerpt.style.border = Some("#4EA854".into());
            classic_rounded_excerpt.style.text_color = Some("#101820".into());

            let ids = [
                sheet.root.id.clone(),
                main.id.clone(),
                default_sub.id.clone(),
                excerpt_sub.id.clone(),
                classic_rounded_excerpt.id.clone(),
            ];
            main.children.extend([default_sub, excerpt_sub, classic_rounded_excerpt]);
            sheet.root.children.push(main);

            let layout = compute_sheet_layout_for_surface(
                &sheet,
                true,
                None,
                Some("#212121"),
                Some("#ECEEF2"),
            );
            for id in &ids {
                let node = layout.nodes.iter().find(|n| &n.id == id).expect("laid out node");
                let plain = matches!(
                    node.shape.as_str(),
                    "none" | "plain" | "text" | "underline" | "line" | "bracket"
                );
                let bg = if plain {
                    layout.canvas_palette.paper.as_str()
                } else {
                    node.effective_fill.as_str()
                };
                let ratio = contrast_ratio(lum(bg), lum(&node.effective_text));
                assert!(
                    ratio >= MIN_TEXT_CONTRAST,
                    "theme={} node={} shape={} bg={} fg={} ratio={:.2}",
                    theme.id,
                    node.title,
                    node.shape,
                    bg,
                    node.effective_text,
                    ratio
                );
            }
        }
    }
}
