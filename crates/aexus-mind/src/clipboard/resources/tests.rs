use super::{capture, paths, prepare};
use crate::{encode_resource, Sheet, Summary, Topic, Workbook};
use anyhow::Result;
use serde_json::{json, Value};
use std::collections::HashMap;

fn bytes(entries: &[(&str, &[u8])]) -> HashMap<String, String> {
    entries.iter().map(|(path, data)| ((*path).into(), encode_resource(data))).collect()
}

fn capsule(link: &str) -> Sheet {
    let mut topic = Topic::new("Copied");
    topic.link = Some(link.into());
    Sheet::new("Clipboard", topic)
}

fn destination(resources: HashMap<String, String>) -> Workbook {
    let mut workbook = Workbook::single_sheet(Sheet::new("Destination", Topic::new("Root")));
    workbook.resources = resources;
    workbook
}

fn manifest(entries: Value) -> HashMap<String, Value> {
    HashMap::from([("file-entries".into(), entries)])
}

#[test]
fn reference_lookup_preserves_exact_names_before_one_decode_and_relative_fallback() {
    use paths::ReferenceKind::{Attachment, Image};
    let resources = bytes(&[("a%20b", b"literal"), ("a b", b"space"), ("/a b", b"absolute")]);
    assert_eq!(paths::resolve("xap:a%20b", Attachment, &resources), Some("a%20b"));
    assert_eq!(paths::resolve("xap:/a%20b", Attachment, &resources), Some("/a b"));
    assert_eq!(paths::resolve("xap:a%2520b", Attachment, &resources), Some("a%20b"));
    assert_eq!(paths::resolve("a b", Attachment, &resources), None);
    assert_eq!(paths::resolve("a b", Image, &resources), Some("a b"));
    let only_decoded = bytes(&[("a b", b"space")]);
    assert_eq!(paths::resolve("xap:a%2520b", Attachment, &only_decoded), None);
    assert_eq!(paths::resolve("xap:////a%20b", Attachment, &only_decoded), Some("a b"));
    assert_eq!(paths::decode_once("%FF"), None);
    assert_eq!(paths::decode_once("%Q0"), None);
}

#[test]
fn allocation_aliases_and_replacement_encoding_do_not_change_lookup_rules() {
    assert_eq!(paths::alias_family("/%252Fassets/%2520p"), "assets/ p");
    assert_eq!(paths::import_path("assets/.env", 2), "assets/.env-import-2");
    assert_eq!(paths::import_path("assets/file.", 2), "assets/file.-import-2");
    assert_eq!(paths::import_path("assets/a.b.png", 2), "assets/a.b-import-2.png");
    assert_eq!(
        paths::encoded_reference("附件/a%20b?#;.png"),
        "xap:%E9%99%84%E4%BB%B6/a%2520b%3F%23%3B.png"
    );
}

#[test]
fn capture_keeps_only_live_carriers_and_selected_descriptors() -> Result<()> {
    let mut sheet = capsule("xap:report%20one.pdf");
    sheet.root.native_fields.insert("image".into(), Value::Null);
    sheet.root.extras.insert("image".into(), json!({"src":"cleared.png"}));
    sheet.root.extras.insert("href".into(), json!("xap:unused.pdf"));
    sheet.root.extras.insert("vendor".into(), json!({"href":"xap:unused.pdf"}));
    sheet.root.extras.insert("children".into(), json!({
        "summary":[{
            "href":"xap:summary.pdf", "image":{"src":"thumb.png"},
            "children":{"callout":[{"href":"xap:deep.pdf"}]}
        }],
        "vendor":[{"href":"xap:unused.pdf"}]
    }));
    let mut inline = Topic::new("Inline");
    inline.native_fields.insert("image".into(), json!("ZGF0YQ=="));
    let mut referenced = Topic::new("Explicit image source");
    referenced.native_fields.insert("image".into(), json!({"src":"data"}));
    sheet.root.children.extend([inline, referenced]);
    let mut floating = Topic::new("Floating");
    floating.link = Some("xap:float.pdf".into());
    sheet.floating.push(floating);
    sheet.extras.insert("image".into(), json!({"src":"unused.pdf"}));
    sheet.extras.insert("children".into(), json!({"detached":[{"image":{"src":"floating.png"}}]}));

    let selected = ["report%20one.pdf", "summary.pdf", "thumb.png", "deep.pdf", "data", "float.pdf", "floating.png"];
    let mut source = destination(HashMap::new());
    for path in selected {
        source.resources.insert(path.into(), encode_resource(path.as_bytes()));
    }
    for path in ["report one.pdf", "cleared.png", "ZGF0YQ==", "unused.pdf"] {
        // Unselected malformed values must not be decoded during capture.
        source.resources.insert(path.into(), "invalid %".into());
    }
    let descriptors: serde_json::Map<_, _> = source.resources.keys()
        .map(|path| (path.clone(), json!({"path":path}))).collect();
    source.manifest = manifest(Value::Object(descriptors));
    source.manifest.insert("source-metadata".into(), json!({"ignored":true}));
    let result = capture(&sheet, &source)?;
    assert_eq!(result.resources.len(), selected.len());
    for path in selected {
        assert_eq!(result.resources.get(path), source.resources.get(path));
        assert_eq!(result.manifest["file-entries"][path], json!({"path":path}));
    }
    assert_eq!(result.manifest.len(), 1);
    assert_eq!(result.manifest["file-entries"].as_object().map(|value| value.len()), Some(selected.len()));
    Ok(())
}

#[test]
fn inline_data_uris_and_explicit_image_clears_do_not_become_resource_references() -> Result<()> {
    let uri = "data:image/png;base64,bmV3";
    let mut sheet = capsule("https://example.invalid/document");
    sheet.root.native_fields.insert("image".into(), json!({"src":uri}));
    sheet.root.extras.insert("image".into(), json!({"src":uri}));
    let mut inline = Topic::new("Inline");
    inline.native_fields.insert("image".into(), json!(uri));
    let mut cleared = Topic::new("Cleared");
    cleared.native_fields.insert("image".into(), Value::Null);
    cleared.extras.insert("image".into(), json!({"src":"cleared.png"}));
    sheet.root.children.extend([inline, cleared]);
    let source = destination(HashMap::from([
        (uri.into(), "invalid %".into()), ("cleared.png".into(), "invalid %".into()),
    ]));
    assert!(capture(&sheet, &source)?.resources.is_empty());
    let incoming = bytes(&[(uri, b"new"), ("cleared.png", b"new")]);
    let target = destination(bytes(&[(uri, b"old"), ("cleared.png", b"old")]));
    let original = sheet.clone();
    let transfer = prepare(sheet, &incoming, &HashMap::new(), &target)?;
    assert_eq!(transfer.capsule, original);
    Ok(())
}

#[test]
fn cross_origin_rewrites_only_the_selected_child_and_known_fields() -> Result<()> {
    let mut sheet = capsule("xap:live.pdf");
    sheet.root.notes = "xap:live.pdf".into();
    sheet.root.extras.insert("href".into(), json!("xap:live.pdf"));
    sheet.root.extras.insert("vendor".into(), json!({"href":"xap:live.pdf"}));
    let summary = Summary::new(vec![sheet.root.id.clone()], "Selected");
    let summary_id = summary.id.clone();
    let records = HashMap::from([(summary_id.clone(), json!({"topicId":"child","href":"xap:live.pdf"}))]);
    sheet.summaries.push(summary);
    sheet.extras.insert("aexus".into(), json!({"crossAnnotationOrigins":{
        "summaries":records,
        "summaryChildren":{
            "child":{
                "href":"xap:live.pdf",
                "image":{"src":"live.pdf"},
                "original":{"href":"xap:live.pdf"},
                "children":{"callout":[{"href":"xap:live.pdf"}]}
            },
            "unselected":{"href":"xap:unused.pdf"}
        }
    }}));
    sheet.extras.insert("__aexusArchiveImport".into(), json!({
        "annotationOrigins":{"summaries":{"vendor":{"child":{"href":"xap:unused.pdf"}}}}
    }));
    let incoming = bytes(&[("live.pdf", b"new"), ("unused.pdf", b"unused")]);
    let target = destination(bytes(&[("live.pdf", b"old")]));
    let captured = capture(&sheet, &destination(incoming.clone()))?;
    assert_eq!(captured.resources.len(), 1);
    let result = prepare(sheet, &incoming, &HashMap::new(), &target)?;
    assert_eq!(result.capsule.root.link.as_deref(), Some("xap:live-import-2.pdf"));
    assert_eq!(result.capsule.root.notes, "xap:live.pdf");
    assert_eq!(result.capsule.root.extras["href"], json!("xap:live.pdf"));
    assert_eq!(result.capsule.root.extras["vendor"]["href"], json!("xap:live.pdf"));
    let origins = &result.capsule.extras["aexus"]["crossAnnotationOrigins"];
    let child = &origins["summaryChildren"]["child"];
    assert_eq!(child["href"], json!("xap:live-import-2.pdf"));
    assert_eq!(child["image"]["src"], json!("xap:live-import-2.pdf"));
    assert_eq!(child["children"]["callout"][0]["href"], json!("xap:live-import-2.pdf"));
    assert_eq!(child["original"]["href"], json!("xap:live.pdf"));
    assert_eq!(origins["summaries"][summary_id.as_str()]["href"], json!("xap:live.pdf"));
    assert_eq!(origins["summaryChildren"]["unselected"]["href"], json!("xap:unused.pdf"));
    Ok(())
}

#[test]
fn incoming_and_manifest_only_names_reserve_suffixes_before_allocation() -> Result<()> {
    let incoming = bytes(&[("report.pdf", b"new"), ("report-import-2.pdf", b"second")]);
    let source_manifest = manifest(json!({
        "report.pdf":{"source":1},
        "report-import-2.pdf":{"source":2},
        "report-import-3.pdf":{"manifestOnly":true}
    }));
    let mut target = destination(bytes(&[("report.pdf", b"old")]));
    target.manifest = manifest(json!({"report-import-4.pdf":{"destinationOnly":true}}));
    target.manifest.insert("vendor".into(), json!({"retained":true}));
    let result = prepare(capsule("xap:report.pdf"), &incoming, &source_manifest, &target)?;
    assert_eq!(result.capsule.root.link.as_deref(), Some("xap:report-import-5.pdf"));
    assert_eq!(result.resources.get("report-import-5.pdf"), incoming.get("report.pdf"));
    assert_eq!(result.resources.get("report-import-2.pdf"), incoming.get("report-import-2.pdf"));
    assert_eq!(result.manifest["file-entries"]["report-import-5.pdf"], json!({"source":1}));
    assert_eq!(result.manifest["file-entries"]["report-import-3.pdf"], json!({"manifestOnly":true}));
    assert_eq!(result.manifest["file-entries"]["report-import-4.pdf"], json!({"destinationOnly":true}));
    assert_eq!(result.manifest["vendor"], target.manifest["vendor"]);
    Ok(())
}

#[test]
fn repeat_import_reuses_an_unambiguous_identical_resource_without_returning_its_bytes() -> Result<()> {
    let incoming = bytes(&[("report.pdf", b"new")]);
    let mut target = destination(bytes(&[("report.pdf", b"old"), ("report-import-2.pdf", b"new")]));
    target.manifest = manifest(json!({"report-import-2.pdf":{"owner":"destination"}}));
    let source_manifest = manifest(json!({"report.pdf":{"owner":"incoming"}}));
    let result = prepare(capsule("xap:report.pdf"), &incoming, &source_manifest, &target)?;
    assert!(result.resources.is_empty());
    assert_eq!(result.capsule.root.link.as_deref(), Some("xap:report-import-2.pdf"));
    assert_eq!(result.manifest, target.manifest);
    let identical = prepare(capsule("xap:report.pdf"), &bytes(&[("report.pdf", b"old")]), &HashMap::new(), &target)?;
    assert!(identical.resources.is_empty());
    assert_eq!(identical.capsule.root.link.as_deref(), Some("xap:report.pdf"));
    Ok(())
}

#[test]
fn extra_target_aliases_force_rebase_but_an_identical_complete_namespace_stays_stable() -> Result<()> {
    let incoming = bytes(&[("assets/a b.png", b"first")]);
    let complete = bytes(&[("assets/a b.png", b"first"), ("assets/a%20b.png", b"second")]);
    let target = destination(complete.clone());
    let result = prepare(capsule("xap:assets/a b.png"), &incoming, &HashMap::new(), &target)?;
    assert_eq!(result.capsule.root.link.as_deref(), Some("xap:assets/a%20b-import-2.png"));
    assert_eq!(result.resources.get("assets/a b-import-2.png"), incoming.get("assets/a b.png"));
    let stable = prepare(capsule("xap:assets/a%20b.png"), &complete, &HashMap::new(), &target)?;
    assert!(stable.resources.is_empty());
    assert_eq!(stable.capsule.root.link.as_deref(), Some("xap:assets/a%20b.png"));

    let literal = bytes(&[("assets/a%20b.png", b"new")]);
    let target = destination(bytes(&[("assets/a b.png", b"old")]));
    let rebased = prepare(capsule("xap:assets/a%2520b.png"), &literal, &HashMap::new(), &target)?;
    assert_eq!(rebased.capsule.root.link.as_deref(), Some("xap:assets/a%2520b-import-2.png"));
    assert_eq!(rebased.resources.get("assets/a%20b-import-2.png"), literal.get("assets/a%20b.png"));
    Ok(())
}

#[test]
fn equal_bytes_in_one_batch_do_not_merge_distinct_source_descriptors() -> Result<()> {
    let incoming = bytes(&[("a-import-2.", b"new"), ("a.-import-2", b"new")]);
    let target = destination(bytes(&[
        ("a-import-2.", b"old"),
        ("a.-import-2", b"old"),
        ("a-import-2.-import-2", b"new"),
    ]));
    let source_manifest = manifest(json!({"a-import-2.":{"source":1},"a.-import-2":{"source":2}}));
    let mut sheet = capsule("xap:a-import-2.");
    let mut second = Topic::new("Second");
    second.link = Some("xap:a.-import-2".into());
    sheet.floating.push(second);
    let result = prepare(sheet, &incoming, &source_manifest, &target)?;
    assert_eq!(result.resources.len(), 1);
    assert_eq!(result.capsule.root.link.as_deref(), Some("xap:a-import-2.-import-2"));
    assert_eq!(result.capsule.floating[0].link.as_deref(), Some("xap:a-import-3.-import-2"));
    assert_eq!(result.manifest["file-entries"]["a-import-2.-import-2"], json!({"source":1}));
    assert_eq!(result.manifest["file-entries"]["a-import-3.-import-2"], json!({"source":2}));
    Ok(())
}

#[test]
fn destination_manifest_reservation_is_not_overwritten_and_opaque_values_stay_opaque() -> Result<()> {
    let incoming = bytes(&[("reserved.pdf", b"new")]);
    let mut source_manifest = manifest(json!({
        "reserved.pdf":{"source":1},
        "external-only.pdf":{"external":true}
    }));
    source_manifest.insert("source-only".into(), json!(true));
    let mut target = destination(HashMap::new());
    target.manifest = manifest(json!({"reserved.pdf":{"destination":true}}));
    let result = prepare(capsule("xap:reserved.pdf"), &incoming, &source_manifest, &target)?;
    assert_eq!(result.capsule.root.link.as_deref(), Some("xap:reserved-import-2.pdf"));
    assert_eq!(result.manifest["file-entries"]["reserved.pdf"], json!({"destination":true}));
    assert_eq!(result.manifest["file-entries"]["external-only.pdf"], json!({"external":true}));
    assert!(!result.manifest.contains_key("source-only"));
    target.manifest = manifest(json!("opaque destination"));
    target.manifest.insert("vendor".into(), json!({"retained":true}));
    let opaque = prepare(capsule("xap:reserved.pdf"), &incoming, &source_manifest, &target)?;
    assert_eq!(opaque.manifest, target.manifest);
    assert_eq!(opaque.resources, incoming);
    Ok(())
}

#[test]
fn invalid_selected_bytes_fail_without_mutation_and_unrelated_destination_bytes_are_not_decoded() {
    let incoming = bytes(&[("live.pdf", b"new")]);
    let mut target = destination(HashMap::from([("unrelated.pdf".into(), "invalid %".into())]));
    let before = target.clone();
    let sheet = capsule("xap:live.pdf");
    assert!(prepare(sheet.clone(), &incoming, &HashMap::new(), &target).is_ok());
    assert_eq!(target, before);
    let invalid = HashMap::from([("live.pdf".into(), "bmV3\n".into())]);
    assert!(prepare(sheet.clone(), &invalid, &HashMap::new(), &target).is_err());
    assert_eq!(target, before);
    target.resources.insert("live.pdf".into(), "invalid %".into());
    let before = target.clone();
    assert!(prepare(sheet.clone(), &incoming, &HashMap::new(), &target).is_err());
    assert!(capture(&sheet, &target).is_err());
    assert_eq!(target, before);
}
