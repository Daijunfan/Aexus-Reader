use super::*;
use crate::{compute_sheet_layout, export_sheet_svg, Sheet, SvgExportOptions};
use serde_json::json;

fn topic(extras: Value) -> Topic {
    let mut topic = Topic::new("Source");
    topic.extras = serde_json::from_value(extras).expect("extras object");
    topic
}

fn page_source(page: Value) -> bool {
    topic(json!({"aexusSources":[{"documentID":"document","pageIndex":page}]})).has_source()
}

#[test]
fn scalar_source_flags_keep_existing_accessor_semantics() {
    assert!(!Topic::new("Empty").has_source());
    assert!(topic(json!({"aexusExcerptID":""})).has_source());
    assert!(topic(json!({"documentID":" "})).has_source());
    let mut masked = topic(json!({
        "aexusExcerptID":null, "excerptID":"legacy",
        "aexusDocumentID":false, "documentID":"document",
    }));
    assert_eq!(masked.excerpt_id(), None);
    assert_eq!(masked.document_id(), None);
    assert!(!masked.has_source());
    masked.extras.insert("mergedExcerptIDs".into(), json!(["merged"]));
    assert!(masked.has_source());
    assert_eq!(masked.excerpt_id(), None);
    assert_eq!(masked.document_id(), None);
}

#[test]
fn merged_ids_accept_only_nonempty_raw_strings_without_scanning_archives() {
    for key in ["aexus.margin.excerptIDs", "aexusMergedExcerptIDs", "mergedExcerptIDs"] {
        let mut topic = Topic::new(key);
        for (value, expected) in [
            (json!(["capture"]), true),
            (json!([" "]), true),
            (json!([null, 7, {}, ""]), false),
            (json!("capture"), false),
            (json!([]), false),
        ] {
            topic.extras.insert(key.into(), value);
            assert_eq!(topic.has_source(), expected, "{key}");
        }
    }
    assert!(!topic(json!({
        "vendor":{"mergedExcerptIDs":["capture"]},
        "aexusMergedTopics":[{"extras":{"aexusExcerptID":"capture"}}],
    })).has_source());
}

#[test]
fn explicit_sources_require_a_known_valid_address_and_fall_back_per_alias() {
    for source in [
        json!({"excerptID":"capture"}),
        json!({"excerptID":"\u{FEFF}", "aexusExcerptID":"capture"}),
        json!({"excerptID":"\u{0085}"}),
        json!({"documentID":"document", "pageIndex":0}),
        json!({"documentID":null, "aexusDocumentID":"document",
            "pageIndex":-1, "aexusPageIndex":"+2"}),
    ] {
        assert!(topic(json!({"aexusSources":[source]})).has_source());
    }
    for source in [
        json!(null), json!([]), json!("capture"), json!({}),
        json!({"excerptID":" \u{FEFF} "}),
        json!({"documentID":"document"}),
        json!({"documentID":"\u{FEFF}", "pageIndex":0}),
        json!({"documentID":"document", "pageIndex":true}),
        json!({"vendor":{"excerptID":"capture"}}),
    ] {
        assert!(!topic(json!({"aexusSources":[source]})).has_source());
    }
    assert!(!topic(json!({"aexusSources":{"excerptID":"capture"}})).has_source());
}

#[test]
fn page_numbers_follow_number_conversion_before_integer_validation() {
    for text in [
        "0", "+1", "1.", "+.0", "-0", "1e2", "1.0000000000000001",
        "-1e-999", "\u{FEFF}2\u{2029}", "0xff", "0O10", "0B11",
    ] {
        assert!(page_source(json!(text)), "{text:?}");
    }
    for text in [
        "", " ", "\u{0085}1", "1\u{200B}", "+0x1", "-0b1",
        "0x", "0o8", "0b2", "1_0", "1.5", "-1", "NaN", "Infinity", "1e999",
    ] {
        assert!(!page_source(json!(text)), "{text:?}");
    }
    assert!(page_source(json!(0)));
    assert!(page_source(json!(1.0)));
    assert!(page_source(json!(u64::MAX)));
    assert!(!page_source(json!(0.5)));
    assert!(!page_source(json!(null)));
}

#[test]
fn radix_values_handle_leading_zeroes_and_the_binary64_overflow_midpoint() {
    let exponent = f64::MAX_EXP as usize;
    let precision = f64::MANTISSA_DIGITS as usize;
    let below = format!("0b{}0{}", "1".repeat(precision), "1".repeat(exponent - precision - 1));
    let midpoint = format!("0b{}{}", "1".repeat(precision + 1), "0".repeat(exponent - precision - 1));
    assert!(page_source(json!(below)));
    assert!(!page_source(json!(midpoint)));
    for text in [
        format!("0b{}{}", "1".repeat(precision), "0".repeat(exponent - precision)),
        format!("0x8{}", "0".repeat(exponent / 4 - 1)),
        format!("0o1{}", "0".repeat((exponent - 1) / 3)),
        format!("0x{}1", "0".repeat(exponent)),
        format!("0b{}", "0".repeat(exponent)),
    ] {
        assert!(page_source(json!(text)), "{text}");
    }
    for text in [
        format!("0b1{}", "0".repeat(exponent)),
        format!("0x1{}", "0".repeat(exponent / 4)),
        format!("0o2{}", "0".repeat((exponent - 1) / 3)),
        format!("0x{}g", "0".repeat(exponent)),
    ] {
        assert!(!page_source(json!(text)), "{text}");
    }
}

#[test]
fn layout_and_svg_consume_merged_sources_without_changing_frames_or_callouts() {
    let mut sheet = Sheet::new("Sources", Topic::with_children("Root", vec![Topic::new("Child")]));
    sheet.root.callout = Some("Root callout".into());
    let mut floating = Topic::new("Floating");
    floating.callout = Some("Floating callout".into());
    sheet.floating.push(floating);
    let before = compute_sheet_layout(&sheet, false);
    let before_svg = export_sheet_svg(&sheet, &SvgExportOptions::default());
    assert!(!before.callouts.is_empty());
    assert!(before.nodes.iter().all(|node| !node.has_source));

    sheet.root.extras.insert("aexus.margin.excerptIDs".into(), json!(["root-source"]));
    sheet.root.children[0].extras.insert("aexusSources".into(), json!([{"aexusExcerptID":"child-source"}]));
    sheet.floating[0].extras.insert("mergedExcerptIDs".into(), json!(["floating-source"]));
    let unchanged = sheet.clone();
    let mut after = compute_sheet_layout(&sheet, false);
    assert_eq!(after.nodes.len(), 3);
    assert!(after.nodes.iter().all(|node| node.has_source));
    let wire = serde_json::to_value(&after).expect("layout wire");
    assert!(wire["nodes"].as_array().expect("nodes").iter().all(|node| node["hasSource"] == true));
    for node in &mut after.nodes {
        node.has_source = false;
    }
    assert_eq!(after, before);

    let svg = export_sheet_svg(&sheet, &SvgExportOptions::default());
    let marker = "M1 0 H7 L10 3 V11 H1 Z M7 0 V3 H10 M3 6 H8 M3 8 H7";
    assert_eq!(before_svg.matches(marker).count(), 0);
    assert_eq!(svg.matches(marker).count(), 3);
    assert_eq!(sheet, unchanged);
}
