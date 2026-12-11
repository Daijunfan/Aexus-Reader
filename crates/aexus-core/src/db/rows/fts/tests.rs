use super::*;
use crate::{AexusDatabase, models::{AexusDocument, DocumentFormat, Excerpt}};
use aexus_review::Flashcard;

#[test]
fn page_replacement_removes_only_generated_entries_including_native_ocr() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let mut doc = AexusDocument::new("Guide", "/input.pdf", DocumentFormat::Pdf, 2, 0);
    doc.id = "doc with \"quotes\"".into();
    db.upsert_document(&doc)?;
    db.with_transaction(|conn| {
        for (kind, suffix, study, page, body) in [
            ("documentPage", "#p0", "", 0, "outdated"),
            ("ocrText", "#ocr0", "", 0, "outdated"),
            ("ocrText", "-user", "", 0, "excerpt"),
            ("documentPage", "#p0", "study", 0, "scoped"),
            ("ocrText", "#ocr1", "", 1, "other"),
            ("documentPage", "#p0", "", 1, "mismatch"),
        ] {
            conn.execute(
                "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,body)
                 VALUES(?1,?2,?3,?4,?5,?6)",
                params![kind, format!("{}{suffix}", doc.id), study, doc.id, page, body],
            )?;
        }
        Ok(())
    })?;
    db.upsert_document_page(&doc.id, 0, &doc.title, "current", "recognized")?;
    assert!(db.search_full_text("outdated", 10)?.is_empty());
    assert_eq!(db.search_full_text("recognized", 10)?.len(), 1);
    db.upsert_document_page(&doc.id, 0, &doc.title, "", "")?;
    db.with_conn(|conn| {
        let mut stmt = conn.prepare("SELECT body FROM aexus_fts ORDER BY body")?;
        let bodies = stmt.query_map([], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        assert_eq!(bodies, ["excerpt", "mismatch", "other", "scoped"]);
        Ok(())
    })
}

#[test]
fn old_ocr_excerpt_rows_disappear_on_edit_even_with_unindexed_ids() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    db.with_transaction(|conn| {
        conn.execute_batch(
            "DROP TABLE aexus_fts;
             CREATE VIRTUAL TABLE aexus_fts USING fts5(
                entity_kind, entity_id UNINDEXED, study_set_id, document_id, page_index UNINDEXED,
                title, body, tags, tokenize='unicode61'
             );
             INSERT INTO aexus_fts(entity_kind,entity_id,document_id,page_index,body)
             VALUES('ocrText','old-id','doc',0,'stale');",
        )?;
        let mut excerpt = Excerpt::new("", "doc", 0, "replacement", 0);
        excerpt.id = "old-id".into();
        super::super::index_excerpt(conn, &excerpt)?;
        let (count, kind): (i64, String) = conn.query_row(
            "SELECT count(*), min(entity_kind) FROM aexus_fts", [], |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        assert_eq!((count, kind.as_str()), (1, "excerpt"));
        Ok(())
    })
}

#[test]
fn scheduling_preserves_fts_identity_but_edits_and_duplicates_reindex() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let mut card = Flashcard::new("study", "deck", "first", "question", "answer");
    card.id = "same-id".into();
    let mut other = card.clone();
    other.id = "same.id".into();
    db.upsert_flashcard(&card)?;
    db.upsert_flashcard(&other)?;
    let row_id = |id: &str| db.with_conn(|conn| {
        Ok(conn.query_row("SELECT rowid FROM aexus_fts WHERE entity_id=?1", [id], |r| r.get::<_, i64>(0))?)
    });
    let old_id = row_id(&card.id)?;
    let other_id = row_id(&other.id)?;
    card.reps += 1;
    card.due_at += 1_000.0;
    db.upsert_flashcard(&card)?;
    assert_eq!(row_id(&card.id)?, old_id);
    db.with_transaction(|conn| {
        conn.execute("INSERT INTO aexus_fts(entity_kind,entity_id) VALUES('flashcard',?1)", [&card.id])?;
        index_card(conn, &card)?;
        card.front_title = "edited".into();
        index_card(conn, &card)?;
        let (count, title): (i64, String) = conn.query_row(
            "SELECT count(*), min(title) FROM aexus_fts WHERE entity_id=?1", [&card.id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        assert_eq!((count, title.as_str()), (1, "edited"));
        Ok(())
    })?;
    assert_eq!(row_id(&other.id)?, other_id);
    Ok(())
}

#[test]
fn metadata_fallback_observes_the_same_wal_snapshot_as_the_literal_pass() -> Result<()> {
    use rusqlite::functions::FunctionFlags;
    use std::sync::atomic::{AtomicBool, Ordering};

    let dir = tempfile::tempdir()?;
    let path = dir.path().join("reader.sqlite");
    let db = AexusDatabase::open(&path)?;
    let doc = AexusDocument::new("Guide", "/input.pdf", DocumentFormat::Pdf, 1, 0);
    db.import_document_with_pages(&doc, &[(0, doc.title.clone(), "ordinary text".into())])?;
    db.with_conn(|conn| {
        // Inject a separate writer exactly while the reader evaluates a literal
        // predicate. The title-only hit must first appear on the *next* search.
        let written = AtomicBool::new(false);
        conn.create_scalar_function("lower", 1, FunctionFlags::SQLITE_UTF8, move |ctx| {
            if !written.swap(true, Ordering::SeqCst) {
                Connection::open(&path)?.execute("UPDATE documents SET title='精读'", [])?;
            }
            Ok(ctx.get::<String>(0)?.to_ascii_lowercase())
        })?;
        Ok(())
    })?;
    assert!(db.search_full_text("精读", 10)?.is_empty());
    let hits = db.search_full_text("精读", 10)?;
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].id, format!("doc:{}", doc.id));
    Ok(())
}
