use super::{ink, raw};
use anyhow::Result;

#[test]
fn raw_metadata_compares_keys_and_strings_without_rounding_unknown_numbers() -> Result<()> {
    let a = r#"{
        "nested":{"number":0.10000000000000000001,"quote\"key":[true,null,"a\u0062"]},
        "maximum":9223372036854775807
    }"#;
    let b = r#"{"maximum":9223372036854775807,
        "nested":{"quote\"key":[true,null,"ab"],"number":0.10000000000000000001}}"#;
    assert!(raw::same_except(a, b, &[])?);
    let changed = b.replace("0.10000000000000000001", "0.10000000000000000002");
    assert!(!raw::same_except(a, &changed, &[])?);
    assert!(!raw::same_except(r#"{"number":0.125}"#, r#"{"number":0.1250}"#, &[])?);
    Ok(())
}

#[test]
fn raw_metadata_rejects_duplicate_members_and_distinguishes_null_from_missing() -> Result<()> {
    let duplicate = r#"{"nested":{"key":1,"key":1}}"#;
    assert!(raw::same_except(duplicate, duplicate, &[]).is_err());
    assert!(raw::same_except(r#"{"view":1,"view":1}"#, r#"{"view":1}"#, &["view"]).is_err());
    assert!(raw::object(r#"{"bad":1,}"#).is_err());
    assert!(!raw::same_except(r#"{"optional":null}"#, "{}", &[])?);
    assert!(!raw::same_except(r#"{"list":[1,2]}"#, r#"{"list":[2,1]}"#, &[])?);
    Ok(())
}

#[test]
fn ink_codec_equivalence_keeps_visibility_aliases_and_unknown_fields_guarded() -> Result<()> {
    let native = r#"{"inkLayersByDocument":{"doc":{
        "activeID":"default","customLayers":[
            {"id":"layer","title":"Layer","extra":{"large":9223372036854775807}}
        ]}}}"#;
    let web = r#"{"inkLayersByDocument":{"doc":{
        "bindsTextboxes":true,"referenceID":"default","activeID":"layer","customLayers":[
            {"extra":{"large":9223372036854775807},"visible":true,"name":"Layer","id":"layer"}
        ]}}}"#;
    assert!(ink::permits(native, web)?);
    assert!(!ink::permits(native, &web.replace("\"visible\":true", "\"visible\":false"))?);
    assert!(!ink::permits(native, &web.replace("9223372036854775807", "9223372036854775806"))?);
    let alias_conflict = web.replace("\"name\":\"Layer\"", "\"name\":\"Layer\",\"title\":\"Other\"");
    assert!(ink::permits(native, &alias_conflict).is_err());
    Ok(())
}

#[test]
fn excerpt_mode_migrates_once_and_compares_by_meaning_for_layout_replay() -> Result<()> {
    use crate::models::{ExcerptInsertionMode::*, StudySet};
    use serde_json::json;
    let study = StudySet::new("legacy", vec![]);
    assert_eq!(study.excerpt_insertion_mode, Sibling);
    for (legacy, explicit, expected) in [
        (None, None, Sibling),
        (Some(false), None, Root),
        (Some(true), None, Child),
        (Some(false), Some("floating"), Floating),
        (Some(true), Some("sibling"), Sibling),
    ] {
        let mut old = serde_json::to_value(&study)?;
        old.as_object_mut().unwrap().remove("excerptInsertionMode");
        old["vendor"] = json!({"keep": 42});
        if let Some(value) = legacy { old["autoInsertAsChild"] = json!(value); }
        if let Some(value) = explicit { old["excerptInsertionMode"] = json!(value); }
        let a: StudySet = serde_json::from_value(old.clone())?;
        assert_eq!(a.excerpt_insertion_mode, expected);
        let mut next = serde_json::to_value(&a)?;
        crate::db::rows::retain_extension_fields(&old, &mut next);
        assert_eq!(next["vendor"], old["vendor"]);
        assert!(next.get("autoInsertAsChild").is_none());
        assert_eq!(next["excerptInsertionMode"], json!(expected));
        let b: StudySet = serde_json::from_value(next.clone())?;
        assert!(super::payload::same_business(&old.to_string(), &a, &next.to_string(), &b)?);
        next["excerptInsertionMode"] = json!(if expected == Child { Root } else { Child });
        let changed = serde_json::from_value(next.clone())?;
        assert!(!super::payload::same_business(&old.to_string(), &a, &next.to_string(), &changed)?);
    }
    Ok(())
}
