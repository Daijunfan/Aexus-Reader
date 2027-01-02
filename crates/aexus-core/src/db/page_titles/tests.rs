use super::*;
use crate::{AexusDatabase, models::{AexusDocument, DocumentFormat}};

fn label(db: &AexusDatabase, entity: &str) -> Result<String> {
    db.with_conn(|conn| Ok(conn.query_row(
        "SELECT title FROM aexus_fts WHERE entity_id=?1", [entity], |row| row.get(0),
    )?))
}

#[test]
fn generated_pages_follow_renames_stale_jobs_and_reopening_without_doubling() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("reader.sqlite");
    let db = AexusDatabase::open(&path)?;
    let doc = AexusDocument::new("Field guide", "/input.pdf", DocumentFormat::Pdf, 2, 0);
    db.import_document_with_pages(&doc, &[(0, doc.title.clone(), "needle".into())])?;
    let entity = format!("{}:p0", doc.id);
    assert_eq!(label(&db, &entity)?, "Field guide · P.1");
    let hits = db.search_full_text("needle", 10)?;
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].title, "Field guide · P.1");
    db.rename_document(&doc.id, "Renamed")?;
    assert_eq!(label(&db, &entity)?, "Renamed · P.1");
    db.upsert_document_page(&doc.id, 0, &doc.title, "updated", "ocr")?;
    assert_eq!(label(&db, &entity)?, "Renamed · P.1");
    db.upsert_document_page(&doc.id, 0, "Renamed", "updated", "ocr")?;
    assert_eq!(db.get_document_page_text(&doc.id, 0)?, ("updated".into(), "ocr".into()));
    assert_eq!(label(&db, &entity)?, "Renamed · P.1");
    drop(db);
    let reopened = AexusDatabase::open(&path)?;
    assert_eq!(label(&reopened, &entity)?, "Renamed · P.1");
    Ok(())
}

#[test]
fn chapters_custom_labels_and_sentinels_do_not_become_page_numbers() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = AexusDocument::new("Guide", "/input.epub", DocumentFormat::Epub, 2, 0);
    db.import_document_with_pages(&doc, &[
        (0, "Guide · First".into(), "chapter".into()),
        (1, "Free label".into(), "custom".into()),
        (-1, doc.title.clone(), "sentinel".into()),
    ])?;
    db.with_transaction(|conn| repair(conn, 0))?;
    db.rename_document(&doc.id, "New")?;
    for (page, expected) in [(0, "Guide · First"), (1, "Free label"), (-1, "Guide")] {
        assert_eq!(label(&db, &format!("{}:p{page}", doc.id))?, expected);
    }
    Ok(())
}

#[test]
fn repair_only_updates_proven_bare_pages_in_the_restored_range() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = AexusDocument::new("Guide", "/input.pdf", DocumentFormat::Pdf, 3, 0);
    db.upsert_document(&doc)?;
    db.with_transaction(|conn| {
        for (rowid, kind, suffix, scope, page) in [
            (1, "documentPage", ":p0", "", 0),
            (2, "documentPage", ":p1", "", 1),
            (3, "documentPage", "#p2", "", 2),
            (4, "documentPage", "#p0", "study", 0),
            (5, "documentPage", "#p90", "", 1),
            (6, "ocrText", "#ocr1", "", 1),
            (7, "ocrText", "-user", "", 1),
        ] {
            conn.execute(
                "INSERT INTO aexus_fts(rowid,entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
                 VALUES(?1,?2,?3,?4,?5,?6,'Guide','original','retained')",
                params![rowid, kind, format!("{}{suffix}", doc.id), scope, doc.id, page],
            )?;
        }
        repair(conn, 1)?;
        repair(conn, 1)?;
        for id in 1..=7 {
            let (title, body, tags): (String, String, String) = conn.query_row(
                "SELECT title,body,tags FROM aexus_fts WHERE rowid=?1", [id],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )?;
            assert_eq!(title, match id { 2 => "Guide · P.2", 3 => "Guide · P.3", _ => "Guide" });
            assert_eq!(body, "original");
            assert_eq!(tags, "retained");
        }
        Ok(())
    })
}

#[test]
fn cjk_latin_page_titles_are_spaced_on_insert_and_rename() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = AexusDocument::new("高效PDF手册", "/guide.pdf", DocumentFormat::Pdf, 1, 0);
    db.import_document_with_pages(&doc, &[(0, doc.title.clone(), "纯中文正文内容".into())])?;
    let entity = format!("{}:p0", doc.id);
    assert_eq!(label(&db, &entity)?, "高效 PDF 手册 · P.1");
    let pdf_hits = db.search_full_text("PDF", 10)?;
    assert_eq!(pdf_hits.len(), 1);
    assert!(pdf_hits[0].score > 0.0);

    db.rename_document(&doc.id, "新版FSRS指南")?;
    assert_eq!(label(&db, &entity)?, "新版 FSRS 指南 · P.1");
    let fsrs_hits = db.search_full_text("FSRS", 10)?;
    assert_eq!(fsrs_hits.len(), 1);
    assert!(fsrs_hits[0].score > 0.0);
    assert!(db.search_full_text("PDF", 10)?.is_empty());
    Ok(())
}
