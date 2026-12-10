//! XMind alone owns import quarantine and the inverse save-time restoration.
use super::{origins, prepare, state};
use super::state::{Fields, Groups, Object};
use crate::model::Sheet;
use anyhow::{ensure, Result};
use serde_json::Value;
use std::borrow::Cow;
use std::collections::{HashMap, HashSet};

fn topic_groups(fields: &Fields, selected: &origins::Selection) -> Groups {
    let mut groups = Groups::new();
    for (kind, ids) in [("boundaries", &selected.boundaries), ("summaries", &selected.summaries)] {
        let mut slots = state::compatible_slots(fields.get(kind), |id| ids.contains(id));
        if kind == "summaries" {
            let records = fields.get(kind).and_then(Value::as_array).map_or(&[][..], Vec::as_slice);
            let children = fields.get("children").and_then(|v| v.get("summary"))
                .and_then(Value::as_array).map_or(&[][..], Vec::as_slice);
            for slot in &mut slots {
                if let Some(target) = records.get(slot.slot).and_then(|v| v.get("topicId")).and_then(Value::as_str) {
                    slot.child_slot = children.iter().position(|child| child.get("id").and_then(Value::as_str) == Some(target));
                }
            }
        }
        if fields.contains_key(kind) || !slots.is_empty() { groups.insert(kind.into(), slots); }
    }
    groups
}
pub(super) fn import(sheet: &mut Sheet) {
    let selected = origins::Selection::of(sheet);
    let mut pending: Vec<_> = sheet.floating.iter_mut().collect();
    pending.push(&mut sheet.root);
    while let Some(topic) = pending.pop() {
        let groups = topic_groups(&topic.extras, &selected);
        if !groups.is_empty() || topic.extras.contains_key(state::IMPORT) {
            // Never take a state from external content.json. It is the original
            // vendor value even when its contents happen to match our schema.
            state::install_topic(&mut topic.extras, groups);
        }
        pending.extend(topic.children.iter_mut());
    }
    let mut groups = Groups::new();
    if let Some(raw) = sheet.extras.get("relationships") {
        let relation_ids: HashSet<_> = sheet
            .relationships
            .iter()
            .map(|relation| state::archive_id(&relation.id))
            .collect();
        let slots = state::compatible_slots(Some(raw), |id| relation_ids.contains(id));
        groups.insert("relationships".into(), slots);
    }
    let vendor = sheet.extras.remove(state::CLONE);
    let needs_state = !groups.is_empty() || vendor.is_some() || sheet.extras.contains_key(state::IMPORT);
    if needs_state { state::install(&mut sheet.extras, groups, None, vendor); }
    let origins = origins::effective(sheet, &selected);
    if !origins.is_empty() {
        let previous = state::take(&mut sheet.extras, "sheet");
        let vendor = sheet.extras.remove(state::CLONE);
        state::install(&mut sheet.extras, previous.map_or_else(Groups::new, |state| state.groups), Some(origins.value()), vendor);
    }
}
fn strip(fields: &mut Fields, scope: &str, ids: &HashMap<&str, HashSet<String>>) {
    let Some(imported) = state::take(fields, scope) else { return };
    let mut removed_children = HashSet::new();
    for (kind, slots) in imported.groups {
        let Some(live) = ids.get(kind.as_str()) else { continue };
        let indexed: HashMap<_, _> = slots.iter().map(|slot| (slot.slot, slot.id.as_str())).collect();
        for slot in &slots {
            if kind == "summaries" && !live.contains(&slot.id) {
                if let Some(child) = slot.child_slot { removed_children.insert(child); }
            }
        }
        if let Some(records) = fields.get_mut(&kind).and_then(Value::as_array_mut) {
            let mut index = 0;
            records.retain(|_| {
                let keep = indexed.get(&index).is_none_or(|id| live.contains(*id));
                index += 1;
                keep
            });
        }
    }
    if !removed_children.is_empty() {
        let references: HashSet<String> = fields.get("summaries").and_then(Value::as_array)
            .into_iter().flatten().filter_map(|record| record.get("topicId")?.as_str().map(str::to_owned)).collect();
        if let Some(children) = fields.get_mut("children").and_then(|v| v.get_mut("summary")).and_then(Value::as_array_mut) {
            let mut index = 0;
            children.retain(|child| {
                let keep = !removed_children.contains(&index)
                    || child.get("id").and_then(Value::as_str).is_some_and(|id| references.contains(id));
                index += 1;
                keep
            });
        }
    }
}
fn publish_origins(sheet: &mut Sheet, origins: &origins::Origins) {
    let has_persisted = state::persisted_object(&sheet.extras).is_some();
    if !origins.is_empty() || has_persisted { state::write_persisted(&mut sheet.extras, origins.value()); }
    let mut app = sheet.extras.get("aexus").and_then(Value::as_object).cloned().unwrap_or_default();
    let previous = app.get("crossAnnotationOrigins").and_then(Value::as_object);
    if origins.is_empty() && previous.is_none() { return; }
    let mut cross = previous.cloned().unwrap_or_default();
    let mut children = Object::new();
    for (kind, ids) in [
        ("boundaries", sheet.boundaries.iter().map(|item| item.id.as_str()).collect::<Vec<_>>()),
        ("summaries", sheet.summaries.iter().map(|item| item.id.as_str()).collect()),
    ] {
        let mut records = Object::new();
        for id in ids {
            if let Some(origin) = origins.records(kind).get(&state::archive_id(id)) {
                records.insert(id.into(), Value::Object(origin.record.clone()));
                if let Some(child) = &origin.child {
                    if let Some(id) = origin.record.get("topicId").or_else(|| child.get("id")).and_then(Value::as_str) {
                        children.insert(id.into(), Value::Object(child.clone()));
                    }
                }
            }
        }
        if records.is_empty() { cross.remove(kind); } else { cross.insert(kind.into(), Value::Object(records)); }
    }
    if children.is_empty() { cross.remove("summaryChildren"); }
    else { cross.insert("summaryChildren".into(), Value::Object(children)); }
    if cross.is_empty() { app.remove("crossAnnotationOrigins"); }
    else { app.insert("crossAnnotationOrigins".into(), Value::Object(cross)); }
    sheet.extras.insert("aexus".into(), Value::Object(app));
}
fn needs_export_view(sheet: &Sheet) -> bool {
    if !sheet.relationships.is_empty() || !sheet.boundaries.is_empty() || !sheet.summaries.is_empty()
        || sheet.extras.contains_key(state::CLONE) || sheet.extras.contains_key(state::IMPORT)
        || sheet.extras.get("aexus").and_then(Value::as_object).is_some_and(|app| {
            app.contains_key(state::PERSISTED) || app.contains_key("crossAnnotationOrigins")
        })
    {
        return true;
    }
    let mut pending: Vec<_> = sheet.floating.iter().collect();
    pending.push(&sheet.root);
    while let Some(topic) = pending.pop() {
        if topic.extras.contains_key(state::IMPORT) { return true; }
        pending.extend(&topic.children);
    }
    false
}
pub(super) fn export(source: &Sheet) -> Result<Cow<'_, Sheet>> {
    // The common path borrows even inline media; only native state publication
    // and restoration need an isolated, mutable representation of the sheet.
    if !needs_export_view(source) { return Ok(Cow::Borrowed(source)); }
    let mut sheet = source.clone();
    prepare(&mut sheet)?;
    let selected = origins::Selection::of(&sheet);
    let origins = origins::effective(&sheet, &selected);
    ensure!(origins.is_empty() || sheet.extras.get("aexus").is_none_or(Value::is_object),
        "cannot preserve native annotation origins inside a non-object aexus payload");
    ensure!(origins.is_empty() || sheet.extras.get("aexus").and_then(|app| app.get("crossAnnotationOrigins")).is_none_or(Value::is_object),
        "cannot preserve native annotation origins over a non-object crossAnnotationOrigins payload");
    publish_origins(&mut sheet, &origins);
    let ids = HashMap::from([
        ("boundaries", selected.boundaries),
        ("summaries", selected.summaries),
        ("relationships", sheet.relationships.iter().map(|r| state::archive_id(&r.id)).collect()),
    ]);
    let mut pending: Vec<_> = sheet.floating.iter_mut().collect();
    pending.push(&mut sheet.root);
    while let Some(topic) = pending.pop() {
        strip(&mut topic.extras, "topic", &ids);
        pending.extend(topic.children.iter_mut());
    }
    strip(&mut sheet.extras, "sheet", &ids);
    // The restored original clone field is now ordinary outgoing native data.
    Ok(Cow::Owned(sheet))
}
