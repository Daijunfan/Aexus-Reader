use super::storage::Snapshot;
use super::super::{load_source_toc, normalize_pdf, resolve_with_source, WorkspaceToc};
use crate::models::{AexusDocument, DocumentFormat, TocItem};
use crate::AexusDatabase;
use anyhow::Result;
use serde_json::{Map, Value};
use std::collections::{HashMap, VecDeque};

pub(super) fn effective_items(db: &AexusDatabase, captured: &Snapshot) -> Result<Vec<TocItem>> {
    resolve_with_source(&captured.document, workspace(captured), || {
        load_source_toc(db, &captured.document)
    })
}

fn workspace(captured: &Snapshot) -> WorkspaceToc {
    WorkspaceToc::from_json(
        captured.stored.virtual_json.as_deref(),
        captured.stored.custom_json.as_deref(),
    )
}

pub(super) struct PreparedEdit {
    pub(super) document: AexusDocument,
    pub(super) items: Vec<TocItem>,
    pub(super) payload_items: Value,
    pub(super) virtual_json: Option<String>,
}

impl PreparedEdit {
    pub(super) fn replace(captured: &Snapshot, mut items: Vec<TocItem>) -> Result<Self> {
        let mut document = captured.document.clone();
        let workspace = workspace(captured);
        let pdf = document.format == DocumentFormat::Pdf;
        let previous = if pdf && workspace.virtual_items.is_some() {
            stored_items(captured.stored.virtual_json.as_deref(), Some("items"))
        } else if document.custom_toc.is_some() {
            stored_items(Some(&captured.stored.document_json), Some("customToc"))
        } else if !workspace.custom_items.is_empty() {
            stored_items(captured.stored.custom_json.as_deref(), None)
        } else {
            Vec::new()
        };
        if pdf {
            normalize_pdf(&mut items, document.page_count, 0);
        }
        let payload_items = preserve_item_fields(&items, &previous);
        let virtual_json = if pdf {
            let mut envelope = match json_value(captured.stored.virtual_json.as_deref()) {
                Some(Value::Object(envelope)) => envelope,
                _ => Map::new(),
            };
            envelope.insert("version".into(), 1.into());
            envelope.insert("items".into(), payload_items.clone());
            Some(serde_json::to_string(&envelope)?)
        } else {
            None
        };
        // A complete edited payload is authoritative for every format, including [].
        document.custom_toc = Some(items.clone());
        Ok(Self { document, items, payload_items, virtual_json })
    }
}

fn json_value(raw: Option<&str>) -> Option<Value> {
    raw.and_then(|raw| serde_json::from_str(raw).ok())
}

fn stored_items(raw: Option<&str>, member: Option<&str>) -> Vec<Value> {
    let Some(mut value) = json_value(raw) else { return Vec::new(); };
    if let Some(member) = member {
        value = value.get_mut(member).map(Value::take).unwrap_or(Value::Null);
    }
    match value {
        Value::Array(items) => items,
        _ => Vec::new(),
    }
}

type StoredItemFields<'a> = HashMap<&'a str, VecDeque<&'a Value>>;

/// Index the entire old tree so Indent/Outdent retain extensions across parents.
fn preserve_item_fields(items: &[TocItem], previous: &[Value]) -> Value {
    let mut by_id = StoredItemFields::new();
    let mut pending: Vec<_> = previous.iter().rev().collect();
    while let Some(value) = pending.pop() {
        if let Some(id) = value.get("id").and_then(Value::as_str) {
            by_id.entry(id).or_default().push_back(value);
        }
        if let Some(children) = value.get("children").and_then(Value::as_array) {
            pending.extend(children.iter().rev());
        }
    }
    item_values(items, &mut by_id)
}

fn item_values(items: &[TocItem], by_id: &mut StoredItemFields<'_>) -> Value {
    Value::Array(items.iter().map(|item| {
        let old = by_id.get_mut(item.id.as_str()).and_then(VecDeque::pop_front);
        let mut object = old.and_then(Value::as_object).map(|object| {
            object.iter().filter(|(key, _)| key.as_str() != "children")
                .map(|(key, value)| (key.clone(), value.clone()))
                .collect::<Map<String, Value>>()
        }).unwrap_or_default();
        object.insert("id".into(), item.id.clone().into());
        object.insert("title".into(), item.title.clone().into());
        object.insert("pageIndex".into(), item.page_index.into());
        object.insert("level".into(), item.level.into());
        match &item.anchor {
            Some(anchor) => {
                object.insert("anchor".into(), anchor.clone().into());
            }
            None => {
                object.remove("anchor");
            }
        }
        object.insert("children".into(), item_values(&item.children, by_id));
        Value::Object(object)
    }).collect())
}
