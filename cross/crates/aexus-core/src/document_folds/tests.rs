use super::{capture_fold_snapshot, remove_fold, upsert_fold, FoldConflict, FoldEditGuard};
use crate::models::{AexusDocument, DocumentFormat, PdfReadingFold, PdfReadingFoldBand};
use crate::AexusDatabase;
use anyhow::{Context, Result};
use rusqlite::params;
use serde_json::{json, Value};
use tempfile::TempDir;

mod edits;
mod conflicts;
mod files;

struct Fixture {
    _directory: TempDir,
    db: AexusDatabase,
    document: AexusDocument,
}

fn fold(id: &str, page_index: i32) -> PdfReadingFold {
    PdfReadingFold {
        id: id.into(),
        title: id.into(),
        chapter_id: None,
        bands: vec![PdfReadingFoldBand { page_index, from: 0.0, to: 1.0 }],
        collapsed: true,
    }
}

fn fixture() -> Result<Fixture> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("offline.pdf");
    let db = AexusDatabase::open_in_memory()?;
    let mut document = AexusDocument::new("Folds", path.to_string_lossy(), DocumentFormat::Pdf, 3, 0);
    document.updated_at = 1_000.0;
    document.pdf_reading_folds = Some(vec![fold("first", 0), fold("second", 2)]);
    db.upsert_document(&document)?;
    Ok(Fixture { _directory: directory, db, document })
}

fn state(db: &AexusDatabase, id: &str) -> Result<(String, f64)> {
    db.with_conn(|conn| Ok(conn.query_row(
        "SELECT payload_json,updated_at FROM documents WHERE id=?1",
        [id], |row| Ok((row.get(0)?, row.get(1)?)),
    )?))
}

fn payload(db: &AexusDatabase, id: &str) -> Result<Value> {
    Ok(serde_json::from_str(&state(db, id)?.0)?)
}

fn replace_payload(db: &AexusDatabase, id: &str, value: &Value) -> Result<()> {
    db.with_conn(|conn| {
        conn.execute("UPDATE documents SET payload_json=?2 WHERE id=?1",
            params![id, serde_json::to_string(value)?])?;
        Ok(())
    })
}

fn conflict<T>(result: Result<T>) -> Result<()> {
    let error = result.err().context("expected a fold conflict")?;
    assert!(error.downcast_ref::<FoldConflict>().is_some(), "{error:#}");
    Ok(())
}

#[test]
fn unchanged_fold_preserves_legacy_shape_and_does_not_create_history() -> Result<()> {
    let Fixture { db, document, _directory } = fixture()?;
    let mut raw = payload(&db, &document.id)?;
    let first = raw["pdfReadingFolds"][0].as_object_mut().context("missing fold")?;
    first.remove("chapterID");
    first.remove("collapsed");
    first.insert("nativeMember".into(), json!({"keep": true}));
    replace_payload(&db, &document.id, &raw)?;
    db.enable_offline_history("Edit page fold")?;
    let snapshot = capture_fold_snapshot(&db, &document.id, "first")?;
    let before = state(&db, &document.id)?;
    let history = db.offline_history_status()?;
    let saved = upsert_fold(&db, &snapshot.expected, fold("first", 0))?;
    assert_eq!(saved.updated_at, document.updated_at);
    assert_eq!(state(&db, &document.id)?, before);
    assert_eq!(db.offline_history_status()?, history);
    Ok(())
}
