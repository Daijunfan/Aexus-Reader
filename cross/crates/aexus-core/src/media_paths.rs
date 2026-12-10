use anyhow::Result;
use serde_json::Value;

const PATH_FIELDS: &[&str] = &[
    "filePath",
    "originalFilePath",
    "basePDFPath",
    "basePdfPath",
    "coverImagePath",
    "imagePath",
    "mediaPath",
    "audioPath",
];

pub(crate) fn walk_paths(
    value: &mut Value,
    map: &mut impl FnMut(&str, &str) -> Result<String>,
) -> Result<bool> {
    map_paths(value, PATH_FIELDS, map)
}

/// Visits nonempty string paths in the selected fields. Callers own path handling.
pub(crate) fn map_paths(
    value: &mut Value,
    fields: &[&str],
    map: &mut impl FnMut(&str, &str) -> Result<String>,
) -> Result<bool> {
    let mut changed = false;
    match value {
        Value::Object(obj) => {
            for (k, value) in obj {
                if fields.contains(&k.as_str()) {
                    if let Some(s) = value.as_str().filter(|s| !s.is_empty()) {
                        let new = map(k, s)?;
                        if new != s {
                            *value = Value::String(new);
                            changed = true;
                        }
                    }
                } else {
                    changed |= map_paths(value, fields, map)?;
                }
            }
        }
        Value::Array(items) => {
            for item in items {
                changed |= map_paths(item, fields, map)?;
            }
        }
        _ => (),
    }
    Ok(changed)
}
