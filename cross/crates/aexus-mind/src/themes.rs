mod callouts;

use crate::color::{brightness, inspector_trim, DARK_PAPER_LUMINANCE};
use serde::{Deserialize, Serialize};
use std::borrow::Cow;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MindMapColorTheme {
    pub id: &'static str,
    pub name_zh: &'static str,
    pub name_en: &'static str,
    pub root_fill: &'static str,
    pub root_border: &'static str,
    pub root_text: &'static str,
    pub main_fill: &'static str,
    pub main_border: &'static str,
    pub main_text: &'static str,
    pub sub_fill: &'static str,
    pub sub_border: &'static str,
    pub sub_text: &'static str,
    pub rainbow: [&'static str; 6],
    pub boundary_color: &'static str,
    pub relationship_color: &'static str,
    pub summary_color: &'static str,
    pub dark_canvas_bg: &'static str,
    pub light_canvas_bg: &'static str,
}

// Branch palettes derive their header and outline colors from the first branch.
// Business and Warm have independent outline colors and keep their full definitions.
struct BranchPalette {
    id: &'static str,
    names: [&'static str; 2],
    root: [&'static str; 2],
    ink: &'static str,
    paper: &'static str,
    dark_paper: &'static str,
    rainbow: [&'static str; 6],
    boundary: &'static str,
    relationship: &'static str,
    summary: &'static str,
}

impl BranchPalette {
    const fn theme(self) -> MindMapColorTheme {
        MindMapColorTheme {
            id: self.id,
            name_zh: self.names[0],
            name_en: self.names[1],
            root_fill: self.root[0],
            root_border: self.root[0],
            root_text: self.root[1],
            main_fill: self.rainbow[0],
            main_border: self.rainbow[0],
            main_text: self.ink,
            sub_fill: self.paper,
            sub_border: self.rainbow[0],
            sub_text: self.ink,
            rainbow: self.rainbow,
            boundary_color: self.boundary,
            relationship_color: self.relationship,
            summary_color: self.summary,
            dark_canvas_bg: self.dark_paper,
            light_canvas_bg: self.paper,
        }
    }
}

pub const MIND_MAP_THEMES: &[MindMapColorTheme] = &[
    BranchPalette {
        id: "aurora", names: ["极光", "Aurora"],
        root: ["#25334D", "#FFFFFF"], ink: "#25334D",
        paper: "#F8F9FC", dark_paper: "#1B1C20",
        rainbow: ["#F18A82", "#F2BA66", "#78BDA2", "#6FADE0", "#A596DF", "#DA91BC"],
        boundary: "#6FADE0", relationship: "#E06D68", summary: "#7C8AA5",
    }.theme(),
    BranchPalette {
        id: "classic", names: ["经典", "Classic"],
        root: ["#05052E", "#FFFFFF"], ink: "#17171B",
        paper: "#FFFFFF", dark_paper: "#1B1C20",
        rainbow: ["#FF453A", "#FFA344", "#F5D51B", "#00BF88", "#468BFA", "#9870DB"],
        boundary: "#468BFA", relationship: "#FF453A", summary: "#6B7280",
    }.theme(),
    BranchPalette {
        id: "midnight", names: ["午夜", "Midnight"],
        root: ["#5269C7", "#FFFFFF"], ink: "#E8ECF6",
        paper: "#191D27", dark_paper: "#191D27",
        rainbow: ["#7D9DF6", "#64C5B3", "#E2AB76", "#BD98E9", "#EE94AD", "#A0BACD"],
        boundary: "#7D9DF6", relationship: "#EE94AD", summary: "#9AA7C0",
    }.theme(),
    BranchPalette {
        id: "paper", names: ["纸张", "Paper"],
        root: ["#55463A", "#FFFFFF"], ink: "#413A32",
        paper: "#FAF8F1", dark_paper: "#1B1C20",
        rainbow: ["#C78160", "#B29A55", "#7B9872", "#6E9CA7", "#A18DAD", "#B78D90"],
        boundary: "#8C7B6B", relationship: "#C78160", summary: "#7D7063",
    }.theme(),
    BranchPalette {
        id: "ocean", names: ["海洋", "Ocean"],
        root: ["#214A76", "#FFFFFF"], ink: "#163B5C",
        paper: "#F2F8FD", dark_paper: "#1B1C20",
        rainbow: ["#397AC4", "#2195AA", "#48A597", "#788FD6", "#527DB4", "#86ADC8"],
        boundary: "#397AC4", relationship: "#2195AA", summary: "#527DB4",
    }.theme(),
    BranchPalette {
        id: "forest", names: ["森林", "Forest"],
        root: ["#2D5B42", "#FFFFFF"], ink: "#2B4935",
        paper: "#F5F8F2", dark_paper: "#1B1C20",
        rainbow: ["#5D906B", "#87A966", "#B0A35D", "#549B95", "#78946A", "#A78869"],
        boundary: "#5D906B", relationship: "#A78869", summary: "#6C826E",
    }.theme(),
    BranchPalette {
        id: "lavender", names: ["薰衣草", "Lavender"],
        root: ["#6354A6", "#FFFFFF"], ink: "#433666",
        paper: "#FAF7FF", dark_paper: "#1B1C20",
        rainbow: ["#8B75CC", "#B47FBD", "#D68DA5", "#7C99CE", "#76B1AA", "#C09B75"],
        boundary: "#8B75CC", relationship: "#D68DA5", summary: "#7F73A6",
    }.theme(),
    BranchPalette {
        id: "monochrome", names: ["黑白", "Monochrome"],
        root: ["#252525", "#FFFFFF"], ink: "#303030",
        paper: "#FFFFFF", dark_paper: "#1B1C20",
        rainbow: ["#555555", "#777777", "#999999", "#444444", "#666666", "#888888"],
        boundary: "#666666", relationship: "#333333", summary: "#555555",
    }.theme(),
    BranchPalette {
        id: "sunset", names: ["落日", "Sunset"],
        root: ["#9E463F", "#FFFFFF"], ink: "#613A39",
        paper: "#FFF8F4", dark_paper: "#1B1C20",
        rainbow: ["#D66C63", "#E29A57", "#CB7C94", "#A382C1", "#CA936B", "#80A9A2"],
        boundary: "#D66C63", relationship: "#E29A57", summary: "#A66A67",
    }.theme(),
    BranchPalette {
        id: "morandi", names: ["莫兰迪", "Morandi"],
        root: ["#7B8584", "#FFFFFF"], ink: "#4B5354",
        paper: "#F5F2ED", dark_paper: "#1B1C20",
        rainbow: ["#B9A4A1", "#C6B699", "#A0B0A2", "#99A9B9", "#B3A4B9", "#D0ADA0"],
        boundary: "#99A9B9", relationship: "#B9A4A1", summary: "#858F8E",
    }.theme(),
    BranchPalette {
        id: "academic", names: ["学术", "Academic"],
        root: ["#243C73", "#FFFFFF"], ink: "#263C63",
        paper: "#F5F7FA", dark_paper: "#1B1C20",
        rainbow: ["#3A67A6", "#5D8DCD", "#8AA9C6", "#5975AD", "#7D90B0", "#527E94"],
        boundary: "#3A67A6", relationship: "#243C73", summary: "#5975AD",
    }.theme(),
    BranchPalette {
        id: "candy", names: ["糖果", "Candy"],
        root: ["#BD5D93", "#FFFFFF"], ink: "#674368",
        paper: "#FFFAFD", dark_paper: "#1B1C20",
        rainbow: ["#F3A3BF", "#F7C77A", "#90D5BE", "#9BC8F2", "#C6B2F5", "#F0B1A8"],
        boundary: "#BD5D93", relationship: "#F3A3BF", summary: "#A67EA6",
    }.theme(),
    BranchPalette {
        id: "frost", names: ["霜色", "Frost"],
        root: ["#383D47", "#FFFFFF"], ink: "#293341",
        paper: "#FFFFFF", dark_paper: "#1B1C20",
        rainbow: ["#E95F59", "#F2AC4C", "#69B785", "#55A3DD", "#9F83D8", "#E488AE"],
        boundary: "#55A3DD", relationship: "#E95F59", summary: "#7B8494",
    }.theme(),
    BranchPalette {
        id: "neon", names: ["夜霓虹", "Night Neon"],
        root: ["#363D54", "#F6F8FF"], ink: "#E8EBFA",
        paper: "#141823", dark_paper: "#141823",
        rainbow: ["#F87CB8", "#FFD46B", "#76E8B5", "#69C7F6", "#AD98FF", "#F9A78C"],
        boundary: "#69C7F6", relationship: "#F87CB8", summary: "#AD98FF",
    }.theme(),
    BranchPalette {
        id: "graphite", names: ["石墨", "Graphite"],
        root: ["#D3D8DF", "#212327"], ink: "#F0F2F4",
        paper: "#202327", dark_paper: "#202327",
        rainbow: ["#E5A16F", "#9BC6A8", "#80A9D5", "#B2A4D7", "#CF9BB4", "#D5C28A"],
        boundary: "#80A9D5", relationship: "#E5A16F", summary: "#A3ACB8",
    }.theme(),
    MindMapColorTheme {
        id: "business",
        name_zh: "商务石墨",
        name_en: "Business",
        root_fill: "#27272A",
        root_border: "#52525B",
        root_text: "#FFFFFF",
        main_fill: "#F4F4F5",
        main_border: "#71717A",
        main_text: "#18181B",
        sub_fill: "#FFFFFF",
        sub_border: "#D4D4D8",
        sub_text: "#27272A",
        rainbow: [
            "#3B82F6", "#6366F1", "#0D9488", "#D97706", "#DC2626", "#4B5563",
        ],
        boundary_color: "#D97706",
        relationship_color: "#3B82F6",
        summary_color: "#D97706",
        dark_canvas_bg: "#1C1C1E",
        light_canvas_bg: "#F4F4F5",
    },
    MindMapColorTheme {
        id: "warm",
        name_zh: "暖纸书卷",
        name_en: "Warm",
        root_fill: "#5C3D2E",
        root_border: "#C08A2E",
        root_text: "#FFFDF9",
        main_fill: "#FDF3E3",
        main_border: "#D4A373",
        main_text: "#3F3528",
        sub_fill: "#FCF8EF",
        sub_border: "#DFD3BF",
        sub_text: "#3F3528",
        rainbow: [
            "#C85A32", "#2F855A", "#2B6CB0", "#B7791F", "#805AD5", "#C53030",
        ],
        boundary_color: "#B7791F",
        relationship_color: "#C85A32",
        summary_color: "#B7791F",
        dark_canvas_bg: "#26211D",
        light_canvas_bg: "#EFE8DA",
    },
];

pub fn mind_map_theme(id: &str) -> &'static MindMapColorTheme {
    let key = id.trim().to_ascii_lowercase();
    MIND_MAP_THEMES
        .iter()
        .find(|t| t.id == key || t.name_en.eq_ignore_ascii_case(&key) || t.name_zh == key)
        .unwrap_or(&MIND_MAP_THEMES[0])
}

// Foundation's caseInsensitiveCompare uses Unicode case folding. These are
// the non-ASCII folds that can occur in the 15 native ASCII IDs/names.
fn inspector_theme_key(value: &str) -> Cow<'_, str> {
    let value = inspector_trim(value);
    if value.is_ascii() {
        return Cow::Borrowed(value);
    }
    let mut folded = String::with_capacity(value.len());
    for ch in value.chars() {
        match ch {
            'ſ' => folded.push('s'),
            'ß' | 'ẞ' => folded.push_str("ss"),
            'ﬅ' | 'ﬆ' => folded.push_str("st"),
            _ => folded.push(ch),
        }
    }
    Cow::Owned(folded)
}

/// Native ThemePalette.lookup has no legacy cross-platform or Chinese aliases.
pub(crate) fn native_inspector_theme(value: &str) -> &'static MindMapColorTheme {
    let key = inspector_theme_key(value);
    MIND_MAP_THEMES
        .iter()
        .find(|theme| {
            !matches!(theme.id, "business" | "warm")
                && (theme.id.eq_ignore_ascii_case(&key) || theme.name_en.eq_ignore_ascii_case(&key))
        })
        .unwrap_or(&MIND_MAP_THEMES[0])
}

impl crate::model::Sheet {
    /// Theme changes reset the previous paper so the new workbook palette is visible.
    pub fn apply_theme(&mut self, theme: &MindMapColorTheme) {
        self.theme = theme.id.to_owned();
        self.options.background = None;
    }
}

/// Independent workbook colors. Embedded editors may substitute their own paper
/// and primary ink only when the original sheet is eligible for a host surface.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CanvasPalette {
    pub paper: String,
    pub ink: String,
    pub uses_host_paper: bool,
    #[serde(default = "callouts::default_fill")]
    pub callout_fill: String,
    #[serde(default = "callouts::default_text")]
    pub callout_text: String,
}

impl Default for CanvasPalette {
    fn default() -> Self {
        canvas_palette("aurora", None, false)
    }
}

pub(crate) struct ResolvedCanvas {
    pub theme: &'static MindMapColorTheme,
    pub palette: CanvasPalette,
    pub adapted: bool,
    pub dark: bool,
}

fn dark_theme(theme: &MindMapColorTheme) -> bool {
    matches!(theme.id, "midnight" | "neon" | "graphite")
}

/// NSColor.canvasHex accepts one optional hash and RGB/RGBA in either length.
pub(crate) fn canvas_hex(color: &str) -> Option<String> {
    let hex = color.trim();
    let hex = hex.strip_prefix('#').unwrap_or(hex);
    if !matches!(hex.len(), 3 | 4 | 6 | 8) || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let mut canonical = String::with_capacity(9);
    canonical.push('#');
    for b in hex.bytes() {
        let digit = char::from(b.to_ascii_uppercase());
        canonical.push(digit);
        if hex.len() <= 4 {
            canonical.push(digit);
        }
    }
    Some(canonical)
}

// Export.Ink preserves explicit backgrounds, including white. Swift emits black
// for an invalid six-digit value, or zero alpha for "transparent"/"none".
fn export_hex(value: &str) -> String {
    if value.eq_ignore_ascii_case("transparent") || value.eq_ignore_ascii_case("none") {
        return "#00000000".into();
    }
    let raw = value.trim().replace('#', "");
    let raw = if matches!(raw.chars().count(), 3 | 4) {
        raw.chars().flat_map(|c| [c, c]).collect::<String>()
    } else {
        raw
    };
    let bits = u64::from_str_radix(&raw, 16).unwrap_or(0);
    if raw.chars().count() == 8 {
        format!("#{:08X}", bits as u32)
    } else {
        format!("#{:06X}", bits & 0xffffff)
    }
}

fn channels(hex: &str) -> Option<[f64; 3]> {
    let raw = hex.strip_prefix('#')?.get(..6)?;
    let rgb = u32::from_str_radix(raw, 16).ok()?;
    Some([(rgb >> 16) & 255, (rgb >> 8) & 255, rgb & 255].map(f64::from))
}

pub(crate) fn dark_paper(hex: &str) -> bool {
    channels(hex).is_some_and(|rgb| {
        brightness(rgb.map(|channel| channel / 255.0)) < DARK_PAPER_LUMINANCE
    })
}

fn visible_on_dark(hex: &str, fallback: &str) -> String {
    let Some(channels) = channels(hex) else {
        return fallback.to_owned();
    };
    let lum = (0.299 * channels[0] + 0.587 * channels[1] + 0.114 * channels[2]) / 255.;
    if lum >= 0.34 {
        return hex.to_owned();
    }
    let lift = (0.56 - lum).min(0.55);
    let [r, g, b] = channels.map(|v| (v + (255. - v) * lift).round() as u8);
    format!("#{r:02X}{g:02X}{b:02X}")
}

impl ResolvedCanvas {
    pub(crate) fn resolved_branch(&self, index: usize) -> String {
        let branch = self.theme.rainbow[index % self.theme.rainbow.len()];
        if self.adapted {
            visible_on_dark(branch, "#8A95A8")
        } else {
            branch.to_owned()
        }
    }
    pub(crate) fn root_fill(&self) -> String {
        if self.adapted {
            "#2D3648"
        } else {
            self.theme.root_fill
        }
        .to_owned()
    }
    pub(crate) fn root_ink(&self) -> &'static str {
        if self.adapted {
            "#F8FAFC"
        } else {
            self.theme.root_text
        }
    }
    pub(crate) fn apply_host(&mut self, paper: Option<&str>, ink: Option<&str>) {
        if !self.palette.uses_host_paper {
            return;
        }
        if let Some(paper) = paper.and_then(canvas_hex) {
            self.dark = dark_paper(&paper);
            self.palette.paper = paper;
            if let Some(ink) = ink.and_then(canvas_hex) {
                self.palette.ink = ink;
            }
        }
    }
}

fn resolved(
    theme: &'static MindMapColorTheme,
    explicit: Option<String>,
    adapted: bool,
    uses_host_paper: bool,
) -> ResolvedCanvas {
    let fallback = if adapted {
        theme.dark_canvas_bg
    } else {
        theme.light_canvas_bg
    };
    let paper = explicit.unwrap_or_else(|| fallback.to_owned());
    let dark = dark_paper(&paper);
    let ink = if adapted { "#ECEEF2" } else { theme.sub_text }.to_owned();
    let (callout_fill, callout_text) = callouts::colors(theme.id, adapted);
    ResolvedCanvas {
        theme,
        palette: CanvasPalette {
            paper,
            ink,
            uses_host_paper,
            callout_fill: callout_fill.to_owned(),
            callout_text: callout_text.to_owned(),
        },
        adapted,
        dark,
    }
}

pub(crate) fn resolve_canvas(
    theme_id: &str,
    background: Option<&str>,
    dark_appearance: bool,
) -> ResolvedCanvas {
    let theme = mind_map_theme(theme_id);
    let custom = background.map(str::trim).filter(|s| {
        !s.is_empty() && !s.eq_ignore_ascii_case("#FFF") && !s.eq_ignore_ascii_case("#FFFFFF")
    });
    // Even an unparsable custom value suppresses host substitution in MapCanvas.updatePalette.
    let eligible = custom.is_none() && !dark_theme(theme);
    resolved(
        theme,
        custom.and_then(canvas_hex),
        dark_appearance && eligible,
        eligible,
    )
}

pub fn canvas_palette(
    theme_id: &str,
    background: Option<&str>,
    dark_appearance: bool,
) -> CanvasPalette {
    resolve_canvas(theme_id, background, dark_appearance).palette
}

pub(crate) fn resolve_export(
    theme_id: &str,
    background: Option<&str>,
    dark_appearance: bool,
) -> ResolvedCanvas {
    let theme = mind_map_theme(theme_id);
    // --dark is an explicit export request in the cross-platform CLI. The
    // ordinary native export uses the file palette, independent of desktop appearance.
    let adapted = dark_appearance && background.is_none() && !dark_theme(theme);
    resolved(theme, background.map(export_hex), adapted, false)
}

pub fn export_palette(
    theme_id: &str,
    background: Option<&str>,
    dark_appearance: bool,
) -> CanvasPalette {
    resolve_export(theme_id, background, dark_appearance).palette
}

pub fn annotation_colors(id: &str, dark_host: bool) -> [String; 3] {
    let theme = mind_map_theme(id);
    let adapt = dark_host && !dark_theme(theme);
    [
        (theme.boundary_color, "#6B9BFF"),
        (theme.relationship_color, "#F27461"),
        (theme.summary_color, "#94A3B8"),
    ]
    .map(|(hex, fallback)| {
        if adapt {
            visible_on_dark(hex, fallback)
        } else {
            hex.to_owned()
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn built_in_dark_palettes_keep_their_paper_on_a_light_host() {
        for (id, paper, ink) in [
            ("midnight", "#191D27", "#E8ECF6"),
            ("neon", "#141823", "#E8EBFA"),
            ("graphite", "#202327", "#F0F2F4"),
        ] {
            for value in [None, Some("  #fff "), Some("#FFFFFF")] {
                let mut c = resolve_canvas(id, value, false);
                c.apply_host(Some("#eee"), Some("#111"));
                assert!(c.dark && !c.adapted && !c.palette.uses_host_paper);
                assert_eq!(
                    (c.palette.paper.as_str(), c.palette.ink.as_str()),
                    (paper, ink)
                );
            }
        }
    }

    #[test]
    fn custom_paper_controls_brightness_without_adapting_the_palette() {
        for (custom, paper, dark) in [
            ("#F8F1DF", "#F8F1DF", false),
            ("#222", "#222222", true),
            ("#abc8", "#AABBCC88", false),
            ("not-a-color", "#F8F9FC", false),
            ("FFFFFF", "#FFFFFF", false),
        ] {
            let mut c = resolve_canvas("aurora", Some(custom), true);
            c.apply_host(Some("#212121"), Some("#ffffff"));
            assert!(!c.adapted && !c.palette.uses_host_paper);
            assert_eq!(c.dark, dark);
            assert_eq!(
                (c.palette.paper.as_str(), c.palette.ink.as_str()),
                (paper, "#25334D")
            );
        }
        // Use the original sRGB channel weights and threshold, not linear WCAG luminance.
        assert!(!resolve_canvas("aurora", Some("#666666"), true).dark);
    }

    #[test]
    fn eligible_host_substitutes_both_colors_only_with_real_paper() {
        let mut c = resolve_canvas("Aurora", Some(" #fFfFfF "), true);
        assert!(c.adapted && c.dark && c.palette.uses_host_paper);
        assert_eq!(
            (c.palette.paper.as_str(), c.palette.ink.as_str()),
            ("#1B1C20", "#ECEEF2")
        );
        assert_eq!(c.root_ink(), "#F8FAFC");
        c.apply_host(None, Some("#090"));
        assert_eq!(c.palette.ink, "#ECEEF2");
        c.apply_host(Some("#ead"), Some("#120"));
        assert_eq!(
            (c.palette.paper.as_str(), c.palette.ink.as_str()),
            ("#EEAADD", "#112200")
        );
        assert!(!c.dark);
    }

    #[test]
    fn explicit_export_white_and_transparency_follow_the_file() {
        assert_eq!(
            canvas_palette("midnight", Some("#fff"), false).paper,
            "#191D27"
        );
        assert_eq!(
            export_palette("midnight", Some("#fff"), false).paper,
            "#FFFFFF"
        );
        assert_eq!(export_palette("aurora", None, false).paper, "#F8F9FC");
        assert_eq!(
            export_palette("aurora", Some("transparent"), false).paper,
            "#00000000"
        );
        assert_eq!(export_palette("aurora", Some(""), false).paper, "#000000");
    }
}
