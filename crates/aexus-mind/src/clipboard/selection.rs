use super::forest::{clear_positions, normalized_roots, outline_text};
use super::graph::{find_sheet, validate_capsule, validate_result, GraphIndex};
use super::{
    native, resources, ClipboardCapture, ClipboardIntent, ClipboardPastePlan, ClipboardSelection,
};
use crate::model::{Sheet, Topic, Workbook};
use anyhow::Result;
use std::collections::HashMap;

/// Capture a closed, isolated forest without changing the source or touching a pasteboard.
/// Cut callers remove `source_root_ids` only after the operating-system write and revision checks.
pub fn capture_clipboard_selection(
    source: &Workbook,
    sheet_id: &str,
    selected_ids: &[String],
    intent: ClipboardIntent,
) -> Result<Option<ClipboardCapture>> {
    let sheet = find_sheet(source, sheet_id)?;
    let source_root_ids = GraphIndex::new(sheet)?.selected_roots(selected_ids, intent)?;
    if source_root_ids.is_empty() {
        return Ok(None);
    }

    let captured = native::capture(sheet, &source_root_ids)?;
    validate_capsule(&captured)?;
    // Imported XMind IDs may be arbitrary strings. The isolated wire graph uses UUIDs,
    // while source_root_ids continue to identify the original Cut ownership.
    let capsule = native::materialize(captured)?;
    validate_capsule(&capsule)?;
    let referenced = resources::capture(&capsule, source)?;
    let plain_text = outline_text(&capsule.root.children);
    let selection = ClipboardSelection {
        topics: capsule.root.children,
        relationships: capsule.relationships,
        boundaries: capsule.boundaries,
        summaries: capsule.summaries,
        resources: referenced.resources,
        native_extras: capsule.extras,
        resource_manifest: referenced.manifest,
        native_fields: HashMap::new(),
    };
    Ok(Some(ClipboardCapture {
        selection,
        plain_text,
        source_sheet_id: sheet.id.clone(),
        source_root_ids,
    }))
}

/// Prepare one complete destination-sheet replacement and its resource delta.
/// All work happens on isolated values; an error leaves both borrowed inputs untouched.
pub fn plan_clipboard_paste(
    destination: &Workbook,
    sheet_id: &str,
    parent_id: Option<&str>,
    selection: &ClipboardSelection,
) -> Result<ClipboardPastePlan> {
    let target = find_sheet(destination, sheet_id)?;
    let roots = normalized_roots(&selection.topics)?;
    let root_ids: Vec<_> = roots.iter().map(|topic| topic.id.clone()).collect();
    let mut source = Sheet::new("Clipboard", Topic::with_children("Selection", roots));
    source.relationships = selection.relationships.clone();
    source.boundaries = selection.boundaries.clone();
    source.summaries = selection.summaries.clone();
    source.extras = selection.native_extras.clone();
    // Unknown envelope fields belong to the wire envelope, not to sheet import state.
    validate_capsule(&source)?;

    let captured = native::capture(&source, &root_ids)?;
    let mut capsule = native::materialize(captured)?;
    validate_capsule(&capsule)?;
    clear_positions(&mut capsule.root.children);
    for relation in &mut capsule.relationships {
        relation.control1 = None;
        relation.control2 = None;
        relation.control_space = None;
    }

    let transfer = resources::prepare(
        capsule,
        &selection.resources,
        &selection.resource_manifest,
        destination,
    )?;
    let mut sheet = target.clone();
    // Consume destination provenance before any incoming IDs enter its graph.
    native::merge(&transfer.capsule, &mut sheet)?;
    let path = GraphIndex::new(&sheet)?.insertion_path(parent_id)?;
    let capsule = transfer.capsule;
    let inserted_root_ids = capsule.root.children.iter().map(|topic| topic.id.clone()).collect();
    path.append(&mut sheet, capsule.root.children)?;
    sheet.relationships.extend(capsule.relationships);
    sheet.boundaries.extend(capsule.boundaries);
    sheet.summaries.extend(capsule.summaries);
    validate_result(&sheet)?;

    Ok(ClipboardPastePlan {
        sheet,
        resources: transfer.resources,
        manifest: transfer.manifest,
        inserted_root_ids,
    })
}
