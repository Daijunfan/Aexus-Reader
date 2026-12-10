//! Native import state is an envelope around, never a replacement for, vendor data.
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use uuid::Uuid;

pub(super) type Object = Map<String, Value>;
pub(super) type Fields = HashMap<String, Value>;
pub(super) type Groups = BTreeMap<String, Vec<Slot>>;
pub(super) const IMPORT: &str = "__aexusArchiveImport";
pub(super) const CLONE: &str = "__aexusCloneProvenance";
pub(super) const PERSISTED: &str = "nativeAnnotationPayloads";
const FORMAT: &str = "org.aexus.mindmap.native-annotation-payloads";

#[derive(Clone, Debug)]
pub(super) struct Slot {
    pub slot: usize,
    pub id: String,
    pub child_slot: Option<usize>,
}
pub(super) struct ImportState {
    pub groups: Groups,
    pub origins: Option<Value>,
}

/// Foundation UUID spelling is uppercase; foreign identifiers remain case-sensitive.
pub(super) fn canonical(value: &str) -> String {
    Uuid::parse_str(value).map_or_else(|_| value.to_owned(), |id| id.to_string().to_uppercase())
}
pub(super) fn fresh() -> String {
    Uuid::new_v4().to_string().to_uppercase()
}
pub(super) fn archive_id(value: &str) -> String {
    if let Ok(id) = Uuid::parse_str(value) {
        return id.to_string().to_uppercase();
    }
    let mut first = 0xcbf2_9ce4_8422_2325_u64;
    let mut second = 0x8422_2325_cbf2_9ce4_u64;
    for byte in value.bytes() {
        first = (first ^ u64::from(byte)).wrapping_mul(0x0100_0000_01b3);
        second = (second ^ u64::from(byte)).wrapping_mul(0x0100_0000_01b3);
    }
    let mut bytes = [0; 16];
    bytes[..8].copy_from_slice(&first.to_le_bytes());
    bytes[8..].copy_from_slice(&second.to_le_bytes());
    Uuid::from_bytes(bytes).to_string().to_uppercase()
}
fn index(value: &Value) -> Option<usize> {
    if let Some(value) = value.as_u64() {
        return value.try_into().ok();
    }
    let value = value.as_f64()?;
    (value.is_finite() && value >= 0. && value.fract() == 0. && value < usize::MAX as f64)
        .then_some(value as usize)
}
pub(super) fn valid_origins(value: &Value) -> bool {
    let Some(raw) = value.as_object() else { return false };
    ["boundaries", "summaries"].into_iter().all(|kind| {
        raw.get(kind).and_then(Value::as_object).is_some_and(|records| {
            records.iter().all(|(id, value)| {
                Uuid::parse_str(id).is_ok() && value.as_object().is_some_and(|origin| {
                    origin.get("owner").and_then(Value::as_str).is_some_and(|id| Uuid::parse_str(id).is_ok())
                        && origin.get("record").is_some_and(Value::is_object)
                        && origin.get("child").is_none_or(Value::is_object)
                })
            })
        })
    })
}
fn parse_groups(raw: &Object) -> Option<Groups> {
    let values = raw.get("groups")?.as_object()?;
    let mut groups = Groups::new();
    for (kind, values) in values {
        let mut slots = Vec::new();
        let mut seen = HashSet::new();
        for value in values.as_array()? {
            let raw = value.as_object()?;
            let slot = index(raw.get("slot")?)?;
            if !seen.insert(slot) { return None; }
            let id = raw.get("id")?.as_str()?;
            let id = Uuid::parse_str(id).ok()?.to_string().to_uppercase();
            let child_slot = match raw.get("childSlot") { Some(value) => Some(index(value)?), None => None };
            slots.push(Slot { slot, id, child_slot });
        }
        groups.insert(kind.clone(), slots);
    }
    Some(groups)
}
fn parsed_import<'a>(fields: &'a Fields, scope: &str) -> Option<(&'a Object, Groups)> {
    let raw = fields.get(IMPORT)?.as_object()?;
    if raw.get("version")?.as_f64()? != 1. || raw.get("scope")?.as_str()? != scope {
        return None;
    }
    // Even origins-only readers must reject the entire envelope on malformed slots.
    Some((raw, parse_groups(raw)?))
}

pub(super) fn groups(fields: &Fields, scope: &str) -> Option<Groups> {
    parsed_import(fields, scope).map(|(_, groups)| groups)
}

pub(super) fn imported_origins(fields: &Fields) -> Option<&Value> {
    let (raw, _) = parsed_import(fields, "sheet")?;
    let value = raw.get("annotationOrigins")?;
    valid_origins(value).then_some(value)
}

pub(super) fn persisted_object(fields: &Fields) -> Option<&Object> {
    let raw = fields.get("aexus")?.get(PERSISTED)?.as_object()?;
    (raw.get("format")?.as_str()? == FORMAT && raw.get("version")?.as_f64()? == 1.
        && valid_origins(raw.get("records")?)).then_some(raw)
}
pub(super) fn persisted_origins(fields: &Fields) -> Option<&Value> {
    persisted_object(fields)?.get("records")
}
pub(super) fn take(fields: &mut Fields, scope: &str) -> Option<ImportState> {
    let groups = groups(fields, scope)?;
    let Value::Object(mut raw) = fields.remove(IMPORT)? else { return None };
    if let Some(original) = raw.remove("original") {
        fields.insert(IMPORT.to_owned(), original);
    }
    if let Some(original) = raw.remove("nativeCloneProvenance") {
        fields.entry(CLONE.to_owned()).or_insert(original);
    }
    Some(ImportState { groups, origins: raw.remove("annotationOrigins").filter(valid_origins) })
}
pub(super) fn install(fields: &mut Fields, groups: Groups, origins: Option<Value>, vendor_clone: Option<Value>) {
    let groups: Object = groups.into_iter().map(|(kind, slots)| {
        let values = slots.into_iter().map(|slot| {
            let mut raw = json!({"slot": slot.slot, "id": slot.id});
            if let Some(child) = slot.child_slot { raw["childSlot"] = json!(child); }
            raw
        }).collect();
        (kind, Value::Array(values))
    }).collect();
    let mut raw = json!({"version": 1, "scope": "sheet", "groups": groups});
    if let Some(original) = fields.remove(IMPORT) { raw["original"] = original; }
    if let Some(value) = vendor_clone { raw["nativeCloneProvenance"] = value; }
    if let Some(value) = origins { raw["annotationOrigins"] = value; }
    fields.insert(IMPORT.to_owned(), raw);
}
pub(super) fn install_topic(fields: &mut Fields, groups: Groups) {
    install(fields, groups, None, None);
    if let Some(raw) = fields.get_mut(IMPORT).and_then(Value::as_object_mut) {
        raw.insert("scope".into(), json!("topic"));
    }
}
pub(super) fn write_persisted(fields: &mut Fields, origins: Value) {
    let previous = persisted_object(fields).cloned();
    let mut app = fields.get("aexus").and_then(Value::as_object).cloned().unwrap_or_default();
    let mut envelope = previous.unwrap_or_else(|| {
        let mut raw = Object::new();
        raw.insert("format".into(), json!(FORMAT));
        raw.insert("version".into(), json!(1));
        if let Some(original) = app.get(PERSISTED) { raw.insert("original".into(), original.clone()); }
        raw
    });
    envelope.insert("records".into(), origins);
    app.insert(PERSISTED.into(), Value::Object(envelope));
    fields.insert("aexus".into(), Value::Object(app));
}
pub(super) fn compatible_slots(
    value: Option<&Value>,
    contains: impl Fn(&str) -> bool,
) -> Vec<Slot> {
    let Some(records) = value.and_then(Value::as_array) else {
        return Vec::new();
    };
    records
        .iter()
        .enumerate()
        .filter_map(|(slot, record)| {
            let raw = record.get("id")?.as_str().filter(|id| !id.is_empty())?;
            let id = archive_id(raw);
            contains(&id).then_some(Slot { slot, id, child_slot: None })
        })
        .collect()
}
