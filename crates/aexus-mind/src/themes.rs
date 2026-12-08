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
    pub dark_canvas_bg: &'static str,
    pub light_canvas_bg: &'static str,
}

pub const MIND_MAP_THEMES: &[MindMapColorTheme] = &[
    MindMapColorTheme {
        id: "classic",
        name_zh: "经典蓝韵",
        name_en: "Classic",
        root_fill: "#1E304B",
        root_border: "#458FF4",
        root_text: "#FFFFFF",
        main_fill: "#FCE7E6",
        main_border: "#E07A7A",
        main_text: "#1F2329",
        sub_fill: "#FFFFFF",
        sub_border: "#D0D7DE",
        sub_text: "#1F2329",
        rainbow: [
            "#E06C75", "#4CAF50", "#458FF4", "#9C78C8", "#F0922B", "#14B8A6",
        ],
        dark_canvas_bg: "#212121",
        light_canvas_bg: "#F2F2F2",
    },
    MindMapColorTheme {
        id: "aurora",
        name_zh: "极光青蓝",
        name_en: "Aurora",
        root_fill: "#1A365D",
        root_border: "#38BDF8",
        root_text: "#FFFFFF",
        main_fill: "#E0F2FE",
        main_border: "#0284C7",
        main_text: "#0F172A",
        sub_fill: "#F8FAFC",
        sub_border: "#CBD5E1",
        sub_text: "#1E293B",
        rainbow: [
            "#0EA5E9", "#8B5CF6", "#10B981", "#F59E0B", "#EC4899", "#06B6D4",
        ],
        dark_canvas_bg: "#161B22",
        light_canvas_bg: "#F4F7FA",
    },
    MindMapColorTheme {
        id: "forest",
        name_zh: "松林护眼",
        name_en: "Forest",
        root_fill: "#1E4620",
        root_border: "#4ADE80",
        root_text: "#FFFFFF",
        main_fill: "#E8F5E9",
        main_border: "#43A047",
        main_text: "#1B3B20",
        sub_fill: "#F4FBF2",
        sub_border: "#A5D6A7",
        sub_text: "#1B3B20",
        rainbow: [
            "#2E7D32", "#00897B", "#558B2F", "#F9A825", "#0277BD", "#6D4C41",
        ],
        dark_canvas_bg: "#18231B",
        light_canvas_bg: "#E9F3DF",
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
        dark_canvas_bg: "#26211D",
        light_canvas_bg: "#EFE8DA",
    },
];

pub fn mind_map_theme(id: &str) -> &'static MindMapColorTheme {
    let key = id.trim().to_ascii_lowercase();
    MIND_MAP_THEMES
        .iter()
        .find(|t| t.id == key)
        .unwrap_or(&MIND_MAP_THEMES[0])
}
