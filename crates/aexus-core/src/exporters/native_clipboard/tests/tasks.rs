use super::*;
use aexus_mind::TaskInfo;

const SAFE_INTEGER: i64 = 9_007_199_254_740_991;

fn wire_progress(progress: i64) -> Value {
    if (-SAFE_INTEGER..=SAFE_INTEGER).contains(&progress) {
        json!(progress)
    } else {
        json!(progress.to_string())
    }
}

#[test]
fn task_int64_survives_wire_and_all_native_clipboard_formats() -> Result<()> {
    for progress in [
        i64::MIN, -SAFE_INTEGER - 2, -SAFE_INTEGER - 1, -SAFE_INTEGER,
        0, 50, 100, SAFE_INTEGER, SAFE_INTEGER + 1, SAFE_INTEGER + 2, i64::MAX,
    ] {
        let mut selection = cross_selection();
        let mut task = TaskInfo { progress, ..TaskInfo::default() };
        task.native_fields.insert("vendor".into(), json!({"progress": "not an integer"}));
        selection.topics[0].task = Some(task);
        selection.topics[0].extras.insert("task".into(), json!({"progress": "opaque"}));
        selection.native_fields.insert("vendor".into(), json!({"task": {"progress": "opaque"}}));

        // This models the JSON boundary used by clients without converting through f64.
        let wire = serde_json::to_value(&selection)?;
        assert_eq!(wire["topics"][0]["task"]["progress"], wire_progress(progress));
        let received: NativeClipboardSelection = serde_json::from_value(wire)?;
        let output = encode_native_clipboard(&received)?;
        let current: Value = serde_json::from_str(&output.selection_json)?;
        let group: Value = serde_json::from_str(&output.legacy_topics_json)?;
        let single: Value = serde_json::from_str(&output.legacy_topic_json)?;
        for topic in [&current["topics"][0], &group[0], &single] {
            assert_eq!(topic["task"]["progress"].as_i64(), Some(progress));
            assert_eq!(topic["task"]["vendor"], json!({"progress": "not an integer"}));
            assert_eq!(topic["extras"]["task"], json!({"progress": "opaque"}));
        }
        assert_eq!(current["vendor"], json!({"task": {"progress": "opaque"}}));
        for (source, format) in [
            (&output.selection_json, NativeClipboardFormat::SelectionV1),
            (&output.legacy_topics_json, NativeClipboardFormat::LegacyTopics),
            (&output.legacy_topic_json, NativeClipboardFormat::LegacyTopic),
        ] {
            let decoded = decode_native_clipboard(source, format)?;
            assert_eq!(decoded.topics[0].task, received.topics[0].task);
            assert_eq!(serde_json::to_value(&decoded)?["topics"][0]["task"]["progress"], wire_progress(progress));
        }
    }
    Ok(())
}

#[test]
fn native_task_progress_rejects_wire_strings_null_fraction_and_overflow() {
    let mut invalid = vec![
        json!("0"), json!(SAFE_INTEGER.to_string()), json!(i64::MAX.to_string()),
        json!(1.5), json!(u64::MAX), Value::Null,
    ];
    // Missing progress must remain a native Codable error despite the cross default.
    invalid.push(json!({"missing": true}));
    for progress in invalid {
        let mut value = native_selection();
        value["topics"][0]["task"] = json!({"progress": progress, "assignee": ""});
        if progress.is_object() {
            value["topics"][0]["task"].as_object_mut().expect("task").remove("progress");
        }
        for (payload, format) in [
            (value.clone(), NativeClipboardFormat::SelectionV1),
            (value["topics"].clone(), NativeClipboardFormat::LegacyTopics),
            (value["topics"][0].clone(), NativeClipboardFormat::LegacyTopic),
        ] {
            assert!(decode_native_clipboard(&payload.to_string(), format).is_err(), "{progress:?}");
        }
    }
}
