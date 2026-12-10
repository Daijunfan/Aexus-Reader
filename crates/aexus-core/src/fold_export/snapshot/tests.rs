use super::*;
use crate::fold_export::{fixtures, FoldExportError};
use crate::models::{DocumentFormat, StudySet};
use rusqlite::params;
use serde_json::json;

#[test]
fn snapshot_freezes_rows_preferences_and_source_before_private_install() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let db = AexusDatabase::open(directory.path().join("original.sqlite"))?;
    let source = directory.path().join("source.pdf");
    fixtures::pdf(100, 200, 1).save(&source)?;
    let document = AexusDocument::new("before", source.to_string_lossy(), DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&document)?;
    let study = StudySet::new("scope", vec![document.id.clone()]);
    db.upsert_study_set(&study)?;
    PreferenceCatalog::set(&db, "reader.extended-note-margin-width", "40")?;
    db.with_conn(|conn| {
        conn.execute("INSERT INTO page_annotations(id,study_set_id,document_id,page_index,created_at,payload_json) VALUES('mark',?1,?2,0,1,?3)",
            params![study.id, document.id, json!({"future":"before"}).to_string()])?;
        conn.execute("INSERT INTO pdf_extended_notes(id,study_set_id,document_id,page_index,revision,payload_json) VALUES('note',?1,?2,0,1,?3)",
            params![study.id, document.id, json!({"id":"note","pageIndex":0,"body":"before"}).to_string()])?;
        Ok(())
    })?;
    let mut request = fixtures::request(&document.id.to_lowercase(), directory.path().join("out.pdf"));
    request.study_set_id = Some(study.id.to_lowercase());
    let work = PdfExportWork::default();
    let mut snapshot = Snapshot::capture(&db, &request, &work)?;
    assert_eq!(snapshot.document.id, document.id);
    assert_eq!(snapshot.study.as_ref().map(|study| &study.id), Some(&study.id));
    let mut changed = document.clone();
    changed.title = "after".into();
    db.upsert_document(&changed)?;
    PreferenceCatalog::set(&db, "reader.extended-note-margin-width", "80")?;
    db.with_conn(|conn| {
        conn.execute("UPDATE page_annotations SET payload_json='{\"future\":\"after\"}' WHERE id='mark'", [])?;
        conn.execute("UPDATE pdf_extended_notes SET payload_json='{\"id\":\"note\",\"pageIndex\":0,\"body\":\"after\"}' WHERE id='note'", [])?;
        Ok(())
    })?;
    let private = tempfile::tempdir()?;
    let stage = AexusDatabase::open(private.path().join("reader.sqlite"))?;
    let mut files = SourceFiles::default();
    snapshot.install(&stage, private.path(), &mut files, &work)?;
    let frozen = stage.get_document(&document.id)?.context("frozen document")?;
    assert_eq!(frozen.title, "before");
    assert_eq!(std::fs::read(&frozen.file_path)?, std::fs::read(&source)?);
    let raw: String = stage.with_conn(|conn| Ok(conn.query_row("SELECT payload_json FROM page_annotations WHERE id='mark'", [], |row| row.get(0))?))?;
    assert_eq!(serde_json::from_str::<serde_json::Value>(&raw)?["future"], "before");
    assert_eq!(PreferenceCatalog::get(&stage, "reader.extended-note-margin-width")?.as_deref(), Some("40"));
    assert_eq!(snapshot.take_notes()[0]["body"], "before");
    std::fs::write(&source, b"changed source")?;
    assert_eq!(FoldExportError::from_anyhow(files.verify(&work).expect_err("source changed")).kind, FoldExportErrorKind::Conflict);
    Ok(())
}

#[test]
fn payload_path_drift_is_rejected_and_all_source_paths_remain_protected() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let document = AexusDocument::new("book", "column.pdf", DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&document)?;
    db.with_conn(|conn| {
        conn.execute("UPDATE documents SET payload_json=json_set(payload_json,'$.filePath','payload.pdf','$.originalFilePath','original.pdf') WHERE id=?1", [&document.id])?;
        Ok(())
    })?;
    let work = PdfExportWork::default();
    let error = Snapshot::capture(&db, &fixtures::request(&document.id, "out.pdf"), &work).err().context("drift rejected")?;
    assert_eq!(FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::Conflict);
    let root = Path::new("/frozen-library");
    let paths = db.with_conn(|conn| protected_paths(conn, root))?;
    for name in ["column.pdf", "payload.pdf", "original.pdf"] {
        assert!(paths.contains(&root.join(name)));
    }
    Ok(())
}

#[test]
fn uuid_alias_resolution_is_unique_and_legacy_ids_are_exact() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let mut document = AexusDocument::new("name must not resolve", "source.pdf", DocumentFormat::Pdf, 1, 0);
    document.id = "A1000000-0000-4000-8000-0000000000FF".into();
    db.upsert_document(&document)?;
    let work = PdfExportWork::default();
    assert!(Snapshot::capture(&db, &fixtures::request("name must not resolve", "out.pdf"), &work).is_err());
    let mut alias = document.clone();
    alias.id = document.id.to_lowercase();
    db.upsert_document(&alias)?;
    let request = fixtures::request(&format!("urn:uuid:{}", document.id), "out.pdf");
    let error = Snapshot::capture(&db, &request, &work).err().context("ambiguous UUID")?;
    assert_eq!(FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::Conflict);
    let exact = Snapshot::capture(&db, &fixtures::request(&alias.id, "out.pdf"), &work)?;
    assert_eq!(exact.document.id, alias.id);
    Ok(())
}
