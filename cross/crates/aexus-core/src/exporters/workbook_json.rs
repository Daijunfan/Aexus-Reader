use aexus_mind::Workbook;
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};

use super::native_json::{points, topic};
fn convert(value: &mut Value, native: bool) -> Result<()> {
    let sheets = value
        .get_mut("sheets")
        .and_then(Value::as_array_mut)
        .context("workbook has no sheets array")?;
    ensure!(!sheets.is_empty(), "workbook contains no sheets");
    for sheet in sheets {
        topic(
            sheet.get_mut("root").context("sheet missing root topic")?,
            native,
        )?;
        if let Some(f) = sheet.get_mut("floating").and_then(Value::as_array_mut) {
            for t in f {
                topic(t, native)?;
            }
        }
        if let Some(rs) = sheet.get_mut("relationships").and_then(Value::as_array_mut) {
            for r in rs {
                points(r, &["control1", "control2"], native)?;
            }
        }
    }
    Ok(())
}

pub fn read(bytes: &[u8]) -> Result<Workbook> {
    let mut json: Value = serde_json::from_slice(bytes).context("invalid workbook JSON")?;
    convert(&mut json, false)?;
    Ok(serde_json::from_value(json)?)
}
pub fn encode(book: &Workbook) -> Result<Vec<u8>> {
    let mut json = serde_json::to_value(book)?;
    if json.get("resources").is_none() {
        json["resources"] = json!({});
    }
    convert(&mut json, true)?;
    Ok(serde_json::to_vec_pretty(&json)?)
}

#[cfg(test)]
mod tests;
