use super::{image_data, TopicImage};
use crate::model::Topic;
use crate::encode_resource;
use serde_json::{json, Value};
use std::collections::HashMap;

fn header(width: u32, height: u32) -> String {
    let mut bytes = b"\x89PNG\r\n\x1a\n\0\0\0\x0dIHDR".to_vec();
    bytes.extend(width.to_be_bytes());
    bytes.extend(height.to_be_bytes());
    encode_resource(&bytes)
}

#[test]
fn native_image_presence_prevents_old_descriptor_resurrection() {
    let encoded = header(96, 48);
    let resources = HashMap::from([("resources/image.png".into(), encoded.clone())]);
    let mut topic = Topic::new("Image");
    topic.extras.insert("image".into(), json!({
        "src": "xap:resources/image.png", "width": 96, "height": 48,
    }));
    assert!(image_data(&topic, Some(&resources)).is_some());
    assert!(TopicImage::from_topic(&topic, None).is_some());
    for cleared in [Value::Null, Value::String(String::new())] {
        topic.native_fields.insert("image".into(), cleared);
        assert!(image_data(&topic, Some(&resources)).is_none());
        assert!(TopicImage::from_topic(&topic, None).is_none());
        assert!(TopicImage::from_topic(&topic, Some(&resources)).is_none());
    }
    topic.native_fields.insert("image".into(), json!(encoded));
    assert_eq!(image_data(&topic, Some(&resources)).map(|data| data.width), Some(96));
}

#[test]
fn image_resource_lookup_uses_exact_then_one_decode_then_relative() {
    let mut resources = HashMap::from([
        ("/resources/a%20b.png".into(), header(11, 10)),
        ("/resources/a b.png".into(), header(22, 10)),
        ("resources/a%20b.png".into(), header(33, 10)),
        ("resources/a b.png".into(), header(44, 10)),
    ]);
    let mut topic = Topic::new("Image");
    topic.extras.insert("image".into(), json!({"src": "xap:/resources/a%20b.png"}));
    for (key, width) in [
        ("/resources/a%20b.png", 11),
        ("/resources/a b.png", 22),
        ("resources/a%20b.png", 33),
        ("resources/a b.png", 44),
    ] {
        assert_eq!(image_data(&topic, Some(&resources)).map(|data| data.width), Some(width));
        resources.remove(key);
    }
    assert!(image_data(&topic, Some(&resources)).is_none());
}

#[test]
fn inline_data_uri_does_not_lookup_an_identically_named_resource() {
    let inline = format!("data:image/png;base64,{}", header(12, 6));
    let resources = HashMap::from([(inline.clone(), header(99, 99))]);
    let mut topic = Topic::new("Inline");
    topic.native_fields.insert("image".into(), json!(inline));
    assert_eq!(image_data(&topic, Some(&resources)).map(|data| data.width), Some(12));
}

#[test]
fn native_data_and_archive_descriptors_keep_their_distinct_priority() {
    let native_data = encode_resource(b"native data");
    let descriptor = "iVBOR-resource.png";
    let resources = HashMap::from([
        (native_data.clone(), header(77, 55)),
        (descriptor.into(), header(66, 44)),
    ]);
    let mut topic = Topic::new("Priority");
    topic.native_fields.insert("image".into(), json!(native_data));
    assert!(image_data(&topic, Some(&resources)).is_none());

    topic.native_fields.insert("image".into(), json!({"src": descriptor}));
    assert_eq!(image_data(&topic, Some(&resources)).map(|data| data.width), Some(66));
    topic.native_fields.remove("image");
    topic.extras.insert("image".into(), json!({"src": descriptor}));
    assert_eq!(image_data(&topic, Some(&resources)).map(|data| data.width), Some(66));

    let invalid_uri = "data:unsupported;base64,invalid";
    let resources = HashMap::from([(invalid_uri.into(), header(99, 99))]);
    topic.extras.insert("image".into(), json!({"src": invalid_uri}));
    assert!(image_data(&topic, Some(&resources)).is_none());
}
