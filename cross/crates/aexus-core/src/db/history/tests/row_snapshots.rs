use super::{fixture, state};
use anyhow::Result;
use rusqlite::{params, Connection};
use serde_json::{json, Value};
use std::path::Path;

fn recorded_row(conn: &Connection, id: &str) -> Result<(String, String)> {
    Ok(conn.query_row(
        "SELECT before_row,after_row FROM cli_history_rows
         WHERE table_name='documents' AND json_extract(row_key,'$.id')=?1",
        [id],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?)
}

fn assert_stored_snapshot(conn: &Connection, id: &str, original_payload: &str) -> Result<()> {
    let (before, after) = recorded_row(conn, id)?;
    let before: Value = serde_json::from_str(&before)?;
    let after: Value = serde_json::from_str(&after)?;
    let (payload, updated_at, title): (String, f64, String) = conn.query_row(
        "SELECT payload_json,updated_at,title FROM documents WHERE id=?1",
        [id],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
    )?;
    assert_eq!(before["payload_json"].as_str(), Some(original_payload));
    assert_eq!(after["payload_json"].as_str(), Some(payload.as_str()));
    assert_eq!(after["updated_at"].as_f64(), Some(updated_at));
    assert_eq!(after["title"].as_str(), Some(title.as_str()));
    Ok(())
}

#[test]
fn json_expression_updates_record_stored_text_and_accumulate_one_entry() -> Result<()> {
    let (db, document) = fixture(Path::new("not-opened.pdf"))?;
    let before = state(&db, &document.id)?;
    db.enable_offline_history("Update JSON twice")?;
    db.with_transaction(|conn| {
        // The title's TEXT and timestamp's REAL affinity also apply before capture.
        conn.execute(
            "UPDATE documents SET title=2000,updated_at='2000',
             payload_json=json_set(payload_json,'$.title','2000',
             '$.updatedAt',2000,'$.vendor',json_object('step',1)) WHERE id=?1",
            [&document.id],
        )?;
        assert_stored_snapshot(conn, &document.id, &before.payload)?;
        conn.execute(
            "UPDATE documents SET updated_at='3000',
             payload_json=json_set(payload_json,'$.updatedAt',3000,
             '$.vendor.step',2) WHERE id=?1",
            [&document.id],
        )?;
        assert_stored_snapshot(conn, &document.id, &before.payload)
    })?;
    let after = state(&db, &document.id)?;
    assert_ne!(after, before);
    assert_eq!(db.offline_history_status()?["undoCount"], 1);
    assert_eq!(db.undo_offline()?["applied"], true);
    assert_eq!(state(&db, &document.id)?, before);
    assert_eq!(db.redo_offline()?["applied"], true);
    assert_eq!(state(&db, &document.id)?, after);
    Ok(())
}

#[test]
fn json_expression_replace_preserves_exact_preimage_and_stored_afterimage() -> Result<()> {
    let (db, document) = fixture(Path::new("not-opened.pdf"))?;
    let original = state(&db, &document.id)?;
    db.with_transaction(|conn| {
        conn.execute(
            "UPDATE documents SET payload_json=?1 WHERE id=?2",
            params![format!("\n {} \t", original.payload), document.id],
        )?;
        Ok(())
    })?;
    let before = state(&db, &document.id)?;
    db.enable_offline_history("Replace JSON document")?;
    db.with_transaction(|conn| {
        conn.execute(
            "INSERT OR REPLACE INTO documents
             (id,folder_id,title,file_path,format,is_trashed,updated_at,payload_json)
             SELECT id,folder_id,title,file_path,format,is_trashed,'2500',
             json_set(payload_json,'$.updatedAt',2500,'$.vendor',json_object('kept',json('true')))
             FROM documents WHERE id=?1",
            [&document.id],
        )?;
        assert_stored_snapshot(conn, &document.id, &before.payload)
    })?;
    let after = state(&db, &document.id)?;
    assert_ne!(after.payload, before.payload);
    assert_eq!(db.offline_history_status()?["undoCount"], 1);
    assert_eq!(db.undo_offline()?["applied"], true);
    assert_eq!(state(&db, &document.id)?, before);
    assert_eq!(db.redo_offline()?["applied"], true);
    assert_eq!(state(&db, &document.id)?, after);
    Ok(())
}

#[test]
fn unrecorded_raw_json_changes_still_conflict_without_moving_history() -> Result<()> {
    for whitespace_only in [true, false] {
        let (db, document) = fixture(Path::new("not-opened.pdf"))?;
        db.enable_offline_history("Recorded JSON edit")?;
        db.with_transaction(|conn| {
            conn.execute(
                "UPDATE documents SET updated_at=2000,
                 payload_json=json_set(payload_json,'$.updatedAt',2000) WHERE id=?1",
                [&document.id],
            )?;
            Ok(())
        })?;
        let recorded = state(&db, &document.id)?;
        let raw = if whitespace_only {
            let raw = format!("\n {} \t", recorded.payload);
            assert_eq!(
                serde_json::from_str::<Value>(&raw)?,
                serde_json::from_str::<Value>(&recorded.payload)?,
            );
            raw
        } else {
            let mut payload: Value = serde_json::from_str(&recorded.payload)?;
            payload["unrecordedVendorField"] = json!({"keep": true});
            serde_json::to_string(&payload)?
        };
        assert_ne!(raw, recorded.payload);
        db.with_transaction(|conn| {
            // This committed write belongs to an unrecorded operation.
            conn.execute("DELETE FROM cli_history_context", [])?;
            conn.execute(
                "UPDATE documents SET payload_json=?1 WHERE id=?2",
                params![raw, document.id],
            )?;
            Ok(())
        })?;
        let concurrent = state(&db, &document.id)?;
        let stack = db.offline_history_status()?;
        let history = db.with_conn(|conn| recorded_row(conn, &document.id))?;
        let error = db.undo_offline().expect_err("raw document changes must conflict");
        assert_eq!(
            error.to_string(),
            "撤销冲突：documents 中的记录已由其他操作修改，操作历史保持不变",
        );
        assert_eq!(state(&db, &document.id)?, concurrent);
        assert_eq!(db.offline_history_status()?, stack);
        assert_eq!(db.with_conn(|conn| recorded_row(conn, &document.id))?, history);
    }
    Ok(())
}
