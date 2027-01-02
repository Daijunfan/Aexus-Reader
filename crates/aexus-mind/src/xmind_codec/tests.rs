use super::legacy::{decode_legacy_xml, read_styles};
use super::modern::{decode_sheet, encode_sheet};
use super::{read_xmind_bytes, read_xmind_file, write_xmind_bytes, write_xmind_file, write_xmind_to};
use crate::model::{Boundary, Sheet, Skeleton, Summary, Topic, Workbook};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::json;

#[test]
fn imports_all_legacy_sheets_and_referenced_styles() {
    let styles=read_styles(br#"<xmap-styles><style id="hot" type="topic"><topic-properties svg:fill="red"/></style></xmap-styles>"#);
    let xml=r#"<xmap-content><sheet id="s1"><title>One</title><topic id="a" style-id="hot"><title>A &amp; B</title><children><topics type="detached"><topic id="b"><title>Free</title></topic></topics></children></topic></sheet><sheet id="s2"><title>Two</title><topic id="c"><title>C</title></topic></sheet></xmap-content>"#;
    let book=decode_legacy_xml(xml,&styles).unwrap();
    assert_eq!(book.sheets.len(),2);
    assert_eq!(book.sheets[0].root.title,"A & B");
    assert_eq!(book.sheets[0].root.style.fill.as_deref(),Some("red"));
    assert_eq!(book.sheets[0].floating[0].id,"b");
}

#[test]
fn updates_and_clears_standard_relationship_properties() {
    let raw = json!({"id":"sheet","rootTopic":{"id":"a","title":"A","children":{
        "attached":[{"id":"b","title":"B"}]}},"relationships":[{"id":"r","end1Id":"a","end2Id":"b",
        "style":{"id":"original-style","vendor":true,"properties":{"line-color":"red","line-pattern":"solid",
            "line-width":1.25,"shape-class":"org.xmind.relationshipShape.curved",
            "arrow-begin-class":"org.xmind.arrowShape.none","arrow-end-class":"org.xmind.arrowShape.normal",
            "vendor-paint":{"blend":"soft"}}}}]});
    let mut sheet = decode_sheet(&raw).unwrap();
    let r = &mut sheet.relationships[0];
    assert_eq!(r.line_shape.as_deref(),Some("curve"));
    assert_eq!(r.line_width,Some(1.25));
    r.line_color=Some("blue".into()); r.line_style=Some("dashed".into()); r.line_width=Some(3.5);
    r.line_shape=Some("elbow".into()); r.start_arrow=Some("diamond".into()); r.end_arrow=Some("open".into());
    let mut output = encode_sheet(&sheet).unwrap();
    let edge = &mut output["relationships"][0];
    assert_eq!(edge["style"]["properties"],json!({"line-color":"blue","line-pattern":"dash","line-width":"3.5pt",
        "shape-class":"org.xmind.relationshipShape.angled","arrow-begin-class":"org.xmind.arrowShape.diamond",
        "arrow-end-class":"org.xmind.arrowShape.open","vendor-paint":{"blend":"soft"}}));
    // A third-party reader sees only standard XMind properties.
    edge.as_object_mut().unwrap().remove("aexus");
    let mut imported = decode_sheet(&output).unwrap();
    let edited = &mut imported.relationships[0];
    assert_eq!(edited.line_style.as_deref(),Some("dashed"));
    assert_eq!(edited.line_shape.as_deref(),Some("elbow"));
    assert_eq!(edited.end_arrow.as_deref(),Some("open"));
    edited.line_color=None; edited.line_style=None; edited.line_width=None;
    edited.line_shape=None; edited.start_arrow=None; edited.end_arrow=None;
    let cleared = encode_sheet(&imported).unwrap();
    assert_eq!(cleared["relationships"][0]["style"], json!({"id":"original-style","vendor":true,
        "properties":{"vendor-paint":{"blend":"soft"}}}));
    let round = decode_sheet(&cleared).unwrap();
    assert_eq!(round.relationships[0],imported.relationships[0]);
}

#[test]
fn callout_edits_leave_opaque_and_secondary_records_intact() {
    let tail = json!({"id":"r-callout","title":"Secondary","vendor":7});
    let mut raw = json!({"id":"s","rootTopic":{"id":"r","children":{
        "callout":[{"vendor":"opaque"},tail]}}});
    let mut sheet = decode_sheet(&raw).unwrap();
    assert!(sheet.root.callout.is_none());
    assert_eq!(encode_sheet(&sheet).unwrap()["rootTopic"]["children"]["callout"],
               raw["rootTopic"]["children"]["callout"]);
    raw["rootTopic"]["children"]["callout"][0] = json!({"id":"first","title":"Primary"});
    sheet = decode_sheet(&raw).unwrap();
    sheet.root.callout = None;
    let cleared = encode_sheet(&sheet).unwrap();
    assert_eq!(cleared["rootTopic"]["children"]["callout"], json!([tail]));
    let mut reopened = decode_sheet(&cleared).unwrap();
    assert!(reopened.root.callout.is_none());
    reopened.root.callout = Some("New".into());
    let saved = encode_sheet(&reopened).unwrap();
    let list = &saved["rootTopic"]["children"]["callout"];
    assert_eq!(list[0]["title"], "New");
    assert_ne!(list[0]["id"], tail["id"]);
    assert_eq!(list[1], tail);
}

#[test]
fn clearing_coordinates_keeps_vendor_fields_and_clears_legacy_fallback() {
    let raw = json!({"id":"s","rootTopic":{"id":"a","position":{"x":"5pt","y":2,"vendor":true},
        "children":{"attached":[{"id":"b"}]}},
        "relationships":[{"id":"r","end1Id":"a","end2Id":"b",
            "controlPoints":{"0":{"x":"4pt","y":7,"tag":"keep"},"1":{"angle":2,"amount":1}},
            "control1":{"x":4,"y":7,"legacy":true}}]});
    let mut sheet = decode_sheet(&raw).unwrap();
    assert_eq!(sheet.root.position.unwrap().x, 5.0);
    assert_eq!(sheet.relationships[0].control1.unwrap().x, 4.0);
    let saved = encode_sheet(&sheet).unwrap();
    assert_eq!(saved["rootTopic"]["position"], raw["rootTopic"]["position"]);
    assert_eq!(saved["relationships"][0]["controlPoints"], raw["relationships"][0]["controlPoints"]);
    sheet.root.position = None;
    sheet.relationships[0].control1 = None;
    let cleared = encode_sheet(&sheet).unwrap();
    assert_eq!(cleared["rootTopic"]["position"], json!({"vendor":true}));
    let edge = &cleared["relationships"][0];
    assert_eq!(edge["controlPoints"]["0"], json!({"tag":"keep"}));
    assert_eq!(edge["controlPoints"]["1"], json!({"angle":2,"amount":1}));
    assert_eq!(edge["control1"], json!({"legacy":true}));
    assert!(decode_sheet(&cleared).unwrap().relationships[0].control1.is_none());
}

#[test]
fn style_resets_remove_only_recognized_values() {
    let raw = json!({"id":"s","rootTopic":{"id":"a","style":{"properties":{
        "fo:font-size":18,"fo:font-weight":"700","fo:font-style":"oblique",
        "fo:text-decoration":"underline,line-through vendor-token","svg:fill-opacity":"42%",
        "border-line-pattern":"dot","line-pattern":"dash","line-width":"1.5pt"}}}});
    let mut sheet = decode_sheet(&raw).unwrap();
    assert_eq!(sheet.root.style.fill_opacity, Some(0.42));
    assert_eq!(sheet.root.style.bold, Some(true));
    assert_eq!(sheet.root.style.italic, Some(true));
    assert_eq!(sheet.root.style.border_dash.as_deref(), Some("dotted"));
    assert_eq!(sheet.root.style.branch_dash.as_deref(), Some("dashed"));
    assert_eq!(sheet.root.style.line_width, 1.5);
    assert_eq!(encode_sheet(&sheet).unwrap()["rootTopic"]["style"]["properties"],
               raw["rootTopic"]["style"]["properties"]);
    sheet.root.style = Default::default();
    let out = encode_sheet(&sheet).unwrap();
    let p = &out["rootTopic"]["style"]["properties"];
    assert_eq!(p["fo:text-decoration"], "vendor-token");
    for key in ["fo:font-size","fo:font-weight","fo:font-style","border-line-pattern","line-pattern","svg:fill-opacity"] {
        assert!(p.get(key).is_none());
    }
    assert_eq!(decode_sheet(&out).unwrap().root.style, sheet.root.style);
}

#[test]
fn native_equation_and_task_extensions_follow_edits_and_removal() {
    let raw = json!({"id":"s","rootTopic":{"id":"r","extensions":[
        {"provider":"vendor","content":{"unknown":42}},
        {"provider":"org.xmind.ui.mathjax","content":[{"content":"x+y","tag":"keep"}]},
        {"provider":"org.xmind.ui.task","content":{"progress":49.6,"end":"2026-05-03","tag":1}}]}});
    let mut sheet = decode_sheet(&raw).unwrap();
    assert_eq!(sheet.root.equation.as_deref(), Some("x+y"));
    let task = sheet.root.task.as_mut().unwrap();
    assert_eq!(task.due.as_deref(), Some("2026-05-03"));
    assert_eq!(task.progress, 50);
    task.progress = 110;
    task.due = None;
    sheet.root.equation = Some("z".into());
    let mut saved = encode_sheet(&sheet).unwrap();
    let root = &mut saved["rootTopic"];
    assert_eq!(root["aexus"]["task"]["progress"], 110);
    assert_eq!(root["extensions"][1]["content"][0]["tag"], "keep");
    assert_eq!(root["extensions"][2]["content"]["tag"], 1);
    root.as_object_mut().unwrap().remove("aexus");
    let mut standard = decode_sheet(&saved).unwrap();
    assert_eq!(standard.root.equation.as_deref(), Some("z"));
    assert_eq!(standard.root.task.as_ref().unwrap().progress, 100);
    assert!(standard.root.task.as_ref().unwrap().due.is_none());
    standard.root.equation = None;
    standard.root.task = None;
    let cleared = encode_sheet(&standard).unwrap();
    assert_eq!(cleared["rootTopic"]["extensions"], json!([raw["rootTopic"]["extensions"][0]]));
    let reopened = decode_sheet(&cleared).unwrap();
    assert!(reopened.root.task.is_none() && reopened.root.equation.is_none());
}

#[test]
fn preserves_foreign_records_resources_and_multiple_sheets() {
    let raw = json!({"id":"cover","title":"Cover","vendorSheet":{"code":77},
        "rootTopic":{"id":"a","title":"Root","children":{
            "attached":[{"id":"b","title":"Child","notes":{"plain":{"content":"Text"},"richVendor":{"v":1}},"vendorTopic":42}],
            "detached":[{"id":"c","title":"Float","position":{"x":18.5,"y":-22}}],
            "vendorChildren":[{"blob":"keep"}]},
            "boundaries":[{"id":"frame","range":[0,0],"title":"Range","style":{"properties":{"vendor":"abc"}}}]},
        "relationships":[{"id":"r","end1Id":"b","end2Id":"c","title":"Related","vendor":true}]});
    let sheet = decode_sheet(&raw).unwrap();
    assert_eq!(sheet.boundaries[0].topics,vec!["b"]);
    let mut wb = Workbook::new(vec![sheet,Sheet::new("Second",Topic::new("Two"))]);
    wb.metadata.insert("activeSheetId".into(),json!(wb.sheets[1].id));
    wb.manifest.insert("vendorManifest".into(),json!(8));
    wb.resources.insert("resources/阅读.png".into(), STANDARD.encode([0,2,3,255]));
    wb.sheets[0].root.children[0].title = "Edited".into();
    let result = read_xmind_bytes(&write_xmind_bytes(&wb).unwrap()).unwrap();
    assert_eq!(result.metadata["activeSheetId"], wb.sheets[1].id.as_str());
    assert_eq!(result.manifest["vendorManifest"],8);
    assert_eq!(result.resources,wb.resources);
    let json = encode_sheet(&result.sheets[0]).unwrap();
    assert_eq!(json["vendorSheet"],raw["vendorSheet"]);
    assert_eq!(json["rootTopic"]["children"]["attached"][0]["title"],"Edited");
    assert_eq!(json["rootTopic"]["children"]["attached"][0]["notes"],raw["rootTopic"]["children"]["attached"][0]["notes"]);
    assert_eq!(json["rootTopic"]["children"]["vendorChildren"],raw["rootTopic"]["children"]["vendorChildren"]);
    assert_eq!(json["relationships"][0]["vendor"],true);
    assert_eq!(json["rootTopic"]["boundaries"][0]["style"]["properties"]["vendor"],"abc");
    assert_eq!(result.sheets[0].floating[0].position.unwrap().y,-22.0);
}

#[test]
fn roundtrips_xmind_bytes() {
    let mut sheet = Sheet::blank_mind_map("认知科学", "主动精读");
    sheet.skeleton = Skeleton::Tree;
    sheet.boundaries.push(Boundary::new(
        vec![sheet.root.children[0].id.clone()],
        "核心组",
    ));
    let wb = Workbook::single_sheet(sheet);
    let bytes = write_xmind_bytes(&wb).unwrap();
    let decoded = read_xmind_bytes(&bytes).unwrap();
    assert_eq!(decoded.sheets.len(), 1);
    assert_eq!(decoded.sheets[0].root.title, "主动精读");
    assert_eq!(decoded.sheets[0].skeleton, Skeleton::Tree);
    assert_eq!(decoded.sheets[0].boundaries.len(), 1);
}

#[test]
fn file_codec_roundtrips_and_replaces_existing_workbook() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("阅读.xmind");
    let mut workbook = Workbook::single_sheet(Sheet::blank_mind_map("One", "Root"));
    workbook.resources.insert(
        "resources/附件.bin".into(),
        STANDARD.encode([0, 1, 2, 128, 255]),
    );
    write_xmind_file(&workbook, &path).unwrap();

    workbook.sheets[0].root.title = "Edited".into();
    workbook.metadata.insert("vendor".into(), json!({"keep": true}));
    write_xmind_file(&workbook, &path).unwrap();

    let file_book = read_xmind_file(&path).unwrap();
    let bytes_book = read_xmind_bytes(&write_xmind_bytes(&workbook).unwrap()).unwrap();
    assert_eq!(file_book, bytes_book);
    assert_eq!(file_book.sheets[0].root.title, "Edited");
    assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
}

#[test]
fn failed_resource_write_preserves_saved_file_and_removes_temporary_file() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("saved.xmind");
    let mut workbook = Workbook::single_sheet(Sheet::blank_mind_map("One", "Root"));
    write_xmind_file(&workbook, &path).unwrap();
    let saved = std::fs::read(&path).unwrap();

    workbook.resources.insert("resources/broken.bin".into(), "%%%".into());
    let error = write_xmind_file(&workbook, &path).unwrap_err();
    assert!(format!("{error:#}").contains("decode resource resources/broken.bin"));
    assert_eq!(std::fs::read(&path).unwrap(), saved);
    assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
}

#[test]
fn malformed_annotation_origins_cannot_panic_when_materializing_groups() {
    let mut sheet = Sheet::blank_mind_map("One", "Root");
    let selected = vec![sheet.root.children[0].id.clone()];
    let boundary = Boundary::new(selected.clone(), "Boundary");
    let summary = Summary::new(selected, "Summary");
    let summary_topic = format!("{}-topic", summary.id);
    sheet.extras.insert("aexus".into(), json!({
        "crossAnnotationOrigins": {
            "boundaries": { (boundary.id.clone()): false },
            "summaries": { (summary.id.clone()): [] },
            "summaryChildren": { (summary_topic): "invalid record" }
        }
    }));
    sheet.boundaries.push(boundary);
    sheet.summaries.push(summary);

    let decoded = decode_sheet(&encode_sheet(&sheet).unwrap()).unwrap();
    assert_eq!(decoded.boundaries, sheet.boundaries);
    assert_eq!(decoded.summaries, sheet.summaries);
}

#[test]
fn legacy_xml_reports_unbalanced_or_missing_document_elements() {
    let styles = std::collections::HashMap::new();
    for xml in ["", "<xmap-content>", "</xmap-content>"] {
        assert!(decode_legacy_xml(xml, &styles).is_err());
    }
}

#[test]
fn archived_summary_identity_is_materialized_for_standard_xmind_readers() {
    for source in [json!({"vendor": true}), json!({"id": "unrelated", "vendor": true})] {
        let mut sheet = Sheet::blank_mind_map("One", "Root");
        let summary = Summary::new(vec![sheet.root.children[0].id.clone()], "Summary");
        let summary_topic = format!("{}-topic", summary.id);
        sheet.extras.insert("aexus".into(), json!({
            "crossAnnotationOrigins": {
                "summaries": { (summary.id.clone()): {"topicId": summary_topic.clone()} },
                "summaryChildren": { (summary_topic.clone()): source }
            }
        }));
        sheet.summaries.push(summary);
        let mut standard = encode_sheet(&sheet).unwrap();
        let child = &standard["rootTopic"]["children"]["summary"][0];
        assert_eq!(child["id"], summary_topic);
        assert_eq!(child["vendor"], true);
        standard.as_object_mut().unwrap().remove("aexus");

        let decoded = decode_sheet(&standard).unwrap();
        assert_eq!(decoded.summaries.len(), 1);
        assert_eq!(decoded.summaries[0].id, sheet.summaries[0].id);
        assert_eq!(decoded.summaries[0].title, "Summary");
    }
}

#[test]
fn seekable_writer_preserves_output_io_error_kind() {
    #[derive(Debug)]
    struct UnavailableOutput;

    impl std::io::Write for UnavailableOutput {
        fn write(&mut self, _bytes: &[u8]) -> std::io::Result<usize> {
            Err(std::io::Error::new(
                std::io::ErrorKind::PermissionDenied,
                "output unavailable",
            ))
        }

        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    impl std::io::Seek for UnavailableOutput {
        fn seek(&mut self, _position: std::io::SeekFrom) -> std::io::Result<u64> {
            Ok(0)
        }
    }

    let book = Workbook::single_sheet(Sheet::blank_mind_map("One", "Root"));
    let error = write_xmind_to(&book, UnavailableOutput).unwrap_err();
    assert_eq!(
        error.downcast_ref::<std::io::Error>().unwrap().kind(),
        std::io::ErrorKind::PermissionDenied
    );
    assert_eq!(error.to_string(), "output unavailable");
}

#[test]
fn relationship_control_space_roundtrips_and_keeps_legacy_xmind_absolute() {
    let legacy = json!({
        "id": "s",
        "rootTopic": { "id": "a", "title": "A", "children": { "attached": [{ "id": "b", "title": "B" }] } },
        "relationships": [{
            "id": "r1",
            "end1Id": "a",
            "end2Id": "b",
            "controlPoints": { "0": { "x": 300.0, "y": 120.0 }, "1": { "x": 420.0, "y": -60.0 } }
        }]
    });
    let mut sheet = decode_sheet(&legacy).unwrap();
    assert_eq!(sheet.relationships[0].control_space, None);

    sheet.relationships[0].control_space = Some(crate::RelationshipControlSpace::Relative);
    let encoded = encode_sheet(&sheet).unwrap();
    assert_eq!(encoded["relationships"][0]["aexus"]["controlSpace"], json!("relative"));
    let decoded = decode_sheet(&encoded).unwrap();
    assert_eq!(
        decoded.relationships[0].control_space,
        Some(crate::RelationshipControlSpace::Relative)
    );

    sheet.relationships[0].control1 = None;
    sheet.relationships[0].control2 = None;
    let cleared = encode_sheet(&sheet).unwrap();
    assert!(cleared["relationships"][0]["aexus"].get("controlSpace").is_none());
}
