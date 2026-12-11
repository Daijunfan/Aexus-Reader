//! Validate model values before serde conversion and native wire values before import.

mod graph;
mod schema;
mod typed;

use super::NativeClipboardSelection;
use anyhow::Result;
use serde_json::Value;

pub(super) fn typed(selection: &NativeClipboardSelection) -> Result<()> {
    typed::validate(selection)
}

/// Check every supplied definition before redundant selection roots are removed.
pub(super) fn native(value: &Value) -> Result<()> {
    schema::validate(value)
}

/// Check the final forest after native root-selection normalization.
pub(super) fn graph(value: &Value) -> Result<()> {
    graph::validate(value)
}
