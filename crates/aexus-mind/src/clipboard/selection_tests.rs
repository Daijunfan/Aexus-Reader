use super::{
    capture_clipboard_selection, plan_clipboard_paste, ClipboardError, ClipboardIntent,
    ClipboardSelection,
};
use crate::model::{Boundary, Point2D, Relationship, Sheet, Summary, Topic, Workbook};
use anyhow::{Context, Result};
use serde_json::json;
use std::collections::HashSet;
use uuid::Uuid;

#[test]
fn capture_keeps_source_order_closed_annotations_and_collapsed_descendants() -> Result<()> {
    let hidden = Topic::new("Hidden child");
    let mut branch = Topic::with_children("First\nline\t", vec![hidden.clone()]);
    branch.collapsed = true;
    let outside = Topic::new("Outside");
    let floating = Topic::new("Floating");
    branch.link = Some(format!("xmind:#{}", floating.id));
    let mut sheet = Sheet::new("Source", Topic::with_children("Central", vec![
        branch.clone(), outside.clone(),
    ]));
    sheet.floating.push(floating.clone());
    sheet.relationships.push(Relationship::new(&hidden.id, &floating.id, "inside"));
    sheet.relationships.push(Relationship::new(&branch.id, &outside.id, "outside"));
    sheet.boundaries.push(Boundary::new(vec![hidden.id.clone(), floating.id.clone()], "closed"));
    sheet.boundaries.push(Boundary::new(vec![branch.id.clone(), outside.id.clone()], "partial"));
    sheet.summaries.push(Summary::new(vec![hidden.id.clone()], "summary"));
    let book = Workbook::single_sheet(sheet);
    let before = book.clone();
    let capture = capture_clipboard_selection(
        &book, &book.sheets[0].id,
        &[floating.id.clone(), hidden.id.clone(), branch.id.clone()],
        ClipboardIntent::Copy,
    )?.context("expected captured forest")?;
    assert_eq!(book, before);
    assert_eq!(capture.source_root_ids, [branch.id.clone(), floating.id.clone()]);
    assert_eq!(capture.plain_text, "First line \n\tHidden child\nFloating");
    let topics = &capture.selection.topics;
    assert_eq!(topics.len(), 2);
    assert!(topics[0].collapsed);
    assert_eq!(topics[0].children[0].title, "Hidden child");
    assert_ne!(topics[0].id, branch.id);
    assert!(Uuid::parse_str(&topics[0].id).is_ok());
    assert_eq!(topics[0].link, Some(format!("xmind:#{}", topics[1].id)));
    assert_eq!(capture.selection.relationships.len(), 1);
    assert_eq!(capture.selection.relationships[0].source, topics[0].children[0].id);
    assert_eq!(capture.selection.relationships[0].target, topics[1].id);
    assert_eq!(capture.selection.boundaries.len(), 1);
    assert_eq!(capture.selection.summaries.len(), 1);
    Ok(())
}

#[test]
fn pasted_reader_cards_keep_content_without_claiming_native_rows() -> Result<()> {
    let mut child = Topic::new("Rich card");
    let detail = "aexus.margin.nodeDetails";
    child.extras.insert("aexus.margin.legacyNodeID".into(), json!("old-card"));
    child.extras.insert("aexus.margin.richCardReadBase".into(), json!({"title":"old"}));
    child.extras.insert(detail.into(), json!({
        "id":"old-card", "studySetID":"old-study", "linkedNodeIDs":["outside"],
        "bodyText":"notes", "excerptID":"source", "comments":[{"content":"kept"}],
    }));
    let branch = Topic::with_children("Parent", vec![child.clone()]);
    let mut sheet = Sheet::new("Study", Topic::with_children("Root", vec![branch.clone()]));
    let mut link = Relationship::new(&branch.id, &child.id, "inside");
    link.native_fields.insert("aexus.margin.legacyLinkID".into(), json!("old-link"));
    link.native_fields.insert("aexus.margin.linkRecord".into(), json!({"id":"old-link"}));
    sheet.relationships.push(link);
    let mut frame = Boundary::new(vec![branch.id.clone(), child.id.clone()], "inside");
    frame.native_fields.insert("aexus.margin.legacyFrameID".into(), json!("old-frame"));
    sheet.boundaries.push(frame);
    let book = Workbook::single_sheet(sheet);
    let sheet = &book.sheets[0];
    let captured = capture_clipboard_selection(&book, &sheet.id, &[branch.id], ClipboardIntent::Copy)?
        .context("expected branch")?;
    let result = plan_clipboard_paste(&book, &sheet.id, None, &captured.selection)?.sheet;
    let copy = &result.root.children[1].children[0];
    assert_eq!(result.root.children[0].children[0], child);
    assert_ne!(copy.id, child.id);
    assert!(!copy.extras.contains_key("aexus.margin.legacyNodeID"));
    assert!(!copy.extras.contains_key("aexus.margin.richCardReadBase"));
    assert_eq!(copy.extras[detail], json!({"id":copy.id, "bodyText":"notes",
        "excerptID":"source", "comments":[{"content":"kept"}]}));
    let link = &result.relationships[1];
    assert_eq!(link.native_fields["aexus.margin.legacyLinkID"], link.id);
    assert!(!link.native_fields.contains_key("aexus.margin.linkRecord"));
    let frame = &result.boundaries[1];
    assert_eq!(frame.native_fields["aexus.margin.legacyFrameID"], frame.id);
    Ok(())
}

#[test]
fn cut_excludes_central_before_pruning_and_preserves_original_ownership() -> Result<()> {
    let child = Topic::new("Child");
    let mut central = Topic::with_children("Central", vec![child.clone()]);
    central.foreign_id = Some("central-import-alias".into());
    let book = Workbook::single_sheet(Sheet::new("Source", central));
    assert!(capture_clipboard_selection(
        &book, &book.sheets[0].id, &[book.sheets[0].root.id.clone()], ClipboardIntent::Cut,
    )?.is_none());
    let captured = capture_clipboard_selection(
        &book, &book.sheets[0].id,
        &["central-import-alias".into(), child.id.clone()],
        ClipboardIntent::Cut,
    )?.context("child remains selected after excluding central")?;
    assert_eq!(captured.source_root_ids.as_slice(), std::slice::from_ref(&child.id));
    assert_ne!(captured.selection.topics[0].id, child.id);
    assert_eq!(book.sheets[0].root.children[0], child);
    Ok(())
}

#[test]
fn legacy_nested_roots_paste_once_and_repeat_pastes_get_fresh_ids() -> Result<()> {
    let mut child = Topic::new("Child");
    child.position = Some(Point2D::new(80.0, 120.0));
    let mut incoming = Topic::with_children("Branch", vec![child.clone()]);
    incoming.position = Some(Point2D::new(-40.0, 22.0));
    incoming.callout_offset = Some(Point2D::new(31.0, 17.0));
    incoming.link = Some(format!("xmind:#{}", child.id));
    let mut relation = Relationship::new(&incoming.id, &child.id, "internal");
    relation.control1 = Some(Point2D::new(1.0, 2.0));
    relation.control2 = Some(Point2D::new(3.0, 4.0));
    let selection = ClipboardSelection {
        topics: vec![child.clone(), incoming.clone(), incoming.clone()],
        relationships: vec![relation],
        ..ClipboardSelection::default()
    };
    let original_selection = selection.clone();
    let mut parent = Topic::new("Parent");
    parent.collapsed = true;
    let parent_id = parent.id.clone();
    let mut central = Topic::with_children("Central", vec![parent]);
    central.collapsed = true;
    let book = Workbook::single_sheet(Sheet::new("Destination", central));
    let before = book.clone();
    let first = plan_clipboard_paste(&book, &book.sheets[0].id, Some(&parent_id), &selection)?;
    assert_eq!(book, before);
    assert_eq!(selection, original_selection);
    assert!(!first.sheet.root.collapsed);
    assert!(!first.sheet.root.children[0].collapsed);
    let pasted = &first.sheet.root.children[0].children[0];
    assert_eq!(first.inserted_root_ids.as_slice(), std::slice::from_ref(&pasted.id));
    assert_eq!(first.sheet.root.children[0].children.len(), 1);
    assert!(pasted.position.is_none());
    assert!(pasted.children[0].position.is_none());
    assert_eq!(pasted.callout_offset, incoming.callout_offset);
    assert_eq!(pasted.link, Some(format!("xmind:#{}", pasted.children[0].id)));
    assert!(first.sheet.relationships[0].control1.is_none());
    assert!(first.sheet.relationships[0].control2.is_none());

    let mut after_first = book.clone();
    after_first.sheets[0] = first.sheet;
    after_first.resources.extend(first.resources);
    after_first.manifest = first.manifest;
    let second = plan_clipboard_paste(
        &after_first, &after_first.sheets[0].id, Some(&parent_id), &selection,
    )?;
    let children = &second.sheet.root.children[0].children;
    assert_eq!(children.len(), 2);
    let ids: HashSet<_> = children.iter()
        .flat_map(|root| [&root.id, &root.children[0].id]).collect();
    assert_eq!(ids.len(), 4);
    assert_ne!(second.inserted_root_ids[0], first.inserted_root_ids[0]);
    Ok(())
}

#[test]
fn foreign_identifiers_are_case_sensitive_and_ambiguous_aliases_fail() -> Result<()> {
    let mut upper = Topic::new("Upper");
    upper.foreign_id = Some("Imported-A".into());
    let mut lower = Topic::new("Lower");
    lower.foreign_id = Some("imported-a".into());
    let mut book = Workbook::single_sheet(Sheet::new(
        "Source", Topic::with_children("Central", vec![upper.clone(), lower]),
    ));
    let captured = capture_clipboard_selection(
        &book, &book.sheets[0].id, &["Imported-A".into()], ClipboardIntent::Copy,
    )?.context("exact foreign alias should resolve")?;
    assert_eq!(captured.source_root_ids, [upper.id]);
    book.sheets[0].root.children[1].foreign_id = Some("Imported-A".into());
    let before = book.clone();
    let error = capture_clipboard_selection(
        &book, &book.sheets[0].id, &["Imported-A".into()], ClipboardIntent::Copy,
    ).expect_err("ambiguous aliases must not pick a branch");
    assert!(matches!(error.downcast_ref::<ClipboardError>(),
        Some(ClipboardError::AmbiguousIdentity { kind: "topic", .. })));
    assert_eq!(book, before);
    Ok(())
}

#[test]
fn missing_parent_falls_back_to_central_and_invalid_graph_is_atomic() -> Result<()> {
    let topic = Topic::new("Incoming");
    let book = Workbook::single_sheet(Sheet::new("Destination", Topic::new("Central")));
    let mut selection = ClipboardSelection {
        topics: vec![topic.clone()], ..ClipboardSelection::default()
    };
    let plan = plan_clipboard_paste(&book, &book.sheets[0].id, Some("removed-parent"), &selection)?;
    assert_eq!(plan.sheet.root.children[0].title, "Incoming");
    selection.relationships.push(Relationship::new(&topic.id, "missing", "invalid"));
    let original = selection.clone();
    let error = plan_clipboard_paste(&book, &book.sheets[0].id, None, &selection)
        .expect_err("dangling relationship must fail");
    assert!(matches!(error.downcast_ref::<ClipboardError>(),
        Some(ClipboardError::UnresolvedReference { .. })));
    assert!(book.sheets[0].root.children.is_empty());
    assert_eq!(selection, original);
    Ok(())
}

#[test]
fn selection_wire_requires_topics_and_preserves_unknown_envelope_values() -> Result<()> {
    assert!(serde_json::from_value::<ClipboardSelection>(json!({})).is_err());
    let value = json!({"topics": [], "vendor": {"opaque": null}});
    let selection: ClipboardSelection = serde_json::from_value(value)?;
    assert!(selection.resources.is_empty());
    assert!(selection.native_extras.is_empty());
    let encoded = serde_json::to_value(&selection)?;
    assert_eq!(encoded["vendor"], json!({"opaque": null}));
    assert_eq!(encoded["nativeExtras"], json!({}));
    assert_eq!(encoded["resourceManifest"], json!({}));
    assert!(encoded.get("version").is_none());
    let book = Workbook::single_sheet(Sheet::new("Destination", Topic::new("Central")));
    let error = plan_clipboard_paste(&book, &book.sheets[0].id, None, &selection)
        .expect_err("an empty decoded envelope is not a paste");
    assert_eq!(error.downcast_ref::<ClipboardError>(), Some(&ClipboardError::EmptySelection));
    Ok(())
}

#[test]
fn native_task_progress_keeps_the_full_signed_integer_domain() -> Result<()> {
    for progress in [i64::MIN, i64::from(i32::MAX) + 1, i64::MAX] {
        let task = crate::model::TaskInfo { progress, ..crate::model::TaskInfo::default() };
        let encoded = serde_json::to_string(&task)?;
        let decoded: crate::model::TaskInfo = serde_json::from_str(&encoded)?;
        assert_eq!(decoded.progress, progress);
    }
    Ok(())
}

#[test]
fn current_sheet_and_topic_ids_outrank_foreign_aliases() -> Result<()> {
    let actual = Topic::new("Actual");
    let mut alias = Topic::new("Alias");
    alias.foreign_id = Some(actual.id.clone());
    let sheet = Sheet::new("Actual sheet", Topic::with_children(
        "Central", vec![alias, actual.clone()],
    ));
    let sheet_id = sheet.id.clone();
    let mut other = Sheet::new("Other sheet", Topic::new("Other"));
    other.foreign_id = Some(sheet_id.clone());
    let book = Workbook::new(vec![other, sheet]);
    let capture = capture_clipboard_selection(
        &book, &sheet_id, std::slice::from_ref(&actual.id), ClipboardIntent::Copy,
    )?.context("actual identities take precedence over foreign aliases")?;
    assert_eq!(capture.source_sheet_id, sheet_id);
    assert_eq!(capture.source_root_ids, [actual.id]);
    assert_eq!(capture.selection.topics[0].title, "Actual");
    Ok(())
}
