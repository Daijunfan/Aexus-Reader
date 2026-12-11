use super::schema::identifier;
use anyhow::{ensure, Context, Result};
use serde_json::Value;
use std::collections::HashSet;
use uuid::Uuid;

fn array<'a>(value: &'a Value, field: &str) -> Result<&'a [Value]> {
    value.get(field).and_then(Value::as_array).map(Vec::as_slice)
        .with_context(|| format!("clipboard {field} must be an array"))
}

fn id(value: &Value, field: &str) -> Result<Uuid> {
    let raw = value.get(field).and_then(Value::as_str)
        .with_context(|| format!("clipboard {field} must be a UUID string"))?;
    identifier(raw, field)
}

fn reference(value: &Value, topics: &HashSet<Uuid>, path: &str) -> Result<()> {
    let raw = value.as_str().with_context(|| format!("{path} must be a UUID string"))?;
    let id = identifier(raw, path)?;
    ensure!(topics.contains(&id), "{path} references a topic outside the clipboard forest");
    Ok(())
}

pub(super) fn validate(value: &Value) -> Result<()> {
    let roots = array(value, "topics")?;
    ensure!(!roots.is_empty(), "clipboard topics must not be empty");
    let mut pending: Vec<_> = roots.iter().collect();
    let mut topics = HashSet::new();
    while let Some(topic) = pending.pop() {
        let id = id(topic, "id")?;
        ensure!(topics.insert(id), "duplicate clipboard topic UUID {id}");
        pending.extend(array(topic, "children")?);
    }
    for (kind, members) in [
        ("relationships", None),
        ("boundaries", Some("topics")),
        ("summaries", Some("topics")),
    ] {
        // Native annotations have independent identity namespaces.
        let mut identities = HashSet::new();
        for annotation in array(value, kind)? {
            let id = id(annotation, "id")?;
            ensure!(identities.insert(id), "duplicate clipboard {kind} UUID {id}");
            if let Some(field) = members {
                for value in array(annotation, field)? {
                    reference(value, &topics, kind)?;
                }
            } else {
                for endpoint in ["source", "target"] {
                    let value = annotation.get(endpoint).context("relationship is missing an endpoint")?;
                    reference(value, &topics, endpoint)?;
                }
            }
        }
    }
    Ok(())
}
