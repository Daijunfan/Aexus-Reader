use super::*;
use std::fs;
use std::io::{Cursor, Write};
use zip::write::SimpleFileOptions;

fn book(path: &Path, include_chapter: bool) -> Result<()> {
    let mut zip = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let options = SimpleFileOptions::default();
    zip.start_file("META-INF/container.xml", options)?;
    zip.write_all(br#"<container><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>"#)?;
    zip.start_file("OPS/book.opf", options)?;
    zip.write_all(br#"<package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:title>Guide &amp; Memory</dc:title></metadata><manifest><item id="one" href="one.xhtml"/></manifest><spine><itemref idref="one"/></spine></package>"#)?;
    if include_chapter {
        zip.start_file("OPS/one.xhtml", options)?;
        zip.write_all(br#"<html><body><h1>First</h1><p>Text only.</p></body></html>"#)?;
    }
    fs::write(path, zip.finish()?.into_inner())?;
    Ok(())
}

#[test]
fn demo_metadata_repair_reads_only_opf_and_preserves_labels_and_progress() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let db = AexusDatabase::open(temp.path().join("reader.sqlite"))?;
    let path = db.managed_documents_dir().join(SHOWCASE_FILE);
    book(&path, false)?;
    assert!(parse_epub(&path).is_err());
    let old = SHOWCASE_FILE.trim_end_matches(".epub");
    let mut doc = AexusDocument::new(old, path.to_string_lossy(), DocumentFormat::Epub, 6, 1);
    doc.id = SHOWCASE_ID.into();
    doc.reading_progress = 0.25;
    db.upsert_document(&doc)?;
    db.with_transaction(|conn| write_page(conn, &doc.id, 0, &format!("{old} · First"), "text", ""))?;
    db.repair_showcase_epub_title()?;
    let repaired = db.get_document(SHOWCASE_ID)?.unwrap();
    assert_eq!(repaired.title,"Guide & Memory");
    assert_eq!(repaired.updated_at,doc.updated_at);
    assert_eq!(repaired.reading_progress,doc.reading_progress);
    db.with_conn(|conn| {
        let label: String = conn.query_row("SELECT title FROM aexus_fts WHERE entity_id=?",
            [format!("{}:p0",doc.id)], |r| r.get(0))?;
        assert_eq!(label,"Guide & Memory · First");
        Ok(())
    })?;
    db.rename_document(SHOWCASE_ID,"My choice")?;
    db.cache_epub_title(SHOWCASE_ID,&doc.file_path,old,"overwrite")?;
    db.repair_showcase_epub_title()?;
    assert_eq!(db.get_document(SHOWCASE_ID)?.unwrap().title,"My choice");
    let mut ordinary = doc.clone();
    ordinary.id = "ordinary".into();
    db.upsert_document(&ordinary)?;
    db.repair_showcase_epub_title()?;
    assert_eq!(db.get_document("ordinary")?.unwrap().title,old);
    Ok(())
}

#[test]
fn first_import_uses_opf_and_explicit_names_remain_exact() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let db = AexusDatabase::open(temp.path().join("reader.sqlite"))?;
    let path = temp.path().join("07_from_filename.epub");
    book(&path,true)?;
    let automatic = crate::import::import_local_document(&db,&path,None)?;
    assert_eq!(automatic.title,"Guide & Memory");
    let explicit = crate::import::import_local_document_with_options(
        &db,&path,None,Some("07_from_filename"),&[],None)?;
    assert_eq!(explicit.title,"07_from_filename");
    let mut old = explicit.clone();
    old.title.clear();
    db.upsert_document(&old)?;
    assert_eq!(db.read_epub_book(&old.id)?.title,"Guide & Memory");
    assert_eq!(db.get_document(&old.id)?.unwrap().title,"Guide & Memory");
    Ok(())
}
