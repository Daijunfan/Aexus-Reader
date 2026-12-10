//! Automatic Inspector swatches from the complete, unfiltered workbook sheet.

#[path = "inspector/context.rs"]
mod context;

use crate::color::{contrast_ratio, RgbaColor, DARK_PAPER_LUMINANCE, MIN_TEXT_CONTRAST};
use crate::model::Sheet;
use crate::themes::{native_inspector_theme, MindMapColorTheme};
use serde::{Deserialize, Serialize};
use std::fmt;

// Native MindMapCanvas/CanvasTokens.swift: CanvasHostSurface's adaptive colors.
const ADAPTIVE_PAPER: RgbaColor = RgbaColor::from_rgb(0x1A1C21);
const ADAPTIVE_INK: RgbaColor = RgbaColor::from_rgb(0xEAECF0);
// Native MindMapUI/Inspector.swift: automatic branch fills and contrast fallback.
const DARK_BRANCH_ALPHA: f64 = 0.20;
const LIGHT_BRANCH_ALPHA: f64 = 0.17;
const OPAQUE_ALPHA_THRESHOLD: f64 = 0.999;
const CONTRAST_DARK_INK: RgbaColor = RgbaColor::from_rgb(0x172033);

/// Automatic source colors, independent of the Inspector's explicit/mixed state.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct InspectorAutomaticColors {
    pub fill: RgbaColor,
    pub border: RgbaColor,
    pub text: RgbaColor,
}

/// Failures in the requested canonical identity or the built-in palette.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum InspectorColorError {
    TopicNotFound {
        topic_id: String,
    },
    AmbiguousTopic {
        topic_id: String,
    },
    InvalidPaletteColor {
        theme_id: &'static str,
        field: &'static str,
    },
}

impl fmt::Display for InspectorColorError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::TopicNotFound { topic_id } => {
                write!(formatter, "inspector topic {topic_id} was not found")
            }
            Self::AmbiguousTopic { topic_id } => {
                write!(formatter, "inspector topic {topic_id} is ambiguous")
            }
            Self::InvalidPaletteColor { theme_id, field } => {
                write!(
                    formatter,
                    "inspector theme {theme_id} has an invalid {field} color"
                )
            }
        }
    }
}

impl std::error::Error for InspectorColorError {}

/// Resolve a canonical topic ID against the complete sheet, including collapsed
/// descendants. ID spelling is ASCII-case-insensitive; foreign IDs are not aliases.
///
/// `dark_adaptation_requested` is the caller's actual dark appearance AND adaptive
/// preference. The sheet background and raw palette determine final eligibility.
pub fn inspector_automatic_colors(
    sheet: &Sheet,
    topic_id: &str,
    dark_adaptation_requested: bool,
) -> Result<InspectorAutomaticColors, InspectorColorError> {
    let context = context::topic_context(sheet, topic_id)?;
    let topic = context.topic;
    let palette = native_inspector_theme(&sheet.theme);
    let raw_paper = palette_color(palette, "canvas", palette.light_canvas_bg)?;
    let root_fill = palette_color(palette, "root", palette.root_fill)?;
    let root_ink = palette_color(palette, "rootText", palette.root_text)?;
    let raw_topic_ink = palette_color(palette, "topicText", palette.sub_text)?;
    let branch_index = if sheet.options.rainbow {
        context.branch
    } else {
        0
    };
    let branch = palette_branch(palette, branch_index)?;

    let adaptive = dark_adaptation_requested
        && sheet.options.background.is_none()
        && raw_paper.brightness() >= DARK_PAPER_LUMINANCE;
    let paper = if adaptive {
        ADAPTIVE_PAPER
    } else {
        sheet
            .options
            .background
            .as_deref()
            .and_then(RgbaColor::parse_renderer_hex)
            .unwrap_or(raw_paper)
    };
    let topic_ink = if adaptive {
        ADAPTIVE_INK
    } else {
        raw_topic_ink
    };
    let root = topic.id.eq_ignore_ascii_case(&sheet.root.id);
    let plain = plain_shape(&topic.style.shape);
    let default_fill = if root {
        root_fill
    } else if context.depth == 1 {
        let alpha = if paper.brightness() < DARK_PAPER_LUMINANCE {
            DARK_BRANCH_ALPHA
        } else {
            LIGHT_BRANCH_ALPHA
        };
        branch.with_alpha(alpha)
    } else {
        paper
    };
    let rendered_default_fill = if default_fill.a < OPAQUE_ALPHA_THRESHOLD {
        default_fill.over_paper(paper)
    } else {
        default_fill
    };
    let base_fill = topic
        .style
        .fill
        .as_deref()
        .and_then(RgbaColor::parse_renderer_hex)
        .unwrap_or(default_fill);
    let opacity = topic.style.fill_opacity.unwrap_or(1.0);
    // Native max(0, min(1, NaN)) resolves to 1; finite and infinite values clamp.
    let opacity = if opacity.is_nan() {
        1.0
    } else {
        opacity.clamp(0.0, 1.0)
    };
    let actual_fill = base_fill.with_alpha(base_fill.a * opacity);
    let preferred_ink = if root && !plain { root_ink } else { topic_ink };
    let adjust = topic.style.fill.is_some()
        || topic.style.fill_opacity.is_some()
        || sheet.options.background.is_some();

    Ok(InspectorAutomaticColors {
        fill: if plain {
            RgbaColor::CLEAR
        } else {
            rendered_default_fill
        },
        border: if root { base_fill } else { branch },
        text: automatic_ink(
            preferred_ink,
            if plain { paper } else { actual_fill },
            paper,
            adjust,
        ),
    })
}

fn palette_error(palette: &MindMapColorTheme, field: &'static str) -> InspectorColorError {
    InspectorColorError::InvalidPaletteColor {
        theme_id: palette.id,
        field,
    }
}

fn palette_color(
    palette: &MindMapColorTheme,
    field: &'static str,
    value: &str,
) -> Result<RgbaColor, InspectorColorError> {
    RgbaColor::parse_renderer_hex(value).ok_or_else(|| palette_error(palette, field))
}

fn palette_branch(
    palette: &MindMapColorTheme,
    branch_index: usize,
) -> Result<RgbaColor, InspectorColorError> {
    let selected_index = branch_index
        .checked_rem(palette.rainbow.len())
        .ok_or_else(|| palette_error(palette, "branches"))?;
    let mut selected = None;
    for (index, value) in palette.rainbow.iter().enumerate() {
        let color = palette_color(palette, "branches", value)?;
        if index == selected_index {
            selected = Some(color);
        }
    }
    selected.ok_or_else(|| palette_error(palette, "branches"))
}

fn plain_shape(value: &str) -> bool {
    let shape = value.to_lowercase();
    matches!(shape.as_str(), "plain" | "text" | "line" | "bracket")
        || shape.contains("underline")
        || shape.contains("none")
}

fn automatic_ink(
    preferred: RgbaColor,
    fill: RgbaColor,
    paper: RgbaColor,
    adjust: bool,
) -> RgbaColor {
    if !adjust {
        return preferred;
    }
    // Text contrast always composites, including alpha values at/above 0.999.
    let background = fill.over_paper(paper).luminance();
    if contrast_ratio(background, preferred.luminance()) >= MIN_TEXT_CONTRAST {
        return preferred;
    }
    let dark_contrast = contrast_ratio(background, CONTRAST_DARK_INK.luminance());
    let white_contrast = contrast_ratio(background, 1.0);
    if dark_contrast.max(white_contrast) >= MIN_TEXT_CONTRAST {
        if dark_contrast >= white_contrast {
            CONTRAST_DARK_INK
        } else {
            RgbaColor::WHITE
        }
    } else if contrast_ratio(background, 0.0) >= white_contrast {
        RgbaColor::BLACK
    } else {
        RgbaColor::WHITE
    }
}

#[cfg(test)]
#[path = "inspector/tests.rs"]
mod tests;
