//! Proven annotation payloads remain independent of the parent omitted by a copy.
use super::state::{self, Object};
use crate::model::{Sheet, Topic};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

#[derive(Clone, Default)]
pub(super) struct Origin {
    pub owner: String,
    pub record: Object,
    pub child: Option<Object>,
    retained: Object,
}
impl Origin {
    fn read(value: &Value) -> Option<Self> {
        let mut raw = value.as_object()?.clone();
        let owner = state::canonical(raw.remove("owner")?.as_str()?);
        let Value::Object(record) = raw.remove("record")? else { return None };
        let child = match raw.remove("child") {
            Some(Value::Object(child)) => Some(child),
            Some(_) => return None,
            None => None,
        };
        Some(Self { owner, record, child, retained: raw })
    }
    fn value(&self) -> Value {
        let mut raw = self.retained.clone();
        raw.insert("owner".into(), json!(self.owner));
        raw.insert("record".into(), Value::Object(self.record.clone()));
        if let Some(child) = &self.child { raw.insert("child".into(), Value::Object(child.clone())); }
        Value::Object(raw)
    }
}
#[derive(Default)]
pub(super) struct Selection {
    pub boundaries: HashSet<String>,
    pub summaries: HashSet<String>,
}
impl Selection {
    pub fn of(sheet: &Sheet) -> Self {
        Self {
            boundaries: sheet.boundaries.iter().map(|item| state::archive_id(&item.id)).collect(),
            summaries: sheet.summaries.iter().map(|item| state::archive_id(&item.id)).collect(),
        }
    }
    fn ids(&self, kind: &str) -> &HashSet<String> {
        if kind == "boundaries" { &self.boundaries } else { &self.summaries }
    }
}
#[derive(Clone, Default)]
pub(super) struct Origins {
    pub boundaries: BTreeMap<String, Origin>,
    pub summaries: BTreeMap<String, Origin>,
    retained: Object,
}
impl Origins {
    pub fn is_empty(&self) -> bool { self.boundaries.is_empty() && self.summaries.is_empty() && self.retained.is_empty() }
    pub fn discard_retained(&mut self) { self.retained.clear(); }
    pub fn value(&self) -> Value {
        let convert = |records: &BTreeMap<String, Origin>| -> Object {
            records.iter().map(|(id, origin)| (id.clone(), origin.value())).collect()
        };
        let mut raw = self.retained.clone();
        raw.insert("boundaries".into(), Value::Object(convert(&self.boundaries)));
        raw.insert("summaries".into(), Value::Object(convert(&self.summaries)));
        Value::Object(raw)
    }
    pub fn records(&self, kind: &str) -> &BTreeMap<String, Origin> {
        if kind == "boundaries" { &self.boundaries } else { &self.summaries }
    }
    fn records_mut(&mut self, kind: &str) -> &mut BTreeMap<String, Origin> {
        if kind == "boundaries" { &mut self.boundaries } else { &mut self.summaries }
    }
    pub fn merge(&mut self, newer: Self) {
        self.boundaries.extend(newer.boundaries);
        self.summaries.extend(newer.summaries);
        self.retained.extend(newer.retained);
    }
    fn merge_value(&mut self, value: Option<&Value>, selected: &Selection) {
        let Some(value) = value.filter(|value| state::valid_origins(value)) else { return };
        if let Some(raw) = value.as_object() {
            self.retained.extend(raw.iter().filter(|(key, _)| !matches!(key.as_str(), "boundaries" | "summaries"))
                .map(|(key, value)| (key.clone(), value.clone())));
        }
        for kind in ["boundaries", "summaries"] {
            if let Some(records) = value.get(kind).and_then(Value::as_object) {
                for (id, raw) in records {
                    let id = state::canonical(id);
                    if selected.ids(kind).contains(&id) {
                        if let Some(origin) = Origin::read(raw) { self.records_mut(kind).insert(id, origin); }
                    }
                }
            }
        }
    }
}
pub(super) fn topics(sheet: &Sheet) -> impl Iterator<Item = &Topic> {
    let mut pending: Vec<_> = sheet.floating.iter().rev().collect();
    pending.push(&sheet.root);
    std::iter::from_fn(move || {
        let topic = pending.pop()?;
        pending.extend(topic.children.iter().rev());
        Some(topic)
    })
}
fn object_children(topic: &Topic) -> &[Value] {
    topic.extras.get("children").and_then(|v| v.get("summary"))
        .and_then(Value::as_array).map_or(&[], Vec::as_slice)
}
fn cross(sheet: &Sheet, selected: &Selection) -> Origins {
    let mut result = Origins::default();
    let Some(raw) = sheet.extras.get("aexus").and_then(|v| v.get("crossAnnotationOrigins")) else { return result };
    // This older cross carrier has no owner. Recover a proven current owner when
    // possible; otherwise the sheet identity is a stable, non-graph provenance anchor.
    let mut owners = HashMap::new();
    for topic in topics(sheet) {
        for kind in ["boundaries", "summaries"] {
            for record in topic.extras.get(kind).and_then(Value::as_array).into_iter().flatten() {
                if let Some(id) = record.get("id").and_then(Value::as_str) {
                    owners.insert((kind, state::archive_id(id)), state::archive_id(&topic.id));
                }
            }
        }
    }
    for kind in ["boundaries", "summaries"] {
        if let Some(records) = raw.get(kind).and_then(Value::as_object) {
            for (id, record) in records {
                let id = state::archive_id(id);
                if !selected.ids(kind).contains(&id) { continue; }
                let Some(record) = record.as_object() else { continue };
                let child = if kind == "summaries" {
                    record.get("topicId").and_then(Value::as_str).and_then(|id| {
                        let mut child = raw.get("summaryChildren")?.get(id)?.as_object()?.clone();
                        // The cross carrier key is the definition identity; its writer
                        // already restores this ID for older child snapshots.
                        child.insert("id".into(), json!(id));
                        Some(child)
                    })
                } else { None };
                result.records_mut(kind).insert(id.clone(), Origin {
                    owner: owners.get(&(kind, id)).cloned().unwrap_or_else(|| state::archive_id(&sheet.id)),
                    record: record.clone(), child, retained: Object::new(),
                });
            }
        }
    }
    result
}
pub(super) fn effective(sheet: &Sheet, selected: &Selection) -> Origins {
    let mut result = cross(sheet, selected);
    result.merge_value(state::persisted_origins(&sheet.extras), selected);
    result.merge_value(state::imported_origins(&sheet.extras), selected);
    for topic in topics(sheet) {
        let mut groups = state::groups(&topic.extras, "topic").unwrap_or_default();
        for kind in ["boundaries", "summaries"] {
            let raw = topic.extras.get(kind);
            let Some(values) = raw.and_then(Value::as_array) else {
                continue;
            };
            let ids = selected.ids(kind);
            // A recorded empty group deliberately excludes every raw record.
            let slots = groups
                .remove(kind)
                .unwrap_or_else(|| state::compatible_slots(raw, |id| ids.contains(id)));
            for slot in slots {
                if !ids.contains(&slot.id) {
                    continue;
                }
                let Some(record) = values.get(slot.slot).and_then(Value::as_object) else { continue };
                let child = if kind == "summaries" {
                    let children = object_children(topic);
                    slot.child_slot.and_then(|i| children.get(i)).or_else(|| {
                        let id = record.get("topicId")?.as_str()?;
                        children.iter().find(|child| child.get("id").and_then(Value::as_str) == Some(id))
                    }).and_then(Value::as_object).cloned()
                } else { None };
                result.records_mut(kind).insert(slot.id, Origin {
                    owner: state::archive_id(&topic.id), record: record.clone(), child,
                    retained: Object::new(),
                });
            }
        }
    }
    refresh_children(&mut result, sheet);
    result
}
fn refresh_children(origins: &mut Origins, sheet: &Sheet) {
    let mut children: HashMap<&str, Vec<(String, &Object)>> = HashMap::new();
    let mut referenced: HashMap<String, HashSet<&str>> = HashMap::new();
    for topic in topics(sheet) {
        let owner = state::archive_id(&topic.id);
        let records = topic.extras.get("summaries").and_then(Value::as_array).map_or(&[][..], Vec::as_slice);
        let groups = state::groups(&topic.extras, "topic");
        let slots: Vec<_> = groups.as_ref().and_then(|g| g.get("summaries"))
            .map_or_else(|| (0..records.len()).collect(), |slots| slots.iter().map(|s| s.slot).collect());
        for slot in slots {
            if let Some(id) = records.get(slot).and_then(|r| r.get("topicId")).and_then(Value::as_str).filter(|s| !s.is_empty()) {
                referenced.entry(owner.clone()).or_default().insert(id);
            }
        }
        for child in object_children(topic) {
            if let Some(raw) = child.as_object() {
                if let Some(id) = raw.get("id").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                    children.entry(id).or_default().push((owner.clone(), raw));
                }
            }
        }
    }
    for origin in origins.summaries.values_mut() {
        let id = origin.child.as_ref().and_then(|c| c.get("id")).or_else(|| origin.record.get("topicId"))
            .and_then(Value::as_str);
        let Some((id, candidates)) = id.and_then(|id| children.get(id).map(|c| (id, c))) else { continue };
        let mut owned = candidates.iter().filter(|(owner, _)| owner == &origin.owner);
        let first = owned.next();
        let chosen = if first.is_some() && owned.next().is_none() {
            first
        } else if first.is_none() && candidates.len() == 1
            && origin.record.get("topicId").and_then(Value::as_str).is_none_or(|reference| reference == id)
            && referenced.get(&candidates[0].0).is_some_and(|references| references.contains(id)) {
            candidates.first()
        } else { None };
        if let Some((owner, child)) = chosen {
            origin.owner.clone_from(owner);
            origin.child = Some((*child).clone());
        }
    }
}

fn visit_values(value: &Value, visit: &mut impl FnMut(&Object)) {
    for kind in ["boundaries", "summaries"] {
        for origin in value.get(kind).and_then(Value::as_object).into_iter().flat_map(|v| v.values()) {
            if let Some(child) = origin.get("child").and_then(Value::as_object) { visit(child); }
        }
    }
}
fn rewrite_values(value: &mut Value, rewrite: &mut impl FnMut(&mut Object)) {
    for kind in ["boundaries", "summaries"] {
        if let Some(records) = value.get_mut(kind).and_then(Value::as_object_mut) {
            for origin in records.values_mut() {
                if let Some(child) = origin.get_mut("child").and_then(Value::as_object_mut) { rewrite(child); }
            }
        }
    }
}
fn cross_child_ids(sheet: &Sheet) -> HashSet<String> {
    let selected = Selection::of(sheet);
    let mut result = HashSet::new();
    if let Some(records) = sheet.extras.get("aexus").and_then(|v| v.get("crossAnnotationOrigins"))
        .and_then(|v| v.get("summaries")).and_then(Value::as_object) {
        for (id, record) in records {
            if selected.summaries.contains(&state::archive_id(id)) {
                if let Some(id) = record.get("topicId").and_then(Value::as_str) { result.insert(id.into()); }
            }
        }
    }
    result
}
pub(super) fn visit_children(sheet: &Sheet, mut visit: impl FnMut(&Object)) {
    for value in [state::imported_origins(&sheet.extras), state::persisted_origins(&sheet.extras)].into_iter().flatten() {
        visit_values(value, &mut visit);
    }
    if let Some(children) = sheet.extras.get("aexus").and_then(|v| v.get("crossAnnotationOrigins"))
        .and_then(|v| v.get("summaryChildren")).and_then(Value::as_object) {
        for id in cross_child_ids(sheet) {
            if let Some(child) = children.get(&id).and_then(Value::as_object) { visit(child); }
        }
    }
}
pub(super) fn rewrite_children(sheet: &mut Sheet, mut rewrite: impl FnMut(&mut Object)) {
    let imported = state::imported_origins(&sheet.extras).is_some();
    let persisted = state::persisted_origins(&sheet.extras).is_some();
    let cross_ids = cross_child_ids(sheet);
    if imported {
        if let Some(value) = sheet.extras.get_mut(state::IMPORT).and_then(|v| v.get_mut("annotationOrigins")) {
            rewrite_values(value, &mut rewrite);
        }
    }
    if persisted {
        if let Some(value) = sheet.extras.get_mut("aexus").and_then(|v| v.get_mut(state::PERSISTED)).and_then(|v| v.get_mut("records")) {
            rewrite_values(value, &mut rewrite);
        }
    }
    if let Some(children) = sheet.extras.get_mut("aexus").and_then(|v| v.get_mut("crossAnnotationOrigins"))
        .and_then(|v| v.get_mut("summaryChildren")).and_then(Value::as_object_mut) {
        for id in cross_ids {
            if let Some(child) = children.get_mut(&id).and_then(Value::as_object_mut) { rewrite(child); }
        }
    }
}
