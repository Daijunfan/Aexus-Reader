//! Identity maps are complete before any modeled or recognized native reference changes.
use super::{origins, state};
use super::state::{Fields, Object, Slot};
use crate::clipboard::ClipboardError;
use crate::model::Sheet;
use anyhow::{bail, ensure, Result};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

const CHILDREN: [&str; 4] = ["attached", "detached", "summary", "callout"];

fn annotation_kinds(scope: &str) -> &'static [&'static str] {
    match scope {
        "sheet" => &["relationships"],
        _ => &["boundaries", "summaries"],
    }
}

struct Context {
    namespace: String,
    topics: HashMap<String, String>,
    annotations: HashMap<&'static str, HashMap<String, String>>,
    styles: HashMap<String, String>,
}
struct Bridge {
    topics: HashMap<String, String>,
    annotations: HashMap<String, String>,
    original: Option<Value>,
}
fn bridge(sheet: &Sheet) -> Option<Bridge> {
    let raw = sheet.extras.get(state::CLONE)?.as_object()?;
    if raw.get("version")?.as_f64()? != 1. { return None; }
    let mut topics = HashMap::new();
    for (reference, value) in raw.get("topics")?.as_object()? {
        let id = Uuid::parse_str(value.as_str()?).ok()?.to_string().to_uppercase();
        topics.insert(reference.clone(), id);
    }
    let mut annotations = HashMap::new();
    for (destination, source) in raw.get("annotations")?.as_object()? {
        let destination = Uuid::parse_str(destination).ok()?.to_string().to_uppercase();
        let source = Uuid::parse_str(source.as_str()?).ok()?.to_string().to_uppercase();
        annotations.insert(destination, source);
    }
    Some(Bridge { topics, annotations, original: raw.get("original").cloned() })
}
pub(super) fn pending(sheet: &Sheet) -> bool { bridge(sheet).is_some() }

impl Context {
    fn stable(&self, role: &str, source: &str) -> String {
        state::archive_id(&format!("clone:{}:{role}:{source}", self.namespace))
    }
    fn alias(&mut self, source: &str, destination: &str, kind: &'static str) -> Result<()> {
        let key = state::canonical(source);
        if let Some(previous) = self.topics.get(&key) {
            ensure!(previous == destination, ClipboardError::AmbiguousIdentity { kind, id: source.into() });
        } else {
            self.topics.insert(key, destination.to_owned());
        }
        Ok(())
    }
    fn fresh(sheet: &Sheet) -> Result<Self> {
        let mut context = Self { namespace: state::fresh(), topics: HashMap::new(),
            annotations: HashMap::new(), styles: HashMap::new() };
        let mut current = HashSet::new();
        let mut copies = Vec::new();
        for topic in origins::topics(sheet) {
            ensure!(!topic.id.is_empty(), ClipboardError::InvalidIdentity { kind: "topic" });
            let key = state::canonical(&topic.id);
            ensure!(current.insert(key.clone()), ClipboardError::DuplicateIdentity { kind: "topic", id: topic.id.clone() });
            let copy = state::fresh();
            context.topics.insert(key, copy.clone());
            copies.push((topic, copy));
        }
        // Current model identities outrank a foreign alias with the same UUID.
        for (topic, copy) in &copies {
            let archived = state::archive_id(&topic.id);
            ensure!(archived == state::canonical(&topic.id) || !current.contains(&archived),
                ClipboardError::AmbiguousIdentity { kind: "topic archive alias", id: topic.id.clone() });
            if !current.contains(&archived) { context.alias(&archived, copy, "topic archive alias")?; }
            if let Some(foreign) = topic.foreign_id.as_deref().filter(|s| !s.is_empty()) {
                if !current.contains(&state::canonical(foreign)) {
                    context.alias(foreign, copy, "topic foreign alias")?;
                }
            }
        }
        for (kind, ids) in [
            ("relationships", sheet.relationships.iter().map(|v| v.id.as_str()).collect::<Vec<_>>()),
            ("boundaries", sheet.boundaries.iter().map(|v| v.id.as_str()).collect()),
            ("summaries", sheet.summaries.iter().map(|v| v.id.as_str()).collect()),
        ] {
            let mut mapping = HashMap::new();
            for id in ids {
                ensure!(!id.is_empty(), ClipboardError::InvalidIdentity { kind });
                ensure!(mapping.insert(state::archive_id(id), state::fresh()).is_none(),
                    ClipboardError::DuplicateIdentity { kind, id: id.into() });
            }
            context.annotations.insert(kind, mapping);
        }
        context.collect(sheet);
        Ok(context)
    }
    fn from_bridge(sheet: &Sheet, bridge: &Bridge) -> Result<Self> {
        let mut reverse = HashMap::new();
        for (destination, source) in &bridge.annotations {
            if let Some(previous) = reverse.insert(source.clone(), destination.clone()) {
                ensure!(previous == *destination, "ambiguous native annotation clone provenance for {source}");
            }
        }
        let mut context = Self { namespace: sheet.id.clone(), topics: HashMap::new(),
            annotations: ["relationships", "boundaries", "summaries"].into_iter()
                .map(|kind| (kind, reverse.clone())).collect(), styles: HashMap::new() };
        for (source, destination) in &bridge.topics {
            context.alias(source, destination, "native topic provenance")?;
        }
        context.collect(sheet);
        Ok(context)
    }
    fn collect_style(&mut self, value: Option<&Value>) {
        let Some(raw) = value.and_then(Value::as_object) else { return };
        if raw.get("properties").is_some_and(Value::is_object) {
            if let Some(id) = raw.get("id").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                let destination = self.stable("style", id);
                self.styles.entry(id.into()).or_insert(destination);
            }
        }
    }
    fn collect_record(&mut self, raw: &Object) {
        self.collect_style(raw.get("style"));
        for kind in ["boundaries", "summaries"] {
            for record in raw.get(kind).and_then(Value::as_array).into_iter().flatten() {
                if let Some(record) = record.as_object() { self.collect_style(record.get("style")); }
            }
        }
    }
    fn collect_children(&mut self, value: Option<&Value>) {
        let mut pending = Vec::new();
        if let Some(children) = value.and_then(Value::as_object) {
            for kind in CHILDREN {
                pending.extend(children.get(kind).and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_object));
            }
        }
        while let Some(raw) = pending.pop() {
            if let Some(id) = raw.get("id").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                let destination = self.stable("topic", id);
                self.topics.entry(state::canonical(id)).or_insert(destination);
            }
            self.collect_record(raw);
            if let Some(children) = raw.get("children").and_then(Value::as_object) {
                for kind in CHILDREN {
                    pending.extend(children.get(kind).and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_object));
                }
            }
        }
    }
    fn collect_fields(&mut self, fields: &Fields, scope: &str) {
        self.collect_style(fields.get("style"));
        for &kind in annotation_kinds(scope) {
            for record in fields.get(kind).and_then(Value::as_array).into_iter().flatten() {
                if let Some(record) = record.as_object() { self.collect_style(record.get("style")); }
            }
        }
        self.collect_children(fields.get("children"));
    }
    fn collect_cross(&mut self, sheet: &Sheet) {
        let Some(raw) = sheet.extras.get("aexus").and_then(|v| v.get("crossAnnotationOrigins")).and_then(Value::as_object) else { return };
        for kind in ["boundaries", "summaries"] {
            for (id, record) in raw.get(kind).and_then(Value::as_object).into_iter().flat_map(|v| v.iter()) {
                if !self.annotations.get(kind).is_some_and(|map| map.contains_key(&state::archive_id(id))) { continue; }
                let Some(record) = record.as_object() else { continue };
                self.collect_style(record.get("style"));
                if kind == "summaries" {
                    if let Some((id, child)) = record.get("topicId").and_then(Value::as_str)
                        .and_then(|id| raw.get("summaryChildren")?.get(id)?.as_object().map(|child| (id, child))) {
                        let destination = self.stable("topic", id);
                        self.topics.entry(state::canonical(id)).or_insert(destination);
                        self.collect_record(child);
                        self.collect_children(child.get("children"));
                    }
                }
            }
        }
    }
    fn collect(&mut self, sheet: &Sheet) {
        self.collect_cross(sheet);
        self.collect_fields(&sheet.extras, "sheet");
        for topic in origins::topics(sheet) { self.collect_fields(&topic.extras, "topic"); }
        // The visitor never enters original/vendor envelopes.
        origins::visit_children(sheet, |child| {
            if let Some(id) = child.get("id").and_then(Value::as_str).filter(|s| !s.is_empty()) {
                let destination = self.stable("topic", id);
                self.topics.entry(state::canonical(id)).or_insert(destination);
            }
            self.collect_record(child);
            self.collect_children(child.get("children"));
        });
        for value in [state::imported_origins(&sheet.extras), state::persisted_origins(&sheet.extras)].into_iter().flatten() {
            for kind in ["boundaries", "summaries"] {
                for origin in value.get(kind).and_then(Value::as_object).into_iter().flat_map(|v| v.values()) {
                    if let Some(record) = origin.get("record").and_then(Value::as_object) { self.collect_style(record.get("style")); }
                }
            }
        }
    }
    fn topic(&self, id: &str) -> Option<&str> { self.topics.get(&state::canonical(id)).map(String::as_str) }
    fn annotation(&self, kind: &str, id: &str) -> String {
        self.annotations.get(kind).and_then(|map| map.get(&state::archive_id(id))).cloned()
            .unwrap_or_else(|| self.stable(kind, id))
    }
    fn link(&self, original: &str) -> String {
        let link = original.trim();
        if !link.get(..7).is_some_and(|prefix| prefix.eq_ignore_ascii_case("xmind:#")) { return original.into(); }
        let encoded = &link[7..];
        let decoded = crate::decode_percent_once(encoded).unwrap_or_else(|| encoded.into());
        self.topic(&decoded).map_or_else(|| original.to_owned(), |id| format!("xmind:#{id}"))
    }
    fn style(&self, value: Option<&mut Value>) {
        let Some(raw) = value.and_then(Value::as_object_mut) else { return };
        if let Some(destination) = raw.get("id").and_then(Value::as_str).and_then(|id| self.styles.get(id)) {
            raw.insert("id".into(), json!(destination));
        }
    }
    fn records(&self, value: Option<&mut Value>, kind: &str, slots: &[Slot]) {
        let Some(values) = value.and_then(Value::as_array_mut) else { return };
        let forced: HashMap<_, _> = slots.iter().map(|slot| (slot.slot, slot.id.as_str())).collect();
        for (index, value) in values.iter_mut().enumerate() {
            let Some(raw) = value.as_object_mut() else { continue };
            let id = forced.get(&index).map(|id| (*id).to_owned())
                .or_else(|| raw.get("id").and_then(Value::as_str).filter(|id| !id.is_empty()).map(|id| self.stable(kind, id)));
            if let Some(id) = id { raw.insert("id".into(), json!(id)); }
            let references: &[&str] = match kind { "relationships" => &["end1Id", "end2Id"], "summaries" => &["topicId"], _ => &[] };
            for key in references {
                if let Some(id) = raw.get(*key).and_then(Value::as_str).and_then(|id| self.topic(id)) {
                    raw.insert((*key).into(), json!(id));
                }
            }
            self.style(raw.get_mut("style"));
        }
    }
    fn native_topic(&self, root: &mut Object) {
        let mut pending = vec![root];
        while let Some(raw) = pending.pop() {
            if let Some(id) = raw.get("id").and_then(Value::as_str).and_then(|id| self.topic(id)) {
                raw.insert("id".into(), json!(id));
            }
            if let Some(link) = raw.get("href").and_then(Value::as_str) {
                raw.insert("href".into(), json!(self.link(link)));
            }
            self.style(raw.get_mut("style"));
            for kind in ["boundaries", "summaries"] { self.records(raw.get_mut(kind), kind, &[]); }
            if let Some(children) = raw.get_mut("children").and_then(Value::as_object_mut) {
                for (kind, group) in children.iter_mut() {
                    if CHILDREN.contains(&kind.as_str()) {
                        if let Some(values) = group.as_array_mut() {
                            pending.extend(values.iter_mut().filter_map(Value::as_object_mut));
                        }
                    }
                }
            }
        }
    }
    fn children(&self, value: Option<&mut Value>) {
        if let Some(children) = value.and_then(Value::as_object_mut) {
            for kind in CHILDREN {
                if let Some(values) = children.get_mut(kind).and_then(Value::as_array_mut) {
                    for child in values.iter_mut().filter_map(Value::as_object_mut) { self.native_topic(child); }
                }
            }
        }
    }
    fn origin_value(&self, value: &Value) -> Value {
        let mut result = value.clone();
        for kind in ["boundaries", "summaries"] {
            let mut rewritten = Object::new();
            if let Some(records) = value.get(kind).and_then(Value::as_object) {
                for (id, origin) in records {
                    let Some(destination) = self.annotations.get(kind).and_then(|map| map.get(&state::canonical(id))) else { continue };
                    let Some(mut raw) = origin.as_object().cloned() else { continue };
                    if let Some(owner) = raw.get("owner").and_then(Value::as_str) {
                        let owner = self.topic(owner).map(str::to_owned).unwrap_or_else(|| self.stable("annotation-owner", owner));
                        raw.insert("owner".into(), json!(owner));
                    }
                    if let Some(record) = raw.get_mut("record").and_then(Value::as_object_mut) {
                        record.insert("id".into(), json!(destination));
                        if kind == "summaries" {
                            if let Some(id) = record.get("topicId").and_then(Value::as_str).and_then(|id| self.topic(id)) {
                                record.insert("topicId".into(), json!(id));
                            }
                        }
                        self.style(record.get_mut("style"));
                    }
                    if let Some(child) = raw.get_mut("child").and_then(Value::as_object_mut) { self.native_topic(child); }
                    rewritten.insert(destination.clone(), Value::Object(raw));
                }
            }
            result[kind] = Value::Object(rewritten);
        }
        result
    }
    fn cross(&self, fields: &mut Fields) {
        let Some(archive) = fields.get_mut("aexus").and_then(|v| v.get_mut("crossAnnotationOrigins")).and_then(Value::as_object_mut) else { return };
        let mut rewritten_children = match archive.remove("summaryChildren") {
            Some(Value::Object(children)) => children,
            Some(opaque) => { archive.insert("summaryChildren".into(), opaque); Object::new() }
            None => Object::new(),
        };
        for kind in ["boundaries", "summaries"] {
            let Some(records) = archive.get_mut(kind).and_then(Value::as_object_mut) else { continue };
            let originals = std::mem::take(records);
            for (source, value) in originals {
                let destination = self.annotations.get(kind).and_then(|map| map.get(&state::archive_id(&source)));
                let (Some(destination), Value::Object(mut raw)) = (destination, value.clone()) else {
                    records.insert(source, value);
                    continue;
                };
                raw.insert("id".into(), json!(destination));
                self.style(raw.get_mut("style"));
                if kind == "summaries" {
                    if let Some(child_id) = raw.get("topicId").and_then(Value::as_str).map(str::to_owned) {
                        if let Some(next) = self.topic(&child_id) {
                            raw.insert("topicId".into(), json!(next));
                            if let Some(mut child) = rewritten_children.get(&child_id).and_then(Value::as_object).cloned() {
                                self.native_topic(&mut child);
                                child.insert("id".into(), json!(next));
                                rewritten_children.insert(next.into(), Value::Object(child));
                            }
                        }
                    }
                }
                records.insert(destination.clone(), Value::Object(raw));
            }
        }
        if !rewritten_children.is_empty() {
            archive.insert("summaryChildren".into(), Value::Object(rewritten_children));
        }
    }
    fn fields(&self, fields: &mut Fields, scope: &str) {
        let previous = state::take(fields, scope);
        let origins = previous.as_ref().and_then(|s| s.origins.as_ref()).map(|v| self.origin_value(v));
        let mut groups = previous.map_or_else(Default::default, |s| s.groups);
        self.style(fields.get_mut("style"));
        self.children(fields.get_mut("children"));
        for &kind in annotation_kinds(scope) {
            let mut slots = groups.remove(kind).unwrap_or_else(|| {
                let Some(raw) = fields.get(kind) else {
                    return Vec::new();
                };
                let Some(ids) = self.annotations.get(kind) else {
                    return Vec::new();
                };
                state::compatible_slots(Some(raw), |id| ids.contains_key(id))
            });
            for slot in &mut slots {
                slot.id = self.annotation(kind, &slot.id);
            }
            self.records(fields.get_mut(kind), kind, &slots);
            if fields.contains_key(kind) || !slots.is_empty() {
                groups.insert(kind.into(), slots);
            }
        }
        if scope == "sheet" {
            self.cross(fields);
            let persisted = state::persisted_origins(fields).map(|value| self.origin_value(value));
            if let Some(value) = persisted { state::write_persisted(fields, value); }
            let vendor = fields.remove(state::CLONE);
            if !groups.is_empty() || origins.is_some() || vendor.is_some() || fields.contains_key(state::IMPORT) {
                state::install(fields, groups, origins, vendor);
            }
        } else if !groups.is_empty() || fields.contains_key(state::IMPORT) {
            state::install_topic(fields, groups);
        }
    }
    fn native(&self, sheet: &mut Sheet) {
        self.fields(&mut sheet.extras, "sheet");
        let mut pending: Vec<_> = sheet.floating.iter_mut().collect();
        pending.push(&mut sheet.root);
        while let Some(topic) = pending.pop() {
            self.fields(&mut topic.extras, "topic");
            pending.extend(topic.children.iter_mut());
        }
    }
    fn modeled(&self, sheet: &mut Sheet) -> Result<()> {
        sheet.id.clone_from(&self.namespace);
        sheet.foreign_id = None;
        let mut pending: Vec<_> = sheet.floating.iter_mut().collect();
        pending.push(&mut sheet.root);
        while let Some(topic) = pending.pop() {
            let Some(id) = self.topic(&topic.id) else { bail!("missing copied topic identity {}", topic.id) };
            topic.id = id.into();
            topic.foreign_id = None;
            // Reader cards carry a second identity in their extras. Keep authored
            // content and source references, but let the destination own the new row.
            for key in ["aexus.margin.legacyNodeID", "aexusLegacyNodeID",
                        "aexus.margin.richCardReadBase", "aexus.margin.syntheticChildRoot"] {
                topic.extras.remove(key);
            }
            if let Some(detail) = topic.extras.get_mut("aexus.margin.nodeDetails").and_then(Value::as_object_mut) {
                detail.insert("id".into(), json!(id));
                for key in ["studySetID", "parentID", "childMindMapOwnerID", "hasChildMindMap",
                            "linkedNodeIDs", "aexus.margin.richCardCreated"] {
                    detail.remove(key);
                }
            }
            if let Some(link) = &topic.link { topic.link = Some(self.link(link)); }
            pending.extend(topic.children.iter_mut());
        }
        for relationship in &mut sheet.relationships {
            for endpoint in [&mut relationship.source, &mut relationship.target] {
                let Some(id) = self.topic(endpoint) else {
                    return Err(ClipboardError::UnresolvedReference { annotation: relationship.id.clone(), topic: endpoint.clone() }.into());
                };
                *endpoint = id.into();
            }
            relationship.id = self.annotation("relationships", &relationship.id);
            if let Some(key) = relationship.native_fields.get_mut("aexus.margin.legacyLinkID") {
                *key = json!(relationship.id);
            }
            relationship.native_fields.remove("aexus.margin.linkRecord");
        }
        for (kind, groups) in [
            ("boundaries", sheet.boundaries.iter_mut().map(|a| (&mut a.id, &mut a.topics)).collect::<Vec<_>>()),
            ("summaries", sheet.summaries.iter_mut().map(|a| (&mut a.id, &mut a.topics)).collect()),
        ] {
            for (id, topics) in groups {
                for topic in topics {
                    let Some(next) = self.topic(topic) else {
                        return Err(ClipboardError::UnresolvedReference { annotation: id.clone(), topic: topic.clone() }.into());
                    };
                    *topic = next.into();
                }
                *id = self.annotation(kind, id);
            }
        }
        for boundary in &mut sheet.boundaries {
            if let Some(key) = boundary.native_fields.get_mut("aexus.margin.legacyFrameID") {
                *key = json!(boundary.id);
            }
        }
        Ok(())
    }
}
pub(super) fn materialize(sheet: &mut Sheet) -> Result<()> {
    let context = Context::fresh(sheet)?;
    context.native(sheet);
    context.modeled(sheet)?;
    sync_native_bodies(sheet);
    Ok(())
}
pub(super) fn prepare(sheet: &mut Sheet) -> Result<()> {
    let Some(bridge) = bridge(sheet) else { return Ok(()) };
    let context = Context::from_bridge(sheet, &bridge)?;
    sheet.extras.remove(state::CLONE);
    if let Some(original) = bridge.original { sheet.extras.insert(state::CLONE.into(), original); }
    context.native(sheet);
    sync_native_bodies(sheet);
    Ok(())
}
// The cross model retains id/href in extras, while native's model omits them.
// Synchronize only these known body fields; modeled links remain authoritative.
fn sync_native_bodies(sheet: &mut Sheet) {
    if sheet.extras.get("id").is_some_and(Value::is_string) {
        sheet.extras.insert("id".into(), json!(sheet.foreign_id.as_ref().unwrap_or(&sheet.id)));
    }
    if let Some(app) = sheet.extras.get_mut("aexus").and_then(Value::as_object_mut) {
        if app.contains_key("localSheetId") {
            app.insert("localSheetId".into(), if sheet.foreign_id.is_some() { json!(sheet.id) } else { Value::Null });
        }
    }
    let mut pending: Vec<_> = sheet.floating.iter_mut().collect();
    pending.push(&mut sheet.root);
    while let Some(topic) = pending.pop() {
        if topic.extras.get("id").is_some_and(Value::is_string) {
            topic.extras.insert("id".into(), json!(topic.foreign_id.as_ref().unwrap_or(&topic.id)));
        }
        if topic.extras.get("href").is_some_and(Value::is_string) {
            if let Some(link) = &topic.link { topic.extras.insert("href".into(), json!(link)); }
            else { topic.extras.remove("href"); }
        }
        if let Some(app) = topic.extras.get_mut("aexus").and_then(Value::as_object_mut) {
            if app.contains_key("localTopicId") {
                app.insert("localTopicId".into(), if topic.foreign_id.is_some() { json!(topic.id) } else { Value::Null });
            }
        }
        pending.extend(topic.children.iter_mut());
    }
}
