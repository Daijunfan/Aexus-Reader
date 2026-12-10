use super::{native_task_value, restore_native_task_progress, TaskProgressError, JS_SAFE_INTEGER_LIMIT};
use crate::model::TaskInfo;
use serde_json::{json, Value};

const INTEGER_CASES: &[(i64, bool)] = &[
    (i64::MIN, false),
    (-JS_SAFE_INTEGER_LIMIT - 2, false),
    (-JS_SAFE_INTEGER_LIMIT - 1, false),
    (-JS_SAFE_INTEGER_LIMIT, true),
    (-1, true),
    (0, true),
    (100, true),
    (JS_SAFE_INTEGER_LIMIT, true),
    (JS_SAFE_INTEGER_LIMIT + 1, false),
    (JS_SAFE_INTEGER_LIMIT + 2, false),
    (i64::MAX, false),
];

#[test]
fn modeled_wire_preserves_both_sides_of_the_javascript_integer_boundary() {
    for &(progress, safe) in INTEGER_CASES {
        let task = TaskInfo { progress, ..TaskInfo::default() };
        let encoded = serde_json::to_value(&task).unwrap();
        let expected = if safe { json!(progress) } else { json!(progress.to_string()) };
        assert_eq!(encoded["progress"], expected, "{progress}");
        let round: TaskInfo = serde_json::from_value(encoded).unwrap();
        assert_eq!(round, task);
    }
}

#[test]
fn native_numbers_and_canonical_strings_decode_to_the_complete_i64_domain() {
    for &(progress, _) in INTEGER_CASES {
        for value in [json!(progress), json!(progress.to_string())] {
            let task: TaskInfo = serde_json::from_value(json!({ "progress": value })).unwrap();
            assert_eq!(task.progress, progress);
        }
    }
    assert_eq!(serde_json::from_str::<TaskInfo>("{}").unwrap().progress, 0);
}

#[test]
fn modeled_wire_rejects_fractional_null_boolean_and_overflow_values() {
    for value in [
        Value::Null,
        json!(true),
        json!([]),
        json!({}),
        json!(1.0),
        json!(0.5),
        json!(u64::MAX),
        json!("9223372036854775808"),
        json!("-9223372036854775809"),
    ] {
        let input = json!({ "progress": value });
        assert!(serde_json::from_value::<TaskInfo>(input.clone()).is_err(), "{input}");
    }
    for input in [
        r#"{"progress":1e0}"#,
        r#"{"progress":-9223372036854775809}"#,
        r#"{"progress":18446744073709551616}"#,
    ] {
        assert!(serde_json::from_str::<TaskInfo>(input).is_err(), "{input}");
    }
}

#[test]
fn modeled_wire_rejects_noncanonical_decimal_strings() {
    for value in [
        "", "-", "+0", "+1", "-0", "00", "01", "-01", " 1", "1 ", "1.0",
        "1e2", "--1", "NaN", "∞", "١",
    ] {
        assert!(
            serde_json::from_value::<TaskInfo>(json!({ "progress": value })).is_err(),
            "{value:?}",
        );
    }
}

#[test]
fn native_projection_restores_only_the_modeled_integer() {
    let mut task = TaskInfo {
        start: Some("2026-12-10".into()),
        due: None,
        progress: i64::MIN,
        assignee: "阅读者".into(),
        ..TaskInfo::default()
    };
    task.native_fields.insert("vendor".into(), json!({
        "task": { "progress": "0007" },
        "progress": u64::MAX,
        "opaque": [null, true, "9007199254740993"],
    }));
    let expected_vendor = task.native_fields["vendor"].clone();
    let native = native_task_value(&task);
    assert_eq!(native["progress"].as_i64(), Some(i64::MIN));
    assert_eq!(native["start"], "2026-12-10");
    assert!(native["due"].is_null());
    assert_eq!(native["assignee"], "阅读者");
    assert_eq!(native["vendor"], expected_vendor);
    assert_eq!(serde_json::from_value::<TaskInfo>(native.clone()).unwrap(), task);

    let mut wire = serde_json::to_value(&task).unwrap();
    assert_eq!(wire["progress"], i64::MIN.to_string());
    restore_native_task_progress(&mut wire).unwrap();
    assert_eq!(wire, native);
}

#[test]
fn native_restore_accepts_exact_integer_and_string_forms_without_touching_null() {
    let mut absent = Value::Null;
    restore_native_task_progress(&mut absent).unwrap();
    assert!(absent.is_null());
    for &(progress, _) in INTEGER_CASES {
        for value in [json!(progress), json!(progress.to_string())] {
            let mut task = json!({ "progress": value, "vendor": { "progress": "01" } });
            restore_native_task_progress(&mut task).unwrap();
            assert_eq!(task["progress"].as_i64(), Some(progress));
            assert_eq!(task["vendor"], json!({ "progress": "01" }));
        }
    }
}

#[test]
fn native_restore_returns_typed_errors_without_partial_mutation() {
    let cases = [
        (json!([]), TaskProgressError::ExpectedTaskObject),
        (json!({}), TaskProgressError::MissingProgress),
        (json!({ "progress": null }), TaskProgressError::ExpectedInteger),
        (json!({ "progress": 1.5 }), TaskProgressError::ExpectedInteger),
        (json!({ "progress": true }), TaskProgressError::ExpectedInteger),
        (json!({ "progress": "01" }), TaskProgressError::NonCanonicalDecimal),
        (json!({ "progress": "-0" }), TaskProgressError::NonCanonicalDecimal),
        (json!({ "progress": "9223372036854775808" }), TaskProgressError::OutOfRange),
        (json!({ "progress": u64::MAX }), TaskProgressError::OutOfRange),
    ];
    for (mut task, expected) in cases {
        let before = task.clone();
        assert_eq!(restore_native_task_progress(&mut task), Err(expected));
        assert_eq!(task, before);
    }
}
