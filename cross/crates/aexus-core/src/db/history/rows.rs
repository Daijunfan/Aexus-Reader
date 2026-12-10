use super::{toc_settings, TABLES};
use anyhow::{ensure, Context, Result};
use rusqlite::{params_from_iter, types::Value as SqlValue, Connection, OptionalExtension};
use serde_json::Value;
use std::collections::BTreeMap;

const REAL: &str = "$aexus_sql_real";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(in crate::db) enum RowEncoding {
    /// Preserve the representation used by existing persisted CLI history.
    Legacy,
    /// Keep REAL values out of SQLite's 15-digit JSON number serialization.
    Exact,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(in crate::db) struct RowChange {
    pub ordinal: i64,
    pub table: String,
    pub key: String,
    pub before: Option<String>,
    pub after: Option<String>,
}

pub(super) struct Columns {
    pub all: Vec<String>,
    pub keys: Vec<String>,
}

pub(super) fn columns(conn: &Connection, table: &str) -> Result<Columns> {
    ensure!(TABLES.contains(&table) || table == toc_settings::TABLE, "无效的历史记录表");
    let mut query = conn.prepare("SELECT name,pk FROM pragma_table_info(?1) ORDER BY cid")?;
    let mut keys = BTreeMap::new();
    let mut all = Vec::new();
    for row in query.query_map([table], |row| Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?)))? {
        let (name, order) = row?;
        ensure!(name.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_'), "不支持的历史记录列名");
        if order > 0 { keys.insert(order, name.clone()); }
        all.push(name);
    }
    ensure!(!keys.is_empty(), "历史记录表缺少主键 {table}");
    Ok(Columns { all, keys: keys.into_values().collect() })
}

pub(super) fn object(columns: &[String], prefix: &str, encoding: RowEncoding) -> String {
    let fields = columns.iter().map(|column| {
        let value = format!("{prefix}\"{column}\"");
        let value = match encoding {
            RowEncoding::Legacy => value,
            // json() restores JSON_SUBTYPE after CASE, so the outer object receives a
            // real carrier or the original scalar, never a doubly quoted JSON string.
            // Payload columns remain TEXT. Only actual SQLite REAL scalars use a carrier.
            RowEncoding::Exact => format!(
                "json(CASE typeof({value}) WHEN 'real' THEN json_object('{REAL}',printf('%!.17g',{value})) ELSE json_quote({value}) END)"
            ),
        };
        format!("'{column}',{value}")
    }).collect::<Vec<_>>().join(",");
    format!("json_object({fields})")
}

fn filter(columns: &Columns) -> String {
    columns.keys.iter().map(|column| format!("\"{column}\" IS json_extract(?1,'$.{column}')"))
        .collect::<Vec<_>>().join(" AND ")
}

pub(in crate::db) fn read(
    conn: &Connection, table: &str, key: &str, encoding: RowEncoding,
) -> Result<Option<String>> {
    let columns = columns(conn, table)?;
    Ok(conn.query_row(
        &format!("SELECT {} FROM {table} WHERE {}", object(&columns.all, "", encoding), filter(&columns)),
        [key], |row| row.get(0),
    ).optional()?)
}

pub(in crate::db) fn guard(
    conn: &Connection, table: &str, key: &str, expected: Option<&str>, encoding: RowEncoding,
) -> Result<bool> {
    Ok(read(conn, table, key, encoding)?.as_deref() == expected)
}

/// Apply a previously guarded row. Revision and scope policies belong to the caller.
pub(in crate::db) fn restore(
    conn: &Connection, table: &str, key: &str, destination: Option<&Value>,
) -> Result<()> {
    let columns = columns(conn, table)?;
    if let Some(destination) = destination {
        let values = columns.all.iter().map(|column| scalar(&destination[column])).collect::<Result<Vec<_>>>()?;
        let fields = columns.all.iter().map(|column| format!("\"{column}\"")).collect::<Vec<_>>().join(",");
        let placeholders = vec!["?"; columns.all.len()].join(",");
        conn.execute(
            &format!("INSERT OR REPLACE INTO {table} ({fields}) VALUES ({placeholders})"),
            params_from_iter(values),
        )?;
    } else {
        conn.execute(&format!("DELETE FROM {table} WHERE {}", filter(&columns)), [key])?;
    }
    Ok(())
}

fn scalar(value: &Value) -> Result<SqlValue> {
    Ok(match value {
        Value::Null => SqlValue::Null,
        Value::String(value) => SqlValue::Text(value.clone()),
        Value::Number(value) if value.is_i64() => SqlValue::Integer(value.as_i64().context("无效的整数")?),
        Value::Number(value) => SqlValue::Real(value.as_f64().context("无效的实数")?),
        Value::Object(fields) if fields.len() == 1 && fields.contains_key(REAL) => {
            // Parsing the decimal string directly also avoids serde_json's optional
            // float-roundtrip parser changing the last bit of an indexed native REAL.
            let value = fields[REAL].as_str().context("无效的历史实数")?
                .parse::<f64>().context("无效的历史实数")?;
            ensure!(value.is_finite(), "历史实数必须为有限值");
            SqlValue::Real(value)
        }
        _ => anyhow::bail!("无法恢复非标量 SQLite 字段"),
    })
}
