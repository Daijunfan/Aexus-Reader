use crate::exporters::{
    import_notebook_package, import_notebook_package_with_options, ImportedNotebookPackage,
};
use crate::{AexusDatabase, StudySet};
use anyhow::{bail, Context, Result};
use std::collections::HashSet;
use std::fs;

const OPML: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<opml version="2.0"><head><title>Research</title></head><body>
  <outline text="Root" _id="source-root">
    <outline text="Child" _id="source-child" _note="Keep &amp; recall" url="xmind:#source-root"/>
  </outline>
</body></opml>"#;

fn study(result: ImportedNotebookPackage) -> Result<StudySet> {
    match result {
        ImportedNotebookPackage::Study(study) => Ok(*study),
        ImportedNotebookPackage::Document(_) => bail!("outline returned a document package"),
    }
}

fn snapshot(db: &AexusDatabase) -> Result<Vec<Vec<String>>> {
    db.with_conn(|conn| {
        [
            "SELECT json_object('id',id,'payload',payload_json) FROM study_sets ORDER BY id",
            "SELECT json_object('id',study_set_id,'revision',revision,'payload',payload_json)
             FROM study_mind_maps ORDER BY study_set_id",
            "SELECT json_object('id',id,'payload',payload_json) FROM mindmap_nodes ORDER BY id",
            "SELECT json_object('kind',entity_kind,'id',entity_id,'study',study_set_id,
             'title',title,'body',body,'tags',tags) FROM aexus_fts ORDER BY rowid",
        ].into_iter().map(|sql| {
            let mut query = conn.prepare(sql)?;
            let rows = query.query_map([], |row| row.get::<_, String>(0))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        }).collect()
    })
}

#[test]
fn opml_and_xml_dispatch_remap_ids_and_local_links_on_every_import() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let db = AexusDatabase::open_in_memory()?;
    let mut imported_ids = HashSet::new();
    for extension in ["OPML", "xml"] {
        let path = directory.path().join(format!("outline.{extension}"));
        fs::write(&path, OPML)?;
        let imported = study(import_notebook_package(&db, &path)?)?;
        assert_eq!(imported.title, "Research");
        let (_, book) = db.get_study_workbook(&imported.id)?.context("missing imported workbook")?;
        let sheet = book.sheets.first().context("missing imported sheet")?;
        let root = &sheet.root;
        let child = root.children.first().context("missing imported child")?;
        assert_eq!(root.title, "Root");
        assert_eq!(child.notes, "Keep & recall");
        assert_ne!(root.id, "source-root");
        assert_ne!(child.id, "source-child");
        assert!(imported_ids.insert(root.id.clone()));
        assert!(imported_ids.insert(child.id.clone()));
        assert_eq!(child.link, Some(format!("xmind:#{}", root.id)));
        assert_eq!(root.foreign_id.as_deref(), Some(root.id.as_str()));
        db.with_conn(|conn| {
            let body: String = conn.query_row(
                "SELECT body FROM aexus_fts WHERE entity_kind='mindMapNode' AND entity_id=?",
                [&child.id], |row| row.get(0),
            )?;
            assert_eq!(body, "Keep & recall");
            Ok(())
        })?;
    }
    assert_eq!(db.list_study_sets(true)?.len(), 2);
    Ok(())
}

#[test]
fn markdown_extensions_preserve_all_canvases_and_apply_destination_options() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let db = AexusDatabase::open_in_memory()?;
    let folder = db.create_folder("Imported".into(), None)?;
    let source = "\u{feff}# First canvas\n- First child\n\n---\n\n# Second canvas\n- Second child\n";
    for extension in ["md", "Markdown"] {
        let path = directory.path().join(format!("outline.{extension}"));
        fs::write(&path, source)?;
        let default_import = study(import_notebook_package(&db, &path)?)?;
        assert_eq!(default_import.title, "outline");
        let imported = study(import_notebook_package_with_options(
            &db, &path, Some(&folder.id), Some("  Imported title  "),
        )?)?;
        assert_eq!(imported.title, "Imported title");
        assert_eq!(imported.folder_id.as_deref(), Some(folder.id.as_str()));
        let stored = db.get_study_set(&imported.id)?.context("missing imported study")?;
        assert_eq!(stored.title, imported.title);
        assert_eq!(stored.folder_id, imported.folder_id);
        let (_, book) = db.get_study_workbook(&imported.id)?.context("missing imported workbook")?;
        assert_eq!(book.sheets.len(), 2);
        assert_eq!(book.sheets[0].root.title, "First canvas");
        assert_eq!(book.sheets[1].root.title, "Second canvas");
        assert_eq!(book.sheets[0].root.children[0].title, "First child");
        assert_eq!(book.sheets[1].root.children[0].title, "Second child");
    }
    Ok(())
}

#[test]
fn malformed_empty_and_non_opml_xml_inputs_leave_no_partial_study() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let db = AexusDatabase::open_in_memory()?;
    let before = snapshot(&db)?;
    for (extension, source) in [
        ("xml", "<html><body><outline text='not OPML'/></body></html>"),
        ("opml", "<opml><body><outline text='truncated'>"),
        ("opml", "<opml><body/></opml>"),
        ("xml", "<opml><body><wrapper><outline text='not a root'/></wrapper></body></opml>"),
        ("md", " \n\t"),
        ("markdown", "---\ntitle: metadata only\n---\n"),
    ] {
        let path = directory.path().join(format!("invalid.{extension}"));
        fs::write(&path, source)?;
        assert!(import_notebook_package(&db, &path).is_err());
        assert_eq!(snapshot(&db)?, before);
    }
    Ok(())
}

#[test]
fn destination_validation_and_late_workbook_failure_roll_back_the_entire_import() -> Result<()> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("outline.opml");
    fs::write(&path, OPML)?;
    let db = AexusDatabase::open_in_memory()?;
    let folder = db.create_folder("Imported".into(), None)?;
    let before = snapshot(&db)?;
    assert!(import_notebook_package_with_options(
        &db, &path, Some("missing-folder"), Some("Rejected"),
    ).is_err());
    assert_eq!(snapshot(&db)?, before);

    db.with_conn(|conn| {
        conn.execute_batch("CREATE TRIGGER reject_imported_workbook BEFORE INSERT ON study_mind_maps
            BEGIN SELECT RAISE(ABORT, 'workbook write rejected'); END;")?;
        Ok(())
    })?;
    assert!(import_notebook_package_with_options(
        &db, &path, Some(&folder.id), Some("Rolled back"),
    ).is_err());
    assert_eq!(snapshot(&db)?, before);
    Ok(())
}
