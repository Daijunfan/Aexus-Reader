//! Only outline workspace state participates in offline document undo.
use anyhow::{ensure, Context, Result};
use rusqlite::Connection;
use serde_json::Value;

pub(super) const TABLE: &str = "app_kv";
const PREFIXES: &[&str] = &["custom_toc.", "virtual_toc.v1."];

pub(super) fn scope(table: &str, row: &str) -> String {
    if table != TABLE {
        return "1".into();
    }
    let predicates = PREFIXES.iter().map(|prefix| {
        // GLOB keeps underscores literal; LIKE would also match unrelated keys.
        format!("{row}\"key\" GLOB '{prefix}*'")
    }).collect::<Vec<_>>().join(" OR ");
    format!("({predicates})")
}

pub(super) fn prevent_key_renames(conn: &Connection) -> Result<()> {
    let old = scope(TABLE, "OLD.");
    let new = scope(TABLE, "NEW.");
    // Public setting mutations preserve keys or delete/insert explicitly. Reject
    // a partial namespace move while recording instead of emitting an invalid row.
    conn.execute_batch(&format!(
        "CREATE TEMP TRIGGER IF NOT EXISTS cli_toc_key_rename BEFORE UPDATE OF key ON main.app_kv
         WHEN EXISTS(SELECT 1 FROM cli_history_context) AND OLD.key IS NOT NEW.key
          AND ({old} OR {new})
         BEGIN SELECT RAISE(ABORT,'offline history cannot rename outline setting keys'); END;"
    ))?;
    Ok(())
}

pub(super) fn validate_change(
    table: &str,
    key_json: &str,
    before: Option<&str>,
    after: Option<&str>,
) -> Result<()> {
    if table != TABLE {
        return Ok(());
    }
    let key: Value = serde_json::from_str(key_json)?;
    let key = key.get("key").and_then(Value::as_str).context("目录历史记录缺少设置键")?;
    ensure!(
        PREFIXES.iter().any(|prefix| key.starts_with(*prefix)),
        "历史记录不能恢复非目录设置"
    );
    for raw in [before, after].into_iter().flatten() {
        let row: Value = serde_json::from_str(raw)?;
        ensure!(
            row.get("key").and_then(Value::as_str) == Some(key),
            "目录历史记录设置键不一致"
        );
    }
    Ok(())
}
