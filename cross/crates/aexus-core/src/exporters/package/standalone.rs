use anyhow::Result;
use rusqlite::{Connection, OptionalExtension};
use serde_json::{json, Value};

mod import;
mod references;
mod snapshot;
mod writer;

pub(super) use import::{import, json_zip};
pub(super) use references::{fingerprint, resolve_references};
pub(super) use writer::export;

const DOCUMENT_NOTEBOOK_SCHEMA: &str = "com.aexus.reader.document-notebook.v1";
const COCOA_UNIX_EPOCH_SECONDS: f64 = 978_307_200.0;

fn setting(conn: &Connection, k: &str) -> Result<Option<String>> {
    Ok(conn
        .query_row("SELECT value FROM app_kv WHERE key=?", [k], |r| r.get(0))
        .optional()?)
}

// Swift Codable dates use seconds since 2001; the cross-platform payloads use Unix milliseconds.
fn map_dates(value: &mut Value, convert: fn(f64) -> f64) {
    match value {
        Value::Array(items) => {
            for item in items {
                map_dates(item, convert);
            }
        }
        Value::Object(fields) => {
            for (key, item) in fields {
                match key.as_str() {
                    "createdAt" | "updatedAt" | "lastOpenedAt" | "lastReviewedAt" | "dueAt" | "reviewedAt" => {
                        if let Some(date) = item.as_f64() { *item = json!(convert(date)); }
                    }
                    _ => map_dates(item, convert),
                }
            }
        }
        _ => {}
    }
}
