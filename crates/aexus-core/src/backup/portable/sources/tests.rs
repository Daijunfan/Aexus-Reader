use super::*;
use crate::backup::{export_library_backup, restore_backup_to_directory, LibraryBackupMode};
use crate::models::{AexusDocument, DocumentFormat, VirtualPdfPage};
use crate::AexusDatabase;
use serde_json::json;

#[test]
fn active_sqlite_members_are_protected_even_through_other_names() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let db = temp.path().join("active.sqlite");
    fs::write(&db, b"database")?;
    let guard = DatabaseFiles::new(&db)?;
    for (i, suffix) in ["", "-wal", "-shm", "-journal"].into_iter().enumerate() {
        let source = temp.path().join(format!("active.sqlite{suffix}"));
        if i != 0 {
            fs::write(&source, suffix)?;
        }
        let alias = temp.path().join(format!("notes-{i}.pdf"));
        fs::hard_link(&source, &alias)?;
        assert!(guard.check(&source).is_err());
        assert!(guard.check(&alias).is_err());
    }
    let ordinary = temp.path().join("different.sqlite");
    fs::write(&ordinary, b"database")?;
    guard.check(&ordinary)?;
    Ok(())
}

#[test]
#[ignore = "requires the product PDFium library"]
fn portable_backup_assembles_live_and_history_pages_without_touching_sources() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let db = AexusDatabase::open(temp.path().join("source/library.sqlite"))?;
    let path = db.managed_documents_dir().join("pages.pdf");
    crate::pdf_engine::generate_blank_notebook_pdf(&path, "ruled", 2)?;
    let mut source_pdf = lopdf::Document::load(&path)?;
    for (index, id) in source_pdf.get_pages() {
        let width = i64::from(index) * 100 + 200;
        source_pdf.get_object_mut(id)?.as_dict_mut()?.set(
            "MediaBox",
            lopdf::Object::Array(vec![0.into(), 0.into(), width.into(), 800.into()]),
        );
    }
    source_pdf.save(&path)?;
    let source = AexusDocument::new(
        "Pages",
        path.to_string_lossy(),
        DocumentFormat::Pdf,
        2,
        i64::try_from(path.metadata()?.len())?,
    );
    db.upsert_document(&source)?;
    let missing = db.managed_documents_dir().join("selected.pdf");
    let mut selected = AexusDocument::new(
        "Selection",
        missing.to_string_lossy(),
        DocumentFormat::Pdf,
        3,
        0,
    );
    selected.virtual_pdf = Some(VirtualPdfLayout {
        pages: [1, 0, 1]
            .into_iter()
            .enumerate()
            .map(|(i, page_index)| VirtualPdfPage {
                id: format!("occurrence-{i}"),
                document_id: source.id.clone(),
                page_index,
                source_excerpt_ids: vec![],
            })
            .collect(),
    });
    db.upsert_document(&selected)?;
    // The historical document exists only in the immutable snapshot. Its reading file
    // never existed. Its own base is a real two-page source with distinguishable widths.
    let archived = json!({"id":"old","title":"历史原文","format":"pdf","file":"managed:history.pdf","base":"managed:pages.pdf",
        "occurrences":[{"documentID":"old","pageIndex":0},{"documentID":"old","pageIndex":1}]});
    let bytes = serde_json::to_vec(&archived)?;
    let hash = hex::encode(Sha256::digest(&bytes));
    let name = format!("document-ref/{}", URL_SAFE_NO_PAD.encode("old"));
    db.with_conn(|conn| {
        conn.execute(
            "INSERT INTO notebook_versions VALUES('v','document','old',1,'{}')",
            [],
        )?;
        conn.execute(
            "INSERT INTO notebook_version_objects VALUES(?1,?2)",
            rusqlite::params![hash, bytes],
        )?;
        conn.execute(
            "INSERT INTO notebook_version_refs VALUES('v','record',?1,?2,'')",
            rusqlite::params![name, hash],
        )?;
        Ok(())
    })?;
    let bundle = temp.path().join("full.aexusbackup");
    let dest = temp.path().join("restored");
    export_library_backup(&db, LibraryBackupMode::Full, &bundle)?;
    let reopened = AexusDatabase::open(restore_backup_to_directory(&bundle, &dest)?)?;
    let restored_root = reopened.storage_root().canonicalize()?;
    let selected_file = PathBuf::from(
        reopened
            .get_document(&selected.id)?
            .context("restored document is missing")?
            .file_path,
    );
    let history_file = reopened.with_conn(|c| {
        let saved: Vec<u8> = c.query_row(
            "SELECT o.bytes FROM notebook_version_refs r
            JOIN notebook_version_objects o ON o.hash=r.hash WHERE r.version_id='v' AND r.name=?",
            [&name],
            |r| r.get(0),
        )?;
        assert_eq!(saved, bytes);
        let record: Value = serde_json::from_slice(&saved)?;
        let token = record["file"]
            .as_str()
            .context("missing historical locator")?;
        let alias: String = c.query_row(
            "SELECT value FROM app_kv WHERE key=?",
            [super::super::alias_key(token)],
            |r| r.get(0),
        )?;
        let resolved = super::super::historical_path(c, &restored_root, token)?;
        assert_eq!(
            resolved.canonicalize()?,
            restored_root.join(alias).canonicalize()?
        );
        Ok(resolved)
    })?;
    for (asset, widths, bookmarks) in [
        (
            selected_file,
            vec![400., 300., 400.],
            vec![("Pages · 2", 0), ("Pages · 1", 1)],
        ),
        (history_file, vec![300., 400.], vec![("历史原文 · 1", 0)]),
    ] {
        assert!(asset.canonicalize()?.starts_with(&restored_root));
        let pdf = lopdf::Document::load(&asset)?;
        let root = pdf.catalog()?.get(b"Outlines")?.as_reference()?;
        assert_eq!(
            pdf.get_dictionary(root)?.get(b"Count")?.as_i64()?,
            i64::try_from(bookmarks.len())?
        );
        let (_, pages, toc, _) = crate::pdf_engine::inspect_pdf(&asset)?;
        assert_eq!(pages.iter().map(|p| p.width).collect::<Vec<_>>(), widths);
        assert_eq!(
            toc.iter()
                .map(|item| (item.title.as_str(), item.page_index))
                .collect::<Vec<_>>(),
            bookmarks
        );
    }
    for name in ["selected.pdf", "history.pdf"] {
        assert!(!db.managed_documents_dir().join(name).exists());
    }
    let original = db.get_document(&selected.id)?.unwrap();
    assert_eq!(original.file_path, missing.to_string_lossy().as_ref());
    Ok(())
}

#[cfg(unix)]
#[test]
fn missing_managed_locator_uses_its_existing_directory_identity() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let physical = temp.path().join("physical");
    let alias = temp.path().join("alias");
    fs::create_dir_all(physical.join("ManagedDocuments"))?;
    std::os::unix::fs::symlink(&physical, &alias)?;
    let tail = Path::new("ManagedDocuments/new/subset.pdf");
    let resolved = super::super::canonical_locator(&alias.join(tail))?;
    assert_eq!(resolved, physical.canonicalize()?.join(tail));
    assert!(!resolved.exists());
    Ok(())
}

#[test]
fn virtual_bookmark_identity_includes_run_source_and_title() -> Result<()> {
    let from_a = source_bookmarks([("a", 0), ("a", 1)], |_| Ok("Common".into()))?;
    let from_b = source_bookmarks([("b", 0), ("b", 1)], |_| Ok("Common".into()))?;
    let renamed = source_bookmarks([("a", 0), ("a", 1)], |_| Ok("Historical title".into()))?;
    let separated = source_bookmarks([("a", 0), ("b", 1)], |_| Ok("Common".into()))?;
    assert_eq!(from_a.len(), 1);
    assert_eq!(separated.len(), 2);
    assert_ne!(from_a, from_b);
    assert_ne!(from_a, renamed);
    Ok(())
}
