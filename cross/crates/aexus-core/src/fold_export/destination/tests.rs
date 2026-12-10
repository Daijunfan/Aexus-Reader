use super::*;
use crate::fold_export::{fixtures, FoldExportError, FoldExportErrorKind};
use crate::models::{AexusDocument, DocumentFormat};
use crate::pdf_engine::PdfExportWork;

fn setup() -> Result<(tempfile::TempDir, AexusDatabase, Snapshot)> {
    let directory = tempfile::tempdir()?;
    let db = AexusDatabase::open(directory.path().join("reader.sqlite"))?;
    let input = directory.path().join("input.pdf");
    fs::write(&input, b"source")?;
    let document = AexusDocument::new("source", input.to_string_lossy(), DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&document)?;
    let request = fixtures::request(&document.id, directory.path().join("output.pdf"));
    let snapshot = Snapshot::capture(&db, &request, &PdfExportWork::default())?;
    Ok((directory, db, snapshot))
}

#[test]
fn new_and_existing_library_targets_and_hardlinks_are_protected() -> Result<()> {
    let (directory, db, snapshot) = setup()?;
    let managed = db.managed_documents_dir().join("new-parent/new.pdf");
    let error = Destination::prepare(&db, &snapshot, &managed).err().context("managed output rejected")?;
    assert_eq!(FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::ProtectedPath);
    assert!(!managed.parent().context("parent")?.exists());
    let alias = directory.path().join("alias.pdf");
    fs::hard_link(&snapshot.document.file_path, &alias)?;
    let error = Destination::prepare(&db, &snapshot, &alias).err().context("hardlink rejected")?;
    assert_eq!(FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::ProtectedPath);
    assert_eq!(fs::read(&alias)?, b"source");
    let sidecar = PathBuf::from(format!("{}-wal", db.db_path.display()));
    assert!(Destination::prepare(&db, &snapshot, &sidecar).is_err());
    Ok(())
}

#[test]
fn unrelated_drifted_payload_and_column_paths_are_both_protected() -> Result<()> {
    let (directory, db, original) = setup()?;
    let column = directory.path().join("absent-column.pdf");
    let payload = directory.path().join("absent-payload.pdf");
    let other = AexusDocument::new("other", column.to_string_lossy(), DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&other)?;
    db.with_conn(|conn| {
        conn.execute("UPDATE documents SET payload_json=json_set(payload_json,'$.filePath',?1) WHERE id=?2",
            rusqlite::params![payload.to_string_lossy(), other.id])?;
        Ok(())
    })?;
    let request = fixtures::request(&original.document.id, directory.path().join("output.pdf"));
    let snapshot = Snapshot::capture(&db, &request, &PdfExportWork::default())?;
    for output in [column, payload] {
        let error = Destination::prepare(&db, &snapshot, &output).err().context("input protected")?;
        assert_eq!(FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::ProtectedPath);
        assert!(!output.exists());
    }
    Ok(())
}

#[test]
fn recreated_output_parent_is_detected_before_publication() -> Result<()> {
    let (directory, db, snapshot) = setup()?;
    let parent = directory.path().join("exports");
    let destination = Destination::prepare(&db, &snapshot, &parent.join("out.pdf"))?;
    fs::rename(&parent, directory.path().join("old-exports"))?;
    fs::create_dir(&parent)?;
    let error = destination.recheck(&db).expect_err("directory identity changed");
    assert_eq!(FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::Conflict);
    Ok(())
}

#[cfg(unix)]
#[test]
fn symlink_targets_and_managed_parent_aliases_cannot_bypass_protection() -> Result<()> {
    let (directory, db, snapshot) = setup()?;
    let target = directory.path().join("linked.pdf");
    std::os::unix::fs::symlink(&snapshot.document.file_path, &target)?;
    assert!(Destination::prepare(&db, &snapshot, &target).is_err());
    let parent = directory.path().join("linked-parent");
    std::os::unix::fs::symlink(db.media_dir(), &parent)?;
    assert!(Destination::prepare(&db, &snapshot, &parent.join("new.pdf")).is_err());
    Ok(())
}

#[test]
fn missing_source_names_are_conservatively_protected_without_blocking_different_names() -> Result<()> {
    let (directory, db, original) = setup()?;
    for name in ["Missing.pdf", "Caf\u{00E9}.pdf"] {
        let source = directory.path().join(name);
        let document = AexusDocument::new("missing source", source.to_string_lossy(), DocumentFormat::Pdf, 1, 0);
        db.upsert_document(&document)?;
    }
    let request = fixtures::request(&original.document.id, directory.path().join("output.pdf"));
    let snapshot = Snapshot::capture(&db, &request, &PdfExportWork::default())?;
    for name in ["missing.pdf", "cafe\u{0301}.PDF"] {
        let output = directory.path().join(name);
        let error = Destination::prepare(&db, &snapshot, &output).err().context("missing source alias protected")?;
        assert_eq!(FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::ProtectedPath);
        assert!(!output.exists());
    }
    let different = directory.path().join("different-result.pdf");
    let destination = Destination::prepare(&db, &snapshot, &different)?;
    destination.recheck(&db)?;
    assert!(!different.exists());
    Ok(())
}
