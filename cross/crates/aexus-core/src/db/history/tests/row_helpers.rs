use super::{capture, rows};
use crate::{models::now_millis, AexusDatabase};
use anyhow::{Context, Result};
use rusqlite::params;
use serde_json::{json, Value};

fn native_fixture() -> Result<(AexusDatabase, f64, String)> {
    let db = AexusDatabase::open_in_memory()?;
    let stamp = now_millis() + 30_000.125;
    let payload = r#"{"unknown":{"large":9223372036854775807,"keep":[1,null]}}"#.to_owned();
    db.with_transaction(|conn| {
        conn.execute(
            "INSERT INTO mindmap_nodes(id,study_set_id,sort_order,updated_at,payload_json)
             VALUES('native','study',?1,?2,?3)",
            params![i64::MAX, stamp, payload],
        )?;
        Ok(())
    })?;
    Ok((db, stamp, payload))
}

#[test]
fn exact_row_encoding_preserves_real_integer_and_payload_with_legacy_projection() -> Result<()> {
    let (db, stamp, payload) = native_fixture()?;
    let key = r#"{"id":"native"}"#;
    db.with_transaction(|conn| {
        let exact = rows::read(conn, "mindmap_nodes", key, rows::RowEncoding::Exact)?
            .context("missing exact row")?;
        let value: Value = serde_json::from_str(&exact)?;
        assert_eq!(value["sort_order"].as_i64(), Some(i64::MAX));
        assert_eq!(value["payload_json"], payload);
        let encoded = value["updated_at"]["$aexus_sql_real"].as_str().context("missing REAL carrier")?;
        assert_eq!(encoded.parse::<f64>()?.to_bits(), stamp.to_bits());

        let legacy = rows::read(conn, "mindmap_nodes", key, rows::RowEncoding::Legacy)?
            .context("missing legacy row")?;
        let original_projection: String = conn.query_row(
            "SELECT json_object('id',id,'study_set_id',study_set_id,'parent_id',parent_id,
             'sort_order',sort_order,'x',x,'y',y,'width',width,'height',height,
             'updated_at',updated_at,'payload_json',payload_json) FROM mindmap_nodes WHERE id='native'",
            [], |row| row.get(0),
        )?;
        assert_eq!(legacy, original_projection);
        conn.execute("UPDATE mindmap_nodes SET sort_order=0,updated_at=1,payload_json='{}' WHERE id='native'", [])?;
        assert!(!rows::guard(conn, "mindmap_nodes", key, Some(&exact), rows::RowEncoding::Exact)?);
        rows::restore(conn, "mindmap_nodes", key, Some(&value))?;
        let restored: (i64, f64, String) = conn.query_row(
            "SELECT sort_order,updated_at,payload_json FROM mindmap_nodes WHERE id='native'",
            [], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )?;
        assert_eq!(restored.0, i64::MAX);
        assert_eq!(restored.1.to_bits(), stamp.to_bits());
        assert_eq!(restored.2, payload);
        assert!(rows::guard(conn, "mindmap_nodes", key, Some(&exact), rows::RowEncoding::Exact)?);
        Ok(())
    })
}

fn cli_state(db: &AexusDatabase) -> Result<Value> {
    db.with_conn(|conn| {
        let collect = |sql: &str| -> Result<Vec<String>> {
            let mut query = conn.prepare(sql)?;
            let values = query.query_map([], |row| row.get::<_, String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(values)
        };
        Ok(json!({
            "entries": collect("SELECT json_object('seq',seq,'id',entry_id,'label',label,'undone',undone)
                FROM cli_history_entries ORDER BY seq")?,
            "rows": collect("SELECT json_object('rowid',rowid,'entry',entry_id,'table',table_name,
                'key',row_key,'before',before_row,'after',after_row) FROM cli_history_rows ORDER BY rowid")?,
            "context": collect("SELECT json_object('rowid',rowid,'id',entry_id,'label',label)
                FROM temp.cli_history_context ORDER BY rowid")?,
            "prior": collect("SELECT json_object('table',table_name,'payload',payload)
                FROM temp.cli_history_prior ORDER BY table_name")?
        }))
    })
}

#[test]
fn cli_pause_preserves_redo_context_and_restores_context_on_rollback() -> Result<()> {
    let (db, _, _) = native_fixture()?;
    db.enable_offline_history("Original")?;
    db.with_transaction(|conn| {
        conn.execute("UPDATE mindmap_nodes SET payload_json='{\"edited\":true}' WHERE id='native'", [])?;
        Ok(())
    })?;
    db.undo_offline()?;
    db.enable_offline_history("Pending CLI action")?;
    let before = cli_state(&db)?;
    assert_eq!(db.offline_history_status()?["redoCount"], 1);

    db.with_transaction(|conn| {
        let paused = capture::pause_cli(conn)?;
        conn.execute("INSERT INTO app_kv(key,value) VALUES('custom_toc.ui','[]')", [])?;
        capture::resume_cli(conn, paused)
    })?;
    assert_eq!(cli_state(&db)?, before);
    let error = db.with_transaction(|conn| -> Result<()> {
        let _paused = capture::pause_cli(conn)?;
        conn.execute("UPDATE app_kv SET value='[1]' WHERE key='custom_toc.ui'", [])?;
        anyhow::bail!("injected independent failure")
    }).expect_err("the independent transaction must fail");
    assert_eq!(error.to_string(), "injected independent failure");
    assert_eq!(cli_state(&db)?, before);
    db.with_conn(|conn| {
        let value: String = conn.query_row("SELECT value FROM app_kv WHERE key='custom_toc.ui'", [], |row| row.get(0))?;
        assert_eq!(value, "[]");
        Ok(())
    })?;
    assert_eq!(db.redo_offline()?["applied"], true);
    Ok(())
}
