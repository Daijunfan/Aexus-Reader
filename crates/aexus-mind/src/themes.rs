use serde::{Deserialize, Serialize};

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

pub const MIND_MAP_THEMES: &[MindMapColorTheme] = &[
    MindMapColorTheme {
        id: "aurora",
        name_zh: "极光",
        name_en: "Aurora",
        root_fill: "#25334D",
        root_border: "#25334D",
        root_text: "#FFFFFF",
        main_fill: "#F18A82",
        main_border: "#F18A82",
        main_text: "#25334D",
        sub_fill: "#F8F9FC",
        sub_border: "#F18A82",
        sub_text: "#25334D",
        rainbow: [
            "#F18A82", "#F2BA66", "#78BDA2", "#6FADE0", "#A596DF", "#DA91BC",
        ],
        boundary_color: "#6FADE0",
        relationship_color: "#E06D68",
        summary_color: "#7C8AA5",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#F8F9FC",
    },
    MindMapColorTheme {
        id: "classic",
        name_zh: "经典",
        name_en: "Classic",
        root_fill: "#05052E",
        root_border: "#05052E",
        root_text: "#FFFFFF",
        main_fill: "#FF453A",
        main_border: "#FF453A",
        main_text: "#17171B",
        sub_fill: "#FFFFFF",
        sub_border: "#FF453A",
        sub_text: "#17171B",
        rainbow: [
            "#FF453A", "#FFA344", "#F5D51B", "#00BF88", "#468BFA", "#9870DB",
        ],
        boundary_color: "#468BFA",
        relationship_color: "#FF453A",
        summary_color: "#6B7280",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#FFFFFF",
    },
    MindMapColorTheme {
        id: "midnight",
        name_zh: "午夜",
        name_en: "Midnight",
        root_fill: "#5269C7",
        root_border: "#5269C7",
        root_text: "#FFFFFF",
        main_fill: "#7D9DF6",
        main_border: "#7D9DF6",
        main_text: "#E8ECF6",
        sub_fill: "#191D27",
        sub_border: "#7D9DF6",
        sub_text: "#E8ECF6",
        rainbow: [
            "#7D9DF6", "#64C5B3", "#E2AB76", "#BD98E9", "#EE94AD", "#A0BACD",
        ],
        boundary_color: "#7D9DF6",
        relationship_color: "#EE94AD",
        summary_color: "#9AA7C0",
        dark_canvas_bg: "#191D27",
        light_canvas_bg: "#191D27",
    },
    MindMapColorTheme {
        id: "paper",
        name_zh: "纸张",
        name_en: "Paper",
        root_fill: "#55463A",
        root_border: "#55463A",
        root_text: "#FFFFFF",
        main_fill: "#C78160",
        main_border: "#C78160",
        main_text: "#413A32",
        sub_fill: "#FAF8F1",
        sub_border: "#C78160",
        sub_text: "#413A32",
        rainbow: [
            "#C78160", "#B29A55", "#7B9872", "#6E9CA7", "#A18DAD", "#B78D90",
        ],
        boundary_color: "#8C7B6B",
        relationship_color: "#C78160",
        summary_color: "#7D7063",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#FAF8F1",
    },
    MindMapColorTheme {
        id: "ocean",
        name_zh: "海洋",
        name_en: "Ocean",
        root_fill: "#214A76",
        root_border: "#214A76",
        root_text: "#FFFFFF",
        main_fill: "#397AC4",
        main_border: "#397AC4",
        main_text: "#163B5C",
        sub_fill: "#F2F8FD",
        sub_border: "#397AC4",
        sub_text: "#163B5C",
        rainbow: [
            "#397AC4", "#2195AA", "#48A597", "#788FD6", "#527DB4", "#86ADC8",
        ],
        boundary_color: "#397AC4",
        relationship_color: "#2195AA",
        summary_color: "#527DB4",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#F2F8FD",
    },
    MindMapColorTheme {
        id: "forest",
        name_zh: "森林",
        name_en: "Forest",
        root_fill: "#2D5B42",
        root_border: "#2D5B42",
        root_text: "#FFFFFF",
        main_fill: "#5D906B",
        main_border: "#5D906B",
        main_text: "#2B4935",
        sub_fill: "#F5F8F2",
        sub_border: "#5D906B",
        sub_text: "#2B4935",
        rainbow: [
            "#5D906B", "#87A966", "#B0A35D", "#549B95", "#78946A", "#A78869",
        ],
        boundary_color: "#5D906B",
        relationship_color: "#A78869",
        summary_color: "#6C826E",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#F5F8F2",
    },
    MindMapColorTheme {
        id: "lavender",
        name_zh: "薰衣草",
        name_en: "Lavender",
        root_fill: "#6354A6",
        root_border: "#6354A6",
        root_text: "#FFFFFF",
        main_fill: "#8B75CC",
        main_border: "#8B75CC",
        main_text: "#433666",
        sub_fill: "#FAF7FF",
        sub_border: "#8B75CC",
        sub_text: "#433666",
        rainbow: [
            "#8B75CC", "#B47FBD", "#D68DA5", "#7C99CE", "#76B1AA", "#C09B75",
        ],
        boundary_color: "#8B75CC",
        relationship_color: "#D68DA5",
        summary_color: "#7F73A6",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#FAF7FF",
    },
    MindMapColorTheme {
        id: "monochrome",
        name_zh: "黑白",
        name_en: "Monochrome",
        root_fill: "#252525",
        root_border: "#252525",
        root_text: "#FFFFFF",
        main_fill: "#555555",
        main_border: "#555555",
        main_text: "#303030",
        sub_fill: "#FFFFFF",
        sub_border: "#555555",
        sub_text: "#303030",
        rainbow: [
            "#555555", "#777777", "#999999", "#444444", "#666666", "#888888",
        ],
        boundary_color: "#666666",
        relationship_color: "#333333",
        summary_color: "#555555",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#FFFFFF",
    },
    MindMapColorTheme {
        id: "sunset",
        name_zh: "落日",
        name_en: "Sunset",
        root_fill: "#9E463F",
        root_border: "#9E463F",
        root_text: "#FFFFFF",
        main_fill: "#D66C63",
        main_border: "#D66C63",
        main_text: "#613A39",
        sub_fill: "#FFF8F4",
        sub_border: "#D66C63",
        sub_text: "#613A39",
        rainbow: [
            "#D66C63", "#E29A57", "#CB7C94", "#A382C1", "#CA936B", "#80A9A2",
        ],
        boundary_color: "#D66C63",
        relationship_color: "#E29A57",
        summary_color: "#A66A67",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#FFF8F4",
    },
    MindMapColorTheme {
        id: "morandi",
        name_zh: "莫兰迪",
        name_en: "Morandi",
        root_fill: "#7B8584",
        root_border: "#7B8584",
        root_text: "#FFFFFF",
        main_fill: "#B9A4A1",
        main_border: "#B9A4A1",
        main_text: "#4B5354",
        sub_fill: "#F5F2ED",
        sub_border: "#B9A4A1",
        sub_text: "#4B5354",
        rainbow: [
            "#B9A4A1", "#C6B699", "#A0B0A2", "#99A9B9", "#B3A4B9", "#D0ADA0",
        ],
        boundary_color: "#99A9B9",
        relationship_color: "#B9A4A1",
        summary_color: "#858F8E",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#F5F2ED",
    },
    MindMapColorTheme {
        id: "academic",
        name_zh: "学术",
        name_en: "Academic",
        root_fill: "#243C73",
        root_border: "#243C73",
        root_text: "#FFFFFF",
        main_fill: "#3A67A6",
        main_border: "#3A67A6",
        main_text: "#263C63",
        sub_fill: "#F5F7FA",
        sub_border: "#3A67A6",
        sub_text: "#263C63",
        rainbow: [
            "#3A67A6", "#5D8DCD", "#8AA9C6", "#5975AD", "#7D90B0", "#527E94",
        ],
        boundary_color: "#3A67A6",
        relationship_color: "#243C73",
        summary_color: "#5975AD",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#F5F7FA",
    },
    MindMapColorTheme {
        id: "candy",
        name_zh: "糖果",
        name_en: "Candy",
        root_fill: "#BD5D93",
        root_border: "#BD5D93",
        root_text: "#FFFFFF",
        main_fill: "#F3A3BF",
        main_border: "#F3A3BF",
        main_text: "#674368",
        sub_fill: "#FFFAFD",
        sub_border: "#F3A3BF",
        sub_text: "#674368",
        rainbow: [
            "#F3A3BF", "#F7C77A", "#90D5BE", "#9BC8F2", "#C6B2F5", "#F0B1A8",
        ],
        boundary_color: "#BD5D93",
        relationship_color: "#F3A3BF",
        summary_color: "#A67EA6",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#FFFAFD",
    },
    MindMapColorTheme {
        id: "frost",
        name_zh: "霜色",
        name_en: "Frost",
        root_fill: "#383D47",
        root_border: "#383D47",
        root_text: "#FFFFFF",
        main_fill: "#E95F59",
        main_border: "#E95F59",
        main_text: "#293341",
        sub_fill: "#FFFFFF",
        sub_border: "#E95F59",
        sub_text: "#293341",
        rainbow: [
            "#E95F59", "#F2AC4C", "#69B785", "#55A3DD", "#9F83D8", "#E488AE",
        ],
        boundary_color: "#55A3DD",
        relationship_color: "#E95F59",
        summary_color: "#7B8494",
        dark_canvas_bg: "#1B1C20",
        light_canvas_bg: "#FFFFFF",
    },
    MindMapColorTheme {
        id: "neon",
        name_zh: "夜霓虹",
        name_en: "Night Neon",
        root_fill: "#363D54",
        root_border: "#363D54",
        root_text: "#F6F8FF",
        main_fill: "#F87CB8",
        main_border: "#F87CB8",
        main_text: "#E8EBFA",
        sub_fill: "#141823",
        sub_border: "#F87CB8",
        sub_text: "#E8EBFA",
        rainbow: [
            "#F87CB8", "#FFD46B", "#76E8B5", "#69C7F6", "#AD98FF", "#F9A78C",
        ],
        boundary_color: "#69C7F6",
        relationship_color: "#F87CB8",
        summary_color: "#AD98FF",
        dark_canvas_bg: "#141823",
        light_canvas_bg: "#141823",
    },
    MindMapColorTheme {
        id: "graphite",
        name_zh: "石墨",
        name_en: "Graphite",
        root_fill: "#D3D8DF",
        root_border: "#D3D8DF",
        root_text: "#212327",
        main_fill: "#E5A16F",
        main_border: "#E5A16F",
        main_text: "#F0F2F4",
        sub_fill: "#202327",
        sub_border: "#E5A16F",
        sub_text: "#F0F2F4",
        rainbow: [
            "#E5A16F", "#9BC6A8", "#80A9D5", "#B2A4D7", "#CF9BB4", "#D5C28A",
        ],
        boundary_color: "#80A9D5",
        relationship_color: "#E5A16F",
        summary_color: "#A3ACB8",
        dark_canvas_bg: "#202327",
        light_canvas_bg: "#202327",
    },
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
fn canvas_hex(color: &str) -> Option<String> {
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

fn dark_paper(hex: &str) -> bool {
    channels(hex).is_some_and(|[r, g, b]| {
        0.2126 * (r / 255.) + 0.7152 * (g / 255.) + 0.0722 * (b / 255.) < 0.4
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
    ResolvedCanvas {
        theme,
        palette: CanvasPalette {
            paper,
            ink,
            uses_host_paper,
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
