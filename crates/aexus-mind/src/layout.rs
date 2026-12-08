use crate::image_asset::TopicImage;
use crate::model::{Point2D, Sheet, Skeleton, Topic};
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
    pub bounds_min_x: f64,
    pub bounds_min_y: f64,
    pub bounds_max_x: f64,
    pub bounds_max_y: f64,
    pub topic_count: usize,
    pub word_count: usize,
}

#[derive(Clone, Copy, Default)]
struct Rect {
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,
}

impl Rect {
    fn centered(w: f64, h: f64) -> Self {
        Self {
            left: -w * 0.5,
            right: w * 0.5,
            top: -h * 0.5,
            bottom: h * 0.5,
        }
    }
    fn width(self) -> f64 {
        self.right - self.left
    }
    fn height(self) -> f64 {
        self.bottom - self.top
    }
    fn mid_x(self) -> f64 {
        (self.left + self.right) * 0.5
    }
    fn mid_y(self) -> f64 {
        (self.top + self.bottom) * 0.5
    }
    fn offset(self, p: Point2D) -> Self {
        Self {
            left: self.left + p.x,
            right: self.right + p.x,
            top: self.top + p.y,
            bottom: self.bottom + p.y,
        }
    }
    fn union(self, other: Self) -> Self {
        Self {
            left: self.left.min(other.left),
            right: self.right.max(other.right),
            top: self.top.min(other.top),
            bottom: self.bottom.max(other.bottom),
        }
    }
    fn pad(self, pad: f64) -> Self {
        Self {
            left: self.left - pad,
            right: self.right + pad,
            top: self.top - pad,
            bottom: self.bottom + pad,
        }
    }
}

fn approximate_advance(c: char) -> f64 {
    match c {
        '\u{0300}'..='\u{036f}' | '\u{fe00}'..='\u{fe0f}' | '\u{200d}' => 0.0,
        'i' | 'l' | 'I' | '.' | ',' | '!' | ' ' => 0.30,
        'M' | 'W' | 'm' | 'w' => 0.85,
        c if c.is_ascii() => 0.56,
        c if (c as u32) < 0x2e80 => 0.64,
        _ => 1.0,
    }
}

fn text_width(text: &str, size: f64) -> f64 {
    text.chars().map(approximate_advance).sum::<f64>() * size
}

fn fullwidth(c: char) -> bool {
    matches!(c as u32, 0x3000..=0x303F | 0x3400..=0x4DBF | 0x4E00..=0x9FFF |
        0xF900..=0xFAFF | 0xFF01..=0xFF60 | 0x20000..=0x2FA1F | 0x30000..=0x323AF)
}

// Advances from the system typeface's 15 pt text instance, U+0020 through U+007E,
// in units of 1/2048 em, including its nominal-size tracking (SFNS hmtx/trak).
const REGULAR_15: [u16; 95] = [
    544, 605, 946, 1258, 1258, 1863, 1425, 576, 750, 750, 934, 1258, 576, 934, 576, 592, 1258, 918,
    1204, 1252, 1286, 1234, 1272, 1134, 1276, 1272, 576, 576, 1258, 1258, 1258, 1018, 1848, 1348,
    1314, 1434, 1456, 1188, 1140, 1497, 1488, 516, 1070, 1317, 1131, 1758, 1488, 1548, 1269, 1548,
    1306, 1273, 1266, 1478, 1348, 1950, 1358, 1310, 1323, 750, 592, 750, 1258, 1163, 992, 1098,
    1226, 1114, 1226, 1138, 709, 1216, 1173, 474, 473, 1080, 486, 1750, 1163, 1178, 1218, 1216,
    748, 1040, 712, 1163, 1078, 1554, 1042, 1080, 1072, 750, 498, 750, 1258,
];
const SEMIBOLD_15: [u16; 95] = [
    512, 667, 1071, 1315, 1315, 2014, 1470, 645, 814, 814, 951, 1315, 645, 951, 645, 633, 1333,
    983, 1258, 1309, 1345, 1296, 1336, 1182, 1351, 1336, 645, 645, 1315, 1315, 1315, 1079, 1860,
    1428, 1363, 1469, 1484, 1224, 1174, 1516, 1544, 585, 1156, 1386, 1168, 1802, 1523, 1568, 1321,
    1568, 1362, 1325, 1302, 1509, 1413, 2007, 1427, 1382, 1342, 814, 633, 814, 1315, 1223, 992,
    1150, 1277, 1152, 1277, 1178, 772, 1265, 1233, 529, 528, 1160, 543, 1835, 1223, 1217, 1268,
    1268, 822, 1099, 779, 1223, 1134, 1653, 1119, 1154, 1109, 814, 553, 814, 1315,
];

// 12 pt medium is the system face used by the native relationship label.
const MEDIUM_12: [u16; 95] = [
    560, 668, 1040, 1318, 1318, 1970, 1480, 643, 814, 814, 975, 1318, 643, 975, 643, 644, 1327,
    983, 1263, 1313, 1348, 1297, 1336, 1190, 1346, 1336, 643, 643, 1318, 1318, 1318, 1080, 1886,
    1420, 1371, 1483, 1502, 1238, 1189, 1538, 1548, 583, 1145, 1384, 1181, 1812, 1538, 1590, 1327,
    1590, 1366, 1331, 1316, 1526, 1412, 2010, 1425, 1378, 1365, 814, 644, 814, 1318, 1225, 1024,
    1156, 1283, 1165, 1283, 1190, 773, 1273, 1235, 533, 533, 1152, 547, 1824, 1225, 1230, 1275,
    1274, 817, 1101, 778, 1225, 1138, 1636, 1112, 1149, 1123, 814, 558, 814, 1318,
];

fn line_advance(line: &str, size: f64, han_scale: Option<f64>, ascii: Option<&[u16; 95]>) -> f64 {
    line.trim_end_matches('\r')
        .chars()
        .map(|c| {
            if fullwidth(c) {
                han_scale.unwrap_or(1.)
            } else if let (Some(metrics), ' '..='~') = (ascii, c) {
                f64::from(metrics[c as usize - 32]) / 2048.
            } else {
                approximate_advance(c)
            }
        })
        .sum::<f64>()
        * size
}

fn relationship_label_size(title: &str) -> Option<(f64, f64)> {
    if title.is_empty() {
        return None;
    }
    let mut width = 0f64;
    let mut height = 0.;
    let han = system_han_scale(12.);
    // SFNS hhea ascender 1980, descender -432, leading 0, UPEM 2048.
    let line_height = ((1980.0_f64 + 432.) * 12. / 2048.).ceil();
    for line in title.split('\n') {
        width = width.max(line_advance(line, 12., han, Some(&MEDIUM_12)));
        height += line_height;
    }
    Some((width, height))
}

fn ascii_metrics(topic: &Topic, depth: usize, central: bool) -> Option<&'static [u16; 95]> {
    let weight = topic
        .style
        .font_weight
        .as_deref()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    match weight.as_str() {
        "normal" | "regular" => Some(&REGULAR_15),
        "semibold" => Some(&SEMIBOLD_15),
        "" => match topic.style.bold {
            Some(true) => None,
            Some(false) => Some(&REGULAR_15),
            None if central => None,
            None if depth == 1 => Some(&SEMIBOLD_15),
            None => Some(&REGULAR_15),
        },
        _ => None,
    }
}

// CoreText scales the system Han fallback with the optical size of the surrounding text.
fn system_han_scale(size: f64) -> Option<f64> {
    const METRICS: [(f64, f64); 13] = [
        (8., 7.953),
        (12., 11.918),
        (15., 14.883),
        (18., 17.842),
        (19., 18.834),
        (20., 19.154),
        (21., 20.053),
        (22., 20.945),
        (24., 22.850),
        (28., 26.658),
        (32., 30.346),
        (48., 45.293),
        (144., 135.880),
    ];
    for pair in METRICS.windows(2) {
        let [(low, lo), (high, hi)] = [pair[0], pair[1]];
        if size <= high {
            let advance = lo + (hi - lo) * (size - low) / (high - low);
            return Some(advance / size);
        }
    }
    None
}

fn measure(
    topic: &Topic,
    title: &str,
    central: bool,
    depth: usize,
    image: Option<TopicImage>,
    sheet_font: Option<&str>,
) -> (Rect, f64, Option<f64>) {
    let font = topic
        .style
        .font_size
        .filter(|s| s.is_finite())
        .unwrap_or(if central { 22.0 } else { 15.0 })
        .clamp(8.0, 144.0);
    let system_font = topic
        .style
        .font_name
        .as_deref()
        .or(sheet_font)
        .is_none_or(|s| s.trim().is_empty());
    let han_scale = system_font.then(|| system_han_scale(font)).flatten();
    let title_width_scale = han_scale.filter(|_| {
        title.chars().any(fullwidth)
            && title
                .chars()
                .all(|c| fullwidth(c) || c == '\n' || c == '\r')
    });
    let ascii = if system_font && font == 15. && topic.style.italic != Some(true) {
        ascii_metrics(topic, depth, central)
    } else {
        None
    };
    let fixed = topic
        .style
        .fixed_width
        .filter(|w| w.is_finite() && *w > 0.0)
        .map(|w| w.clamp(48.0, 1200.0));
    let pad_x = if central { 24.0 } else { 15.0 };
    let pad_y = if central { 14.0 } else { 9.0 };
    let has_attachment = ["attachmentName", "attachmentResource"].iter().any(|key| {
        topic
            .native_fields
            .get(*key)
            .and_then(|value| value.as_str())
            .is_some_and(|name| !name.trim().is_empty())
    });
    let details = (!topic.notes.is_empty()) as usize
        + topic
            .link
            .as_deref()
            .is_some_and(|link| !link.trim().is_empty()) as usize
        + has_attachment as usize;
    let has_sticker = topic
        .sticker
        .as_deref()
        .is_some_and(|sticker| !sticker.trim().is_empty());
    let marker_width = (topic.markers.len().min(8) * 16) as f64;
    let non_marker_width = if details > 0 {
        (details * 16 + 2) as f64
    } else {
        0.0
    } + if topic.task.is_some() { 18.0 } else { 0.0 }
        + if has_sticker { 38.0 } else { 0.0 };
    let mut stacked_markers = 0.0;
    let mut assets = non_marker_width + marker_width;
    let limit = if let Some(w) = fixed {
        let inner = if let Some(media) = image.filter(|i| i.horizontal()) {
            w - pad_x - 8.0 - media.width - 8.0
        } else {
            w - 2.0 * pad_x
        };
        let remaining = (inner - non_marker_width).max(24.0);
        if marker_width > 0.0 && remaining - marker_width < 72.0 {
            let per_row = ((remaining + 2.0) / 15.0).floor().max(1.0) as usize;
            stacked_markers = topic.markers.len().min(8).div_ceil(per_row) as f64 * 16.0 + 2.0;
            assets = non_marker_width;
            remaining
        } else {
            (remaining - marker_width).max(24.0)
        }
    } else {
        (font * 14.5).max(if central { 320.0 } else { 260.0 })
    };
    let mut widest: f64 = 0.0;
    let mut count = 0;
    for line in title.split('\n') {
        let raw = line_advance(line, font, han_scale, ascii);
        let lines = (raw / limit).ceil().max(1.0) as usize;
        let balanced = fixed.is_none() && (2..=4).contains(&lines) && raw % limit < limit * 0.55;
        let width = if balanced {
            (raw / lines as f64).max(limit * 0.82)
        } else {
            raw.min(limit)
        };
        widest = widest.max(width);
        count += lines;
    }
    // Native labels occupy a separate row. Only the title and inline accessories
    // participate in the column width. Round before adding the 6 pt safety buffer.
    let title_width = if title.is_empty() {
        0.
    } else {
        widest.ceil() + 6.
    };
    let mut content_width = title_width + assets;
    let measured_title_height =
        font * 1.32 * count.min(8) as f64 + if count > 8 { 18.0 } else { 0.0 };
    let mut content_height =
        (measured_title_height + stacked_markers).max(if has_sticker { 36.0 } else { 0.0 })
            + if topic.labels.is_empty() { 0.0 } else { 19.0 }
            + if topic.equation.as_ref().is_some_and(|s| !s.is_empty()) {
                font + 8.0
            } else {
                0.0
            }
            + if topic.task.as_ref().is_some_and(|t| {
                t.progress > 0 || t.start.is_some() || t.due.is_some() || !t.assignee.is_empty()
            }) {
                18.0
            } else {
                0.0
            };
    if let Some(media) = image {
        if media.horizontal() {
            content_width += media.width + 8.0;
            content_height = content_height.max(media.height);
        } else {
            content_width = content_width.max(media.width);
            content_height += media.height + 8.0;
        }
    }
    let width =
        fixed.unwrap_or((content_width + 2.0 * pad_x).max(if central { 144.0 } else { 82.0 }));
    let h = content_height + 2.0 * pad_y;
    (
        Rect::centered(
            width.ceil(),
            h.max(if central { 54.0 } else { 34.0 }).ceil(),
        ),
        font,
        title_width_scale,
    )
}

struct Node<'a> {
    topic: &'a Topic,
    parent: Option<usize>,
    children: Vec<usize>,
    title: String,
    depth: usize,
    branch: usize,
    leaves: usize,
    mode: Skeleton,
    side: i32,
    frame: Rect,
    envelope: Rect,
    font: f64,
    title_width_scale: Option<f64>,
    image: Option<TopicImage>,
    offset: Point2D,
    center: Point2D,
    cell: Option<Rect>,
    table: usize,
    table_depth: usize,
}

fn finite(point: Option<Point2D>) -> Option<Point2D> {
    point.filter(|p| p.x.is_finite() && p.y.is_finite())
}

fn split_point(nodes: &[Node<'_>], owner: usize, balance: bool) -> usize {
    let children = &nodes[owner].children;
    let mid = children.len().div_ceil(2);
    if !balance || children.len() < 2 {
        return mid;
    }
    let total = nodes[owner].leaves;
    let mut prefix = 0;
    (1..children.len())
        .min_by_key(|&i| {
            prefix += nodes[children[i - 1]].leaves;
            (total.abs_diff(2 * prefix), i.abs_diff(mid))
        })
        .unwrap_or(mid)
}

fn numbering(index: usize, depth: usize, style: Option<&str>) -> String {
    let n = index + 1;
    match style.unwrap_or("decimal") {
        "none" => String::new(),
        "alpha" | "A.a" => {
            let mut k = n;
            let mut digits = Vec::new();
            while k > 0 {
                k -= 1;
                digits.push((if depth % 2 == 1 { b'A' } else { b'a' } + (k % 26) as u8) as char);
                k /= 26;
            }
            digits.into_iter().rev().collect()
        }
        "roman" | "I.i" if n <= 3999 => {
            let mut remaining = n;
            let mut out = String::new();
            for (v, s) in [
                (1000, "M"),
                (900, "CM"),
                (500, "D"),
                (400, "CD"),
                (100, "C"),
                (90, "XC"),
                (50, "L"),
                (40, "XL"),
                (10, "X"),
                (9, "IX"),
                (5, "V"),
                (4, "IV"),
                (1, "I"),
            ] {
                while remaining >= v {
                    remaining -= v;
                    out.push_str(s);
                }
            }
            if depth % 2 == 1 {
                out
            } else {
                out.to_lowercase()
            }
        }
        _ => n.to_string(),
    }
}

fn collect<'a>(sheet: &'a Sheet, resources: Option<&HashMap<String, String>>) -> Vec<Node<'a>> {
    let mut nodes: Vec<Node<'_>> = Vec::new();
    let mut pending = Vec::new();
    for t in sheet.floating.iter().rev() {
        pending.push((t, None::<usize>, 0, 0, String::new()));
    }
    pending.push((&sheet.root, None, 0, 0, String::new()));
    while let Some((t, parent, depth, branch, prefix)) = pending.pop() {
        let i = nodes.len();
        let mut title = match t.style.text_case.as_deref() {
            Some("uppercase") | Some("upper") => t.title.to_uppercase(),
            Some("lowercase") | Some("lower") => t.title.to_lowercase(),
            _ => t.title.clone(),
        };
        if !prefix.is_empty() {
            title = format!("{prefix}  {title}");
        }
        let fixed = t
            .style
            .fixed_width
            .filter(|w| w.is_finite() && *w > 0.0)
            .map(|w| w.clamp(48.0, 1200.0));
        let image = TopicImage::from_topic(t, resources).map(|i| i.fit_side(fixed));
        let (frame, font, title_width_scale) = measure(
            t,
            &title,
            i == 0,
            depth,
            image,
            sheet.global_font.as_deref(),
        );
        nodes.push(Node {
            topic: t,
            title,
            parent,
            children: Vec::new(),
            depth,
            branch,
            leaves: 1,
            mode: t.skeleton.unwrap_or(if i == 0 {
                sheet.skeleton
            } else {
                Skeleton::Right
            }),
            frame,
            font,
            title_width_scale,
            image,
            envelope: frame,
            side: 0,
            offset: Point2D::new(0.0, 0.0),
            center: Point2D::new(0.0, 0.0),
            cell: None,
            table: i,
            table_depth: 0,
        });
        if let Some(p) = parent {
            nodes[p].children.push(i);
        }
        if !t.collapsed {
            for (j, child) in t.children.iter().enumerate().rev() {
                let mut label = String::new();
                if sheet.options.numbering {
                    let part = numbering(j, depth + 1, sheet.numbering_style.as_deref());
                    if !part.is_empty() {
                        label = if prefix.is_empty() {
                            part
                        } else {
                            format!("{prefix}.{part}")
                        };
                    }
                }
                pending.push((
                    child,
                    Some(i),
                    depth + 1,
                    if parent.is_none() { j } else { branch },
                    label,
                ));
            }
        }
    }
    for i in (0..nodes.len()).rev() {
        nodes[i].leaves = nodes[i]
            .children
            .iter()
            .map(|&j| nodes[j].leaves)
            .sum::<usize>()
            .max(1);
    }
    for i in 0..nodes.len() {
        use Skeleton::*;
        let mode = nodes[i].mode;
        let split = split_point(&nodes, i, mode == Mindmap && sheet.options.auto_balance);
        for order in 0..nodes[i].children.len() {
            let j = nodes[i].children[order];
            let (inherited, side) = match mode {
                Clockwise | Counterclockwise | Mindmap => {
                    let right = (order < split) != (mode == Counterclockwise);
                    if right {
                        (Right, 1)
                    } else {
                        (Left, -1)
                    }
                }
                FishboneLeft | MatrixColumn => (Right, 1),
                FishboneRight => (Left, -1),
                TimelineVertical if order % 2 == 1 => (Left, -1),
                TimelineVertical => (Right, 1),
                TimelineHorizontalUp => (OrganizationUp, -1),
                TimelineHorizontal if order % 2 == 1 => (OrganizationUp, -1),
                Matrix | TimelineHorizontal | TimelineHorizontalDown => (Organization, 1),
                Left | LogicLeft | BracketLeft | TreeLeft | OrganizationUp => (mode, -1),
                _ => (mode, 1),
            };
            nodes[j].mode = nodes[j].topic.skeleton.unwrap_or(inherited);
            nodes[j].side = side;
            if matches!(mode, TreeTable | TreeTableVertical) && nodes[j].mode == mode {
                nodes[j].table = nodes[i].table;
                nodes[j].table_depth = nodes[i].table_depth + 1;
            }
        }
    }
    nodes
}

fn band(
    nodes: &mut [Node<'_>],
    ids: &[usize],
    parent: Rect,
    right: bool,
    level: f64,
    gap: f64,
    aligned: bool,
) {
    if ids.is_empty() {
        return;
    }
    let span =
        ids.iter().map(|&j| nodes[j].envelope.height()).sum::<f64>() + gap * (ids.len() - 1) as f64;
    let backward = ids
        .iter()
        .map(|&j| {
            let n = &nodes[j];
            if right {
                n.frame.left - n.envelope.left
            } else {
                n.envelope.right - n.frame.right
            }
        })
        .fold(0.0, f64::max);
    let mut y = -span / 2.0;
    for &j in ids {
        let n = &mut nodes[j];
        let b = n.envelope;
        let x = match (right, aligned) {
            (true, true) => parent.right + level + backward - n.frame.left,
            (false, true) => parent.left - level - backward - n.frame.right,
            (true, false) => parent.right + level - b.left,
            (false, false) => parent.left - level - b.right,
        };
        n.offset = Point2D::new(x, y - b.top);
        y += b.height() + gap;
    }
}

fn grid(nodes: &mut [Node<'_>], ids: &[usize], frame: Rect, transpose: bool, gap: f64, level: f64) {
    if ids.is_empty() {
        return;
    }
    let short = (ids.len() as f64).sqrt().ceil() as usize;
    let long = ids.len().div_ceil(short);
    let (cols, rows) = if transpose {
        (long, short)
    } else {
        (short, long)
    };
    let index = |i: usize| {
        if transpose {
            (i / rows, i % rows)
        } else {
            (i % cols, i / cols)
        }
    };
    let mut left = vec![0.0_f64; cols];
    let mut right = left.clone();
    let mut up = vec![0.0_f64; rows];
    let mut down = up.clone();
    for (i, &j) in ids.iter().enumerate() {
        let (c, r) = index(i);
        let b = nodes[j].envelope;
        left[c] = left[c].max(-b.left);
        right[c] = right[c].max(b.right);
        up[r] = up[r].max(nodes[j].frame.top - b.top);
        down[r] = down[r].max(b.bottom - nodes[j].frame.top);
    }
    let pad = (gap * 0.85).max(16.0);
    let widths: Vec<_> = (0..cols).map(|c| left[c] + right[c] + 2.0 * pad).collect();
    let heights: Vec<_> = (0..rows)
        .map(|r| up[r] + down[r] + 2.0 * pad + 10.0)
        .collect();
    let prefixes = |sizes: &[f64], mut pos: f64| -> Vec<f64> {
        sizes
            .iter()
            .map(|s| {
                let current = pos;
                pos += s;
                current
            })
            .collect()
    };
    let x = prefixes(
        &widths,
        if transpose {
            frame.right + level * 1.2
        } else {
            -widths.iter().sum::<f64>() / 2.0
        },
    );
    let y = prefixes(
        &heights,
        if transpose {
            -heights.iter().sum::<f64>() / 2.0
        } else {
            frame.bottom + level * 1.2
        },
    );
    for (i, &j) in ids.iter().enumerate() {
        let (c, r) = index(i);
        let p = Point2D::new(
            x[c] + pad + left[c],
            y[r] + pad + up[r] - nodes[j].frame.top,
        );
        nodes[j].offset = p;
        nodes[j].cell = Some(Rect {
            left: x[c] - p.x,
            right: x[c] + widths[c] - p.x,
            top: y[r] - p.y,
            bottom: y[r] + heights[r] - p.y,
        });
    }
}

fn table(
    nodes: &mut [Node<'_>],
    owner: usize,
    ids: &[usize],
    vertical: bool,
    widths: &HashMap<(usize, usize), f64>,
    pad: f64,
) {
    let n = &nodes[owner];
    let mode = n.mode;
    let width = widths[&(n.table, n.table_depth)];
    let next = widths
        .get(&(n.table, n.table_depth + 1))
        .copied()
        .unwrap_or(width);
    let transverse = |b: Rect| if vertical { b.width() } else { b.height() };
    let size = |n: &Node<'_>| transverse(n.envelope) + if n.mode == mode { 0.0 } else { pad * 2.0 };
    let total: f64 = ids.iter().map(|&j| size(&nodes[j])).sum();
    let span = (transverse(n.frame) + 2.0 * pad).max(total);
    nodes[owner].cell = Some(if vertical {
        Rect::centered(span, width)
    } else {
        Rect::centered(width, span)
    });
    let mut cursor = -total / 2.0;
    for &j in ids {
        let n = &mut nodes[j];
        let b = n.envelope;
        let span = size(n);
        let nested = n.mode == mode;
        let sideways =
            cursor + if nested { 0.0 } else { pad } - if vertical { b.left } else { b.top };
        let extent = if vertical { b.height() } else { b.width() };
        let step = if nested {
            next
        } else {
            next.max(extent + 2.0 * pad)
        };
        let advance = if nested {
            (width + step) * 0.5
        } else {
            width * 0.5 + (step - extent) * 0.5 - if vertical { b.top } else { b.left }
        };
        let p = if vertical {
            Point2D::new(sideways, advance)
        } else {
            Point2D::new(advance, sideways)
        };
        n.offset = p;
        if !nested {
            let cell = if vertical {
                Rect {
                    left: cursor,
                    right: cursor + span,
                    top: width / 2.0,
                    bottom: width / 2.0 + step,
                }
            } else {
                Rect {
                    left: width / 2.0,
                    right: width / 2.0 + step,
                    top: cursor,
                    bottom: cursor + span,
                }
            };
            n.cell = Some(cell.offset(Point2D::new(-p.x, -p.y)));
        }
        cursor += span;
    }
}

fn solve(nodes: &mut [Node<'_>], sheet: &Sheet) {
    use Skeleton::*;
    let (gap, level): (f64, f64) = if sheet.options.compact {
        (13.0, 32.0)
    } else {
        (24.0, 54.0)
    };
    let mut reserves: HashMap<&str, (f64, f64)> = HashMap::new();
    for b in &sheet.boundaries {
        if b.fixed_rect().is_some() {
            continue;
        }
        if let Some(first) = b.topics.first() {
            let h: f64 = if b.title.trim().is_empty() {
                12.0
            } else {
                30.0
            };
            let r = reserves.entry(first).or_default();
            r.0 = r.0.max(h);
        }
        if let Some(last) = b.topics.last() {
            reserves.entry(last).or_default().1 = 12.0;
        }
    }
    let pad = (gap * 0.55).max(8.0);
    let mut widths: HashMap<(usize, usize), f64> = HashMap::new();
    for n in nodes
        .iter()
        .filter(|n| matches!(n.mode, TreeTable | TreeTableVertical))
    {
        let size = |r: Rect| {
            if n.mode == TreeTableVertical {
                r.height()
            } else {
                r.width()
            }
        };
        let w = widths.entry((n.table, n.table_depth)).or_default();
        *w = w.max(size(n.frame) + 2.0 * pad);
        for &j in &n.children {
            let w = widths.entry((n.table, n.table_depth + 1)).or_default();
            *w = w.max(size(nodes[j].frame) + 2.0 * pad);
        }
    }
    for i in (0..nodes.len()).rev() {
        let ids = nodes[i].children.clone();
        let f = nodes[i].frame;
        let mode = nodes[i].mode;
        match mode {
            Mindmap | Clockwise | Counterclockwise => {
                let split = split_point(nodes, i, mode == Mindmap && sheet.options.auto_balance);
                let mut suffix = ids[split..].to_vec();
                if i == 0 || mode != Mindmap {
                    suffix.reverse();
                }
                let g = if i == 0 && !sheet.options.compact {
                    gap.max((f.height() * 1.25).min(level * 2.0))
                } else {
                    gap
                };
                band(
                    nodes,
                    &ids[..split],
                    f,
                    mode != Counterclockwise,
                    level,
                    g,
                    false,
                );
                band(nodes, &suffix, f, mode == Counterclockwise, level, g, false);
            }
            Right | Left | Logic | LogicLeft | Bracket | BracketLeft => {
                let bracket = matches!(mode, Bracket | BracketLeft);
                let logic = matches!(mode, Logic | LogicLeft);
                let d = if bracket {
                    level * 0.90
                } else if logic {
                    level * 1.45
                } else {
                    level
                };
                let g = if bracket {
                    gap * 0.55
                } else if logic {
                    gap * 1.05
                } else {
                    gap
                };
                band(
                    nodes,
                    &ids,
                    f,
                    matches!(mode, Right | Logic | Bracket),
                    d,
                    g,
                    logic || bracket,
                );
                if logic && !ids.is_empty() {
                    let center =
                        (nodes[ids[0]].offset.y + nodes[*ids.last().unwrap()].offset.y) / 2.0;
                    for &j in &ids {
                        nodes[j].offset.y -= center;
                    }
                }
            }
            Tree | TreeLeft => {
                let left = mode == TreeLeft;
                let backward = ids
                    .iter()
                    .map(|&j| {
                        let n = &nodes[j];
                        if left {
                            n.envelope.right - n.frame.right
                        } else {
                            n.frame.left - n.envelope.left
                        }
                    })
                    .fold(0.0, f64::max);
                let mut y = f.bottom + gap;
                for &j in &ids {
                    let n = &mut nodes[j];
                    let indent = level * 0.72 + backward;
                    n.offset = Point2D::new(
                        if left {
                            f.right - indent - n.frame.right
                        } else {
                            f.left + indent - n.frame.left
                        },
                        y - n.envelope.top,
                    );
                    y += n.envelope.height() + gap;
                }
            }
            Organization | OrganizationUp => {
                let up = mode == OrganizationUp;
                let g = gap * 1.25;
                let width = ids.iter().map(|&j| nodes[j].envelope.width()).sum::<f64>()
                    + g * ids.len().saturating_sub(1) as f64;
                let backward = ids
                    .iter()
                    .map(|&j| {
                        let n = &nodes[j];
                        if up {
                            n.envelope.bottom - n.frame.bottom
                        } else {
                            n.frame.top - n.envelope.top
                        }
                    })
                    .fold(0.0, f64::max);
                let mut x = -width / 2.0;
                for &j in &ids {
                    let n = &mut nodes[j];
                    n.offset = Point2D::new(
                        x - n.envelope.left,
                        if up {
                            f.top - level * 1.15 - backward - n.frame.bottom
                        } else {
                            f.bottom + level * 1.15 + backward - n.frame.top
                        },
                    );
                    x += n.envelope.width() + g;
                }
            }
            TimelineHorizontal
            | TimelineHorizontalDown
            | TimelineHorizontalUp
            | TimelineVertical => {
                let v = mode == TimelineVertical;
                let station = (gap * 1.5).max(level * 0.75);
                let clearance =
                    (level * 0.75).max((if v { f.width() } else { f.height() }) * 0.5 + gap * 0.55);
                let mut cursor = (if v { f.bottom } else { f.right }) + station;
                for (order, &j) in ids.iter().enumerate() {
                    let b = nodes[j].envelope;
                    let positive = match mode {
                        TimelineHorizontalDown => true,
                        TimelineHorizontalUp => false,
                        _ => order % 2 == 0,
                    };
                    nodes[j].offset = if v {
                        Point2D::new(
                            if positive {
                                clearance - b.left
                            } else {
                                -clearance - b.right
                            },
                            cursor - b.top,
                        )
                    } else {
                        Point2D::new(
                            cursor - b.left,
                            if positive {
                                clearance - b.top
                            } else {
                                -clearance - b.bottom
                            },
                        )
                    };
                    cursor += (if v { b.height() } else { b.width() }) + station;
                }
            }
            FishboneLeft | FishboneRight => {
                let dir = if mode == FishboneLeft { 1.0 } else { -1.0 };
                let clearance = (f.height() / 2.0 + gap).max(level * 1.15);
                let station = (level * 0.75).max(gap * 1.3);
                let mut cursor = f.right + station;
                for pair in ids.chunks(2) {
                    let mut leading: f64 = 0.0;
                    let mut trailing: f64 = 0.0;
                    for (order, &j) in pair.iter().enumerate() {
                        let b = nodes[j].envelope;
                        let y = if order == 0 {
                            clearance - b.top
                        } else {
                            -clearance - b.bottom
                        };
                        let shift = 0.65 * y.abs();
                        let left = if dir > 0.0 { b.left } else { -b.right };
                        let right = if dir > 0.0 { b.right } else { -b.left };
                        leading = leading.max(-left - shift);
                        trailing = trailing.max(right + shift);
                        nodes[j].offset = Point2D::new(dir * shift, y);
                    }
                    let at = cursor + leading;
                    for &j in pair {
                        nodes[j].offset.x += dir * at;
                    }
                    cursor = at + trailing + station;
                }
            }
            Matrix | MatrixColumn => grid(nodes, &ids, f, mode == MatrixColumn, gap, level),
            TreeTable | TreeTableVertical => {
                table(nodes, i, &ids, mode == TreeTableVertical, &widths, pad)
            }
        }
        let mut env = nodes[i].cell.unwrap_or(f).union(f);
        if let Some(callout) = callout_rect(nodes[i].topic, f) {
            env = env.union(callout);
        }
        for j in ids {
            let n = &nodes[j];
            env = env.union(n.envelope.offset(n.offset));
            if let Some(cell) = n.cell {
                env = env.union(cell.offset(n.offset));
            }
        }
        if let Some((above, below)) = reserves.get(nodes[i].topic.id.as_str()) {
            env.top -= above;
            env.bottom += below;
        }
        nodes[i].envelope = env;
    }
    let root = finite(nodes[0].topic.position).unwrap_or(Point2D::new(0.0, 0.0));
    let mut occupied = nodes[0].envelope.offset(root);
    for n in nodes.iter() {
        if n.parent.is_none() || sheet.options.free_position {
            if let Some(p) = finite(n.topic.position) {
                occupied = occupied.union(n.envelope.offset(p));
            }
        }
    }
    for i in 0..nodes.len() {
        let n = &nodes[i];
        let p = if let Some(parent) = n.parent {
            let base = nodes[parent].center;
            finite(n.topic.position)
                .filter(|_| sheet.options.free_position)
                .unwrap_or(Point2D::new(base.x + n.offset.x, base.y + n.offset.y))
        } else if i == 0 {
            root
        } else if let Some(p) = finite(n.topic.position) {
            p
        } else {
            let p = Point2D::new(
                -n.envelope.mid_x(),
                occupied.bottom + level * 1.5 - n.envelope.top,
            );
            occupied = occupied.union(n.envelope.offset(p));
            p
        };
        nodes[i].center = p;
    }
}

fn rgb(hex: &str) -> Option<[u8; 3]> {
    let value = hex.trim().trim_start_matches('#');
    if !value.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let expand = |start: usize| {
        u8::from_str_radix(&value[start..start + 1], 16)
            .ok()
            .map(|n| n * 17)
    };
    let byte = |start: usize| u8::from_str_radix(&value[start..start + 2], 16).ok();
    match value.len() {
        3 | 4 => Some([expand(0)?, expand(1)?, expand(2)?]),
        6 | 8 => Some([byte(0)?, byte(2)?, byte(4)?]),
        _ => None,
    }
}

fn mix(base: &str, tint: &str, alpha: f64) -> String {
    let (Some(a), Some(b)) = (rgb(base), rgb(tint)) else {
        return tint.to_owned();
    };
    let channel = |i: usize| (a[i] as f64 * (1.0 - alpha) + b[i] as f64 * alpha).round() as u8;
    format!("#{:02X}{:02X}{:02X}", channel(0), channel(1), channel(2))
}

fn luminance([r, g, b]: [u8; 3]) -> f64 {
    let linear = |x: u8| {
        let c = f64::from(x) / 255.0;
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    };
    0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
}

fn readable_ink(fill: &str, preferred: &str, preserve_preferred: bool) -> String {
    let Some(background) = rgb(fill).map(luminance) else {
        return preferred.to_owned();
    };
    let contrast =
        |foreground: f64| (background.max(foreground) + 0.05) / (background.min(foreground) + 0.05);
    if preserve_preferred && rgb(preferred).is_some_and(|color| contrast(luminance(color)) >= 4.5) {
        return preferred.to_owned();
    }
    let (dark_hex, dark_rgb) = if preserve_preferred {
        ("#172033", [23, 32, 51])
    } else {
        ("#17171B", [23, 23, 27])
    };
    let dark = contrast(luminance(dark_rgb));
    let white = contrast(1.0);
    if dark.max(white) >= 4.5 {
        if dark >= white {
            dark_hex
        } else {
            "#FFFFFF"
        }
    } else if contrast(0.0) >= white {
        "#000000"
    } else {
        "#FFFFFF"
    }
    .to_owned()
}

enum PaintTarget {
    Canvas { floating_fill: Option<String> },
    Export,
}

fn render_node(n: &Node<'_>, sheet: &Sheet, canvas: &ResolvedCanvas, target: &PaintTarget) -> LayoutNode {
    let t = n.topic;
    let s = &t.style;
    let f = n.frame.offset(n.center);
    let theme = canvas.theme;
    let dark = canvas.dark;
    let root = t.id == sheet.root.id;
    let floating = n.depth == 0 && !root;
    let export = matches!(target, PaintTarget::Export);
    let default_branch = canvas.resolved_branch(if sheet.options.rainbow { n.branch } else { 0 });
    let branch = s.branch_color.as_deref().or(s.border.as_deref()).unwrap_or(&default_branch);
    let paper = canvas.palette.paper.as_str();
    let ink = canvas.palette.ink.as_str();
    let export_floating_card = export && floating && s.shape == "rounded" &&
        matches!(theme.id, "classic" | "paper" | "monochrome" | "academic" | "frost" | "graphite");
    let fill = s.fill.clone().unwrap_or_else(|| match (root, floating, target) {
        (true, _, _) => canvas.root_fill(),
        (_, true, PaintTarget::Canvas { floating_fill }) => floating_fill.as_deref()
            .unwrap_or(if dark { "#333840" } else { "#F2F5F7" }).to_owned(),
        _ if export_floating_card => (if dark { "#32363F" } else { "#F2F4F7" }).to_owned(),
        _ if n.depth == 1 && theme.id == "classic" => default_branch.clone(),
        _ if n.depth == 1 => {
            let tint = match (export, dark) {
                (true, true) => 0.20,
                (true, false) => 0.17,
                (false, true) => 0.22,
                (false, false) => 0.16,
            };
            mix(paper, &default_branch, tint)
        }
        _ => paper.to_owned(),
    });
    let default_text = if root { canvas.root_ink() } else { ink };
    let shape: &str = match (s.shape.as_str(), root, n.depth, theme.id) {
        ("rounded", true, _, "ocean" | "lavender" | "sunset" | "candy" | "neon") => "pill",
        ("rounded", true, _, "monochrome") => "rect",
        ("rounded", false, 1, "candy") => "pill",
        (
            "rounded",
            false,
            d,
            "classic" | "paper" | "monochrome" | "academic" | "frost" | "graphite",
        ) if d > 1 => {
            if n.cell.is_some() {
                "none"
            } else {
                "underline"
            }
        }
        _ => &s.shape,
    };
    let fill_opacity = s.fill_opacity.unwrap_or(1.0).clamp(0.0, 1.0);
    let text = s.text_color.clone().unwrap_or_else(|| {
        let plain = matches!(shape, "none" | "plain" | "text" | "underline" | "line" | "bracket");
        let preferred = if plain { ink } else { default_text };
        let solid_main = n.depth == 1 && theme.id == "classic" && !plain;
        if export && s.fill.is_none() && s.fill_opacity.is_none() && sheet.options.background.is_none() && !solid_main {
            return preferred.to_owned();
        }
        let backdrop = if plain {
            paper.to_owned()
        } else if fill_opacity < 0.999 {
            mix(paper, &fill, fill_opacity)
        } else {
            fill.clone()
        };
        let contrast_fill = if export {
            rgb(&backdrop).is_some_and(|channels| {
                let [r, g, b] = channels;
                let range = r.max(g).max(b) - r.min(g).min(b);
                (plain || fill_opacity >= 0.85) && range >= 64
            })
        } else {
            !plain && (s.fill.is_some() || solid_main)
        };
        readable_ink(&backdrop, preferred, !contrast_fill)
    });
    let (image_rect, text_content_rect) = n
        .image
        .map(|image| image.rects(f.width(), f.height(), root))
        .unzip();
    LayoutNode {
        image_rect,
        text_content_rect,
        id: t.id.clone(),
        parent_id: None,
        depth: n.depth,
        branch_index: n.branch,
        side: n.side,
        x: f.left,
        y: f.top,
        width: f.width(),
        height: f.height(),
        resolved_skeleton: n.mode,
        effective_border: s.border.clone().unwrap_or_else(|| {
            if root {
                fill.clone()
            } else {
                default_branch.to_owned()
            }
        }),
        effective_fill: fill,
        effective_text: text,
        branch_color: branch.to_owned(),
        collapsed: t.collapsed,
        child_count: t.children.len(),
        has_source: t.excerpt_id().is_some() || t.document_id().is_some(),
        title: n.title.clone(),
        labels: t.labels.clone(),
        markers: t.markers.clone(),
        notes_preview: t
            .notes
            .lines()
            .next()
            .unwrap_or("")
            .chars()
            .take(80)
            .collect(),
        equation: t.equation.clone(),
        shape: shape.to_string(),
        font_size: n.font,
        title_width_scale: n.title_width_scale,
        bold: s.bold.unwrap_or(
            root || n.depth == 1
                || matches!(s.font_weight.as_deref(), Some("bold" | "heavy" | "black")),
        ),
        italic: s.italic.unwrap_or(false),
        underline: s.underline.unwrap_or(false),
        strikethrough: s.strikethrough.unwrap_or(false),
        text_alignment: s.text_alignment.clone().unwrap_or_else(|| "center".into()),
        border_width: s
            .border_width
            .unwrap_or((s.line_width * 0.65).clamp(0.75, 4.0))
            .clamp(0.0, 12.0),
        border_dash: s.border_dash.clone().unwrap_or_else(|| "solid".into()),
        fill_opacity,
        task_progress: t.task.as_ref().map(|v| v.progress.clamp(0, 100)),
    }
}

fn edge(parent: &Node<'_>, child: &Node<'_>, paint: &LayoutNode, sheet: &Sheet) -> LayoutEdge {
    use Skeleton::*;
    let a = parent.frame.offset(parent.center);
    let b = child.frame.offset(child.center);
    let mode = parent.mode;
    let right = child.side >= 0;
    let point = Point2D::new;
    let (kind, points) = match mode {
        Matrix | MatrixColumn | TreeTable | TreeTableVertical => {
            let c = child.cell.unwrap_or(child.frame).offset(child.center);
            (
                "matrix",
                vec![
                    point(c.left, c.top),
                    point(c.right, c.top),
                    point(c.right, c.bottom),
                    point(c.left, c.bottom),
                    point(c.left, c.top),
                ],
            )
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
        TimelineHorizontal | TimelineHorizontalDown | TimelineHorizontalUp => (
            "timeline",
            vec![
                point(a.right, a.mid_y()),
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
        ),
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
        _ => {
            let p = point(if right { a.right } else { a.left }, a.mid_y());
            let q = point(if right { b.left } else { b.right }, b.mid_y());
            let m = (p.x + q.x) * 0.5;
            let kind = match mode {
                Bracket | BracketLeft => "brace",
                Logic | LogicLeft => "ortho",
                _ => "bezier",
            };
            (kind, vec![p, point(m, p.y), point(m, q.y), q])
        }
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

mod relationship_routing;

fn callout_rect(topic: &Topic, frame: Rect) -> Option<Rect> {
    let note = topic.callout.as_deref()?.trim();
    if note.is_empty() {
        return None;
    }
    let size = Rect::centered((text_width(note, 11.) + 16.).clamp(36., 220.), 30.);
    let center = finite(topic.callout_offset).map_or_else(
        || Point2D::new(frame.right + size.width() / 2., frame.top - 14.),
        |p| {
            Point2D::new(
                frame.mid_x() + p.x.clamp(-4000., 4000.),
                frame.mid_y() + p.y.clamp(-4000., 4000.),
            )
        },
    );
    Some(size.offset(center))
}

/// Count tasks across collapsed children as well as visible descendants, then
/// reserve the same below-topic due/assignee/rollup rectangles as AnnotationLayout.
fn task_pill_rects(work: &[Node<'_>], frames: &[Rect]) -> Vec<Rect> {
    let mut counts = vec![0usize; work.len()];
    let mut pills = Vec::new();
    for (i, node) in work.iter().enumerate().rev() {
        let topic = node.topic;
        if topic.collapsed {
            let mut hidden = topic.children.iter().collect::<Vec<_>>();
            while let Some(t) = hidden.pop() {
                counts[i] += usize::from(t.task.is_some());
                hidden.extend(t.children.iter());
            }
        }
        let descendants = counts[i];
        let total = descendants + usize::from(topic.task.is_some());
        if let Some(parent) = node.parent {
            counts[parent] += total;
        }
        let mut widths = Vec::new();
        if descendants > 0 {
            widths.push(format!("{total}/{total}").len() as f64 * 6.5 + 12.);
        }
        if let Some(task) = &topic.task {
            if let Some(due) = task.due.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                widths.push(due.chars().count() as f64 * 6.2 + 12.);
            }
            let assignee = task.assignee.trim();
            if !assignee.is_empty() {
                widths.push((assignee.chars().count() + 1) as f64 * 6.2 + 12.);
            }
        }
        if !widths.is_empty() {
            let width = widths.iter().sum::<f64>() + (widths.len() - 1) as f64 * 4.;
            let left = frames[i].left + 4.;
            let top = frames[i].bottom + 2.;
            pills.push(Rect {
                left,
                top,
                right: left + width.max(36.),
                bottom: top + 18.,
            });
        }
    }
    pills
}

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
    work: &[Node<'_>],
    frames: &'a [Rect],
    by_id: &HashMap<&str, usize>,
    boundaries: &[LayoutBoundary],
    summaries: &[LayoutSummary],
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
        pills: task_pill_rects(work, frames),
        boundaries: boundaries
            .iter()
            .map(|b| Rect {
                left: b.x,
                top: b.y,
                right: b.x + b.width,
                bottom: b.y + b.height,
            })
            .collect(),
        callouts: work
            .iter()
            .zip(frames)
            .filter_map(|(n, &f)| callout_rect(n.topic, f))
            .collect(),
    }
}

fn curve_point(p: &[Point2D; 4], t: f64) -> Point2D {
    let u = 1.0 - t;
    let f = |a, b, c, d| u * u * u * a + 3.0 * u * u * t * b + 3.0 * u * t * t * c + t * t * t * d;
    Point2D::new(
        f(p[0].x, p[1].x, p[2].x, p[3].x),
        f(p[0].y, p[1].y, p[2].y, p[3].y),
    )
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

    let mut nodes = Vec::with_capacity(work.len());
    let mut edges = Vec::new();
    let mut frames = Vec::with_capacity(work.len());
    let mut by_id = HashMap::with_capacity(work.len());
    let mut bounds = work[0].frame.offset(work[0].center);
    for (i, n) in work.iter().enumerate() {
        let frame = n.frame.offset(n.center);
        bounds = bounds.union(frame);
        let mut paint = render_node(n, sheet, canvas, &target);
        if let Some(parent) = n.parent {
            paint.parent_id = Some(work[parent].topic.id.clone());
            edges.push(edge(&work[parent], n, &paint, sheet));
        }
        let owns_table = matches!(n.mode, Skeleton::TreeTable | Skeleton::TreeTableVertical)
            && n.parent.map_or(true, |p| work[p].mode != n.mode);
        if owns_table {
            if let Some(c) = n.cell.map(|r| r.offset(n.center)) {
                let point = Point2D::new;
                let vertices = vec![
                    point(c.left, c.top),
                    point(c.right, c.top),
                    point(c.right, c.bottom),
                    point(c.left, c.bottom),
                    point(c.left, c.top),
                ];
                edges.push(LayoutEdge {
                    from_id: n.topic.id.clone(),
                    to_id: n.topic.id.clone(),
                    kind: "matrix".into(),
                    points: vertices,
                    color: paint.branch_color.clone(),
                    width: 1.0,
                    dash: "solid".into(),
                    tapered: false,
                });
            }
        }
        if let Some(cell) = n.cell {
            bounds = bounds.union(cell.offset(n.center));
        }
        frames.push(frame);
        by_id.insert(n.topic.id.as_str(), i);
        nodes.push(paint);
    }
    // Groups follow visible descendants, including manual positions and floating trees.
    let mut subtrees = frames.clone();
    for i in (0..work.len()).rev() {
        if let Some(p) = work[i].parent {
            subtrees[p] = subtrees[p].union(subtrees[i]);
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
    let obstacles = (!sheet.relationships.is_empty()).then(|| {
        let scene = crate::structure_geometry::compute_parts(&nodes, &edges, sheet.options.compact);
        relationship_obstacles(scene, &work, &frames, &by_id, &boundaries, &summaries)
    });
    let mut relationships = Vec::new();
    for r in &sheet.relationships {
        let (Some(&a), Some(&b)) = (by_id.get(r.source.as_str()), by_id.get(r.target.as_str()))
        else {
            continue;
        };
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
    let outer = bounds.pad(42.0);
    SheetLayout {
        sheet_id: sheet.id.clone(),
        canvas_palette: palette,
        skeleton: sheet.skeleton,
        nodes,
        edges,
        boundaries,
        summaries,
        relationships,
        bounds_min_x: outer.left,
        bounds_min_y: outer.top,
        bounds_max_x: outer.right,
        bounds_max_y: outer.bottom,
        topic_count: sheet.topic_count(),
        word_count: sheet.word_count(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
        let obstacles = relationship_routing::Obstacles {
            frames: &frames,
            boundaries: vec![frames[0].union(frames[1]).pad(14.)],
            braces: vec![],
            labels: vec![],
            callouts: vec![],
            pills: vec![],
            matrix: vec![],
            branches: vec![],
        };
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
