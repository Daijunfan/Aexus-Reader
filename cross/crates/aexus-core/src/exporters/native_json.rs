use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};

mod tasks;
pub(super) use tasks::workbook as restore_workbook_tasks;

// Swift's CGPoint Codable representation is [x,y]. Limit adaptation to those
// fields in the native data model so arbitrary extras/metadata are untouched.
pub(super) fn points(value: &mut Value, keys: &[&str], native: bool) -> Result<()> {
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

pub(super) fn topic(t: &mut Value, native: bool) -> Result<()> {
    if native { tasks::topic(t)?; }
    points(t, &["position", "calloutOffset"], native)?;
    if let Some(children) = t.get_mut("children").and_then(Value::as_array_mut) {
        for child in children {
            topic(child, native)?;
        }
    }
    Ok(())
}

