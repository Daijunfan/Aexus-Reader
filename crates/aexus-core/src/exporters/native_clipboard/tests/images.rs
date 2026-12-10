use super::*;

fn with_image(image: Value) -> NativeClipboardSelection {
    let mut selection = cross_selection();
    selection.topics[0].native_fields.insert("image".into(), image);
    selection
}

#[test]
fn image_descriptor_merge_keeps_dimensions_unknown_fields_and_source_unchanged() {
    let mut selection = with_image(json!({
        "src": "xap:resources/image",
        "width": 120,
        "height": 80,
        "vendor": {"incoming": [1, 2]}
    }));
    selection.topics[0].extras.insert("image".into(), json!({
        "width": 120,
        "vendor": {"existing": true}
    }));
    selection.topics[0].extras.insert("unrelated".into(), json!({"opaque": false}));
    selection.resources.insert("resources/image".into(), "AP97".into());
    let before = selection.clone();
    let wire = encoded(&selection);
    assert_eq!(wire["topics"][0]["image"], json!("AP97"));
    assert_eq!(wire["topics"][0]["extras"]["image"], json!({
        "src": "xap:resources/image", "width": 120, "height": 80,
        "vendor": {"incoming": [1, 2], "existing": true}
    }));
    assert_eq!(wire["topics"][0]["extras"]["unrelated"], json!({"opaque": false}));
    assert_eq!(selection, before);
    let representations = encode_native_clipboard(&selection).expect("all formats");
    let legacy: Value = serde_json::from_str(&representations.legacy_topic_json).expect("legacy");
    assert_eq!(legacy["image"], json!("AP97"));
}

#[test]
fn image_resources_follow_native_exact_and_single_percent_decode_order() {
    let paths = [
        "/resources/image%20name", "/resources/image name",
        "resources/image%20name", "resources/image name",
    ];
    let mut selection = with_image(json!({"src": "xap:/resources/image%20name"}));
    for (index, path) in paths.iter().enumerate() {
        selection.resources.insert((*path).into(), aexus_mind::encode_resource(&[index as u8]));
    }
    for (index, path) in paths.iter().enumerate() {
        assert_eq!(
            encoded(&selection)["topics"][0]["image"],
            json!(aexus_mind::encode_resource(&[index as u8]))
        );
        selection.resources.remove(*path);
    }
    assert!(encode_native_clipboard(&selection).is_err());

    let mut once = with_image(json!({"src": "xap:resources/image%2520name"}));
    once.resources.insert("resources/image%20name".into(), "AA==".into());
    once.resources.insert("resources/image name".into(), "AQ==".into());
    assert_eq!(encoded(&once)["topics"][0]["image"], json!("AA=="));
    once.resources.remove("resources/image%20name");
    assert!(encode_native_clipboard(&once).is_err());
}

#[test]
fn missing_or_conflicting_image_data_fails_without_discarding_descriptors() {
    let mut missing = with_image(json!({"src": "data", "width": 10}));
    // "data" is itself valid base64, but a descriptor is a resource reference.
    assert!(encode_native_clipboard(&missing).is_err());
    missing.resources.insert("data".into(), "invalid base64!".into());
    assert!(encode_native_clipboard(&missing).is_err());
    missing.resources.insert("data".into(), "AP97".into());
    missing.topics[0].extras.insert("image".into(), json!({"width": 11}));
    let before = missing.clone();
    assert!(encode_native_clipboard(&missing).is_err());
    assert_eq!(missing, before);
    missing.topics[0].extras.insert("image".into(), json!("opaque vendor payload"));
    assert!(encode_native_clipboard(&missing).is_err());
}

#[test]
fn explicit_null_stays_cleared_and_native_data_does_not_require_image_sniffing() {
    let mut cleared = with_image(Value::Null);
    cleared.topics[0].extras.insert("image".into(), json!({"src": "xap:gone", "width": 50}));
    assert_eq!(encoded(&cleared)["topics"][0]["image"], Value::Null);
    cleared.topics[0].native_fields.remove("image");
    assert!(encode_native_clipboard(&cleared).is_err());
    cleared.resources.insert("gone".into(), "AP97".into());
    assert_eq!(encoded(&cleared)["topics"][0]["image"], json!("AP97"));

    for (input, expected) in [
        ("", ""),
        ("AP97", "AP97"),
        ("data:application/octet-stream;base64,AP97", "AP97"),
    ] {
        let mut selection = with_image(json!(input));
        selection.resources.insert("AP97".into(), "AA==".into());
        assert_eq!(encoded(&selection)["topics"][0]["image"], json!(expected));
    }
}

#[test]
fn omitted_native_data_stays_cleared_through_decode_and_reencode() {
    let mut value = native_selection();
    value["topics"][0]["extras"]["image"] = json!({"src": "xap:resources/old", "width": 10});
    value["topics"][0]["vendor"] = json!({"image": {"src": "opaque"}});
    value["resources"] = json!({"resources/old": "AP97"});
    let selection = decode(&value).expect("omitted Optional Data");
    assert_eq!(selection.topics[0].native_fields["image"], Value::Null);
    assert_eq!(selection.topics[0].children[0].native_fields["image"], Value::Null);
    let wire = encoded(&selection);
    assert_eq!(wire["topics"][0]["image"], Value::Null);
    assert_eq!(wire["topics"][0]["extras"]["image"], value["topics"][0]["extras"]["image"]);
    assert_eq!(wire["topics"][0]["vendor"], value["topics"][0]["vendor"]);
}

#[test]
fn legacy_descriptor_inline_images_preserve_resource_precedence() {
    for source in ["iVBORw0KGgo=", "/9j/2Q=="] {
        let mut selection = with_image(json!({"src": source}));
        assert_eq!(encoded(&selection)["topics"][0]["image"], json!(source));
        selection.resources.insert(source.into(), "AP97".into());
        assert_eq!(encoded(&selection)["topics"][0]["image"], json!("AP97"));
        selection.resources.insert(source.into(), "invalid base64!".into());
        assert!(encode_native_clipboard(&selection).is_err());
    }
    assert!(encode_native_clipboard(&with_image(json!({"src": "iVBOR invalid"}))).is_err());
}
