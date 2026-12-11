use super::{payload, raw};
use crate::models::ReaderInkLayerState;
use anyhow::{ensure, Result};
use rusqlite::Connection;
use std::collections::{BTreeMap, BTreeSet};

const STATE_FIELDS: &[&str] = &["activeID", "referenceID", "customLayers", "bindsTextboxes"];
const LAYER_FIELDS: &[&str] = &["id", "name", "title", "visible"];

fn states(payload: &str) -> Result<BTreeMap<String, &str>> {
    let fields = raw::object(payload)?;
    match fields.get("inkLayersByDocument").copied() {
        None | Some("null") => Ok(BTreeMap::new()),
        Some(value) => raw::object(value),
    }
}

fn state(value: &str) -> Result<ReaderInkLayerState> {
    for layer in layers(value)? {
        let fields = raw::object(layer)?;
        if let (Some(name), Some(title)) = (fields.get("name"), fields.get("title")) {
            if *name != "null" && *title != "null" {
                ensure!(serde_json::from_str::<String>(name)? == serde_json::from_str::<String>(title)?,
                    "Ink layer aliases disagree");
            }
        }
    }
    let state: ReaderInkLayerState = serde_json::from_str(value)?;
    let ids: BTreeSet<_> = state.custom_layers.iter().map(|layer| layer.id.as_str()).collect();
    ensure!(ids.len() == state.custom_layers.len() && !ids.contains("default")
        && !ids.contains(""), "Ink catalog has an invalid identity");
    let contains = |id: &str| id == "default" || ids.contains(id);
    ensure!(contains(&state.active_id) && state.reference_id.as_deref()
        .is_none_or(|id| id != state.active_id.as_str() && contains(id)), "Ink display is unavailable");
    Ok(state)
}

fn layers(value: &str) -> Result<Vec<&str>> {
    let fields = raw::object(value)?;
    raw::array(fields.get("customLayers").copied().unwrap_or("[]"))
}

fn same_catalog(left: &str, right: &str) -> Result<bool> {
    let (a, b) = (state(left)?, state(right)?);
    if a.custom_layers != b.custom_layers || !raw::same_except(left, right, STATE_FIELDS)? {
        return Ok(false);
    }
    let (left, right) = (layers(left)?, layers(right)?);
    if left.len() != right.len() { return Ok(false); }
    for (a, b) in left.into_iter().zip(right) {
        // InkLayerWire's name/title alias and missing visible=true are known codec forms.
        if !raw::same_except(a, b, LAYER_FIELDS)? { return Ok(false); }
    }
    Ok(true)
}

pub(super) fn permits(expected: &str, live: &str) -> Result<bool> {
    let (expected, live) = (states(expected)?, states(live)?);
    let keys: BTreeSet<_> = expected.keys().chain(live.keys()).collect();
    for key in keys {
        if !same_catalog(
            expected.get(key).copied().unwrap_or("{}"),
            live.get(key).copied().unwrap_or("{}"),
        )? { return Ok(false); }
    }
    Ok(true)
}

/// Keep the target catalog and unknown fields, applying only native preservingDisplay.
pub(super) fn restore(conn: &Connection, target: &str, live: &str) -> Result<Option<String>> {
    let (target, live) = (states(target)?, states(live)?);
    let keys: BTreeSet<_> = target.keys().chain(live.keys()).collect();
    let mut restored = BTreeMap::new();
    for key in keys {
        let target_raw = target.get(key).copied().unwrap_or("{}");
        let a = state(target_raw)?;
        let b = state(live.get(key).copied().unwrap_or("{}"))?;
        let contains = |id: &str| id == "default" || a.custom_layers.iter().any(|layer| layer.id == id);
        let active = if contains(&b.active_id) { &b.active_id } else { &a.active_id };
        let reference = b.reference_id.as_deref().filter(|id| *id != active.as_str() && contains(id));
        let default = a.custom_layers.is_empty() && active == "default" && reference.is_none()
            && !b.binds_textboxes && raw::same_except(target_raw, "{}", STATE_FIELDS)?;
        if default { continue; }
        let mut value = payload::patch(
            conn, target_raw, "$.activeID", Some(&serde_json::to_string(active)?),
        )?;
        value = payload::patch(conn, &value, "$.referenceID",
            reference.map(serde_json::to_string).transpose()?.as_deref())?;
        value = payload::patch(conn, &value, "$.bindsTextboxes",
            Some(if b.binds_textboxes { "true" } else { "false" }))?;
        restored.insert(key.to_owned(), value);
    }
    if restored.is_empty() { Ok(None) } else { raw::encode_object(&restored).map(Some) }
}
