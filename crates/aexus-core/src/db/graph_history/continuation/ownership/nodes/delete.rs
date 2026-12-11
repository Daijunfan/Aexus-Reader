use super::{at, native_conflict, DETAILS};
use anyhow::Result;
use serde_json::Value;

const OWNED: &str = "aexus.margin.richCardCreated";

/// Only these rows are actually deleted by rich_cards::mirror. An incomplete
/// descriptor cannot prove their full native preimage: reject rather than infer
/// geometry, parentage, neighbor lists or newly added vendor fields from defaults.
pub(super) fn guard(current: &Value, native: &Value, id: &str) -> Result<()> {
    let owned = native.get(OWNED).is_some_and(|value| match value {
        Value::Bool(value) => *value,
        Value::Number(value) => value.as_f64() == Some(1.0),
        _ => false,
    });
    if !owned { return Ok(()); }
    let expected = at(current, &["extras", DETAILS]).and_then(Value::as_object)
        .ok_or_else(|| native_conflict("mindmap_nodes", id))?;
    let actual = native.as_object().ok_or_else(|| native_conflict("mindmap_nodes", id))?;
    // Compare both directions: an independently removed native extension matters
    // just as much as an added one. Only the private ownership flag and writer clock
    // are absent from the user's business preimage.
    for key in actual.keys().chain(expected.keys()) {
        if key != OWNED && key != "updatedAt" && expected.get(key) != actual.get(key) {
            return Err(native_conflict("mindmap_nodes", id));
        }
    }
    Ok(())
}
