use anyhow::{bail, ensure, Context, Result};
use serde_json::{Map, Value};
use std::collections::HashMap;

/// Resolve cross-format image references using only the supplied resource map.
/// A native Data string takes precedence over a same-named resource; object
/// descriptors carry explicit references and use exact resource matching first.
pub(super) fn prepare(
    topics: &mut [Value],
    resources: &HashMap<String, String>,
) -> Result<()> {
    for_each_topic(topics, |topic| {
        prepare_topic(topic, resources).context("invalid clipboard topic image")
    })
}

/// Swift omits nil Optional Data. Preserve that absence as an explicit clear
/// before cross-format archive references can be considered during re-encoding.
pub(super) fn preserve_nil(topics: &mut [Value]) -> Result<()> {
    for_each_topic(topics, |topic| {
        topic.as_object_mut().context("clipboard topic must be an object")?
            .entry("image").or_insert(Value::Null);
        Ok(())
    })
}

fn for_each_topic(
    topics: &mut [Value],
    mut visit: impl FnMut(&mut Value) -> Result<()>,
) -> Result<()> {
    let mut pending: Vec<_> = topics.iter_mut().collect();
    while let Some(topic) = pending.pop() {
        visit(topic)?;
        if let Some(children) = topic.get_mut("children").and_then(Value::as_array_mut) {
            pending.extend(children.iter_mut());
        }
    }
    Ok(())
}

fn prepare_topic(topic: &mut Value, resources: &HashMap<String, String>) -> Result<()> {
    let object = topic.as_object_mut().context("clipboard topic must be an object")?;
    let image = object.get("image").cloned();
    let encoded = match image {
        // Clearing an image must not revive an obsolete archive descriptor.
        Some(Value::Null) => return Ok(()),
        Some(Value::String(source)) => Some(inline_or_resource(&source, resources)?),
        Some(Value::Object(descriptor)) => {
            let source = descriptor
                .get("src")
                .and_then(Value::as_str)
                .context("image descriptor requires a string src")?;
            let encoded = reference_or_data(source, resources)?;
            merge_descriptor(object, descriptor)?;
            Some(encoded)
        }
        Some(_) => bail!("image must be native Data, an image descriptor, or null"),
        None => match object
            .get("extras")
            .and_then(|extras| extras.get("image"))
            .and_then(|descriptor| descriptor.get("src"))
        {
            Some(source) if !source.is_null() => Some(reference_or_data(
                source.as_str().context("extras.image.src must be a string")?,
                resources,
            )?),
            _ => None,
        },
    };
    if let Some(encoded) = encoded {
        object.insert("image".into(), Value::String(encoded));
    }
    Ok(())
}

fn merge_descriptor(topic: &mut Map<String, Value>, incoming: Map<String, Value>) -> Result<()> {
    let extras = topic
        .get_mut("extras")
        .and_then(Value::as_object_mut)
        .context("topic extras must be an object")?;
    let Some(existing) = extras.get_mut("image") else {
        extras.insert("image".into(), Value::Object(incoming));
        return Ok(());
    };
    let existing = existing
        .as_object_mut()
        .context("image descriptor conflicts with non-object extras.image")?;
    merge_missing(existing, incoming)
}

fn merge_missing(existing: &mut Map<String, Value>, incoming: Map<String, Value>) -> Result<()> {
    for (key, value) in incoming {
        match existing.get_mut(&key) {
            Some(previous) if previous == &value => {}
            Some(Value::Object(previous)) => {
                let Value::Object(value) = value else {
                    bail!("image descriptor field conflicts with extras.image: {key}");
                };
                merge_missing(previous, value)?;
            }
            Some(_) => bail!("image descriptor field conflicts with extras.image: {key}"),
            None => {
                existing.insert(key, value);
            }
        }
    }
    Ok(())
}

fn inline_or_resource(source: &str, resources: &HashMap<String, String>) -> Result<String> {
    if source.starts_with("data:") {
        return data_uri(source);
    }
    if !source.starts_with("xap:") {
        if let Ok(bytes) = aexus_mind::decode_resource(source) {
            return Ok(aexus_mind::encode_resource(&bytes));
        }
    }
    resource(source, resources)
}

fn reference_or_data(source: &str, resources: &HashMap<String, String>) -> Result<String> {
    if source.starts_with("data:") {
        return data_uri(source);
    }
    if let Some(encoded) = lookup_resource(source, resources) {
        return canonical_data(encoded).context("referenced image resource contains invalid base64");
    }
    // Older cross workbooks also store bare PNG/JPEG base64 in descriptors.
    // These are compatibility discriminators, not restrictions on native Data.
    if source.starts_with("iVBOR") || source.starts_with("/9j/") {
        return canonical_data(source).context("inline image descriptor contains invalid base64");
    }
    // A missing reference such as "data" must not silently become unrelated bytes.
    bail!("clipboard image resource is missing")
}

fn resource(source: &str, resources: &HashMap<String, String>) -> Result<String> {
    canonical_data(
        lookup_resource(source, resources).context("clipboard image resource is missing")?,
    )
    .context("referenced image resource contains invalid base64")
}

fn data_uri(source: &str) -> Result<String> {
    let (header, encoded) = source.split_once(',').context("invalid image data URI")?;
    ensure!(
        header.rsplit(';').next().is_some_and(|encoding| encoding.eq_ignore_ascii_case("base64")),
        "image data URI must contain base64 Data"
    );
    canonical_data(encoded).context("image data URI contains invalid base64")
}

fn canonical_data(encoded: &str) -> Result<String> {
    Ok(aexus_mind::encode_resource(&aexus_mind::decode_resource(encoded)?))
}

fn lookup_resource<'a>(source: &str, resources: &'a HashMap<String, String>) -> Option<&'a str> {
    let path = source.strip_prefix("xap:").unwrap_or(source);
    for candidate in [path, path.trim_start_matches('/')] {
        if let Some(value) = resources.get(candidate) {
            return Some(value);
        }
        if let Some(decoded) = percent_decode_once(candidate) {
            if let Some(value) = resources.get(&decoded) {
                return Some(value);
            }
        }
    }
    None
}

fn percent_decode_once(source: &str) -> Option<String> {
    let mut bytes = Vec::with_capacity(source.len());
    let mut remaining = source.as_bytes().iter().copied();
    while let Some(byte) = remaining.next() {
        if byte == b'%' {
            let high = char::from(remaining.next()?).to_digit(16)?;
            let low = char::from(remaining.next()?).to_digit(16)?;
            bytes.push(((high << 4) | low) as u8);
        } else {
            bytes.push(byte);
        }
    }
    String::from_utf8(bytes).ok()
}
