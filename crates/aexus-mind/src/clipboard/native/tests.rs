use super::*;
use crate::model::{Boundary, Relationship, Summary, Workbook};
use serde_json::json;

fn topic(id: &str) -> Topic {
    let mut topic = Topic::new(id);
    topic.id = id.into();
    topic
}
fn fixture() -> Sheet {
    let mut root = topic("owner");
    root.children = vec![topic("a"), topic("b"), topic("c")];
    root.children[0].link = Some("  XmInD:#%62  ".into());
    root.children[0].extras.insert("id".into(), json!("a"));
    root.children[0].extras.insert("href".into(), json!("xmind:#b"));
    root.children[0].extras.insert("aexus".into(), json!({"localTopicId":"a","vendor":"unchanged"}));
    let rich = json!({
        "id": "rich-summary", "title": "Summary", "href": "xap:resources/kept.bin",
        "style": {"id": "rich-style", "properties": {"fo:font-size": "18pt"}},
        "notes": {"plain": {"content": "xmind:#a stays literal"}},
        "vendor": {"id": "a", "href": "xmind:#a"},
        "__aexusArchiveImport": {"version":1,"scope":"topic","groups":{}},
        "children": {"attached":[{"id":"rich-detail","href":"xmind:#a","vendor":"a"}]}
    });
    root.extras.insert("children".into(), json!({
        "attached":[{"id":"a"},{"id":"b"},{"id":"c"}], "summary":[rich]
    }));
    root.extras.insert("summaries".into(), json!([
        {"id":"summary-ab","range":"(0,1)","topicId":"rich-summary","vendor":"kept"},
        {"id":"summary-bc","range":"(1,2)","title":"Partial"}
    ]));
    root.extras.insert("boundaries".into(), json!([
        {"id":"boundary-ab","range":"(0,1)","vendor":"boundary"}
    ]));
    let mut sheet = Sheet::new("Source", root);
    let mut summary = Summary::new(vec!["a".into(), "b".into()], "Summary");
    summary.id = "summary-ab".into();
    let mut partial = Summary::new(vec!["b".into(), "c".into()], "Partial");
    partial.id = "summary-bc".into();
    sheet.summaries = vec![summary, partial];
    let mut boundary = Boundary::new(vec!["a".into(), "b".into()], "Boundary");
    boundary.id = "boundary-ab".into();
    sheet.boundaries.push(boundary);
    for (id, target) in [("relation-ab", "b"), ("relation-ac", "c")] {
        let mut relation = Relationship::new("a", target, "Related");
        relation.id = id.into();
        sheet.relationships.push(relation);
    }
    sheet.extras.insert("relationships".into(), json!([
        {"id":"relation-ab","end1Id":"a","end2Id":"b","vendor":"kept relation"},
        {"id":"relation-ac","end1Id":"a","end2Id":"c","vendor":"omitted relation"}
    ]));
    sheet.extras.insert("unselected-sheet-vendor".into(), json!("outside"));
    archive_import(&mut sheet);
    sheet
}
fn selected(sheet: &Sheet) -> Result<Sheet> {
    capture(sheet, &["b".into(), "a".into()])
}
fn summary_child(sheet: &Sheet) -> Object {
    origins::effective(sheet, &origins::Selection::of(sheet)).summaries
        .into_values().next().expect("summary origin").child.expect("rich summary child")
}

#[test]
fn empty_group_suppresses_raw_fallback_but_missing_group_allows_it() {
    let mut sheet = fixture();
    let selected = origins::Selection::of(&sheet);
    let key = state::archive_id("summary-ab");
    let raw = sheet.root.extras.get_mut("summaries").expect("raw summaries");
    raw[0]["vendor"] = json!("raw replacement");
    let envelope = sheet.root.extras.get_mut(state::IMPORT).expect("topic import");
    envelope["groups"]["summaries"] = json!([]);

    let registered = origins::effective(&sheet, &selected);
    assert_eq!(registered.summaries[&key].record["vendor"], "kept");

    let envelope = sheet.root.extras.get_mut(state::IMPORT).expect("topic import");
    envelope["groups"].as_object_mut().expect("groups").remove("summaries");
    let inferred = origins::effective(&sheet, &selected);
    assert_eq!(inferred.summaries[&key].record["vendor"], "raw replacement");
}

#[test]
fn malformed_slots_quarantine_even_valid_origins_without_consuming_vendor_data() {
    let mut sheet = fixture();
    assert!(state::imported_origins(&sheet.extras).is_some());
    let envelope = sheet.extras.get_mut(state::IMPORT).expect("sheet import");
    let id = state::archive_id("relation-ab");
    envelope["groups"]["relationships"] = json!([
        {"slot": 0, "id": id}, {"slot": 0, "id": id}
    ]);
    let before = sheet.extras.clone();

    assert!(state::imported_origins(&sheet.extras).is_none());
    assert!(state::take(&mut sheet.extras, "sheet").is_none());
    assert_eq!(sheet.extras, before);
}

#[test]
fn capture_uses_source_order_and_keeps_external_parent_origin_only() -> Result<()> {
    let source = fixture();
    let before = source.clone();
    let capsule = selected(&source)?;
    assert_eq!(capsule.root.children.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(), ["a", "b"]);
    assert_eq!((capsule.relationships.len(), capsule.boundaries.len(), capsule.summaries.len()), (1, 1, 1));
    assert!(!capsule.extras.contains_key("unselected-sheet-vendor"));
    let origins = origins::effective(&capsule, &origins::Selection::of(&capsule));
    let origin = origins.summaries.values().next().expect("summary");
    assert_eq!(origin.owner, state::archive_id("owner"));
    assert_eq!(origin.record["vendor"], "kept");
    assert_eq!(origin.child.as_ref().expect("child")["href"], "xap:resources/kept.bin");
    assert_eq!(source, before);
    let reconstructed = capture(&capsule, &["a".into(), "b".into()])?;
    assert_eq!(summary_child(&reconstructed), summary_child(&capsule));
    Ok(())
}

#[test]
fn repeated_materialization_refreshes_every_known_identity_without_rewriting_vendor_text() -> Result<()> {
    let capsule = selected(&fixture())?;
    let first = materialize(capsule.clone())?;
    let second = materialize(capsule)?;
    assert_ne!(first.root.children[0].id, second.root.children[0].id);
    assert_ne!(first.summaries[0].id, second.summaries[0].id);
    assert_eq!(first.root.children[0].link, Some(format!("xmind:#{}", first.root.children[1].id)));
    assert!(first.root.children.iter().all(|topic| topic.foreign_id.is_none()));
    let body = &first.root.children[0];
    assert_eq!(body.extras["id"], body.id);
    assert_eq!(body.extras["href"].as_str(), body.link.as_deref());
    assert!(body.extras["aexus"]["localTopicId"].is_null());
    assert_eq!(body.extras["aexus"]["vendor"], "unchanged");
    let child = summary_child(&first);
    let other = summary_child(&second);
    assert_ne!(child["id"], other["id"]);
    assert_ne!(child["style"]["id"], "rich-style");
    assert_eq!(child["children"]["attached"][0]["href"], format!("xmind:#{}", first.root.children[0].id));
    assert_eq!(child["notes"]["plain"]["content"], "xmind:#a stays literal");
    assert_eq!(child["vendor"], json!({"id":"a","href":"xmind:#a"}));
    assert_eq!(child["__aexusArchiveImport"], json!({"version":1,"scope":"topic","groups":{}}));
    assert!(!first.extras.contains_key(state::CLONE));
    Ok(())
}

#[test]
fn archive_quarantine_restores_exactly_one_vendor_layer_on_each_save() -> Result<()> {
    let vendor = json!({"version":1,"topics":{"a":"11111111-1111-1111-1111-111111111111"},"annotations":{},"vendor":null});
    let import_vendor = json!({"version":1,"scope":"sheet","groups":{},"vendor":[1,null]});
    let mut sheet = Sheet::new("Vendor", topic("a"));
    sheet.extras.insert(state::CLONE.into(), vendor.clone());
    sheet.extras.insert(state::IMPORT.into(), import_vendor.clone());
    for _ in 0..2 {
        archive_import(&mut sheet);
        assert!(!identity::pending(&sheet));
        let prepared = archive_export(&sheet)?.into_owned();
        assert_eq!(prepared.root.id, "a");
        assert_eq!(prepared.extras[state::CLONE], vendor);
        assert_eq!(prepared.extras[state::IMPORT], import_vendor);
        sheet = prepared;
    }
    Ok(())
}

#[test]
fn metadata_merge_and_xmind_roundtrip_keep_repeated_rich_copies() -> Result<()> {
    let capsule = selected(&fixture())?;
    let first = materialize(capsule.clone())?;
    let second = materialize(capsule)?;
    let mut destination = Sheet::new("Destination", Topic::new("Target"));
    for incoming in [&first, &second] {
        merge(incoming, &mut destination)?;
        destination.root.children.extend(incoming.root.children.clone());
        destination.relationships.extend(incoming.relationships.clone());
        destination.boundaries.extend(incoming.boundaries.clone());
        destination.summaries.extend(incoming.summaries.clone());
    }
    let first_id = first.summaries[0].id.clone();
    let second_id = second.summaries[0].id.clone();
    let mut book = Workbook::single_sheet(destination);
    for _ in 0..2 {
        let bytes = crate::write_xmind_bytes(&book)?;
        book = crate::read_xmind_bytes(&bytes)?;
        let sheet = &book.sheets[0];
        assert_eq!((sheet.relationships.len(), sheet.boundaries.len(), sheet.summaries.len()), (2, 2, 2));
        let origins = origins::effective(sheet, &origins::Selection::of(sheet));
        for id in [&first_id, &second_id] {
            let child = origins.summaries.get(id).expect("retained origin").child.as_ref().expect("rich child");
            assert_eq!(child["vendor"], json!({"id":"a","href":"xmind:#a"}));
            assert_eq!(child["href"], "xap:resources/kept.bin");
        }
    }
    Ok(())
}

#[test]
fn duplicate_uuid_spelling_is_rejected_before_any_copy_is_returned() {
    let mut root = Topic::new("Wrapper");
    let mut first = Topic::new("First");
    first.id = "ABCDEFAB-1234-1234-1234-123456789ABC".into();
    let mut second = Topic::new("Second");
    second.id = first.id.to_lowercase();
    root.children = vec![first, second];
    let source = Sheet::new("Duplicate", root);
    assert!(materialize(source).is_err());
}

#[test]
fn pending_destination_bridge_is_consumed_before_incoming_models_are_added() -> Result<()> {
    for cross_only in [false, true] {
    let capsule = selected(&fixture())?;
    let mut destination = capsule.clone();
    if cross_only {
        let origins = origins::effective(&destination, &origins::Selection::of(&destination));
        let summary = origins.summaries.values().next().expect("source summary");
        let boundary = origins.boundaries.values().next().expect("source boundary");
        destination.extras.remove(state::IMPORT);
        destination.extras.insert("aexus".into(), json!({"crossAnnotationOrigins":{
            "boundaries":{"boundary-ab":boundary.record},
            "summaries":{"summary-ab":summary.record},
            "summaryChildren":{"rich-summary":summary.child}
        }}));
    }
    let copied_root = state::fresh();
    let copied_a = state::fresh();
    let copied_b = state::fresh();
    let copied_relation = state::fresh();
    let copied_boundary = state::fresh();
    let copied_summary = state::fresh();
    let original_root = destination.root.id.clone();
    destination.id = state::fresh();
    destination.root.id = copied_root.clone();
    destination.root.children[0].id = copied_a.clone();
    destination.root.children[1].id = copied_b.clone();
    destination.root.children[0].link = Some("xmind:#a".into()); // A later explicit link back.
    destination.relationships[0].id = copied_relation.clone();
    destination.relationships[0].source = copied_a.clone();
    destination.relationships[0].target = copied_b.clone();
    destination.boundaries[0].id = copied_boundary.clone();
    destination.boundaries[0].topics = vec![copied_a.clone(), copied_b.clone()];
    destination.summaries[0].id = copied_summary.clone();
    destination.summaries[0].topics = vec![copied_a.clone(), copied_b.clone()];
    destination.extras.insert(state::CLONE.into(), json!({
        "version":1,
        "topics":{(original_root):copied_root, "a":copied_a, "b":copied_b},
        "annotations":{
            (copied_relation):state::archive_id("relation-ab"),
            (copied_boundary):state::archive_id("boundary-ab"),
            (copied_summary.clone()):state::archive_id("summary-ab")
        },
        "original":{"vendor":"original"}
    }));
    let incoming = materialize(capsule)?;
    merge(&incoming, &mut destination)?;
    assert!(!identity::pending(&destination));
    assert_eq!(destination.root.children[0].link.as_deref(), Some("xmind:#a"));
    let prepared = origins::effective(&destination, &origins::Selection::of(&destination));
    let child = prepared.summaries.get(&copied_summary).expect("prepared destination origin")
        .child.as_ref().expect("rich child");
    assert_eq!(child["children"]["attached"][0]["href"], format!("xmind:#{copied_a}"));
    destination.root.children.extend(incoming.root.children);
    destination.relationships.extend(incoming.relationships);
    destination.boundaries.extend(incoming.boundaries);
    destination.summaries.extend(incoming.summaries);
    let origins = origins::effective(&destination, &origins::Selection::of(&destination));
    assert_eq!(origins.summaries.len(), 2);
    assert_eq!(archive_export(&destination)?.extras[state::CLONE], json!({"vendor":"original"}));
    }
    Ok(())
}

#[test]
fn fresh_cross_origin_child_uses_its_carrier_key_even_without_an_embedded_id() -> Result<()> {
    let mut sheet = Sheet::new("Cross origin", Topic::with_children("Owner", vec![topic("a"), topic("b")]));
    let mut summary = Summary::new(vec!["a".into(), "b".into()], "Kept");
    summary.id = "cross-summary".into();
    sheet.summaries.push(summary);
    sheet.extras.insert("aexus".into(), json!({"crossAnnotationOrigins":{
        "summaries":{"cross-summary":{"id":"cross-summary","topicId":"cross-child","vendor":true}},
        "summaryChildren":{"cross-child":{"title":"Old","vendor":{"id":"keep"}}}
    }}));
    let capsule = materialize(capture(&sheet, &["a".into(), "b".into()])?)?;
    let origins = origins::effective(&capsule, &origins::Selection::of(&capsule));
    let origin = origins.summaries.values().next().expect("origin");
    let child = origin.child.as_ref().expect("child");
    assert_eq!(origin.record["topicId"], child["id"]);
    assert_ne!(child["id"], "cross-child");
    assert_eq!(child["vendor"], json!({"id":"keep"}));
    let mut opaque = Sheet::new("Opaque app", Topic::new("Root"));
    opaque.extras.insert("aexus".into(), json!(17));
    assert_eq!(archive_export(&opaque)?.extras["aexus"], json!(17));
    assert!(matches!(archive_export(&opaque)?, Cow::Borrowed(_)));
    let mut conflict = fixture();
    conflict.extras.insert("aexus".into(), json!({"crossAnnotationOrigins":17}));
    let before = conflict.clone();
    assert!(archive_export(&conflict).is_err());
    assert_eq!(conflict, before);
    Ok(())
}

#[test]
fn ordinary_media_sheet_is_borrowed_but_floating_import_state_is_isolated() -> Result<()> {
    let mut sheet = Sheet::new("Media", Topic::new("Root"));
    sheet.root.extras.insert("image".into(), json!({"src":"data:image/png;base64,AA=="}));
    let view = archive_export(&sheet)?;
    assert!(matches!(view, Cow::Borrowed(_)));
    assert!(std::ptr::eq(view.as_ref(), &sheet));
    let mut floating = Topic::new("Floating");
    floating.extras.insert(state::IMPORT.into(), json!({"version":1,"scope":"topic","groups":{}}));
    sheet.floating.push(floating);
    let view = archive_export(&sheet)?;
    assert!(matches!(view, Cow::Owned(_)));
    assert!(!view.floating[0].extras.contains_key(state::IMPORT));
    assert!(sheet.floating[0].extras.contains_key(state::IMPORT));
    assert_eq!(view.root.extras["image"], sheet.root.extras["image"]);
    Ok(())
}
