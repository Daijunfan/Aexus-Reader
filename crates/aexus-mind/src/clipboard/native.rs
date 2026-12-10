//! Pure native graph capture and paste metadata preparation.
//! Platform clipboard formats and workbook publication belong to higher layers.
mod archive;
mod identity;
mod origins;
mod state;

use crate::clipboard::ClipboardError;
use crate::model::{Sheet, Topic};
use anyhow::{ensure, Result};
use serde_json::{Map, Value};
use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use state::{Groups, Object, Slot};

pub(super) fn prepare(sheet: &mut Sheet) -> Result<()> {
    identity::prepare(sheet)?;
    // A restored same-name vendor field must never become a second live bridge.
    if sheet.extras.contains_key(state::CLONE) {
        let previous = state::take(&mut sheet.extras, "sheet");
        let vendor = sheet.extras.remove(state::CLONE);
        let (groups, origins) = previous.map_or_else(
            || (Groups::new(), None), |state| (state.groups, state.origins));
        state::install(&mut sheet.extras, groups, origins, vendor);
    }
    Ok(())
}

fn model_aliases(sheet: &Sheet) -> Result<HashMap<String, String>> {
    let mut aliases = HashMap::new();
    let mut current = HashSet::new();
    for topic in origins::topics(sheet) {
        let id = state::canonical(&topic.id);
        ensure!(current.insert(id.clone()), ClipboardError::DuplicateIdentity { kind: "topic", id: topic.id.clone() });
        aliases.insert(id, state::archive_id(&topic.id));
    }
    for topic in origins::topics(sheet) {
        if let Some(foreign) = topic.foreign_id.as_deref().filter(|id| !id.is_empty()) {
            let key = state::canonical(foreign);
            if current.contains(&key) { continue; }
            let id = state::archive_id(&topic.id);
            if let Some(previous) = aliases.insert(key, id.clone()) {
                ensure!(previous == id, ClipboardError::AmbiguousIdentity { kind: "topic foreign alias", id: foreign.into() });
            }
        }
    }
    Ok(aliases)
}
pub(super) fn capture(source: &Sheet, root_ids: &[String]) -> Result<Sheet> {
    // Ordinary selections do not deep-copy unselected source branches.
    let source = if identity::pending(source) {
        let mut copy = source.clone();
        prepare(&mut copy)?;
        Cow::Owned(copy)
    } else { Cow::Borrowed(source) };
    let aliases = model_aliases(&source)?;
    let selected: HashSet<_> = root_ids.iter().map(|id| state::canonical(id)).collect();
    let mut pending: Vec<_> = source.floating.iter().rev().collect();
    pending.push(&source.root);
    let mut forest = Vec::new();
    while let Some(topic) = pending.pop() {
        if selected.contains(&state::canonical(&topic.id)) { forest.push(topic.clone()); }
        else { pending.extend(topic.children.iter().rev()); }
    }
    ensure!(!forest.is_empty(), ClipboardError::EmptySelection);
    let mut included = HashSet::new();
    let mut pending: Vec<_> = forest.iter().collect();
    while let Some(topic) = pending.pop() {
        included.insert(state::archive_id(&topic.id));
        pending.extend(&topic.children);
    }
    let includes = |id: &str| aliases.get(&state::canonical(id)).is_some_and(|id| included.contains(id));
    let mut capsule = Sheet::new("Clipboard", Topic::with_children("Selection", forest));
    capsule.relationships = source.relationships.iter().filter(|r| includes(&r.source) && includes(&r.target)).cloned().collect();
    capsule.boundaries = source.boundaries.iter().filter(|b| !b.topics.is_empty() && b.topics.iter().all(|id| includes(id))).cloned().collect();
    capsule.summaries = source.summaries.iter().filter(|s| !s.topics.is_empty() && s.topics.iter().all(|id| includes(id))).cloned().collect();
    let mut origins = origins::effective(&source, &origins::Selection::of(&capsule));
    origins.discard_retained();
    let records = relationship_records(&source);
    let mut selected_records = Vec::new();
    let mut slots = Vec::new();
    for relation in &capsule.relationships {
        let id = state::archive_id(&relation.id);
        if let Some(record) = records.get(&id) {
            slots.push(Slot { slot: selected_records.len(), id, child_slot: None });
            selected_records.push(Value::Object(record.clone()));
        }
    }
    if !selected_records.is_empty() {
        capsule.extras.insert("relationships".into(), Value::Array(selected_records));
    }
    if !slots.is_empty() || !origins.is_empty() {
        let mut groups = Groups::new();
        groups.insert("relationships".into(), slots);
        let origins = (!origins.is_empty()).then(|| origins.value());
        state::install(&mut capsule.extras, groups, origins, None);
    }
    Ok(capsule)
}
pub(super) fn materialize(mut capsule: Sheet) -> Result<Sheet> {
    prepare(&mut capsule)?;
    identity::materialize(&mut capsule)?;
    Ok(capsule)
}
fn relationship_records(sheet: &Sheet) -> HashMap<String, Object> {
    let values = sheet.extras.get("relationships").and_then(Value::as_array).map_or(&[][..], Vec::as_slice);
    let selected: HashSet<_> = sheet.relationships.iter().map(|r| state::archive_id(&r.id)).collect();
    let mut records = HashMap::new();
    for value in values {
        if let Some(record) = value.as_object() {
            if let Some(id) = record.get("id").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                let id = state::archive_id(id);
                if selected.contains(&id) { records.entry(id).or_insert_with(|| record.clone()); }
            }
        }
    }
    let mut indexed = HashSet::new();
    if let Some(groups) = state::groups(&sheet.extras, "sheet") {
        for slot in groups.get("relationships").into_iter().flatten() {
            if selected.contains(&slot.id) && indexed.insert(slot.id.clone()) {
                if let Some(record) = values.get(slot.slot).and_then(Value::as_object) {
                    records.insert(slot.id.clone(), record.clone());
                }
            }
        }
    }
    records
}
pub(super) fn merge(capsule: &Sheet, destination: &mut Sheet) -> Result<()> {
    prepare(destination)?;
    let incoming_origins = origins::effective(capsule, &origins::Selection::of(capsule));
    let incoming_records = relationship_records(capsule);
    if incoming_origins.is_empty() && incoming_records.is_empty() { return Ok(()); }
    let mut merged = origins::effective(destination, &origins::Selection::of(destination));
    merged.merge(incoming_origins);
    let previous = state::take(&mut destination.extras, "sheet");
    let mut groups = previous.map_or_else(Groups::new, |state| state.groups);
    let original = destination.extras.get("relationships");
    let mut records = original.and_then(Value::as_array).cloned().unwrap_or_default();
    let mut slots = groups.remove("relationships").unwrap_or_else(|| {
        if records.is_empty() {
            return Vec::new();
        }
        let existing_ids: HashSet<_> = destination
            .relationships
            .iter()
            .map(|relation| state::archive_id(&relation.id))
            .collect();
        state::compatible_slots(original, |id| existing_ids.contains(id))
    });
    let previous_count = records.len();
    for relationship in &capsule.relationships {
        let id = state::archive_id(&relationship.id);
        if let Some(record) = incoming_records.get(&id) {
            slots.push(Slot { slot: records.len(), id, child_slot: None });
            records.push(Value::Object(record.clone()));
        }
    }
    if records.len() != previous_count {
        destination.extras.insert("relationships".into(), Value::Array(records));
    }
    groups.insert("relationships".into(), slots);
    let vendor = destination.extras.remove(state::CLONE);
    state::install(&mut destination.extras, groups, (!merged.is_empty()).then(|| merged.value()), vendor);
    Ok(())
}

/// Only external XMind decoding may establish this import boundary.
pub(crate) fn archive_import(sheet: &mut Sheet) { archive::import(sheet); }
/// Borrow ordinary sheets; isolate native state before emitting content.json.
pub(crate) fn archive_export(sheet: &Sheet) -> Result<Cow<'_, Sheet>> { archive::export(sheet) }

pub(super) fn visit_origin_children(sheet: &Sheet, visit: impl FnMut(&Map<String, Value>)) {
    origins::visit_children(sheet, visit);
}
pub(super) fn rewrite_origin_children(sheet: &mut Sheet, rewrite: impl FnMut(&mut Map<String, Value>)) {
    origins::rewrite_children(sheet, rewrite);
}

#[cfg(test)]
#[path = "native/tests.rs"]
mod tests;
