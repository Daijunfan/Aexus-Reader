//! Stable visible-node traversal, numbering, and inherited skeleton topology.

use super::geometry::Rect;
use super::measure::measure;
use crate::image_asset::TopicImage;
use crate::model::{Point2D, Sheet, Skeleton, Topic};
use std::borrow::Cow;
use std::collections::HashMap;

pub(super) struct Node<'a> {
    pub(super) topic: &'a Topic,
    pub(super) parent: Option<usize>,
    pub(super) children: Vec<usize>,
    pub(super) title: Cow<'a, str>,
    pub(super) depth: usize,
    pub(super) branch: usize,
    leaves: usize,
    pub(super) mode: Skeleton,
    pub(super) side: i32,
    pub(super) frame: Rect,
    pub(super) envelope: Rect,
    pub(super) font: f64,
    pub(super) title_width_scale: Option<f64>,
    pub(super) image: Option<TopicImage>,
    pub(super) offset: Point2D,
    pub(super) center: Point2D,
    pub(super) cell: Option<Rect>,
    pub(super) table: usize,
    pub(super) table_depth: usize,
}

pub(super) fn split_point(nodes: &[Node<'_>], owner: usize, balance: bool) -> usize {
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

pub(super) fn collect<'a>(sheet: &'a Sheet, resources: Option<&HashMap<String, String>>) -> Vec<Node<'a>> {
    let mut nodes: Vec<Node<'_>> = Vec::new();
    let mut pending = Vec::new();
    for t in sheet.floating.iter().rev() {
        pending.push((t, None::<usize>, 0, 0, String::new()));
    }
    pending.push((&sheet.root, None, 0, 0, String::new()));
    while let Some((t, parent, depth, branch, prefix)) = pending.pop() {
        let i = nodes.len();
        let mut title = match t.style.text_case.as_deref() {
            Some("uppercase") | Some("upper") => Cow::Owned(t.title.to_uppercase()),
            Some("lowercase") | Some("lower") => Cow::Owned(t.title.to_lowercase()),
            _ => Cow::Borrowed(t.title.as_str()),
        };
        if !prefix.is_empty() {
            title = Cow::Owned(format!("{prefix}  {title}"));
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
