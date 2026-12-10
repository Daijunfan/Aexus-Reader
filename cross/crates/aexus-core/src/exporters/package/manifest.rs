//! Portable package fields, names, timestamps, and content digests.

use anyhow::{anyhow, Result};
use chrono::{DateTime, SecondsFormat, Utc};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::fs::File;
use std::io;
use std::path::Path;

pub(super) fn string<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| anyhow!("学习包字段无效 {key}"))
}
pub(super) fn array<'a>(v: &'a Value, key: &str) -> Result<&'a [Value]> {
    match v.get(key) {
        Some(Value::Array(a)) => Ok(a),
        None | Some(Value::Null) => Ok(&[]),
        _ => Err(anyhow!("无效的学习包数组 {key}")),
    }
}
pub(super) fn hash(b: &[u8]) -> String {
    hex::encode(Sha256::digest(b))
}
pub(super) fn digest_file(p: &Path) -> Result<String> {
    let mut s = Sha256::new();
    io::copy(&mut File::open(p)?, &mut s)?;
    Ok(hex::encode(s.finalize()))
}
pub(super) fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.split('/').all(|part| {
            let base = part.split('.').next().unwrap_or("").to_ascii_uppercase();
            !part.is_empty()
                && part != "."
                && part != ".."
                && !part.ends_with([' ', '.'])
                && !part
                    .chars()
                    .any(|c| c.is_control() || "<>:\"\\|?*".contains(c))
                && !matches!(
                    base.as_str(),
                    "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$"
                )
                && !(base.len() == 4
                    && (base.starts_with("COM") || base.starts_with("LPT"))
                    && base.as_bytes()[3].is_ascii_digit())
        })
}
pub(super) fn dates(v: &mut Value, export: bool) -> Result<()> {
    match v {
        Value::Array(a) => {
            for value in a {
                dates(value, export)?;
            }
        }
        Value::Object(obj) => {
            for (key, value) in obj {
                if matches!(
                    key.as_str(),
                    "createdAt"
                        | "updatedAt"
                        | "lastOpenedAt"
                        | "lastReviewedAt"
                        | "dueAt"
                        | "reviewedAt"
                        | "lastReviewAt"
                ) {
                    if export {
                        if let Some(ms) = value.as_f64() {
                            *value = Value::String(
                                DateTime::<Utc>::from_timestamp_millis(ms as i64)
                                    .ok_or_else(|| anyhow!("日期越界"))?
                                    .to_rfc3339_opts(SecondsFormat::Secs, true),
                            );
                        }
                    } else if let Some(s) = value.as_str() {
                        *value = json!(DateTime::parse_from_rfc3339(s)?.timestamp_millis());
                    }
                } else {
                    dates(value, export)?;
                }
            }
        }
        _ => (),
    }
    Ok(())
}
