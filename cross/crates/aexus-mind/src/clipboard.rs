//! Pure clipboard graph planning. Callers own pasteboard writes, revisions, and undo.

mod error;
mod forest;
mod graph;
pub(crate) mod native;
mod resources;
mod selection;
mod text;

use crate::model::{Boundary, Relationship, Sheet, Summary, Topic};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;

pub use error::ClipboardError;
pub use selection::{capture_clipboard_selection, plan_clipboard_paste};
pub use text::parse_clipboard_forest;

/// Versioning and native wire validation belong to the clipboard codec.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardSelection {
    pub topics: Vec<Topic>,
    #[serde(default)]
    pub relationships: Vec<Relationship>,
    #[serde(default)]
    pub boundaries: Vec<Boundary>,
    #[serde(default)]
    pub summaries: Vec<Summary>,
    #[serde(default)]
    pub resources: HashMap<String, String>,
    #[serde(default)]
    pub native_extras: HashMap<String, Value>,
    #[serde(default)]
    pub resource_manifest: HashMap<String, Value>,
    #[serde(default, flatten)]
    pub native_fields: HashMap<String, Value>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ClipboardIntent {
    Copy,
    Cut,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardCapture {
    pub selection: ClipboardSelection,
    pub plain_text: String,
    pub source_sheet_id: String,
    /// Original source identities, retained for Cut after a successful clipboard write.
    pub source_root_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardPastePlan {
    /// The complete replacement for the selected destination sheet.
    pub sheet: Sheet,
    /// Only keys absent from the destination resource table are returned.
    pub resources: HashMap<String, String>,
    /// The complete final manifest, including untouched destination metadata.
    pub manifest: HashMap<String, Value>,
    pub inserted_root_ids: Vec<String>,
}

#[cfg(test)]
#[path = "clipboard/selection_tests.rs"]
mod selection_tests;
