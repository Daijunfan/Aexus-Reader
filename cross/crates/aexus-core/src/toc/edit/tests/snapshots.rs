use super::{fixture, item};
use super::super::{capture_toc_snapshot, TocConflict, CONFLICT};
use crate::models::DocumentFormat;
use anyhow::Result;
use serde_json::json;

#[test]
fn captured_outline_guard_validates_in_the_callers_transaction() -> Result<()> {
    let (db, document) = fixture(DocumentFormat::Pdf)?;
    let key = format!("virtual_toc.v1.{}", document.id);
    let original = json!({"version": 1, "items": [item("captured", 1)]}).to_string();
    db.set_kv(&key, &original)?;
    let snapshot = capture_toc_snapshot(&db, &document.id)?;
    assert_eq!(snapshot.document().id, document.id);
    assert_eq!(snapshot.items()[0].id, "captured");

    let error = db.with_conn(|conn| snapshot.check_in(conn)).expect_err("transaction required");
    assert_eq!(error.to_string(), "目录快照校验必须在事务中执行");
    assert!(error.downcast_ref::<TocConflict>().is_none());
    db.set_kv(&key, &json!({"version": 1, "items": [item("interleaved", 2)]}).to_string())?;
    let error = db.with_transaction(|conn| snapshot.check_in(conn)).expect_err("changed setting");
    assert_eq!(error.to_string(), CONFLICT);
    assert!(error.downcast_ref::<TocConflict>().is_some());
    assert_eq!(snapshot.items()[0].id, "captured");

    // Restore A after B. The guard still accompanies the tree resolved from A;
    // no second settings read can substitute the interleaved B tree.
    db.set_kv(&key, &original)?;
    db.with_transaction(|conn| {
        snapshot.check_in(conn)?;
        conn.execute(
            "INSERT INTO app_kv(key,value) VALUES('toc-import-marker','validated')",
            [],
        )?;
        Ok(())
    })?;
    assert_eq!(db.get_kv("toc-import-marker")?.as_deref(), Some("validated"));
    assert_eq!(snapshot.items()[0].id, "captured");
    Ok(())
}
