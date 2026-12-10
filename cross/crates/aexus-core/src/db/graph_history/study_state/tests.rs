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
