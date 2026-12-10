use super::*;

#[test]
fn native_optional_envelope_collections_accept_missing_and_null_only() {
    for nulls in [false, true] {
        let mut value = json!({"topics": [native_topic(ROOT_ID, "Root")]});
        if nulls {
            for key in ["version", "relationships", "boundaries", "summaries", "resources", "nativeExtras", "resourceManifest"] {
                value[key] = Value::Null;
            }
        }
        let selection = decode(&value).expect("native defaults");
        assert!(selection.relationships.is_empty());
        assert!(selection.resources.is_empty());
        assert!(selection.native_extras.is_empty());
        assert!(!selection.native_fields.contains_key("version"));
    }
    for version in [json!(0), json!(2), json!("1"), json!(true)] {
        let mut value = native_selection();
        value["version"] = version;
        assert!(decode(&value).is_err());
    }
    for topics in [Value::Null, json!([]), json!({})] {
        assert!(decode(&json!({"topics": topics})).is_err());
    }
    for key in ["relationships", "boundaries", "summaries", "resources", "nativeExtras", "resourceManifest"] {
        let mut value = native_selection();
        value[key] = json!(false);
        assert!(decode(&value).is_err(), "{key}");
    }
}

#[test]
fn synthesized_native_required_fields_cannot_be_repaired_by_cross_defaults() {
    for field in ["id", "title", "children", "style", "notes", "labels", "markers", "collapsed", "extras"] {
        for null in [false, true] {
            let mut topic = native_topic(ROOT_ID, "Root");
            if null {
                topic[field] = Value::Null;
            } else {
                topic.as_object_mut().expect("topic").remove(field);
            }
            assert!(decode(&json!({"topics": [topic]})).is_err(), "topic.{field}");
        }
    }
    for field in ["shape", "lineWidth", "lineStyle", "tapered", "handDrawn"] {
        let mut value = native_selection();
        value["topics"][0]["style"].as_object_mut().expect("style").remove(field);
        assert!(decode(&value).is_err(), "style.{field}");
        let mut value = native_selection();
        let mut style = value["topics"][0]["style"].clone();
        style[field] = Value::Null;
        value["topics"][0]["calloutStyle"] = style.clone();
        assert!(decode(&value).is_err(), "calloutStyle.{field}");
        value["topics"][0].as_object_mut().expect("topic").remove("calloutStyle");
        value["summaries"][0]["topicStyle"] = style;
        assert!(decode(&value).is_err(), "summary.topicStyle.{field}");
    }
    for (collection, fields) in [
        ("relationships", &["id", "source", "target", "title"][..]),
        ("boundaries", &["id", "topics", "title"][..]),
        ("summaries", &["id", "topics", "title"][..]),
    ] {
        for field in fields {
            let mut value = native_selection();
            value[collection][0].as_object_mut().expect("annotation").remove(*field);
            assert!(decode(&value).is_err(), "{collection}.{field}");
        }
    }
    for field in ["progress", "assignee"] {
        let mut value = native_selection();
        value["topics"][0]["task"] = json!({"progress": 50, "assignee": ""});
        value["topics"][0]["task"].as_object_mut().expect("task").remove(field);
        assert!(decode(&value).is_err(), "task.{field}");
    }
}

#[test]
fn native_points_data_and_known_optional_fields_are_strict() {
    for point in [json!([1]), json!([1, 2, 3]), json!([1, "2"]), json!({"x": 1, "y": 2})] {
        let mut value = native_selection();
        value["topics"][0]["position"] = point.clone();
        assert!(decode(&value).is_err());
        value["topics"][0].as_object_mut().expect("topic").remove("position");
        value["relationships"][0]["control2"] = point;
        assert!(decode(&value).is_err());
    }
    for (field, invalid) in [
        ("image", json!({"src": "resources/x"})),
        ("image", json!("not base64!")),
        ("imagePlacement", json!(false)),
        ("attachmentName", json!([])),
        ("attachmentResource", json!(2)),
        ("skeleton", json!("futureLayout")),
        ("task", json!({"progress": 1.5, "assignee": ""})),
    ] {
        let mut value = native_selection();
        value["topics"][0][field] = invalid;
        assert!(decode(&value).is_err(), "{field}");
    }
    let mut value = native_selection();
    value["resources"] = json!({"image": "not base64!"});
    assert!(decode(&value).is_err());
    let mut value = native_selection();
    for field in ["image", "task", "calloutStyle", "position", "foreignID", "skeleton"] {
        value["topics"][0][field] = Value::Null;
    }
    value["resources"] = json!({"empty": "", "arbitrary": "AP97"});
    assert!(decode(&value).is_ok());
    assert!(decode_native_clipboard("not JSON", NativeClipboardFormat::SelectionV1).is_err());
    assert!(decode_native_clipboard("[]", NativeClipboardFormat::LegacyTopics).is_err());
    assert!(decode_native_clipboard("{}", NativeClipboardFormat::LegacyTopic).is_err());
}
