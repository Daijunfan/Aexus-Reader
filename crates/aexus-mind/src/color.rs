//! Shared sRGB arithmetic. Callers keep their own rendering and parsing policies.

use serde::{Deserialize, Serialize};

/// A color with normalized sRGB components; inspector results are finite in 0..=1.
/// Keeping components as f64 preserves translucent source and composite colors.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct RgbaColor {
    pub r: f64,
    pub g: f64,
    pub b: f64,
    pub a: f64,
}

pub(crate) const DARK_PAPER_LUMINANCE: f64 = 0.4;
pub(crate) const MIN_TEXT_CONTRAST: f64 = 4.5;
const CHANNEL_MAX: f64 = u8::MAX as f64;

impl RgbaColor {
    pub(crate) const WHITE: Self = Self::from_rgb(0xffffff);
    pub(crate) const BLACK: Self = Self::from_rgb(0x000000);
    pub(crate) const CLEAR: Self = Self::BLACK.with_alpha(0.0);

    pub(crate) const fn from_rgb(rgb: u32) -> Self {
        Self {
            r: ((rgb >> 16) & 255) as f64 / CHANNEL_MAX,
            g: ((rgb >> 8) & 255) as f64 / CHANNEL_MAX,
            b: (rgb & 255) as f64 / CHANNEL_MAX,
            a: 1.0,
        }
    }

    pub(crate) const fn with_alpha(self, alpha: f64) -> Self {
        Self { a: alpha, ..self }
    }

    /// Keep the renderer's outer 3/6/8-character gate separate from the
    /// editable parser's second trim, optional hash and short-RGBA expansion.
    pub(crate) fn parse_renderer_hex(value: &str) -> Option<Self> {
        let outer = trim_and_strip_hash(value);
        if !matches!(renderer_character_count(outer), 3 | 6 | 8) {
            return None;
        }
        let hex = trim_and_strip_hash(outer);
        let (bits, has_alpha) = match hex.len() {
            3 | 4 => {
                let bits = hex.bytes().try_fold(0_u32, |rgb, digit| {
                    char::from(digit)
                        .to_digit(16)
                        .map(|nibble| (rgb << 8) | (nibble * 17))
                })?;
                (bits, hex.len() == 4)
            }
            6 | 8 => (native_hex_integer(hex)?, hex.len() == 8),
            _ => return None,
        };
        Some(if has_alpha {
            Self::from_rgb(bits >> 8).with_alpha(f64::from(bits & 255) / CHANNEL_MAX)
        } else {
            Self::from_rgb(bits)
        })
    }

    pub(crate) const fn rgb(self) -> [f64; 3] {
        [self.r, self.g, self.b]
    }

    pub(crate) fn brightness(self) -> f64 {
        brightness(self.rgb())
    }

    pub(crate) fn luminance(self) -> f64 {
        relative_luminance(self.rgb())
    }

    /// Inspector composites RGB over paper without using the paper's own alpha.
    /// Its caller decides whether to retain an almost-opaque source unchanged.
    pub(crate) fn over_paper(self, paper: Self) -> Self {
        let inverse = 1.0 - self.a;
        Self {
            r: self.r * self.a + paper.r * inverse,
            g: self.g * self.a + paper.g * inverse,
            b: self.b * self.a + paper.b * inverse,
            a: 1.0,
        }
    }
}

/// Foundation's whitespacesAndNewlines also includes the zero-width space.
pub(crate) fn inspector_trim(value: &str) -> &str {
    value.trim_matches(|ch: char| ch.is_whitespace() || ch == '\u{200b}')
}

fn trim_and_strip_hash(value: &str) -> &str {
    let trimmed = inspector_trim(value);
    trimmed.strip_prefix('#').unwrap_or(trimmed)
}

// Successful inputs contain ASCII hex/sign/hash plus trimmed whitespace.
// Swift counts a CRLF whitespace pair as one Character in its outer gate.
fn renderer_character_count(value: &str) -> usize {
    let mut previous = None;
    value
        .chars()
        .filter(|&character| {
            let starts_character = !(previous == Some('\r') && character == '\n');
            previous = Some(character);
            starts_character
        })
        .count()
}

// Swift UInt32 accepts signed zero while rejecting negative nonzero values.
// Keep that behavior inside the renderer's existing total-length gate.
fn native_hex_integer(hex: &str) -> Option<u32> {
    if let Some(digits) = hex.strip_prefix('-') {
        return (!digits.is_empty() && digits.bytes().all(|digit| digit == b'0')).then_some(0);
    }
    u32::from_str_radix(hex, 16).ok()
}

/// Native dark-paper classification uses weighted components without gamma.
pub(crate) fn brightness([r, g, b]: [f64; 3]) -> f64 {
    0.2126 * r + 0.7152 * g + 0.0722 * b
}

/// WCAG relative luminance of unquantized sRGB components.
pub(crate) fn relative_luminance(rgb: [f64; 3]) -> f64 {
    fn linear(channel: f64) -> f64 {
        if channel <= 0.04045 {
            channel / 12.92
        } else {
            ((channel + 0.055) / 1.055).powf(2.4)
        }
    }
    brightness(rgb.map(linear))
}

pub(crate) fn contrast_ratio(background: f64, foreground: f64) -> f64 {
    (background.max(foreground) + 0.05) / (background.min(foreground) + 0.05)
}
