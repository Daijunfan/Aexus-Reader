use super::*;

fn fixture() -> Result<(AexusDatabase, StudySet, AttachedPdfNotebook)> {
    let db = AexusDatabase::open_in_memory()?;
    let source = AexusDocument::new("Source", "source.pdf", DocumentFormat::Pdf, 12, 1);
    let notebook = AexusDocument::new("Notebook", "notebook.pdf", DocumentFormat::Pdf, 10, 1);
    db.upsert_document(&source)?;
    db.upsert_document(&notebook)?;
    let study = StudySet::new("Study", vec![source.id.clone(), notebook.id.clone()]);
    db.upsert_study_set(&study)?;
    let pair = AttachedPdfNotebook { id: String::new(), source_document_id: source.id,
        notebook_document_id: notebook.id, page_offset: 2 };
    Ok((db, study, pair))
}

#[test]
fn native_pair_without_synthetic_id_roundtrips() -> Result<()> {
    let raw = json!({"sourceDocumentID":"source","notebookDocumentID":"notes","pageOffset":-2});
    let pair: AttachedPdfNotebook = serde_json::from_value(raw.clone())?;
    assert_eq!(serde_json::to_value(pair)?, raw);
    Ok(())
}

#[test]
fn binding_updates_existing_and_new_excerpt_anchors_without_losing_extensions() -> Result<()> {
    let (db, study, pair) = fixture()?;
    let mut excerpt = Excerpt::new(&study.id, &pair.notebook_document_id, 3, "Keep this", 2);
    db.upsert_excerpt(&excerpt)?;
    db.with_conn(|conn| {
        conn.execute("UPDATE excerpts SET payload_json=json_set(payload_json,'$.nativeExtension','preserved') WHERE id=?",
            [&excerpt.id])?;
        Ok(())
    })?;
    db.bind_attached_notebook(&study.id, &pair, None, None)?;
    let read = || db.with_conn(|conn| {
        let raw: String = conn.query_row("SELECT payload_json FROM excerpts WHERE id=?", [&excerpt.id], |row| row.get(0))?;
        Ok(serde_json::from_str::<Value>(&raw)?)
    });
    assert_eq!(read()?["attachedNotebookAnchor"]["sourcePageIndex"], 5);
    assert_eq!(read()?["nativeExtension"], "preserved");
    excerpt.page_index = 4;
    db.upsert_excerpt(&excerpt)?;
    let raw: Value = db.with_conn(|conn| {
        let raw: String = conn.query_row("SELECT payload_json FROM excerpts WHERE id=?", [&excerpt.id], |row| row.get(0))?;
        Ok(serde_json::from_str(&raw)?)
    })?;
    assert_eq!(raw["attachedNotebookAnchor"]["sourcePageIndex"], 6);
    assert_eq!(raw["nativeExtension"], "preserved");
    Ok(())
}

#[test]
fn conflicts_and_invalid_offsets_do_not_publish_partial_pairs() -> Result<()> {
    let (db, study, pair) = fixture()?;
    let mut bad = pair.clone();
    bad.page_offset = i32::MIN;
    assert!(db.bind_attached_notebook(&study.id, &bad, None, None).is_err());
    assert!(db.get_study_set(&study.id)?.unwrap().attached_notebooks.is_none());
    let bound = db.bind_attached_notebook(&study.id, &pair, None, None)?;
    assert_eq!(db.bind_attached_notebook(&study.id, &pair, None, None)?, bound);
    let swapped = AttachedPdfNotebook { source_document_id: pair.notebook_document_id.clone(),
        notebook_document_id: pair.source_document_id.clone(), ..pair.clone() };
    assert!(db.bind_attached_notebook(&study.id, &swapped, None, None).is_err());
    assert_eq!(db.get_study_set(&study.id)?.unwrap(), bound);
    Ok(())
}

#[test]
fn shared_notebook_cannot_be_trashed_and_unlink_preserves_source_history() -> Result<()> {
    let (db, study, pair) = fixture()?;
    let bound = db.bind_attached_notebook(&study.id, &pair, None, None)?;
    let other = StudySet::new("Other", vec![pair.notebook_document_id.clone()]);
    db.upsert_study_set(&other)?;
    assert!(db.unbind_attached_notebook(&study.id, &pair, true).is_err());
    assert_eq!(db.get_study_set(&study.id)?.unwrap(), bound);
    assert!(!db.get_document(&pair.notebook_document_id)?.unwrap().is_trashed);
    let unbound = db.unbind_attached_notebook(&study.id, &pair, false)?;
    assert!(unbound.attached_notebooks.is_none());
    assert_eq!(unbound.document_ids, study.document_ids);
    assert!(db.unbind_attached_notebook(&study.id, &pair, false).is_err());
    Ok(())
}

#[test]
fn failed_creation_removes_only_the_new_notebook_and_large_sources_keep_every_page() -> Result<()> {
    let root = tempfile::tempdir()?;
    let db = AexusDatabase::open(root.path().join("reader.sqlite"))?;
    let source = AexusDocument::new("501 pages", "source.pdf", DocumentFormat::Pdf, 501, 1);
    db.upsert_document(&source)?;
    assert!(db.create_attached_notebook("missing", &source.id).is_err());
    assert_eq!(std::fs::read_dir(db.managed_documents_dir())?.count(), 0);
    let study = StudySet::new("Study", vec![source.id.clone()]);
    db.upsert_study_set(&study)?;
    let created = db.create_attached_notebook(&study.id, &source.id)?;
    let pair = &created.attached_notebooks.as_ref().unwrap()[0];
    let notebook = db.get_document(&pair.notebook_document_id)?.unwrap();
    assert_eq!(notebook.page_count, 501);
    assert_eq!(lopdf::Document::load(&notebook.file_path)?.get_pages().len(), 501);
    db.unbind_attached_notebook(&study.id, pair, true)?;
    assert!(db.get_document(&notebook.id)?.unwrap().is_trashed);
    assert!(std::path::Path::new(&notebook.file_path).is_file());
    Ok(())
}

#[test]
fn detaching_or_purging_a_tab_clears_the_pair_and_keeps_versions_restorable() -> Result<()> {
    use crate::versions::{preview_version_restore, save_study_version};
    let (db, study, pair) = fixture()?;
    let bound = db.bind_attached_notebook(&study.id, &pair, None, None)?;
    let change = StudyDocumentSelectionChange {
        document_id: pair.notebook_document_id.clone(), selected: false,
    };
    let detached = db.apply_study_document_selection(&study.id, &[change])?;
    assert!(detached.attached_notebooks.is_none());
    db.upsert_study_set(&bound)?;
    db.delete_document(&pair.source_document_id, false)?;
    db.empty_trash_partial()?;
    assert!(db.get_study_set(&study.id)?.unwrap().attached_notebooks.is_none());
    let saved = save_study_version(&db, &study.id, "manual", "")?;
    assert_eq!(preview_version_restore(&db, &saved.id)?.summary, "与当前版本一致");
    Ok(())
}
