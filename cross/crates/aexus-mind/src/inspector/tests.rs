// Regression expectations come from native Inspector.swift and ThemePalette.all.
use crate::{
    inspector_automatic_colors, mind_map_theme, InspectorAutomaticColors, InspectorColorError,
    RgbaColor, Sheet, Topic,
};
use serde_json::json;

fn topic(id: &str, children: Vec<Topic>) -> Topic {
    let mut topic = Topic::with_children(id, children);
    topic.id = id.to_owned();
    topic
}

fn fixture() -> Sheet {
    let mut sheet = Sheet::new(
        "Inspector",
        topic("ROOT", vec![topic("A", vec![]), topic("B", vec![topic("B1", vec![])])]),
    );
    sheet.theme = "frost".into();
    sheet.floating = vec![
        topic("F0", vec![]),
        topic("F1", vec![
            topic("F1-A", vec![]),
            topic("F1-B", vec![topic("F1-B1", vec![])]),
        ]),
    ];
    sheet
}

fn colors(sheet: &Sheet, id: &str, dark: bool) -> InspectorAutomaticColors {
    inspector_automatic_colors(sheet, id, dark).expect("fixture topic must resolve")
}

// RGB expectations use byte units, including fractional composite values; alpha is normalized.
fn assert_rgba(actual: RgbaColor, [r, g, b, a]: [f64; 4]) {
    for (actual, expected) in [actual.r, actual.g, actual.b, actual.a]
        .into_iter()
        .zip([r / 255.0, g / 255.0, b / 255.0, a])
    {
        assert!((actual - expected).abs() < 1e-12, "{actual} != {expected}");
    }
}

#[test]
fn collapsed_attached_topics_keep_original_depth_and_branch() {
    let mut sheet = fixture();
    sheet.root.children[1].collapsed = true;
    for (id, fill, border) in [
        ("ROOT", [56.0, 61.0, 71.0, 1.0], [56.0, 61.0, 71.0, 1.0]),
        ("A", [251.26, 227.8, 226.78, 1.0], [233.0, 95.0, 89.0, 1.0]),
        ("B", [252.79, 240.89, 224.57, 1.0], [242.0, 172.0, 76.0, 1.0]),
        ("B1", [255.0, 255.0, 255.0, 1.0], [242.0, 172.0, 76.0, 1.0]),
    ] {
        let automatic = colors(&sheet, id, false);
        assert_rgba(automatic.fill, fill);
        assert_rgba(automatic.border, border);
    }
}

#[test]
fn floating_roots_are_not_the_main_root_and_children_restart_branch_indices() {
    let mut sheet = fixture();
    sheet.floating[1].collapsed = true;
    for (id, fill, border) in [
        ("F0", [255.0, 255.0, 255.0, 1.0], [242.0, 172.0, 76.0, 1.0]),
        ("F1", [255.0, 255.0, 255.0, 1.0], [105.0, 183.0, 133.0, 1.0]),
        ("F1-A", [251.26, 227.8, 226.78, 1.0], [233.0, 95.0, 89.0, 1.0]),
        ("F1-B", [252.79, 240.89, 224.57, 1.0], [242.0, 172.0, 76.0, 1.0]),
        ("F1-B1", [255.0, 255.0, 255.0, 1.0], [242.0, 172.0, 76.0, 1.0]),
    ] {
        let automatic = colors(&sheet, id, false);
        assert_rgba(automatic.fill, fill);
        assert_rgba(automatic.border, border);
        assert_rgba(automatic.text, [41.0, 51.0, 65.0, 1.0]);
    }
}

#[test]
fn identity_is_case_insensitive_canonical_id_without_foreign_aliases() {
    let mut sheet = fixture();
    sheet.root.children[0].foreign_id = Some("legacy-alias".into());
    sheet.floating[0].foreign_id = Some("a".into());
    assert_eq!(colors(&sheet, "a", false), colors(&sheet, "A", false));
    assert_eq!(colors(&sheet, "root", false), colors(&sheet, "ROOT", false));
    for id in ["legacy-alias", "missing", " ROOT "] {
        assert!(matches!(
            inspector_automatic_colors(&sheet, id, false),
            Err(InspectorColorError::TopicNotFound { topic_id }) if topic_id == id
        ));
    }
}

#[test]
fn duplicate_targets_are_rejected_even_after_a_root_or_collapsed_match() {
    for id in ["ROOT", "A", "F1-B1"] {
        let mut sheet = fixture();
        sheet.floating[0].collapsed = true;
        sheet.floating[0].children.push(topic(&id.to_ascii_lowercase(), vec![]));
        assert!(matches!(
            inspector_automatic_colors(&sheet, id, false),
            Err(InspectorColorError::AmbiguousTopic { topic_id }) if topic_id == id
        ));
        assert_rgba(colors(&sheet, "B", false).border, [242.0, 172.0, 76.0, 1.0]);
    }
}

#[test]
fn rainbow_wraps_original_indices_and_disabled_rainbow_uses_first_branch() {
    let mut sheet = fixture();
    for index in 2..8 {
        sheet.root.children.push(topic(&format!("N{index}"), vec![]));
    }
    assert_rgba(colors(&sheet, "N6", false).border, [233.0, 95.0, 89.0, 1.0]);
    assert_rgba(colors(&sheet, "N7", false).border, [242.0, 172.0, 76.0, 1.0]);
    sheet.options.rainbow = false;
    for id in ["B", "B1", "F1", "F1-B", "F1-B1", "N7"] {
        assert_rgba(colors(&sheet, id, false).border, [233.0, 95.0, 89.0, 1.0]);
    }
    assert_rgba(colors(&sheet, "B", false).fill, [251.26, 227.8, 226.78, 1.0]);
}

#[test]
fn dark_adaptation_changes_paper_and_topic_ink_but_keeps_raw_root_and_branches() {
    let sheet = fixture();
    assert_rgba(colors(&sheet, "B1", false).fill, [255.0, 255.0, 255.0, 1.0]);
    assert_rgba(colors(&sheet, "B1", true).fill, [26.0, 28.0, 33.0, 1.0]);
    assert_rgba(colors(&sheet, "B1", true).text, [234.0, 236.0, 240.0, 1.0]);
    let branch = colors(&sheet, "A", true);
    assert_rgba(branch.fill, [67.4, 41.4, 44.2, 1.0]);
    assert_rgba(branch.border, [233.0, 95.0, 89.0, 1.0]);
    assert_eq!(colors(&sheet, "ROOT", true), colors(&sheet, "ROOT", false));
}

#[test]
fn background_presence_blocks_adaptation_and_raw_dark_palettes_stay_raw() {
    let mut sheet = fixture();
    for background in ["", "invalid", "#GGGGGG", "#0000", "#FFF", "#FFFFFF"] {
        sheet.options.background = Some(background.into());
        let automatic = colors(&sheet, "B1", true);
        assert_rgba(automatic.fill, [255.0, 255.0, 255.0, 1.0]);
        assert_rgba(automatic.text, [41.0, 51.0, 65.0, 1.0]);
    }
    sheet.options.background = Some("#000000".into());
    assert_rgba(colors(&sheet, "A", true).fill, [46.6, 19.0, 17.8, 1.0]);
    assert_rgba(colors(&sheet, "A", true).text, [255.0, 255.0, 255.0, 1.0]);
    sheet.options.background = None;
    for theme in ["midnight", "neon", "graphite"] {
        sheet.theme = theme.into();
        for id in ["ROOT", "A", "B1"] {
            assert_eq!(colors(&sheet, id, true), colors(&sheet, id, false));
        }
    }
}

#[test]
fn native_palette_names_use_raw_colors_and_do_not_accept_legacy_aliases() {
    let mut sheet = fixture();
    for (id, name, rgb) in [
        ("aurora", "Aurora", [37.0, 51.0, 77.0, 1.0]),
        ("classic", "Classic", [5.0, 5.0, 46.0, 1.0]),
        ("midnight", "Midnight", [82.0, 105.0, 199.0, 1.0]),
        ("paper", "Paper", [85.0, 70.0, 58.0, 1.0]),
        ("ocean", "Ocean", [33.0, 74.0, 118.0, 1.0]),
        ("forest", "Forest", [45.0, 91.0, 66.0, 1.0]),
        ("lavender", "Lavender", [99.0, 84.0, 166.0, 1.0]),
        ("monochrome", "Monochrome", [37.0, 37.0, 37.0, 1.0]),
        ("sunset", "Sunset", [158.0, 70.0, 63.0, 1.0]),
        ("morandi", "Morandi", [123.0, 133.0, 132.0, 1.0]),
        ("academic", "Academic", [36.0, 60.0, 115.0, 1.0]),
        ("candy", "Candy", [189.0, 93.0, 147.0, 1.0]),
        ("frost", "Frost", [56.0, 61.0, 71.0, 1.0]),
        ("neon", "Night Neon", [54.0, 61.0, 84.0, 1.0]),
        ("graphite", "Graphite", [211.0, 216.0, 223.0, 1.0]),
    ] {
        for selector in [id.to_owned(), format!(" \t{} \n", name.to_ascii_uppercase())] {
            sheet.theme = selector;
            assert_rgba(colors(&sheet, "ROOT", false).fill, rgb);
        }
    }
    sheet.theme = "\u{200b}Night Neon\u{200b}".into();
    assert_rgba(colors(&sheet, "ROOT", false).fill, [54.0, 61.0, 84.0, 1.0]);
    for (selector, rgb) in [
        ("ſUNSET", [158.0, 70.0, 63.0, 1.0]),
        ("claßic", [5.0, 5.0, 46.0, 1.0]),
        ("claẞic", [5.0, 5.0, 46.0, 1.0]),
        ("foreﬆ", [45.0, 91.0, 66.0, 1.0]),
        ("froﬅ", [56.0, 61.0, 71.0, 1.0]),
    ] {
        sheet.theme = selector.into();
        assert_rgba(colors(&sheet, "ROOT", false).fill, rgb);
    }
    for selector in ["business", "warm", "经典", "午夜", "unknown", "classıc", "fŕost"] {
        sheet.theme = selector.into();
        assert_rgba(colors(&sheet, "ROOT", false).fill, [37.0, 51.0, 77.0, 1.0]);
    }
    assert_eq!(mind_map_theme("business").id, "business");
    assert_eq!(mind_map_theme("经典").id, "classic");
}

#[test]
fn root_automatic_fill_ignores_overrides_and_border_keeps_unscaled_intrinsic_alpha() {
    let mut sheet = fixture();
    sheet.root.style.fill = Some("#00FF0080".into());
    sheet.root.style.fill_opacity = Some(0.25);
    let automatic = colors(&sheet, "ROOT", false);
    assert_rgba(automatic.fill, [56.0, 61.0, 71.0, 1.0]);
    assert_rgba(automatic.border, [0.0, 255.0, 0.0, 128.0 / 255.0]);
    assert_rgba(automatic.text, [23.0, 32.0, 51.0, 1.0]);
    sheet.root.style.fill = Some("#000000".into());
    for (opacity, ink) in [
        (-1.0, [23.0, 32.0, 51.0, 1.0]),
        (0.0, [23.0, 32.0, 51.0, 1.0]),
        (0.25, [23.0, 32.0, 51.0, 1.0]),
        (1.0, [255.0, 255.0, 255.0, 1.0]),
        (2.0, [255.0, 255.0, 255.0, 1.0]),
        (f64::NEG_INFINITY, [23.0, 32.0, 51.0, 1.0]),
        (f64::INFINITY, [255.0, 255.0, 255.0, 1.0]),
        (f64::NAN, [255.0, 255.0, 255.0, 1.0]),
    ] {
        sheet.root.style.fill_opacity = Some(opacity);
        let automatic = colors(&sheet, "ROOT", false);
        assert_rgba(automatic.fill, [56.0, 61.0, 71.0, 1.0]);
        assert_rgba(automatic.border, [0.0, 0.0, 0.0, 1.0]);
        assert_rgba(automatic.text, ink);
    }
}

#[test]
fn nonroot_automatic_swatches_ignore_explicit_border_branch_and_text_colors() {
    let mut sheet = fixture();
    let baseline = colors(&sheet, "A", false);
    let style = &mut sheet.root.children[0].style;
    style.fill = Some("#000000".into());
    style.border = Some("#00FF00".into());
    style.branch_color = Some("#0000FF".into());
    style.text_color = Some("#FF00FF".into());
    let automatic = colors(&sheet, "A", false);
    assert_eq!(automatic.fill, baseline.fill);
    assert_eq!(automatic.border, baseline.border);
    assert_rgba(automatic.text, [255.0, 255.0, 255.0, 1.0]);
}

#[test]
fn plain_aliases_clear_fill_without_trimming_and_still_adjust_text_against_paper() {
    let mut sheet = fixture();
    for shape in ["plain", "TEXT", "line", "custom-underline-style", "prefix-NONE-suffix", "bracket"] {
        sheet.root.style.shape = shape.into();
        let automatic = colors(&sheet, "ROOT", false);
        assert_rgba(automatic.fill, [0.0, 0.0, 0.0, 0.0]);
        assert_rgba(automatic.border, [56.0, 61.0, 71.0, 1.0]);
        assert_rgba(automatic.text, [41.0, 51.0, 65.0, 1.0]);
    }
    for shape in ["plain ", " text", "bracket ", "auto", "rounded"] {
        sheet.root.style.shape = shape.into();
        assert_rgba(colors(&sheet, "ROOT", false).fill, [56.0, 61.0, 71.0, 1.0]);
    }
    sheet.root.children[1].children[0].style.shape = "auto".into();
    assert_rgba(colors(&sheet, "B1", false).fill, [255.0, 255.0, 255.0, 1.0]);
    sheet.root.style.shape = "plain".into();
    sheet.root.style.fill = Some("#FFFFFF".into());
    sheet.options.background = Some("#000000".into());
    assert_rgba(colors(&sheet, "ROOT", false).text, [255.0, 255.0, 255.0, 1.0]);
}

#[test]
fn renderer_hex_accepts_rgb_and_rgba_but_rejects_short_rgba_without_quantization() {
    let mut sheet = fixture();
    for (fill, border) in [
        (" \n#A3c\t", [170.0, 51.0, 204.0, 1.0]),
        ("123456", [18.0, 52.0, 86.0, 1.0]),
        (" #12345680 ", [18.0, 52.0, 86.0, 128.0 / 255.0]),
        ("12345600", [18.0, 52.0, 86.0, 0.0]),
        ("#   ABC", [170.0, 187.0, 204.0, 1.0]),
        ("#  ABCD", [170.0, 187.0, 204.0, 221.0 / 255.0]),
        ("# #123456", [18.0, 52.0, 86.0, 1.0]),
        ("#\r\n ABCD", [170.0, 187.0, 204.0, 221.0 / 255.0]),
        ("\u{200b}#aBc\u{200b}", [170.0, 187.0, 204.0, 1.0]),
        ("+ABCDE", [10.0, 188.0, 222.0, 1.0]),
        ("+ABCDEF0", [10.0, 188.0, 222.0, 240.0 / 255.0]),
        ("-00000", [0.0, 0.0, 0.0, 1.0]),
        ("-0000000", [0.0, 0.0, 0.0, 0.0]),
    ] {
        sheet.root.style.fill = Some(fill.into());
        assert_rgba(colors(&sheet, "ROOT", false).border, border);
    }
    for fill in [
        "#1234", "1234", "#12345", "#1234567", "#GGG", "##123456", "", "-00001", "+AB", "-00",
        "#\r\nABCD", "\u{feff}#123456",
    ] {
        sheet.root.style.fill = Some(fill.into());
        assert_rgba(colors(&sheet, "ROOT", false).border, [56.0, 61.0, 71.0, 1.0]);
    }
    for background in ["#12345600", "#12345680", "#123456FE", "#123456FF"] {
        sheet.options.background = Some(background.into());
        assert_rgba(colors(&sheet, "B1", false).fill, [18.0, 52.0, 86.0, 1.0]);
    }
}

#[test]
fn contrast_retains_preferred_then_uses_branded_and_true_black_fallbacks() {
    for (id, fill, ink) in [
        ("ROOT", "#000000", [255.0, 255.0, 255.0, 1.0]),
        ("A", "#FFFFFF", [41.0, 51.0, 65.0, 1.0]),
        ("ROOT", "#FFFFFF", [23.0, 32.0, 51.0, 1.0]),
        ("A", "#000000", [255.0, 255.0, 255.0, 1.0]),
        ("ROOT", "#777777", [0.0, 0.0, 0.0, 1.0]),
    ] {
        let mut sheet = fixture();
        let topic = if id == "ROOT" { &mut sheet.root } else { &mut sheet.root.children[0] };
        topic.style.fill = Some(fill.into());
        assert_rgba(colors(&sheet, id, false).text, ink);
    }
    // Candy's unadjusted white fails 4.5; even an invalid override enables adjustment.
    for trigger in 0..3 {
        let mut sheet = fixture();
        sheet.theme = "candy".into();
        assert_rgba(colors(&sheet, "ROOT", false).text, [255.0, 255.0, 255.0, 1.0]);
        match trigger {
            0 => sheet.root.style.fill = Some("invalid".into()),
            1 => sheet.root.style.fill_opacity = Some(1.0),
            _ => sheet.options.background = Some("#FFFAFD".into()),
        }
        assert_rgba(colors(&sheet, "ROOT", false).text, [0.0, 0.0, 0.0, 1.0]);
    }
}

#[test]
fn dto_has_normalized_rgba_fields_and_queries_preserve_the_entire_input() {
    let mut sheet = fixture();
    sheet.root.native_fields.insert("futureTopic".into(), json!({"keep": [1, 2]}));
    sheet.root.style.native_fields.insert("futureStyle".into(), json!("preserve"));
    sheet.options.native_fields.insert("futureOption".into(), json!(true));
    let before = sheet.clone();
    let root = colors(&sheet, "ROOT", false);
    let encoded = serde_json::to_value(root).expect("serialize inspector colors");
    let root_color = json!({"r": 56.0 / 255.0, "g": 61.0 / 255.0, "b": 71.0 / 255.0, "a": 1.0});
    assert_eq!(encoded, json!({
        "fill": root_color.clone(),
        "border": root_color,
        "text": {"r": 1.0, "g": 1.0, "b": 1.0, "a": 1.0},
    }));
    let decoded: InspectorAutomaticColors =
        serde_json::from_value(encoded).expect("deserialize inspector colors");
    assert_eq!(decoded, root);
    for dark in [false, true] {
        for id in ["ROOT", "A", "B1", "F0", "F1-B1"] {
            let automatic = colors(&sheet, id, dark);
            for color in [automatic.fill, automatic.border, automatic.text] {
                assert!([color.r, color.g, color.b, color.a]
                    .into_iter()
                    .all(|component| component.is_finite() && (0.0..=1.0).contains(&component)));
            }
        }
    }
    assert_eq!(sheet, before);
}
