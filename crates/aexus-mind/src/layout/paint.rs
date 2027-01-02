//! Resolve node styling for the interactive canvas and independent export paper.

use super::topology::Node;
use super::LayoutNode;
use crate::color::{contrast_ratio, relative_luminance, MIN_TEXT_CONTRAST};
use crate::model::Sheet;
use crate::themes::ResolvedCanvas;
use std::borrow::Cow;

pub(super) fn rgb(hex: &str) -> Option<[u8; 3]> {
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

pub(super) fn mix(base: &str, tint: &str, alpha: f64) -> String {
    let (Some(a), Some(b)) = (rgb(base), rgb(tint)) else {
        return tint.to_owned();
    };
    let channel = |i: usize| (a[i] as f64 * (1.0 - alpha) + b[i] as f64 * alpha).round() as u8;
    format!("#{:02X}{:02X}{:02X}", channel(0), channel(1), channel(2))
}

fn luminance(rgb: [u8; 3]) -> f64 {
    relative_luminance(rgb.map(|channel| f64::from(channel) / 255.0))
}

pub(super) fn readable_ink(fill: &str, preferred: &str, preserve_preferred: bool) -> String {
    readable_ink_with_saturation(fill, preferred, preserve_preferred, false)
}

fn readable_ink_with_saturation(
    fill: &str,
    preferred: &str,
    preserve_preferred: bool,
    prefer_white_on_saturated: bool,
) -> String {
    let Some(channels) = rgb(fill) else {
        return preferred.to_owned();
    };
    let background = luminance(channels);
    let contrast = |foreground| contrast_ratio(background, foreground);
    if preserve_preferred
        && rgb(preferred).is_some_and(|color| contrast(luminance(color)) >= MIN_TEXT_CONTRAST)
    {
        return preferred.to_owned();
    }
    let white = contrast(1.0);
    if prefer_white_on_saturated {
        let chroma = channels.into_iter().max().unwrap_or(0) - channels.into_iter().min().unwrap_or(0);
        if chroma >= 96 && background <= 0.31 && white >= 3.0 {
            return "#FFFFFF".to_owned();
        }
    }
    let (dark_hex, dark_rgb) = if preserve_preferred {
        ("#172033", [23, 32, 51])
    } else {
        ("#17171B", [23, 23, 27])
    };
    let dark = contrast(luminance(dark_rgb));
    if dark.max(white) >= MIN_TEXT_CONTRAST {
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

pub(super) enum PaintTarget {
    Canvas { floating_fill: Option<String> },
    Export,
}

pub(super) fn render_node(
    n: &Node<'_>, sheet: &Sheet, canvas: &ResolvedCanvas, target: &PaintTarget, default_branch: &str,
    paper_ink: &str,
) -> LayoutNode {
    let t = n.topic;
    let s = &t.style;
    let f = n.frame.offset(n.center);
    let theme = canvas.theme;
    let dark = canvas.dark;
    let root = t.id == sheet.root.id;
    let floating = n.depth == 0 && !root;
    let export = matches!(target, PaintTarget::Export);
    let branch = s.branch_color.as_deref().or(s.border.as_deref()).unwrap_or(default_branch);
    let paper = canvas.palette.paper.as_str();
    let ink = canvas.palette.ink.as_str();
    let export_floating_card = export && floating && s.shape == "rounded" &&
        matches!(theme.id, "classic" | "paper" | "monochrome" | "academic" | "frost" | "graphite");
    let fill = s.fill.clone().unwrap_or_else(|| match (root, floating, target) {
        (true, _, _) => canvas.root_fill(),
        (_, true, PaintTarget::Canvas { floating_fill }) => floating_fill.as_deref()
            .unwrap_or(if dark { "#333840" } else { "#F2F5F7" }).to_owned(),
        _ if export_floating_card => (if dark { "#32363F" } else { "#F2F4F7" }).to_owned(),
        _ if n.depth == 1 && theme.id == "classic" => default_branch.to_owned(),
        _ if n.depth == 1 => {
            let tint = match (export, dark) {
                (true, true) => 0.20,
                (true, false) => 0.17,
                (false, true) => 0.22,
                (false, false) => 0.16,
            };
            mix(paper, default_branch, tint)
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
    let plain = matches!(shape, "none" | "plain" | "text" | "underline" | "line" | "bracket");
    let preferred = if plain { ink } else { default_text };
    let solid_main = n.depth == 1 && theme.id == "classic" && !plain;
    let backdrop = if plain {
        Cow::Borrowed(paper)
    } else if fill_opacity < 0.999 {
        Cow::Owned(mix(paper, &fill, fill_opacity))
    } else {
        Cow::Borrowed(fill.as_str())
    };
    let text = if let Some(explicit) = s.text_color.as_deref() {
        let unreadable_on_dark_backdrop = dark
            && (plain || s.fill.is_none())
            && rgb(&backdrop)
                .zip(rgb(explicit))
                .is_some_and(|(bg, fg)| {
                    contrast_ratio(luminance(bg), luminance(fg)) < MIN_TEXT_CONTRAST
                });
        if unreadable_on_dark_backdrop {
            readable_ink(&backdrop, preferred, true)
        } else {
            explicit.to_owned()
        }
    } else if export && s.fill.is_none() && s.fill_opacity.is_none() && sheet.options.background.is_none() && !solid_main {
        preferred.to_owned()
    } else {
        let contrast_fill = if export {
            rgb(&backdrop).is_some_and(|channels| {
                let [r, g, b] = channels;
                let range = r.max(g).max(b) - r.min(g).min(b);
                (plain || fill_opacity >= 0.85) && range >= 64
            })
        } else {
            !plain && (s.fill.is_some() || solid_main)
        };
        if !contrast_fill && backdrop.as_ref() == paper && preferred == ink {
            paper_ink.to_owned()
        } else {
            readable_ink_with_saturation(&backdrop, preferred, !contrast_fill, !plain && s.fill.is_some())
        }
    };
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
        has_source: t.has_source(),
        title: n.title.to_string(),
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
        task_progress: t.task.as_ref().map(|v| v.progress.clamp(0, 100) as i32),
    }
}

