//! Compare JSON fragments without converting unknown numeric tokens to floats.
use anyhow::{ensure, Context, Result};
use serde::de::IgnoredAny;
use std::collections::BTreeMap;

pub(super) fn object(raw: &str) -> Result<BTreeMap<String, &str>> {
    serde_json::from_str::<IgnoredAny>(raw)?;
    let mut body = raw.trim().strip_prefix('{').and_then(|s| s.strip_suffix('}'))
        .context("Study metadata must be an object")?.trim();
    let mut fields = BTreeMap::new();
    while !body.is_empty() {
        let key: String = serde_json::from_str(take(&mut body)?)?;
        body = body.trim_start().strip_prefix(':').context("Missing metadata separator")?;
        let value = take(&mut body)?;
        ensure!(fields.insert(key, value).is_none(), "Duplicate Study metadata key");
        body = next(body)?;
    }
    Ok(fields)
}

pub(super) fn array(raw: &str) -> Result<Vec<&str>> {
    serde_json::from_str::<IgnoredAny>(raw)?;
    let mut body = raw.trim().strip_prefix('[').and_then(|s| s.strip_suffix(']'))
        .context("Study metadata must be an array")?.trim();
    let mut values = Vec::new();
    while !body.is_empty() {
        values.push(take(&mut body)?);
        body = next(body)?;
    }
    Ok(values)
}

fn take<'a>(input: &mut &'a str) -> Result<&'a str> {
    let raw = (*input).trim_start();
    let mut stream = serde_json::Deserializer::from_str(raw).into_iter::<IgnoredAny>();
    stream.next().transpose()?.context("Missing Study metadata value")?;
    let end = stream.byte_offset();
    *input = &raw[end..];
    Ok(&raw[..end])
}

fn next(body: &str) -> Result<&str> {
    let body = body.trim_start();
    if body.is_empty() { return Ok(body); }
    body.strip_prefix(',').map(str::trim_start).context("Missing metadata comma")
}

pub(super) fn same_except(left: &str, right: &str, known: &[&str]) -> Result<bool> {
    let mut left = object(left)?;
    let mut right = object(right)?;
    for key in known { left.remove(*key); right.remove(*key); }
    maps_equal(&left, &right, 0)
}

fn maps_equal(
    left: &BTreeMap<String, &str>, right: &BTreeMap<String, &str>, depth: usize,
) -> Result<bool> {
    if left.len() != right.len() { return Ok(false); }
    for (key, value) in left {
        let Some(other) = right.get(key) else { return Ok(false); };
        if !same(value, other, depth + 1)? { return Ok(false); }
    }
    Ok(true)
}

fn same(left: &str, right: &str, depth: usize) -> Result<bool> {
    ensure!(depth < 128, "Study metadata is too deeply nested");
    let (left, right) = (left.trim(), right.trim());
    match (left.as_bytes().first(), right.as_bytes().first()) {
        (Some(b'{'), Some(b'{')) => maps_equal(&object(left)?, &object(right)?, depth),
        (Some(b'['), Some(b'[')) => {
            let (left, right) = (array(left)?, array(right)?);
            if left.len() != right.len() { return Ok(false); }
            for (a, b) in left.into_iter().zip(right) {
                if !same(a, b, depth + 1)? { return Ok(false); }
            }
            Ok(true)
        }
        (Some(b'"'), Some(b'"')) => Ok(
            serde_json::from_str::<String>(left)? == serde_json::from_str::<String>(right)?
        ),
        // Different spellings of an unknown number are not normalized into permission.
        _ => Ok(left == right),
    }
}

pub(super) fn encode_object(fields: &BTreeMap<String, String>) -> Result<String> {
    let fields = fields.iter().map(|(key, value)| {
        Ok(format!("{}:{value}", serde_json::to_string(key)?))
    }).collect::<Result<Vec<_>>>()?;
    Ok(format!("{{{}}}", fields.join(",")))
}
