use super::{PreferenceCatalog, PreferenceDef, Rule};
use crate::AexusDatabase;
use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::collections::HashMap;

const SPEEDS: &[&str] = &["default", "slow", "fast", "very-fast"];

pub(super) fn native_speed(value: &str) -> Option<&'static str> {
    if let Some(s) = SPEEDS.iter().find(|s| s.eq_ignore_ascii_case(value.trim())) {
        return Some(*s);
    }
    match value.trim().parse::<f64>().ok()? {
        0.75 => Some("slow"),
        1.0 => Some("default"),
        1.2 => Some("fast"),
        1.4 => Some("very-fast"),
        _ => None,
    }
}

fn scalar(rule: &Rule, value: &str) -> Result<Value> {
    Ok(match rule {
        Rule::Bool => json!(value.parse::<bool>()?),
        Rule::Integer(..) => json!(value.parse::<i64>()?),
        Rule::Number(..) => json!(value.parse::<f64>()?),
        Rule::Choice(_) | Rule::UrlTemplate | Rule::OcrLanguages | Rule::Text(_) | Rule::JsonArray => json!(value),
    })
}

impl PreferenceCatalog {
    /// Native typed settings read from one SQLite snapshot, retaining the stored text and revision.
    pub fn records(db: &AexusDatabase) -> Result<Vec<Value>> {
        db.with_conn(|conn| Self::records_in(conn))
    }

    /// Read the exact stored values and revisions visible to the caller's transaction.
    pub fn records_in(conn: &rusqlite::Connection) -> Result<Vec<Value>> {
        let mut keys = Vec::with_capacity(Self::ALL.len() * 3);
        for def in Self::ALL {
            keys.push(def.key.to_owned());
            keys.push(
                Self::storage_key(def.key)
                    .context("missing settings storage key")?
                    .into(),
            );
            keys.push(format!("settings.revision.{}", def.key));
        }
        let slots = vec!["?"; keys.len()].join(",");
        let mut stmt = conn.prepare_cached(&format!(
            "SELECT key,value FROM app_kv WHERE key IN ({slots})"
        ))?;
        let rows = stmt.query_map(rusqlite::params_from_iter(keys.iter()), |r| {
            Ok((r.get(0)?, r.get(1)?))
        })?;
        let values = rows.collect::<rusqlite::Result<HashMap<String, String>>>()?;
        Self::ALL
            .iter()
            .map(|def| Self::record_from(def, &values))
            .collect()
    }

    fn record_from(def: &PreferenceDef, values: &HashMap<String, String>) -> Result<Value> {
        let storage = Self::storage_key(def.key).context("missing settings storage key")?;
        let speed = def.key == "review.speech.speed";
        let rule = if speed {
            Rule::Choice(SPEEDS)
        } else {
            Self::rule(def.key).context("missing setting rule")?
        };
        let default = scalar(&rule, if speed { "default" } else { def.default_value })?;
        let raw = values.get(storage).or_else(|| values.get(def.key));
        let normalized = raw.and_then(|value| {
            if speed {
                native_speed(value).map(str::to_owned)
            } else {
                Self::validate(def.key, value).ok()
            }
        });
        let clamped = if normalized.is_none() && def.key == "review.desired-retention" {
            raw.and_then(|s| Self::read_value(def.key, s))
        } else {
            None
        };
        let (value, source) = match (normalized, clamped, raw) {
            (Some(v), _, _) => (scalar(&rule, &v)?, "stored"),
            (_, Some(v), _) => (scalar(&rule, &v)?, "clamped"),
            (_, _, Some(_)) => (default.clone(), "default-invalid"),
            _ => (default.clone(), "default"),
        };
        let (kind, choices) = match &rule {
            Rule::Bool => ("boolean", &[][..]),
            Rule::Integer(..) => ("integer", &[][..]),
            Rule::Number(..) => ("number", &[][..]),
            Rule::Choice(list) => ("choice", *list),
            Rule::UrlTemplate | Rule::OcrLanguages | Rule::Text(_) | Rule::JsonArray => ("text", &[][..]),
        };
        let mut out = json!({"key":def.key,"storageKey":storage,"category":def.category,"type":kind,"value":value,"defaultValue":default,"choices":choices,"source":source});
        match rule {
            Rule::Integer(low, high) => {
                out["minimum"] = json!(low);
                out["maximum"] = json!(high);
            }
            Rule::Number(low, high) => {
                out["minimum"] = json!(low);
                out["maximum"] = json!(high);
            }
            _ => {}
        }
        if let Some(s) = raw {
            out["storedValue"] = json!(s);
        }
        if let Some(s) = values.get(&format!("settings.revision.{}", def.key)) {
            out["revision"] = json!(s);
        }
        Ok(out)
    }
}
