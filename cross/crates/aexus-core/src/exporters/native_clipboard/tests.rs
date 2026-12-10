use super::*;
use aexus_mind::{Point2D, TopicStyle};

mod images;
mod schema;
mod tasks;

const ROOT_ID: &str = "00112233-4455-6677-8899-aabbccddeeff";
const CHILD_ID: &str = "11112233-4455-6677-8899-aabbccddeeff";
const OTHER_ID: &str = "22112233-4455-6677-8899-aabbccddeeff";
const RELATION_ID: &str = "33112233-4455-6677-8899-aabbccddeeff";

fn native_topic(id: &str, title: &str) -> Value {
    json!({
        "id": id,
        "title": title,
        "children": [],
        "style": {
            "shape": "roundedRect", "lineWidth": 2.0, "lineStyle": "solid",
            "tapered": false, "handDrawn": false
        },
        "notes": "",
        "labels": [],
        "markers": [],
        "collapsed": false,
        "extras": {}
    })
}

fn native_selection() -> Value {
    let mut root = native_topic(ROOT_ID, "Root");
    root["children"] = json!([native_topic(CHILD_ID, "Child")]);
    json!({
        "version": 1,
        "topics": [root],
        "relationships": [{
            "id": RELATION_ID, "source": ROOT_ID, "target": CHILD_ID,
            "title": "Relation", "control1": [1.0, 2.0]
        }],
        "boundaries": [{ "id": OTHER_ID, "topics": [ROOT_ID, CHILD_ID], "title": "Boundary" }],
        "summaries": [{ "id": OTHER_ID, "topics": [CHILD_ID], "title": "Summary" }],
        "resources": {},
        "nativeExtras": {},
        "resourceManifest": {}
    })
}

fn decode(value: &Value) -> Result<NativeClipboardSelection> {
    decode_native_clipboard(&value.to_string(), NativeClipboardFormat::SelectionV1)
}

fn cross_selection() -> NativeClipboardSelection {
    decode(&native_selection()).expect("valid native fixture")
}

fn encoded(selection: &NativeClipboardSelection) -> Value {
    let wire = encode_native_clipboard(selection).expect("encode fixture");
    serde_json::from_str(&wire.selection_json).expect("encoded native JSON")
}

#[test]
fn native_v1_and_two_legacy_representations_share_the_same_forest() {
    let mut value = native_selection();
    value["topics"][0]["position"] = json!([12.5, -3.0]);
    value["topics"][0]["calloutOffset"] = json!([4.0, 5.0]);
    value["topics"][0]["calloutStyle"] = value["topics"][0]["style"].clone();
    value["topics"][0]["image"] = json!(aexus_mind::encode_resource(&[0, 255, 123]));
    value["topics"][0]["vendor"] = json!({"position": {"x": "opaque"}, "id": "not-a-uuid"});
    value["topics"][0]["style"]["vendorStyle"] = json!([3, "unknown"]);
    value["topics"][0]["extras"]["image"] = json!({"width": "120px", "vendor": true});
    value["vendorEnvelope"] = json!({"keep": null});
    value["nativeExtras"] = json!({"nativeCarrier": {"version": 1}});
    value["resources"] = json!({"resources/image": "AP97"});
    value["resourceManifest"] = json!({"file-entries": {"resources/image": {"vendor": true}}});
    let selection = decode(&value).expect("native fixture");
    assert_eq!(selection.topics[0].position, Some(Point2D::new(12.5, -3.0)));
    assert_eq!(selection.relationships[0].control1, Some(Point2D::new(1.0, 2.0)));
    let representations = encode_native_clipboard(&selection).expect("native representations");
    let current: Value = serde_json::from_str(&representations.selection_json).expect("current");
    let legacy: Value = serde_json::from_str(&representations.legacy_topics_json).expect("group");
    let first: Value = serde_json::from_str(&representations.legacy_topic_json).expect("single");
    assert_eq!(legacy, current["topics"]);
    assert_eq!(first, current["topics"][0]);
    assert_eq!(current["topics"][0]["position"], json!([12.5, -3.0]));
    assert_eq!(current["topics"][0]["vendor"], value["topics"][0]["vendor"]);
    assert_eq!(current["topics"][0]["extras"], value["topics"][0]["extras"]);
    assert_eq!(current["topics"][0]["style"]["vendorStyle"], json!([3, "unknown"]));
    assert_eq!(current["resourceManifest"], value["resourceManifest"]);
    assert_eq!(current["vendorEnvelope"], value["vendorEnvelope"]);
    assert_eq!(decode(&current).expect("roundtrip"), selection);
    let group = decode_native_clipboard(
        &representations.legacy_topics_json, NativeClipboardFormat::LegacyTopics,
    ).expect("legacy group");
    let single = decode_native_clipboard(
        &representations.legacy_topic_json, NativeClipboardFormat::LegacyTopic,
    ).expect("legacy single");
    assert_eq!(group.topics, selection.topics);
    assert_eq!(single.topics, selection.topics);
    assert!(group.resources.is_empty() && group.relationships.is_empty());
    let dto = serde_json::to_value(representations).expect("DTO");
    assert!(dto.get("selectionJson").is_some() && dto.get("legacyTopicsJson").is_some());
    for (format, spelling) in [
        (NativeClipboardFormat::SelectionV1, "selectionV1"),
        (NativeClipboardFormat::LegacyTopics, "legacyTopics"),
        (NativeClipboardFormat::LegacyTopic, "legacyTopic"),
    ] {
        assert_eq!(serde_json::to_value(format).expect("format"), json!(spelling));
    }
}

#[test]
fn current_and_legacy_root_normalization_matches_native_insertion_order() {
    let child = native_topic(CHILD_ID, "Child");
    let mut parent = native_topic(ROOT_ID, "Parent");
    parent["children"] = json!([child.clone()]);
    let independent = native_topic(OTHER_ID, "Independent");
    let roots = json!([child, independent.clone(), parent, independent]);
    for (format, payload) in [
        (NativeClipboardFormat::SelectionV1, json!({"topics": roots.clone()})),
        (NativeClipboardFormat::LegacyTopics, roots),
    ] {
        let result = decode_native_clipboard(&payload.to_string(), format).expect("normalized");
        let ids: Vec<_> = result.topics.iter().map(|topic| topic.id.as_str()).collect();
        assert_eq!(ids, vec![OTHER_ID, ROOT_ID]);
        assert_eq!(result.topics[1].children[0].id, CHILD_ID);
    }
    // A duplicate root that would be discarded must still satisfy native Codable.
    let good = native_topic(ROOT_ID, "Good");
    let mut invalid = good.clone();
    invalid.as_object_mut().expect("topic").remove("notes");
    assert!(decode(&json!({"topics": [good, invalid]})).is_err());
}

#[test]
fn uuid_semantics_validate_graph_references_without_rewriting_wire_ids() {
    let mut value = native_selection();
    value["relationships"][0]["source"] = json!(ROOT_ID.to_uppercase());
    let decoded = decode(&value).expect("UUID case is semantic");
    assert_eq!(decoded.topics[0].id, ROOT_ID);
    assert_eq!(decoded.relationships[0].source, ROOT_ID.to_uppercase());
    // Cross-kind IDs remain distinct namespaces, as native annotated models are.
    assert_eq!(decoded.boundaries[0].id, decoded.summaries[0].id);
    for invalid in ["xmind-topic", "00112233445566778899aabbccddeeff", "{00112233-4455-6677-8899-aabbccddeeff}"] {
        let mut bad = value.clone();
        bad["topics"][0]["id"] = json!(invalid);
        assert!(decode(&bad).is_err());
    }
    let mut dangling = value.clone();
    dangling["relationships"][0]["target"] = json!(OTHER_ID);
    assert!(decode(&dangling).is_err());
    let mut duplicate = cross_selection();
    duplicate.topics.push(duplicate.topics[0].clone());
    assert!(encode_native_clipboard(&duplicate).is_err());
}

#[test]
fn nonfinite_typed_values_and_flattened_reserved_collisions_fail_before_serialization() {
    let mut selection = cross_selection();
    selection.topics[0].style.font_size = Some(f64::NAN);
    assert!(encode_native_clipboard(&selection).is_err());
    let mut selection = cross_selection();
    selection.topics[0].callout_style = Some(Box::new(TopicStyle {
        fixed_width: Some(f64::INFINITY), ..TopicStyle::default()
    }));
    assert!(encode_native_clipboard(&selection).is_err());
    let mut selection = cross_selection();
    selection.summaries[0].topic_style = Some(TopicStyle {
        border_width: Some(f64::NEG_INFINITY), ..TopicStyle::default()
    });
    assert!(encode_native_clipboard(&selection).is_err());
    let mut selection = cross_selection();
    selection.relationships[0].control2 = Some(Point2D::new(f64::NAN, 0.0));
    assert!(encode_native_clipboard(&selection).is_err());
    let mut selection = cross_selection();
    selection.native_fields.insert("version".into(), json!(1));
    assert!(encode_native_clipboard(&selection).is_err());
    let mut selection = cross_selection();
    selection.topics[0].native_fields.insert("title".into(), json!("shadow"));
    assert!(encode_native_clipboard(&selection).is_err());
}
