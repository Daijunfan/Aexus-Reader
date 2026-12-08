use aexus_mind::Workbook;
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};

// Swift's CGPoint Codable representation is [x,y]. Limit adaptation to those
// fields in the native data model so arbitrary extras/metadata are untouched.
fn points(value: &mut Value, keys: &[&str], native: bool) -> Result<()> {
    for &key in keys {
        let Some(point) = value.get_mut(key).filter(|v| !v.is_null()) else {
            continue;
        };
        if native {
            if let Some(obj) = point.as_object() {
                let x = obj
                    .get("x")
                    .and_then(Value::as_f64)
                    .context("invalid point x")?;
                let y = obj
                    .get("y")
                    .and_then(Value::as_f64)
                    .context("invalid point y")?;
                *point = json!([x, y]);
            }
        } else if let Some(pair) = point.as_array() {
            ensure!(
                pair.len() == 2 && pair.iter().all(Value::is_number),
                "invalid native point"
            );
            *point = json!({"x":pair[0],"y":pair[1]});
        }
    }
    Ok(())
}

fn topic(t: &mut Value, native: bool) -> Result<()> {
    points(t, &["position", "calloutOffset"], native)?;
    if let Some(children) = t.get_mut("children").and_then(Value::as_array_mut) {
        for child in children {
            topic(child, native)?;
        }
    }
    Ok(())
}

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
