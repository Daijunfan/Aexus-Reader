//! Native integer projection for the known workbook topic tree only.
use anyhow::{Context, Result};
use serde_json::Value;

/// Convert this topic's task without inspecting any extension or vendor objects.
pub(super) fn topic(value: &mut Value) -> Result<()> {
    if let Some(task) = value.get_mut("task") {
        aexus_mind::restore_native_task_progress(task).context("invalid native topic task progress")?;
    }
    Ok(())
}

fn tree(value: &mut Value) -> Result<()> {
    let mut pending = vec![value];
    while let Some(value) = pending.pop() {
        topic(value)?;
        if let Some(children) = value.get_mut("children").and_then(Value::as_array_mut) {
            pending.extend(children);
        }
    }
    Ok(())
}

/// Raw package workbooks retain unknown fields and their existing point encoding.
pub(in crate::exporters) fn workbook(value: &mut Value) -> Result<()> {
    if value.is_null() {
        return Ok(());
    }
    let sheets = value.get_mut("sheets").and_then(Value::as_array_mut)
        .context("workbook has no sheets array")?;
    for sheet in sheets {
        tree(sheet.get_mut("root").context("sheet missing root topic")?)?;
        if let Some(floating) = sheet.get_mut("floating").and_then(Value::as_array_mut) {
            for topic in floating {
                tree(topic)?;
            }
        }
    }
    Ok(())
}
