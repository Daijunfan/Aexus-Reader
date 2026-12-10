//! Pure conversion between the cross-platform model and the native pasteboard
//! representations. Clipboard access, graph reidentification and destination
//! resource rebasing belong to the caller.
mod forest;
mod images;
mod validation;

use super::native_json;
use anyhow::{ensure, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

/// A selected forest and its associated native payload. Resources contain
/// standard base64 Data; resource_manifest is the native selection's manifest,
/// not a renamed copy of the complete XMind manifest.
pub use aexus_mind::clipboard::ClipboardSelection as NativeClipboardSelection;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum NativeClipboardFormat {
    SelectionV1,
    LegacyTopics,
    LegacyTopic,
}

/// All native rich representations are prepared before an OS clipboard write.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeClipboardRepresentations {
    pub selection_json: String,
    pub legacy_topics_json: String,
    pub legacy_topic_json: String,
}

/// Encode an already reidentified UUID forest without mutating its identities,
/// extras or source resources. An image that cannot be represented fails the
/// entire conversion, so callers can keep the current clipboard unchanged.
pub fn encode_native_clipboard(
    selection: &NativeClipboardSelection,
) -> Result<NativeClipboardRepresentations> {
    validation::typed(selection)?;
    let mut value = serde_json::to_value(selection).context("encode clipboard model")?;
    value["version"] = json!(1);
    images::prepare(
        value["topics"].as_array_mut().context("clipboard topics must be an array")?,
        &selection.resources,
    )?;
    adapt_points(&mut value, true)?;
    validation::native(&value)?;
    validation::graph(&value)?;
    let topics = value["topics"].as_array().context("clipboard topics must be an array")?;
    let first = topics.first().context("clipboard contains no topics")?;
    Ok(NativeClipboardRepresentations {
        selection_json: serde_json::to_string(&value)?,
        legacy_topics_json: serde_json::to_string(topics)?,
        legacy_topic_json: serde_json::to_string(first)?,
    })
}

/// Decode one explicitly identified native format. Invalid rich data returns an
/// error so the caller can continue its native-format/plain-text fallback chain.
/// Like native insertion, redundant roots are filtered after every raw topic
/// has passed schema validation; no topic or reference receives a new identity.
pub fn decode_native_clipboard(
    source: &str,
    format: NativeClipboardFormat,
) -> Result<NativeClipboardSelection> {
    let parsed: Value = serde_json::from_str(source).context("invalid native clipboard JSON")?;
    let mut value = match format {
        NativeClipboardFormat::SelectionV1 => parsed,
        NativeClipboardFormat::LegacyTopics => json!({ "topics": parsed }),
        NativeClipboardFormat::LegacyTopic => json!({ "topics": [parsed] }),
    };
    normalize_envelope(&mut value)?;
    validation::native(&value)?;
    let topics = value["topics"].as_array_mut().context("clipboard topics must be an array")?;
    forest::normalize(topics)?;
    images::preserve_nil(topics)?;
    validation::graph(&value)?;
    adapt_points(&mut value, false)?;
    value.as_object_mut().context("clipboard selection must be an object")?.remove("version");
    serde_json::from_value(value).context("native clipboard is incompatible with the mind-map model")
}

fn normalize_envelope(value: &mut Value) -> Result<()> {
    let object = value.as_object_mut().context("clipboard selection must be an object")?;
    match object.get("version") {
        None | Some(Value::Null) => {
            object.insert("version".into(), json!(1));
        }
        Some(version) => ensure!(version.as_i64() == Some(1), "unsupported clipboard version"),
    }
    ensure!(
        object.get("topics").and_then(Value::as_array).is_some_and(|topics| !topics.is_empty()),
        "clipboard topics must be a nonempty array"
    );
    for key in ["relationships", "boundaries", "summaries"] {
        match object.get(key) {
            None | Some(Value::Null) => {
                object.insert(key.into(), json!([]));
            }
            Some(value) => ensure!(value.is_array(), "clipboard {key} must be an array"),
        }
    }
    for key in ["resources", "nativeExtras", "resourceManifest"] {
        match object.get(key) {
            None | Some(Value::Null) => {
                object.insert(key.into(), json!({}));
            }
            Some(value) => ensure!(value.is_object(), "clipboard {key} must be an object"),
        }
    }
    Ok(())
}

fn adapt_points(value: &mut Value, native: bool) -> Result<()> {
    let topics = value["topics"].as_array_mut().context("clipboard topics must be an array")?;
    for topic in topics {
        native_json::topic(topic, native)?;
    }
    if let Some(relationships) = value.get_mut("relationships").and_then(Value::as_array_mut) {
        for relationship in relationships {
            native_json::points(relationship, &["control1", "control2"], native)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests;
