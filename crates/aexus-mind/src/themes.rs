mod callouts;

use crate::color::{brightness, inspector_trim, DARK_PAPER_LUMINANCE};
use serde::{Deserialize, Serialize};
use std::borrow::Cow;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MindMapThemeCategory {
    Classic,
    Nature,
    Academic,
    Dark,
    Vibrant,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MindMapColorTheme {
    pub id: &'static str,
    pub name_zh: &'static str,
    pub name_en: &'static str,
    pub category: MindMapThemeCategory,
    pub is_dark: bool,
    pub is_legacy: bool,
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
    pub callout_fill: &'static str,
    pub callout_text: &'static str,
    pub default_tapered: bool,
    pub default_shadow: bool,
    pub uses_solid_main_topics: bool,
    pub root_shape: &'static str,
    pub main_shape: &'static str,
    pub subtopic_shape: &'static str,
}

struct PaletteStyle {
    tapered: bool,
    shadow: bool,
    solid_main: bool,
    shapes: [&'static str; 3],
}

// Branch palettes derive their header and outline colors from the first branch.
// Business and Warm have independent outline colors and keep their full definitions.
struct BranchPalette {
    id: &'static str,
    names: [&'static str; 2],
    category: MindMapThemeCategory,
    is_dark: bool,
    root: [&'static str; 2],
    ink: &'static str,
    paper: &'static str,
    dark_paper: &'static str,
    callout: [&'static str; 2],
    rainbow: [&'static str; 6],
    boundary: &'static str,
    relationship: &'static str,
    summary: &'static str,
    style: PaletteStyle,
}

impl BranchPalette {
    const fn theme(self) -> MindMapColorTheme {
        MindMapColorTheme {
            id: self.id,
            name_zh: self.names[0],
            name_en: self.names[1],
            category: self.category,
            is_dark: self.is_dark,
            is_legacy: false,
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
            callout_fill: self.callout[0],
            callout_text: self.callout[1],
            default_tapered: self.style.tapered,
            default_shadow: self.style.shadow,
            uses_solid_main_topics: self.style.solid_main,
            root_shape: self.style.shapes[0],
            main_shape: self.style.shapes[1],
            subtopic_shape: self.style.shapes[2],
        }
    }
}

pub const MIND_MAP_THEMES: &[MindMapColorTheme] = &[
    BranchPalette {
        id: "aurora", names: ["极光", "Aurora"],
        category: MindMapThemeCategory::Classic, is_dark: false,
        root: ["#25334D", "#FFFFFF"], ink: "#25334D",
        paper: "#F8F9FC", dark_paper: "#1B1C20",
        callout: ["#FFF6E5", "#25334D"],
        rainbow: ["#F18A82", "#F2BA66", "#78BDA2", "#6FADE0", "#A596DF", "#DA91BC"],
        boundary: "#6FADE0", relationship: "#E06D68", summary: "#7C8AA5",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "classic", names: ["经典", "Classic"],
        category: MindMapThemeCategory::Classic, is_dark: false,
        root: ["#05052E", "#FFFFFF"], ink: "#17171B",
        paper: "#FFFFFF", dark_paper: "#1B1C20",
        callout: ["#FFF8DC", "#17171B"],
        rainbow: ["#FF453A", "#FFA344", "#F5D51B", "#00BF88", "#468BFA", "#9870DB"],
        boundary: "#468BFA", relationship: "#FF453A", summary: "#6B7280",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: true, shapes: ["rounded", "rounded", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "midnight", names: ["午夜", "Midnight"],
        category: MindMapThemeCategory::Dark, is_dark: true,
        root: ["#5269C7", "#FFFFFF"], ink: "#E8ECF6",
        paper: "#191D27", dark_paper: "#191D27",
        callout: ["#2A3142", "#E8ECF6"],
        rainbow: ["#7D9DF6", "#64C5B3", "#E2AB76", "#BD98E9", "#EE94AD", "#A0BACD"],
        boundary: "#7D9DF6", relationship: "#EE94AD", summary: "#9AA7C0",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "paper", names: ["纸张", "Paper"],
        category: MindMapThemeCategory::Academic, is_dark: false,
        root: ["#55463A", "#FFFFFF"], ink: "#413A32",
        paper: "#FAF8F1", dark_paper: "#1B1C20",
        callout: ["#F2EBDC", "#413A32"],
        rainbow: ["#C78160", "#B29A55", "#7B9872", "#6E9CA7", "#A18DAD", "#B78D90"],
        boundary: "#8C7B6B", relationship: "#C78160", summary: "#7D7063",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rect", "rect", "underline"] },
    }.theme(),
    BranchPalette {
        id: "ocean", names: ["海洋", "Ocean"],
        category: MindMapThemeCategory::Nature, is_dark: false,
        root: ["#214A76", "#FFFFFF"], ink: "#163B5C",
        paper: "#F2F8FD", dark_paper: "#1B1C20",
        callout: ["#E5F2FC", "#163B5C"],
        rainbow: ["#397AC4", "#2195AA", "#48A597", "#788FD6", "#527DB4", "#86ADC8"],
        boundary: "#397AC4", relationship: "#2195AA", summary: "#527DB4",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["pill", "rounded", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "forest", names: ["森林", "Forest"],
        category: MindMapThemeCategory::Nature, is_dark: false,
        root: ["#2D5B42", "#FFFFFF"], ink: "#2B4935",
        paper: "#F5F8F2", dark_paper: "#1B1C20",
        callout: ["#EAF2E4", "#2B4935"],
        rainbow: ["#5D906B", "#87A966", "#B0A35D", "#549B95", "#78946A", "#A78869"],
        boundary: "#5D906B", relationship: "#A78869", summary: "#6C826E",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "lavender", names: ["薰衣草", "Lavender"],
        category: MindMapThemeCategory::Nature, is_dark: false,
        root: ["#6354A6", "#FFFFFF"], ink: "#433666",
        paper: "#FAF7FF", dark_paper: "#1B1C20",
        callout: ["#F2ECFC", "#433666"],
        rainbow: ["#8B75CC", "#B47FBD", "#D68DA5", "#7C99CE", "#76B1AA", "#C09B75"],
        boundary: "#8B75CC", relationship: "#D68DA5", summary: "#7F73A6",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["pill", "pill", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "monochrome", names: ["黑白", "Monochrome"],
        category: MindMapThemeCategory::Classic, is_dark: false,
        root: ["#252525", "#FFFFFF"], ink: "#303030",
        paper: "#FFFFFF", dark_paper: "#1B1C20",
        callout: ["#F2F3F5", "#252525"],
        rainbow: ["#555555", "#777777", "#999999", "#444444", "#666666", "#888888"],
        boundary: "#666666", relationship: "#333333", summary: "#555555",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rect", "rect", "underline"] },
    }.theme(),
    BranchPalette {
        id: "sunset", names: ["落日", "Sunset"],
        category: MindMapThemeCategory::Vibrant, is_dark: false,
        root: ["#9E463F", "#FFFFFF"], ink: "#613A39",
        paper: "#FFF8F4", dark_paper: "#1B1C20",
        callout: ["#FFF0E6", "#613A39"],
        rainbow: ["#D66C63", "#E29A57", "#CB7C94", "#A382C1", "#CA936B", "#80A9A2"],
        boundary: "#D66C63", relationship: "#E29A57", summary: "#A66A67",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "morandi", names: ["莫兰迪", "Morandi"],
        category: MindMapThemeCategory::Classic, is_dark: false,
        root: ["#7B8584", "#FFFFFF"], ink: "#4B5354",
        paper: "#F5F2ED", dark_paper: "#1B1C20",
        callout: ["#ECE8E1", "#4B5354"],
        rainbow: ["#B9A4A1", "#C6B699", "#A0B0A2", "#99A9B9", "#B3A4B9", "#D0ADA0"],
        boundary: "#99A9B9", relationship: "#B9A4A1", summary: "#858F8E",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "academic", names: ["学术", "Academic"],
        category: MindMapThemeCategory::Academic, is_dark: false,
        root: ["#243C73", "#FFFFFF"], ink: "#263C63",
        paper: "#F5F7FA", dark_paper: "#1B1C20",
        callout: ["#E9EFF8", "#263C63"],
        rainbow: ["#3A67A6", "#5D8DCD", "#8AA9C6", "#5975AD", "#7D90B0", "#527E94"],
        boundary: "#3A67A6", relationship: "#243C73", summary: "#5975AD",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rect", "rect", "underline"] },
    }.theme(),
    BranchPalette {
        id: "candy", names: ["糖果", "Candy"],
        category: MindMapThemeCategory::Vibrant, is_dark: false,
        root: ["#BD5D93", "#FFFFFF"], ink: "#674368",
        paper: "#FFFAFD", dark_paper: "#1B1C20",
        callout: ["#FFF0F6", "#674368"],
        rainbow: ["#F3A3BF", "#F7C77A", "#90D5BE", "#9BC8F2", "#C6B2F5", "#F0B1A8"],
        boundary: "#BD5D93", relationship: "#F3A3BF", summary: "#A67EA6",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["pill", "pill", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "frost", names: ["霜色", "Frost"],
        category: MindMapThemeCategory::Classic, is_dark: false,
        root: ["#383D47", "#FFFFFF"], ink: "#293341",
        paper: "#FFFFFF", dark_paper: "#1B1C20",
        callout: ["#FFF8E1", "#293341"],
        rainbow: ["#E95F59", "#F2AC4C", "#69B785", "#55A3DD", "#9F83D8", "#E488AE"],
        boundary: "#55A3DD", relationship: "#E95F59", summary: "#7B8494",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "neon", names: ["夜霓虹", "Night Neon"],
        category: MindMapThemeCategory::Dark, is_dark: true,
        root: ["#363D54", "#F6F8FF"], ink: "#E8EBFA",
        paper: "#141823", dark_paper: "#141823",
        callout: ["#252B3D", "#F6F8FF"],
        rainbow: ["#F87CB8", "#FFD46B", "#76E8B5", "#69C7F6", "#AD98FF", "#F9A78C"],
        boundary: "#69C7F6", relationship: "#F87CB8", summary: "#AD98FF",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["pill", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "graphite", names: ["石墨", "Graphite"],
        category: MindMapThemeCategory::Dark, is_dark: true,
        root: ["#D3D8DF", "#212327"], ink: "#F0F2F4",
        paper: "#202327", dark_paper: "#202327",
        callout: ["#2D3138", "#F0F2F4"],
        rainbow: ["#E5A16F", "#9BC6A8", "#80A9D5", "#B2A4D7", "#CF9BB4", "#D5C28A"],
        boundary: "#80A9D5", relationship: "#E5A16F", summary: "#A3ACB8",
        style: PaletteStyle { tapered: false, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    // Curated v1.0.22 palettes across all 5 categories (WCAG 2.1 AA+ verified).
    BranchPalette {
        id: "inkWash", names: ["水墨青花", "Ink Wash"],
        category: MindMapThemeCategory::Academic, is_dark: false,
        root: ["#1C3144", "#FFFFFF"], ink: "#23303E",
        paper: "#F7F6F2", dark_paper: "#181C22",
        callout: ["#EAEFF4", "#23303E"],
        rainbow: ["#2F5D8A", "#4A7C7E", "#8A6D4B", "#5B6C8F", "#6B8270", "#7D5E6B"],
        boundary: "#2F5D8A", relationship: "#8A6D4B", summary: "#5B6C8F",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rect", "rect", "underline"] },
    }.theme(),
    BranchPalette {
        id: "nordicSlate", names: ["北欧岩灰", "Nordic Slate"],
        category: MindMapThemeCategory::Academic, is_dark: false,
        root: ["#2B3A4A", "#FFFFFF"], ink: "#24303C",
        paper: "#F4F6F8", dark_paper: "#191E24",
        callout: ["#E6ECF2", "#24303C"],
        rainbow: ["#4C7294", "#5F8D8B", "#B37A59", "#746B9E", "#6E8B63", "#A66A78"],
        boundary: "#4C7294", relationship: "#B37A59", summary: "#5C6D7E",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "amberStudy", names: ["琥珀书房", "Amber Study"],
        category: MindMapThemeCategory::Academic, is_dark: false,
        root: ["#5C3419", "#FFFDF9"], ink: "#3B2818",
        paper: "#FAF5EB", dark_paper: "#1F1B16",
        callout: ["#F3E7D3", "#3B2818"],
        rainbow: ["#B86B2B", "#3B7A6C", "#486B94", "#9E5342", "#7C6B3B", "#7B5B82"],
        boundary: "#B86B2B", relationship: "#9E5342", summary: "#7C6B3B",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rect", "rect", "underline"] },
    }.theme(),
    BranchPalette {
        id: "cobaltTech", names: ["钴蓝科技", "Cobalt Tech"],
        category: MindMapThemeCategory::Academic, is_dark: false,
        root: ["#1B4596", "#FFFFFF"], ink: "#1B2D4F",
        paper: "#F4F7FC", dark_paper: "#161B26",
        callout: ["#E4ECFA", "#1B2D4F"],
        rainbow: ["#2563EB", "#0891B2", "#4F46E5", "#0D9488", "#D97706", "#7C3AED"],
        boundary: "#2563EB", relationship: "#0891B2", summary: "#475569",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "swissGrid", names: ["瑞士极简", "Swiss Grid"],
        category: MindMapThemeCategory::Classic, is_dark: false,
        root: ["#161618", "#FFFFFF"], ink: "#18181B",
        paper: "#FFFFFF", dark_paper: "#18181B",
        callout: ["#F2F2F4", "#18181B"],
        rainbow: ["#D93829", "#1F56B3", "#C88A14", "#1C7C6B", "#6D44B8", "#52525B"],
        boundary: "#1F56B3", relationship: "#D93829", summary: "#52525B",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rect", "rect", "underline"] },
    }.theme(),
    BranchPalette {
        id: "terracotta", names: ["陶土暖阳", "Terracotta"],
        category: MindMapThemeCategory::Classic, is_dark: false,
        root: ["#8F3D29", "#FFFFFF"], ink: "#4A2B22",
        paper: "#FBF6F1", dark_paper: "#211B18",
        callout: ["#F5E7DC", "#4A2B22"],
        rainbow: ["#C45B3E", "#D18D45", "#5C8A72", "#4F7896", "#9A617A", "#8B7D5B"],
        boundary: "#C45B3E", relationship: "#D18D45", summary: "#8A6558",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "kyotoMatcha", names: ["京都抹茶", "Kyoto Matcha"],
        category: MindMapThemeCategory::Nature, is_dark: false,
        root: ["#2F5233", "#FFFFFF"], ink: "#263B28",
        paper: "#F4F7F0", dark_paper: "#181F19",
        callout: ["#E7EFE0", "#263B28"],
        rainbow: ["#5B8A4E", "#8EA85A", "#4A8B7C", "#B5894C", "#6E8594", "#9E7065"],
        boundary: "#5B8A4E", relationship: "#B5894C", summary: "#5D7360",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "sakuraMist", names: ["樱雾粉黛", "Sakura Mist"],
        category: MindMapThemeCategory::Nature, is_dark: false,
        root: ["#8C3559", "#FFFFFF"], ink: "#4D2436",
        paper: "#FDF7F9", dark_paper: "#21181D",
        callout: ["#F8E8EE", "#4D2436"],
        rainbow: ["#D46B92", "#E09675", "#76A89D", "#7E94CE", "#A77EC4", "#C9896B"],
        boundary: "#D46B92", relationship: "#A77EC4", summary: "#8E6577",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["pill", "pill", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "coralBreeze", names: ["珊瑚海风", "Coral Breeze"],
        category: MindMapThemeCategory::Vibrant, is_dark: false,
        root: ["#B0382E", "#FFFFFF"], ink: "#4A2522",
        paper: "#FFF9F6", dark_paper: "#211918",
        callout: ["#FCEBE6", "#4A2522"],
        rainbow: ["#E85D4F", "#1F9D97", "#F09B3E", "#3B7DD8", "#8C5FD4", "#D95D8E"],
        boundary: "#1F9D97", relationship: "#E85D4F", summary: "#8C635E",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["pill", "rounded", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "bauhaus", names: ["包豪斯", "Bauhaus"],
        category: MindMapThemeCategory::Vibrant, is_dark: false,
        root: ["#1D3557", "#FFFFFF"], ink: "#1C1E21",
        paper: "#FAF8F5", dark_paper: "#1B1C20",
        callout: ["#F2ECE1", "#1C1E21"],
        rainbow: ["#D62828", "#2B59C3", "#E09F1F", "#2A9D8F", "#E76F51", "#5C5470"],
        boundary: "#2B59C3", relationship: "#D62828", summary: "#5C5470",
        style: PaletteStyle { tapered: false, shadow: false, solid_main: false, shapes: ["rect", "rect", "rounded"] },
    }.theme(),
    BranchPalette {
        id: "obsidianGold", names: ["黑曜鎏金", "Obsidian Gold"],
        category: MindMapThemeCategory::Dark, is_dark: true,
        root: ["#D4A843", "#141519"], ink: "#EDEAE2",
        paper: "#141519", dark_paper: "#141519",
        callout: ["#22242B", "#EDEAE2"],
        rainbow: ["#E2B857", "#6FB8A6", "#7AA2E3", "#D98A6C", "#B494E0", "#A6B5C9"],
        boundary: "#E2B857", relationship: "#D98A6C", summary: "#A6B5C9",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "tokyoCyber", names: ["东京赛博", "Tokyo Cyber"],
        category: MindMapThemeCategory::Dark, is_dark: true,
        root: ["#3E2A6E", "#F4F6FF"], ink: "#E6EAFF",
        paper: "#111322", dark_paper: "#111322",
        callout: ["#1D213B", "#E6EAFF"],
        rainbow: ["#4CC9F0", "#F72585", "#9B72FF", "#4AD6A7", "#FFB74D", "#729BFF"],
        boundary: "#4CC9F0", relationship: "#F72585", summary: "#9B72FF",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["pill", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "emeraldNight", names: ["翡翠深林", "Emerald Night"],
        category: MindMapThemeCategory::Dark, is_dark: true,
        root: ["#1F5E46", "#F2FBF7"], ink: "#E3F0EA",
        paper: "#111C18", dark_paper: "#111C18",
        callout: ["#1C2E27", "#E3F0EA"],
        rainbow: ["#52C498", "#88C97E", "#6BB2D9", "#E0B46A", "#B594DC", "#E08989"],
        boundary: "#52C498", relationship: "#E0B46A", summary: "#8CB3A4",
        style: PaletteStyle { tapered: true, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "nordDark", names: ["极夜北境", "Nord Dark"],
        category: MindMapThemeCategory::Dark, is_dark: true,
        root: ["#3B5273", "#F2F6FC"], ink: "#E5ECF4",
        paper: "#1E2430", dark_paper: "#1E2430",
        callout: ["#2A3242", "#E5ECF4"],
        rainbow: ["#88C0D0", "#81A1C1", "#A3BE8C", "#EBCB8B", "#D08770", "#B48EAD"],
        boundary: "#88C0D0", relationship: "#D08770", summary: "#9AA8BE",
        style: PaletteStyle { tapered: false, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    BranchPalette {
        id: "espressoNoir", names: ["焦糖暗夜", "Espresso Noir"],
        category: MindMapThemeCategory::Dark, is_dark: true,
        root: ["#5E3A24", "#FDF7F0"], ink: "#F0E6DC",
        paper: "#1C1714", dark_paper: "#1C1714",
        callout: ["#2B231E", "#F0E6DC"],
        rainbow: ["#DE9B63", "#8BB89A", "#7EA4CC", "#D67E7E", "#BBA0D4", "#C9B375"],
        boundary: "#DE9B63", relationship: "#D67E7E", summary: "#B5A598",
        style: PaletteStyle { tapered: false, shadow: true, solid_main: false, shapes: ["rounded", "rounded", "underline"] },
    }.theme(),
    MindMapColorTheme {
        id: "business",
        name_zh: "商务石墨",
        name_en: "Business",
        category: MindMapThemeCategory::Classic,
        is_dark: false,
        is_legacy: true,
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
        callout_fill: "#FFF6E5",
        callout_text: "#25334D",
        default_tapered: false,
        default_shadow: false,
        uses_solid_main_topics: false,
        root_shape: "rect",
        main_shape: "rect",
        subtopic_shape: "underline",
    },
    MindMapColorTheme {
        id: "warm",
        name_zh: "暖纸书卷",
        name_en: "Warm",
        category: MindMapThemeCategory::Academic,
        is_dark: false,
        is_legacy: true,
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
        callout_fill: "#FFF6E5",
        callout_text: "#25334D",
        default_tapered: false,
        default_shadow: false,
        uses_solid_main_topics: false,
        root_shape: "rect",
        main_shape: "rect",
        subtopic_shape: "underline",
    },
];

pub fn mind_map_theme(id: &str) -> &'static MindMapColorTheme {
    let key = id.trim();
    MIND_MAP_THEMES
        .iter()
        .find(|t| {
            t.id.eq_ignore_ascii_case(key)
                || t.name_en.eq_ignore_ascii_case(key)
                || t.name_zh == key
        })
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
            !theme.is_legacy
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
    theme.is_dark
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
    let (callout_fill, callout_text) = callouts::colors(theme, adapted);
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

    fn is_valid_hex6(value: &str) -> bool {
        let Some(hex) = value.strip_prefix('#') else {
            return false;
        };
        hex.len() == 6 && hex.bytes().all(|b| b.is_ascii_hexdigit())
    }

    fn wcag_contrast(fg: &str, bg: &str) -> f64 {
        use crate::color::{contrast_ratio, relative_luminance};
        let fg_rgb = channels(fg)
            .expect("valid fg hex")
            .map(|channel| channel / 255.0);
        let bg_rgb = channels(bg)
            .expect("valid bg hex")
            .map(|channel| channel / 255.0);
        contrast_ratio(relative_luminance(bg_rgb), relative_luminance(fg_rgb))
    }

    #[test]
    fn theme_catalog_invariants_categories_lookup_and_wcag_contrast() {
        use std::collections::HashSet;

        let official: Vec<&MindMapColorTheme> =
            MIND_MAP_THEMES.iter().filter(|t| !t.is_legacy).collect();
        let legacy: Vec<&MindMapColorTheme> =
            MIND_MAP_THEMES.iter().filter(|t| t.is_legacy).collect();
        assert_eq!(official.len(), 30);
        assert_eq!(legacy.len(), 2);

        let mut ids = HashSet::new();
        let mut categories = HashSet::new();

        for theme in MIND_MAP_THEMES {
            assert!(
                ids.insert(theme.id.to_ascii_lowercase()),
                "duplicate theme id: {}",
                theme.id
            );
            assert!(!theme.name_zh.trim().is_empty(), "empty name_zh: {}", theme.id);
            assert!(!theme.name_en.trim().is_empty(), "empty name_en: {}", theme.id);
            if !theme.is_legacy {
                categories.insert(theme.category);
            }

            for (field, hex) in [
                ("root_fill", theme.root_fill),
                ("root_border", theme.root_border),
                ("root_text", theme.root_text),
                ("main_fill", theme.main_fill),
                ("main_border", theme.main_border),
                ("main_text", theme.main_text),
                ("sub_fill", theme.sub_fill),
                ("sub_border", theme.sub_border),
                ("sub_text", theme.sub_text),
                ("boundary_color", theme.boundary_color),
                ("relationship_color", theme.relationship_color),
                ("summary_color", theme.summary_color),
                ("dark_canvas_bg", theme.dark_canvas_bg),
                ("light_canvas_bg", theme.light_canvas_bg),
                ("callout_fill", theme.callout_fill),
                ("callout_text", theme.callout_text),
            ] {
                assert!(
                    is_valid_hex6(hex),
                    "theme {} field {} has invalid hex {}",
                    theme.id,
                    field,
                    hex
                );
            }
            for (idx, branch_hex) in theme.rainbow.iter().enumerate() {
                assert!(
                    is_valid_hex6(branch_hex),
                    "theme {} rainbow[{idx}] has invalid hex {branch_hex}",
                    theme.id
                );
            }

            assert!(
                matches!(theme.root_shape, "rounded" | "pill" | "rect"),
                "theme {} invalid root_shape {}",
                theme.id,
                theme.root_shape
            );
            assert!(
                matches!(theme.main_shape, "rounded" | "pill" | "rect"),
                "theme {} invalid main_shape {}",
                theme.id,
                theme.main_shape
            );
            assert!(
                matches!(theme.subtopic_shape, "rounded" | "underline"),
                "theme {} invalid subtopic_shape {}",
                theme.id,
                theme.subtopic_shape
            );

            assert_eq!(
                theme.is_dark,
                dark_paper(theme.light_canvas_bg),
                "theme {} is_dark mismatch for light_canvas_bg {}",
                theme.id,
                theme.light_canvas_bg
            );

            assert_eq!(mind_map_theme(theme.id).id, theme.id);
            assert_eq!(mind_map_theme(&theme.id.to_ascii_lowercase()).id, theme.id);
            assert_eq!(mind_map_theme(theme.name_en).id, theme.id);
            assert_eq!(mind_map_theme(theme.name_zh).id, theme.id);

            if theme.is_legacy {
                assert_eq!(native_inspector_theme(theme.id).id, "aurora");
            } else {
                assert_eq!(native_inspector_theme(theme.id).id, theme.id);
                assert_eq!(native_inspector_theme(theme.name_en).id, theme.id);
            }
        }

        assert_eq!(categories.len(), 5, "all 5 theme categories must be covered");

        for theme in &official {
            let sub_contrast = wcag_contrast(theme.sub_text, theme.light_canvas_bg);
            assert!(
                sub_contrast >= 4.5,
                "theme {} sub_text/light_canvas_bg contrast {sub_contrast:.2} < 4.5",
                theme.id
            );
            let callout_contrast = wcag_contrast(theme.callout_text, theme.callout_fill);
            assert!(
                callout_contrast >= 4.5,
                "theme {} callout_text/callout_fill contrast {callout_contrast:.2} < 4.5",
                theme.id
            );
            let root_contrast = wcag_contrast(theme.root_text, theme.root_fill);
            // Morandi (3.80) and Candy (4.08) are native-parity large-text roots locked by inspector tests.
            let min_root = if matches!(theme.id, "morandi" | "candy") {
                3.0
            } else {
                4.5
            };
            assert!(
                root_contrast >= min_root,
                "theme {} root_text/root_fill contrast {root_contrast:.2} < {min_root}",
                theme.id
            );

            if theme.is_dark {
                let mut canvas = resolve_canvas(theme.id, None, false);
                canvas.apply_host(Some("#EEEEEE"), Some("#111111"));
                assert!(
                    canvas.dark && !canvas.adapted && !canvas.palette.uses_host_paper,
                    "dark theme {} must keep its own dark paper on light host",
                    theme.id
                );
            }
        }
    }

    #[test]
    fn all_official_themes_resolve_in_inspector_automatic_colors() {
        use crate::inspector::inspector_automatic_colors;
        use crate::model::{Sheet, Topic};

        let mut sheet = Sheet::new(
            "Themes",
            Topic::with_children(
                "Root",
                vec![Topic::with_children("Main", vec![Topic::new("Sub")])],
            ),
        );
        let root_id = sheet.root.id.clone();
        let main_id = sheet.root.children[0].id.clone();
        let sub_id = sheet.root.children[0].children[0].id.clone();

        for theme in MIND_MAP_THEMES.iter().filter(|t| !t.is_legacy) {
            sheet.theme = theme.id.to_owned();
            for dark in [false, true] {
                for id in [&root_id, &main_id, &sub_id] {
                    let result = inspector_automatic_colors(&sheet, id, dark);
                    assert!(
                        result.is_ok(),
                        "theme {} dark={dark} failed inspector_automatic_colors: {result:?}",
                        theme.id
                    );
                }
            }
        }
    }
}
