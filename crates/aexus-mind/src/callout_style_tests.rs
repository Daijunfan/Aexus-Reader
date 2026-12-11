use super::{Sheet, Topic, TopicStyle};
use crate::live_code::{parse_live_code, serialize_live_code, LiveCodeFormat};
use crate::xmind_codec::{read_xmind_bytes, write_xmind_bytes};
use crate::model::Workbook;
use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::io::Cursor;
use zip::write::SimpleFileOptions;
use zip::{ZipArchive, ZipWriter};

fn style_json(fill: &str) -> Value {
    json!({
        "fill": fill,
        "border": "#112233",
        "textColor": "#445566",
        "fontSize": 27.0,
        "vendorPaint": {"blend":"multiply","stops":[1,2,3]}
    })
}

fn workbook_with_app(app: Value) -> Result<Workbook> {
    let content = json!([{
        "id":"sheet","title":"Sheet",
        "rootTopic":{"id":"root","title":"Root","aexus":app}
    }]);
    let mut archive = ZipWriter::new(Cursor::new(Vec::new()));
    archive.start_file("content.json", SimpleFileOptions::default())?;
    serde_json::to_writer(&mut archive, &content)?;
    let bytes = archive.finish()?.into_inner();
    read_xmind_bytes(&bytes)
}

fn archive_content(bytes: &[u8]) -> Result<Value> {
    let mut archive = ZipArchive::new(Cursor::new(bytes))?;
    let content = serde_json::from_reader(archive.by_name("content.json")?)?;
    Ok(content)
}

#[test]
fn topic_serde_defaults_and_promotes_callout_style() -> Result<()> {
    for raw in [json!({"id":"topic"}), json!({"id":"topic","calloutStyle":null})] {
        let topic: Topic = serde_json::from_value(raw)?;
        assert!(topic.callout_style.is_none());
        assert_eq!(serde_json::to_value(&topic)?.get("calloutStyle"), Some(&Value::Null));
        assert!(!topic.native_fields.contains_key("calloutStyle"));
    }
    let new_topic = Topic::new("New");
    assert!(new_topic.callout_style.is_none());
    assert_eq!(serde_json::to_value(new_topic)?.get("calloutStyle"), Some(&Value::Null));

    let topic: Topic = serde_json::from_value(json!({
        "id":"styled","calloutStyle":style_json("#ABCDEF")
    }))?;
    let style = topic.callout_style.as_ref().context("missing callout style")?;
    assert_eq!(style.fill.as_deref(), Some("#ABCDEF"));
    assert_eq!(style.text_color.as_deref(), Some("#445566"));
    assert_eq!(style.font_size, Some(27.0));
    assert!(!topic.native_fields.contains_key("calloutStyle"));
    let encoded = serde_json::to_value(&topic)?;
    assert_eq!(encoded["calloutStyle"]["vendorPaint"], style_json("")["vendorPaint"]);
    assert_eq!(serde_json::from_value::<Topic>(encoded)?, topic);
    Ok(())
}

#[test]
fn xmind_migrates_legacy_callout_style_and_retains_vendor_fields() -> Result<()> {
    let book = workbook_with_app(json!({
        "nativeFields": {
            "calloutStyle":style_json("#ABCDEF"),
            "vendorTopic":{"keep":true}
        },
        "vendorApp":17
    }))?;
    let topic = &book.sheets[0].root;
    assert_eq!(topic.callout_style.as_ref().context("legacy style not migrated")?.fill.as_deref(), Some("#ABCDEF"));
    assert!(!topic.native_fields.contains_key("calloutStyle"));
    assert_eq!(topic.native_fields["vendorTopic"], json!({"keep":true}));
    assert!(topic.extras["aexus"]["nativeFields"].get("calloutStyle").is_none());

    let bytes = write_xmind_bytes(&book)?;
    let content = archive_content(&bytes)?;
    let app = &content[0]["rootTopic"]["aexus"];
    assert_eq!(app["calloutStyle"]["fill"], "#ABCDEF");
    assert_eq!(app["calloutStyle"]["vendorPaint"], style_json("")["vendorPaint"]);
    assert_eq!(app["nativeFields"]["vendorTopic"], json!({"keep":true}));
    assert!(app["nativeFields"].get("calloutStyle").is_none());
    assert_eq!(app["vendorApp"], 17);
    let decoded = read_xmind_bytes(&bytes)?;
    assert_eq!(decoded.sheets[0].root.callout_style, topic.callout_style);
    Ok(())
}

#[test]
fn xmind_explicit_style_or_null_wins_over_the_legacy_key() -> Result<()> {
    for current in [style_json("#334455"), Value::Null] {
        let expected: Option<Box<TopicStyle>> = serde_json::from_value(current.clone())?;
        let book = workbook_with_app(json!({
            "calloutStyle":current,
            "nativeFields":{"calloutStyle":style_json("#LEGACY")}
        }))?;
        let topic = &book.sheets[0].root;
        assert_eq!(topic.callout_style, expected);
        assert!(topic.native_fields.is_empty());
        assert!(topic.extras["aexus"].get("nativeFields").is_none());

        let bytes = write_xmind_bytes(&book)?;
        let content = archive_content(&bytes)?;
        let app = &content[0]["rootTopic"]["aexus"];
        assert_eq!(app.get("calloutStyle"), Some(&serde_json::to_value(&expected)?));
        assert!(app.get("nativeFields").is_none());
        assert_eq!(read_xmind_bytes(&bytes)?.sheets[0].root.callout_style, expected);
    }
    Ok(())
}

#[test]
fn xmind_clear_cannot_revive_style_from_stale_raw_or_native_fields() -> Result<()> {
    for legacy_in_model in [false, true] {
        let mut book = workbook_with_app(json!({
            "nativeFields":{"calloutStyle":style_json("#ABCDEF")}
        }))?;
        let topic = &mut book.sheets[0].root;
        topic.callout_style = None;
        assert!(topic.native_fields.is_empty());
        topic.extras.insert("aexus".into(), json!({
            "nativeFields":{"calloutStyle":style_json("#ABCDEF"),"vendorTopic":17}
        }));
        if legacy_in_model {
            topic.native_fields.insert("calloutStyle".into(), style_json("#ABCDEF"));
            topic.native_fields.insert("vendorTopic".into(), json!(17));
        }

        let bytes = write_xmind_bytes(&book)?;
        let content = archive_content(&bytes)?;
        let app = &content[0]["rootTopic"]["aexus"];
        assert_eq!(app.get("calloutStyle"), Some(&Value::Null));
        assert_eq!(app["nativeFields"]["vendorTopic"], 17);
        assert!(app["nativeFields"].get("calloutStyle").is_none());
        let decoded = read_xmind_bytes(&bytes)?;
        assert!(decoded.sheets[0].root.callout_style.is_none());
        assert!(!decoded.sheets[0].root.native_fields.contains_key("calloutStyle"));
    }
    Ok(())
}

#[test]
fn live_code_preserves_callout_style_through_both_formats_and_reparenting() -> Result<()> {
    let mut sheet = Sheet::new("Root", Topic::with_children("Root", vec![
        Topic::with_children("A", vec![Topic::new("Move")]),
        Topic::new("B"),
    ]));
    sheet.root.callout = Some("Root callout".into());
    sheet.root.callout_style = Some(serde_json::from_value(style_json("#ROOT"))?);
    let moved = &mut sheet.root.children[0].children[0];
    moved.callout = Some("Moved callout".into());
    moved.callout_style = Some(serde_json::from_value(style_json("#MOVED"))?);
    let moved_id = moved.id.clone();
    let expected = moved.callout_style.clone();

    for (format, edited) in [
        (LiveCodeFormat::Markdown, "# Renamed\n## B\n- Move\n## A\n## New\n"),
        (LiveCodeFormat::Mermaid, "mindmap\n  root((Renamed))\n    B\n      Move\n    A\n    New\n"),
    ] {
        let code = serialize_live_code(&sheet, format);
        let round = parse_live_code(&code, format, Some(&sheet)).sheet;
        assert_eq!(round.root.callout_style, sheet.root.callout_style);
        assert_eq!(round.find(&moved_id).context("round-trip topic missing")?.callout_style, expected);

        let updated = parse_live_code(edited, format, Some(&sheet)).sheet;
        assert_eq!(updated.root.title, "Renamed");
        assert_eq!(updated.root.callout_style, sheet.root.callout_style);
        assert_eq!(updated.root.children[0].title, "B");
        assert_eq!(updated.root.children[0].children[0].id, moved_id);
        assert_eq!(updated.find(&moved_id).context("moved topic missing")?.callout_style, expected);
        assert!(updated.root.children[2].callout_style.is_none());
    }
    Ok(())
}
