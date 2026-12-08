use crate::model::{Point2D, Sheet, Skeleton, Topic};
use crate::themes::mind_map_theme;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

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
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
    pub strikethrough: bool,
    pub text_alignment: String,
    pub border_width: f64,
    pub border_dash: String,
    pub fill_opacity: f64,
    pub task_progress: Option<i32>,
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

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SheetLayout {
    pub sheet_id: String,
    pub skeleton: Skeleton,
    pub nodes: Vec<LayoutNode>,
    pub edges: Vec<LayoutEdge>,
    pub boundaries: Vec<LayoutBoundary>,
    pub summaries: Vec<LayoutSummary>,
    pub relationships: Vec<LayoutRelationship>,
    pub bounds_min_x: f64,
    pub bounds_min_y: f64,
    pub bounds_max_x: f64,
    pub bounds_max_y: f64,
    pub topic_count: usize,
    pub word_count: usize,
}

/// Measure topic card box size deterministically in pure Rust.
fn measure_topic(topic: &Topic, depth: usize, compact: bool) -> (f64, f64, f64) {
    let font_size = topic.style.font_size.unwrap_or(match depth {
        0 => 20.0,
        1 => 14.5,
        _ => 13.5,
    });
    let pad_x = if depth == 0 {
        26.0
    } else if compact {
        12.0
    } else {
        16.0
    };
    let pad_y = if depth == 0 {
        14.0
    } else if compact {
        7.0
    } else {
        10.0
    };

    let mut visual_units = 0.0;
    for ch in topic.title.chars() {
        visual_units += if ch.is_ascii() { 0.56 } else { 1.02 };
    }
    let has_source = topic.excerpt_id().is_some() || topic.document_id().is_some();
    let icon_extra = if has_source { 24.0 } else { 0.0 };
    let max_text_w = topic.style.fixed_width.unwrap_or(if depth == 0 {
        320.0
    } else {
        296.0
    });
    let raw_text_w = (visual_units * font_size).max(48.0);
    let text_w = raw_text_w.min(max_text_w);
    let lines = ((raw_text_w / max_text_w).ceil() as usize).clamp(1, 6);
    let line_h = font_size * 1.42;

    let label_h = if !topic.labels.is_empty() { 22.0 } else { 0.0 };
    let eq_h = if topic
        .equation
        .as_deref()
        .is_some_and(|e| !e.trim().is_empty())
    {
        22.0
    } else {
        0.0
    };

    let w = (text_w + pad_x * 2.0 + icon_extra).clamp(if depth == 0 { 160.0 } else { 108.0 }, 380.0);
    let h = (lines as f64 * line_h + pad_y * 2.0 + label_h + eq_h).max(if depth == 0 {
        52.0
    } else {
        38.0
    });
    (w, h, font_size)
}

#[derive(Clone)]
struct MeasuredBox {
    w: f64,
    h: f64,
    font_size: f64,
    subtree_w: f64,
    subtree_h: f64,
}

fn measure_subtree(
    topic: &Topic,
    depth: usize,
    parent_skel: Skeleton,
    compact: bool,
    cache: &mut HashMap<String, MeasuredBox>,
) -> (f64, f64) {
    let skel = topic.skeleton.unwrap_or(parent_skel);
    let (w, h, font_size) = measure_topic(topic, depth, compact);
    let h_gap = if compact { 32.0 } else { 44.0 };
    let v_gap = if compact { 12.0 } else { 18.0 };

    if topic.collapsed || topic.children.is_empty() {
        cache.insert(
            topic.id.clone(),
            MeasuredBox {
                w,
                h,
                font_size,
                subtree_w: w,
                subtree_h: h,
            },
        );
        return (w, h);
    }

    let mut child_dims = Vec::with_capacity(topic.children.len());
    for c in &topic.children {
        child_dims.push(measure_subtree(c, depth + 1, skel, compact, cache));
    }

    let (sw, sh) = match skel {
        Skeleton::Organization | Skeleton::OrganizationUp => {
            let total_w: f64 = child_dims.iter().map(|d| d.0).sum::<f64>()
                + v_gap * (child_dims.len().saturating_sub(1)) as f64;
            let max_h = child_dims.iter().map(|d| d.1).fold(0.0_f64, f64::max);
            (w.max(total_w), h + h_gap + max_h)
        }
        Skeleton::Tree | Skeleton::TreeLeft => {
            let indent = if depth == 0 { 28.0 } else { 32.0 };
            let max_cw = child_dims.iter().map(|d| d.0).fold(0.0_f64, f64::max);
            let total_h: f64 = child_dims.iter().map(|d| d.1).sum::<f64>()
                + v_gap * child_dims.len() as f64;
            (w.max(indent + max_cw), h + total_h + 8.0)
        }
        Skeleton::TimelineHorizontal
        | Skeleton::TimelineHorizontalUp
        | Skeleton::TimelineHorizontalDown => {
            let total_w: f64 = child_dims.iter().map(|d| d.0).sum::<f64>()
                + h_gap * child_dims.len() as f64;
            let max_h = child_dims.iter().map(|d| d.1).fold(0.0_f64, f64::max);
            (w + h_gap + total_w, (max_h * 2.0 + h + 48.0).max(h))
        }
        Skeleton::TimelineVertical => {
            let max_w = child_dims.iter().map(|d| d.0).fold(0.0_f64, f64::max);
            let total_h: f64 = child_dims.iter().map(|d| d.1).sum::<f64>()
                + (v_gap + 12.0) * child_dims.len() as f64;
            ((max_w * 2.0 + w + 80.0).max(w), h + 40.0 + total_h)
        }
        Skeleton::FishboneLeft | Skeleton::FishboneRight => {
            let total_w: f64 = child_dims.iter().map(|d| d.0).sum::<f64>()
                + (h_gap * 0.8) * child_dims.len() as f64;
            let max_h = child_dims.iter().map(|d| d.1).fold(0.0_f64, f64::max);
            (w + 64.0 + total_w, (max_h * 2.0 + h + 72.0).max(h))
        }
        Skeleton::Matrix | Skeleton::MatrixColumn | Skeleton::TreeTable | Skeleton::TreeTableVertical => {
            let max_w = child_dims.iter().map(|d| d.0).fold(0.0_f64, f64::max);
            let total_h: f64 = child_dims.iter().map(|d| d.1).sum::<f64>()
                + v_gap * (child_dims.len().saturating_sub(1)) as f64;
            (w + h_gap + max_w, h.max(total_h))
        }
        // Mindmap / Logic / Bracket / Left / Right / Clockwise / Counterclockwise
        _ => {
            let max_w = child_dims.iter().map(|d| d.0).fold(0.0_f64, f64::max);
            let total_h: f64 = child_dims.iter().map(|d| d.1).sum::<f64>()
                + v_gap * (child_dims.len().saturating_sub(1)) as f64;
            (w + h_gap + max_w, h.max(total_h))
        }
    };

    cache.insert(
        topic.id.clone(),
        MeasuredBox {
            w,
            h,
            font_size,
            subtree_w: sw,
            subtree_h: sh,
        },
    );
    (sw, sh)
}

/// Computes complete deterministic layout for any of the 23 skeletons + per-topic mixed sub-skeletons.
pub fn compute_sheet_layout(sheet: &Sheet, is_dark_host: bool) -> SheetLayout {
    let theme = mind_map_theme(&sheet.theme);
    let compact = sheet.options.compact;
    let mut cache: HashMap<String, MeasuredBox> = HashMap::new();

    measure_subtree(&sheet.root, 0, sheet.skeleton, compact, &mut cache);
    for f in &sheet.floating {
        measure_subtree(f, 1, sheet.skeleton, compact, &mut cache);
    }

    let mut nodes: Vec<LayoutNode> = Vec::new();
    let mut edges: Vec<LayoutEdge> = Vec::new();

    let root_m = cache
        .get(&sheet.root.id)
        .cloned()
        .unwrap_or(MeasuredBox {
            w: 180.0,
            h: 52.0,
            font_size: 20.0,
            subtree_w: 180.0,
            subtree_h: 52.0,
        });

    let root_x = -root_m.w / 2.0;
    let root_y = -root_m.h / 2.0;

    let mut ctx = PlaceCtx {
        sheet,
        theme,
        is_dark_host,
        compact,
        cache: &cache,
        nodes: &mut nodes,
        edges: &mut edges,
    };

    ctx.push_node(&sheet.root, None, 0, 0, 0, root_x, root_y, sheet.skeleton);
    ctx.place_children(
        &sheet.root,
        0,
        0,
        0,
        root_x,
        root_y,
        root_m.w,
        root_m.h,
        sheet.skeleton,
    );

    // Floating topics positioned freely or below main map
    let mut float_y = 260.0;
    for (idx, f) in sheet.floating.iter().enumerate() {
        let fm = cache.get(&f.id).cloned().unwrap_or(MeasuredBox {
            w: 140.0,
            h: 40.0,
            font_size: 14.0,
            subtree_w: 140.0,
            subtree_h: 40.0,
        });
        let (fx, fy) = match f.position {
            Some(pos) => (pos.x, pos.y),
            None => (-fm.w / 2.0, float_y),
        };
        float_y += fm.subtree_h + 36.0;
        let f_skel = f.skeleton.unwrap_or(Skeleton::Logic);
        ctx.push_node(f, None, 1, idx, 1, fx, fy, f_skel);
        ctx.place_children(f, 1, idx, 1, fx, fy, fm.w, fm.h, f_skel);
    }

    let node_map: HashMap<String, LayoutNode> =
        nodes.iter().map(|n| (n.id.clone(), n.clone())).collect();

    // Compute Boundaries wrapping member subtrees
    let mut boundaries = Vec::new();
    for b in &sheet.boundaries {
        let mut member_ids = HashSet::new();
        for tid in &b.topics {
            if let Some(t) = sheet.find(tid) {
                t.collect_ids(&mut member_ids);
            } else {
                member_ids.insert(tid.clone());
            }
        }
        let mut min_x = f64::INFINITY;
        let mut min_y = f64::INFINITY;
        let mut max_x = f64::NEG_INFINITY;
        let mut max_y = f64::NEG_INFINITY;
        for nid in &member_ids {
            if let Some(n) = node_map.get(nid) {
                min_x = min_x.min(n.x);
                min_y = min_y.min(n.y);
                max_x = max_x.max(n.x + n.width);
                max_y = max_y.max(n.y + n.height);
            }
        }
        if min_x.is_finite() {
            let pad = 16.0;
            boundaries.push(LayoutBoundary {
                id: b.id.clone(),
                title: b.title.clone(),
                x: min_x - pad,
                y: min_y - pad,
                width: (max_x - min_x) + pad * 2.0,
                height: (max_y - min_y) + pad * 2.0,
                shape: b.shape.clone().unwrap_or_else(|| "rounded".to_string()),
                line_style: b.line_style.clone().unwrap_or_else(|| "dashed".to_string()),
                fill_color: b
                    .fill_color
                    .clone()
                    .unwrap_or_else(|| "rgba(96, 156, 235, 0.08)".to_string()),
                border_color: b
                    .border_color
                    .clone()
                    .unwrap_or_else(|| "#609CEB".to_string()),
                border_width: b.border_width.unwrap_or(1.4),
            });
        }
    }

    // Compute Summaries (curly / square braces next to target sibling groups)
    let mut summaries = Vec::new();
    for s in &sheet.summaries {
        let mut min_y = f64::INFINITY;
        let mut max_y = f64::NEG_INFINITY;
        let mut max_x = f64::NEG_INFINITY;
        for tid in &s.topics {
            if let Some(n) = node_map.get(tid) {
                min_y = min_y.min(n.y);
                max_y = max_y.max(n.y + n.height);
                max_x = max_x.max(n.x + n.width);
            }
        }
        if min_y.is_finite() {
            let bx = max_x + 16.0;
            summaries.push(LayoutSummary {
                id: s.id.clone(),
                title: s.title.clone(),
                brace_x: bx,
                brace_y1: min_y,
                brace_y2: max_y,
                label_x: bx + 22.0,
                label_y: (min_y + max_y) / 2.0,
                brace_shape: s.brace_shape.clone().unwrap_or_else(|| "curly".to_string()),
                line_color: s
                    .line_color
                    .clone()
                    .unwrap_or_else(|| "#5B9BF3".to_string()),
            });
        }
    }

    // Compute cross-node Relationships (cubic Bezier)
    let mut relationships = Vec::new();
    for r in &sheet.relationships {
        if let (Some(src), Some(dst)) = (node_map.get(&r.source), node_map.get(&r.target)) {
            let p0 = Point2D::new(src.x, src.y + src.height / 2.0);
            let p3 = Point2D::new(dst.x, dst.y + dst.height / 2.0);
            let dx = (p3.x - p0.x).abs();
            let dy = (p3.y - p0.y).abs();
            let bow = (dx.max(dy) * 0.35).clamp(48.0, 120.0);
            let c1 = r
                .control1
                .unwrap_or_else(|| Point2D::new(p0.x - bow, p0.y + (p3.y - p0.y) * 0.25));
            let c2 = r
                .control2
                .unwrap_or_else(|| Point2D::new(p3.x - bow, p3.y - (p3.y - p0.y) * 0.25));
            relationships.push(LayoutRelationship {
                id: r.id.clone(),
                source_id: r.source.clone(),
                target_id: r.target.clone(),
                title: r.title.clone(),
                p0,
                c1,
                c2,
                p3,
                line_style: r
                    .line_style
                    .clone()
                    .unwrap_or_else(|| "dashed".to_string()),
                line_color: r
                    .line_color
                    .clone()
                    .unwrap_or_else(|| "#E06C75".to_string()),
                line_width: r.line_width.unwrap_or(1.6),
                start_arrow: r.start_arrow.clone().unwrap_or_else(|| "none".to_string()),
                end_arrow: r.end_arrow.clone().unwrap_or_else(|| "arrow".to_string()),
            });
        }
    }

    let mut min_x = f64::INFINITY;
    let mut min_y = f64::INFINITY;
    let mut max_x = f64::NEG_INFINITY;
    let mut max_y = f64::NEG_INFINITY;
    for n in &nodes {
        min_x = min_x.min(n.x);
        min_y = min_y.min(n.y);
        max_x = max_x.max(n.x + n.width);
        max_y = max_y.max(n.y + n.height);
    }
    for b in &boundaries {
        min_x = min_x.min(b.x);
        min_y = min_y.min(b.y);
        max_x = max_x.max(b.x + b.width);
        max_y = max_y.max(b.y + b.height);
    }
    if !min_x.is_finite() {
        min_x = -200.0;
        min_y = -120.0;
        max_x = 200.0;
        max_y = 120.0;
    }

    SheetLayout {
        sheet_id: sheet.id.clone(),
        skeleton: sheet.skeleton,
        nodes,
        edges,
        boundaries,
        summaries,
        relationships,
        bounds_min_x: min_x - 60.0,
        bounds_min_y: min_y - 60.0,
        bounds_max_x: max_x + 60.0,
        bounds_max_y: max_y + 60.0,
        topic_count: sheet.topic_count(),
        word_count: sheet.word_count(),
    }
}

struct PlaceCtx<'a> {
    sheet: &'a Sheet,
    theme: &'a crate::themes::MindMapColorTheme,
    is_dark_host: bool,
    compact: bool,
    cache: &'a HashMap<String, MeasuredBox>,
    nodes: &'a mut Vec<LayoutNode>,
    edges: &'a mut Vec<LayoutEdge>,
}

impl<'a> PlaceCtx<'a> {
    fn branch_color(&self, topic: &Topic, branch_index: usize) -> String {
        if let Some(ref c) = topic.style.branch_color {
            return c.clone();
        }
        if self.sheet.options.rainbow {
            self.theme.rainbow[branch_index % self.theme.rainbow.len()].to_string()
        } else {
            self.theme.main_border.to_string()
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn push_node(
        &mut self,
        topic: &Topic,
        parent_id: Option<String>,
        depth: usize,
        branch_index: usize,
        side: i32,
        x: f64,
        y: f64,
        resolved_skeleton: Skeleton,
    ) {
        let m = self.cache.get(&topic.id).cloned().unwrap_or(MeasuredBox {
            w: 160.0,
            h: 42.0,
            font_size: 14.0,
            subtree_w: 160.0,
            subtree_h: 42.0,
        });
        let branch_col = self.branch_color(topic, branch_index);
        let (default_fill, default_border, default_text) = if depth == 0 {
            (
                self.theme.root_fill.to_string(),
                self.theme.root_border.to_string(),
                self.theme.root_text.to_string(),
            )
        } else if depth == 1 {
            if self.is_dark_host {
                (
                    "#3A2D2E".to_string(),
                    branch_col.clone(),
                    "#F1F1F3".to_string(),
                )
            } else {
                (
                    self.theme.main_fill.to_string(),
                    branch_col.clone(),
                    self.theme.main_text.to_string(),
                )
            }
        } else if self.is_dark_host {
            (
                "#2A2B2F".to_string(),
                branch_col.clone(),
                "#E8E8EC".to_string(),
            )
        } else {
            (
                self.theme.sub_fill.to_string(),
                branch_col.clone(),
                self.theme.sub_text.to_string(),
            )
        };

        let effective_fill = topic.style.fill.clone().unwrap_or(default_fill);
        let effective_border = topic.style.border.clone().unwrap_or(default_border);
        let effective_text = topic.style.text_color.clone().unwrap_or(default_text);
        let notes_preview = topic
            .notes
            .lines()
            .next()
            .unwrap_or("")
            .chars()
            .take(80)
            .collect();

        self.nodes.push(LayoutNode {
            id: topic.id.clone(),
            parent_id,
            depth,
            branch_index,
            side,
            x,
            y,
            width: m.w,
            height: m.h,
            resolved_skeleton,
            effective_fill,
            effective_border,
            effective_text,
            branch_color: branch_col,
            collapsed: topic.collapsed,
            child_count: topic.children.len(),
            has_source: topic.excerpt_id().is_some() || topic.document_id().is_some(),
            title: topic.title.clone(),
            labels: topic.labels.clone(),
            markers: topic.markers.clone(),
            notes_preview,
            equation: topic.equation.clone(),
            shape: topic.style.shape.clone(),
            font_size: m.font_size,
            bold: topic.style.bold.unwrap_or(depth == 0),
            italic: topic.style.italic.unwrap_or(false),
            underline: topic.style.underline.unwrap_or(false),
            strikethrough: topic.style.strikethrough.unwrap_or(false),
            text_alignment: topic
                .style
                .text_alignment
                .clone()
                .unwrap_or_else(|| if depth == 0 { "center" } else { "left" }.to_string()),
            border_width: topic
                .style
                .border_width
                .unwrap_or(if depth == 0 { 2.0 } else { 1.3 }),
            border_dash: topic
                .style
                .border_dash
                .clone()
                .unwrap_or_else(|| "solid".to_string()),
            fill_opacity: topic.style.fill_opacity.unwrap_or(1.0),
            task_progress: topic.task.as_ref().map(|t| t.progress),
        });
    }

    #[allow(clippy::too_many_arguments)]
    fn place_children(
        &mut self,
        parent: &Topic,
        depth: usize,
        branch_index: usize,
        parent_side: i32,
        px: f64,
        py: f64,
        pw: f64,
        ph: f64,
        inherited_skel: Skeleton,
    ) {
        if parent.collapsed || parent.children.is_empty() {
            return;
        }
        let skel = parent.skeleton.unwrap_or(inherited_skel);
        let h_gap = if self.compact { 32.0 } else { 44.0 };
        let v_gap = if self.compact { 12.0 } else { 18.0 };
        let tapered = self.sheet.tapered_default && skel.supports_tapered_branches();

        match skel {
            // 1. Balanced Mind Map / Clockwise / Counterclockwise (Root splits left & right)
            Skeleton::Mindmap | Skeleton::Clockwise | Skeleton::Counterclockwise if depth == 0 => {
                let n = parent.children.len();
                let mut right_indices = Vec::new();
                let mut left_indices = Vec::new();
                for i in 0..n {
                    let on_right = match skel {
                        Skeleton::Clockwise => i < n.div_ceil(2),
                        Skeleton::Counterclockwise => i >= n / 2,
                        _ => i % 2 == 0,
                    };
                    if on_right {
                        right_indices.push(i);
                    } else {
                        left_indices.push(i);
                    }
                }
                self.place_horizontal_side(
                    parent,
                    &right_indices,
                    depth,
                    1,
                    px,
                    py,
                    pw,
                    ph,
                    h_gap,
                    v_gap,
                    skel,
                    "bezier",
                    tapered,
                );
                self.place_horizontal_side(
                    parent,
                    &left_indices,
                    depth,
                    -1,
                    px,
                    py,
                    pw,
                    ph,
                    h_gap,
                    v_gap,
                    skel,
                    "bezier",
                    tapered,
                );
            }

            // 2. Horizontal Right / Left (Mindmap subtrees, Left/Right, Logic/LogicLeft, Bracket/BracketLeft, Matrix)
            Skeleton::Mindmap
            | Skeleton::Clockwise
            | Skeleton::Counterclockwise
            | Skeleton::Right
            | Skeleton::Left
            | Skeleton::Logic
            | Skeleton::LogicLeft
            | Skeleton::Bracket
            | Skeleton::BracketLeft
            | Skeleton::Matrix
            | Skeleton::MatrixColumn
            | Skeleton::TreeTable
            | Skeleton::TreeTableVertical => {
                let dir = match skel {
                    Skeleton::Left | Skeleton::LogicLeft | Skeleton::BracketLeft => -1,
                    Skeleton::Right | Skeleton::Logic | Skeleton::Bracket => 1,
                    _ => {
                        if parent_side == -1 {
                            -1
                        } else {
                            1
                        }
                    }
                };
                let edge_kind = match skel {
                    Skeleton::Bracket | Skeleton::BracketLeft => "brace",
                    Skeleton::Logic | Skeleton::LogicLeft => "ortho",
                    Skeleton::Matrix
                    | Skeleton::MatrixColumn
                    | Skeleton::TreeTable
                    | Skeleton::TreeTableVertical => "matrix",
                    _ => "bezier",
                };
                let indices: Vec<usize> = (0..parent.children.len()).collect();
                self.place_horizontal_side(
                    parent,
                    &indices,
                    depth,
                    dir,
                    px,
                    py,
                    pw,
                    ph,
                    h_gap,
                    v_gap,
                    skel,
                    edge_kind,
                    tapered,
                );
            }

            // 3. Tree Chart (Vertical indented list with crisp L-shaped trunk connectors — matches hero screenshot!)
            Skeleton::Tree | Skeleton::TreeLeft => {
                let dir = if skel == Skeleton::TreeLeft { -1.0 } else { 1.0 };
                let indent = if depth == 0 { 28.0 } else { 32.0 };
                let mut cur_y = py + ph + (if depth == 0 { 22.0 } else { 16.0 });
                let trunk_x = if dir > 0.0 {
                    px + 18.0
                } else {
                    px + pw - 18.0
                };

                for (i, child) in parent.children.iter().enumerate() {
                    let b_idx = if depth == 0 { i } else { branch_index };
                    let starts_boundary = self
                        .sheet
                        .boundaries
                        .iter()
                        .any(|b| b.topics.first().map(|s| s.as_str()) == Some(child.id.as_str()));
                    let ends_boundary = self
                        .sheet
                        .boundaries
                        .iter()
                        .any(|b| b.topics.last().map(|s| s.as_str()) == Some(child.id.as_str()));
                    if starts_boundary {
                        cur_y += 38.0;
                    }
                    let cm = self.cache.get(&child.id).cloned().unwrap();
                    let cx = if dir > 0.0 {
                        trunk_x + indent
                    } else {
                        trunk_x - indent - cm.w
                    };
                    let cy = cur_y;
                    let c_skel = child.skeleton.unwrap_or(skel);
                    self.push_node(child, Some(parent.id.clone()), depth + 1, b_idx, dir as i32, cx, cy, c_skel);

                    let start_pt = Point2D::new(trunk_x, py + ph);
                    let corner_pt = Point2D::new(trunk_x, cy + cm.h / 2.0);
                    let end_pt = Point2D::new(if dir > 0.0 { cx } else { cx + cm.w }, cy + cm.h / 2.0);
                    let col = self.branch_color(child, b_idx);
                    self.edges.push(LayoutEdge {
                        from_id: parent.id.clone(),
                        to_id: child.id.clone(),
                        kind: "tree".to_string(),
                        points: vec![start_pt, corner_pt, end_pt],
                        color: col,
                        width: child.style.line_width,
                        dash: child.style.branch_dash.clone().unwrap_or_else(|| "solid".to_string()),
                        tapered: false,
                    });

                    self.place_children(child, depth + 1, b_idx, dir as i32, cx, cy, cm.w, cm.h, c_skel);
                    cur_y += cm.subtree_h + v_gap + if ends_boundary { 18.0 } else { 0.0 };
                }
            }

            // 4. Organization Chart (Down / Up)
            Skeleton::Organization | Skeleton::OrganizationUp => {
                let up = skel == Skeleton::OrganizationUp;
                let total_w: f64 = parent
                    .children
                    .iter()
                    .map(|c| self.cache.get(&c.id).map(|m| m.subtree_w).unwrap_or(140.0))
                    .sum::<f64>()
                    + v_gap * (parent.children.len().saturating_sub(1)) as f64;
                let mut cur_x = px + pw / 2.0 - total_w / 2.0;

                for (i, child) in parent.children.iter().enumerate() {
                    let b_idx = if depth == 0 { i } else { branch_index };
                    let cm = self.cache.get(&child.id).cloned().unwrap();
                    let cx = cur_x + (cm.subtree_w - cm.w) / 2.0;
                    let cy = if up {
                        py - h_gap - cm.h
                    } else {
                        py + ph + h_gap
                    };
                    let c_skel = child.skeleton.unwrap_or(skel);
                    self.push_node(child, Some(parent.id.clone()), depth + 1, b_idx, if up { -1 } else { 1 }, cx, cy, c_skel);

                    let p0 = Point2D::new(px + pw / 2.0, if up { py } else { py + ph });
                    let mid_y = if up {
                        py - h_gap * 0.5
                    } else {
                        py + ph + h_gap * 0.5
                    };
                    let p1 = Point2D::new(p0.x, mid_y);
                    let p2 = Point2D::new(cx + cm.w / 2.0, mid_y);
                    let p3 = Point2D::new(cx + cm.w / 2.0, if up { cy + cm.h } else { cy });
                    let col = self.branch_color(child, b_idx);
                    self.edges.push(LayoutEdge {
                        from_id: parent.id.clone(),
                        to_id: child.id.clone(),
                        kind: "ortho".to_string(),
                        points: vec![p0, p1, p2, p3],
                        color: col,
                        width: child.style.line_width,
                        dash: child.style.branch_dash.clone().unwrap_or_else(|| "solid".to_string()),
                        tapered: false,
                    });

                    self.place_children(child, depth + 1, b_idx, if up { -1 } else { 1 }, cx, cy, cm.w, cm.h, c_skel);
                    cur_x += cm.subtree_w + v_gap;
                }
            }

            // 5. Timelines (Horizontal / Up / Down / Vertical)
            Skeleton::TimelineHorizontal
            | Skeleton::TimelineHorizontalUp
            | Skeleton::TimelineHorizontalDown => {
                let axis_y = py + ph / 2.0;
                let mut cur_x = px + pw + h_gap;
                for (i, child) in parent.children.iter().enumerate() {
                    let b_idx = if depth == 0 { i } else { branch_index };
                    let cm = self.cache.get(&child.id).cloned().unwrap();
                    let place_above = match skel {
                        Skeleton::TimelineHorizontalUp => true,
                        Skeleton::TimelineHorizontalDown => false,
                        _ => i % 2 == 0,
                    };
                    let cx = cur_x;
                    let cy = if place_above {
                        axis_y - 36.0 - cm.h
                    } else {
                        axis_y + 36.0
                    };
                    let c_skel = child.skeleton.unwrap_or(Skeleton::Tree);
                    self.push_node(child, Some(parent.id.clone()), depth + 1, b_idx, 1, cx, cy, c_skel);
                    let col = self.branch_color(child, b_idx);
                    self.edges.push(LayoutEdge {
                        from_id: parent.id.clone(),
                        to_id: child.id.clone(),
                        kind: "timeline".to_string(),
                        points: vec![
                            Point2D::new(px + pw, axis_y),
                            Point2D::new(cx + cm.w / 2.0, axis_y),
                            Point2D::new(cx + cm.w / 2.0, if place_above { cy + cm.h } else { cy }),
                        ],
                        color: col,
                        width: 2.2,
                        dash: "solid".to_string(),
                        tapered: false,
                    });
                    self.place_children(child, depth + 1, b_idx, 1, cx, cy, cm.w, cm.h, c_skel);
                    cur_x += cm.subtree_w.max(cm.w) + h_gap;
                }
            }

            Skeleton::TimelineVertical => {
                let axis_x = px + pw / 2.0;
                let mut cur_y = py + ph + 36.0;
                for (i, child) in parent.children.iter().enumerate() {
                    let b_idx = if depth == 0 { i } else { branch_index };
                    let cm = self.cache.get(&child.id).cloned().unwrap();
                    let on_right = i % 2 == 0;
                    let cx = if on_right {
                        axis_x + 42.0
                    } else {
                        axis_x - 42.0 - cm.w
                    };
                    let cy = cur_y;
                    let c_skel = child.skeleton.unwrap_or(if on_right { Skeleton::Logic } else { Skeleton::LogicLeft });
                    self.push_node(child, Some(parent.id.clone()), depth + 1, b_idx, if on_right { 1 } else { -1 }, cx, cy, c_skel);
                    let col = self.branch_color(child, b_idx);
                    self.edges.push(LayoutEdge {
                        from_id: parent.id.clone(),
                        to_id: child.id.clone(),
                        kind: "timeline".to_string(),
                        points: vec![
                            Point2D::new(axis_x, py + ph),
                            Point2D::new(axis_x, cy + cm.h / 2.0),
                            Point2D::new(if on_right { cx } else { cx + cm.w }, cy + cm.h / 2.0),
                        ],
                        color: col,
                        width: 2.2,
                        dash: "solid".to_string(),
                        tapered: false,
                    });
                    self.place_children(child, depth + 1, b_idx, if on_right { 1 } else { -1 }, cx, cy, cm.w, cm.h, c_skel);
                    cur_y += cm.subtree_h + v_gap + 12.0;
                }
            }

            // 6. Fishbone (Left / Right diagonal ribs)
            Skeleton::FishboneLeft | Skeleton::FishboneRight => {
                let spine_dir = if skel == Skeleton::FishboneRight { 1.0 } else { -1.0 };
                let spine_y = py + ph / 2.0;
                let mut cur_x = if spine_dir > 0.0 {
                    px + pw + 56.0
                } else {
                    px - 56.0
                };
                for (i, child) in parent.children.iter().enumerate() {
                    let b_idx = if depth == 0 { i } else { branch_index };
                    let cm = self.cache.get(&child.id).cloned().unwrap();
                    let above = i % 2 == 0;
                    let rib_anchor_x = cur_x;
                    let cx = if spine_dir > 0.0 {
                        rib_anchor_x + 34.0
                    } else {
                        rib_anchor_x - 34.0 - cm.w
                    };
                    let cy = if above {
                        spine_y - 54.0 - cm.h
                    } else {
                        spine_y + 54.0
                    };
                    let c_skel = child.skeleton.unwrap_or(if spine_dir > 0.0 { Skeleton::Logic } else { Skeleton::LogicLeft });
                    self.push_node(child, Some(parent.id.clone()), depth + 1, b_idx, spine_dir as i32, cx, cy, c_skel);
                    let col = self.branch_color(child, b_idx);
                    self.edges.push(LayoutEdge {
                        from_id: parent.id.clone(),
                        to_id: child.id.clone(),
                        kind: "fishbone".to_string(),
                        points: vec![
                            Point2D::new(if spine_dir > 0.0 { px + pw } else { px }, spine_y),
                            Point2D::new(rib_anchor_x, spine_y),
                            Point2D::new(if spine_dir > 0.0 { cx } else { cx + cm.w }, cy + cm.h / 2.0),
                        ],
                        color: col,
                        width: 2.0,
                        dash: "solid".to_string(),
                        tapered,
                    });
                    self.place_children(child, depth + 1, b_idx, spine_dir as i32, cx, cy, cm.w, cm.h, c_skel);
                    cur_x += spine_dir * (cm.subtree_w.max(cm.w) + h_gap * 0.7);
                }
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn place_horizontal_side(
        &mut self,
        parent: &Topic,
        indices: &[usize],
        depth: usize,
        dir: i32,
        px: f64,
        py: f64,
        pw: f64,
        ph: f64,
        h_gap: f64,
        v_gap: f64,
        skel: Skeleton,
        edge_kind: &str,
        tapered: bool,
    ) {
        if indices.is_empty() {
            return;
        }
        let total_h: f64 = indices
            .iter()
            .map(|&i| {
                self.cache
                    .get(&parent.children[i].id)
                    .map(|m| m.subtree_h)
                    .unwrap_or(42.0)
            })
            .sum::<f64>()
            + v_gap * (indices.len().saturating_sub(1)) as f64;
        let mut cur_y = py + ph / 2.0 - total_h / 2.0;

        for &i in indices {
            let child = &parent.children[i];
            let b_idx = if depth == 0 { i } else { i };
            let cm = self.cache.get(&child.id).cloned().unwrap();
            let cx = if dir > 0 {
                px + pw + h_gap
            } else {
                px - h_gap - cm.w
            };
            let cy = cur_y + (cm.subtree_h - cm.h) / 2.0;
            let c_skel = child.skeleton.unwrap_or(skel);
            self.push_node(child, Some(parent.id.clone()), depth + 1, b_idx, dir, cx, cy, c_skel);

            let p0 = Point2D::new(if dir > 0 { px + pw } else { px }, py + ph / 2.0);
            let p3 = Point2D::new(if dir > 0 { cx } else { cx + cm.w }, cy + cm.h / 2.0);
            let mid_x = (p0.x + p3.x) / 2.0;
            let pts = match edge_kind {
                "ortho" | "matrix" => vec![
                    p0,
                    Point2D::new(mid_x, p0.y),
                    Point2D::new(mid_x, p3.y),
                    p3,
                ],
                _ => vec![
                    p0,
                    Point2D::new(mid_x, p0.y),
                    Point2D::new(mid_x, p3.y),
                    p3,
                ],
            };
            let col = self.branch_color(child, b_idx);
            self.edges.push(LayoutEdge {
                from_id: parent.id.clone(),
                to_id: child.id.clone(),
                kind: edge_kind.to_string(),
                points: pts,
                color: col,
                width: child.style.line_width,
                dash: child
                    .style
                    .branch_dash
                    .clone()
                    .unwrap_or_else(|| "solid".to_string()),
                tapered: tapered && depth == 0,
            });

            self.place_children(child, depth + 1, b_idx, dir, cx, cy, cm.w, cm.h, c_skel);
            cur_y += cm.subtree_h + v_gap;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
}
