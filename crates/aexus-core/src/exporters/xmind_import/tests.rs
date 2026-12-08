use super::*;
use crate::models::{AexusDocument, DocumentFormat, Excerpt};
use aexus_mind::{Boundary, Relationship, Sheet, Topic};

#[test]
fn repeated_file_imports_leave_original_graph_and_citation_intact() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let path = temp.path().join("notes.xmind");
    let db = AexusDatabase::open_in_memory()?;
    let doc = AexusDocument::new("Shared source", "", DocumentFormat::Pdf, 5, 0);
    let study = StudySet::new("Original", vec![doc.id.clone()]);
    let mut root = Topic::new("Root");
    let mut child = Topic::new("Child");
    let mut excerpt = Excerpt::new(&study.id, &doc.id, 3, "Citation", 2);
    root.foreign_id = Some("xmind-root".into());
    child.foreign_id = Some("xmind-child".into());
    root.extras.insert(LEGACY.into(), json!("native-root"));
    child.extras.insert(LEGACY.into(), json!("native-child"));
    root.set_source_metadata(Some(&excerpt.id), Some(&doc.id), Some(3), Some(2));
    root.extras.insert(DETAILS.into(), json!({"id":"native-root","studySetID":study.id,
        "bodyText":"Body can mention native-child verbatim","excerptID":excerpt.id,"documentID":doc.id,
        "pageIndex":3,"linkedNodeIDs":["native-child"],"title":"Root"}));
    child.extras.insert(
        DETAILS.into(),
        json!({"id":"native-child","studySetID":study.id,"parentID":"native-root","title":"Child"}),
    );
    root.extras.insert(
        "aexusSources".into(),
        json!([{"studySetID":study.id,"topicID":"native-root",
        "excerptID":excerpt.id,"documentID":doc.id,"pageIndex":3}]),
    );
    excerpt.linked_node_id = Some(root.id.clone());
    let mut sheet = Sheet::new("Notes", root);
    sheet
        .relationships
        .push(Relationship::new(&sheet.root.id, &child.id, "child link"));
    sheet
        .boundaries
        .push(Boundary::new(vec![child.id.clone()], "Group"));
    sheet.root.children.push(child);
    let workbook = Workbook::single_sheet(sheet);
    db.with_transaction(|c| {
        crate::db::write_document(c, &doc)?;
        write_study(c, &study)?;
        crate::db::write_excerpt(c, &excerpt)?;
        write_workbook(c, &study.id, &workbook, Some(0))?;
        Ok(())
    })?;
    let before = db.get_study_workbook(&study.id)?.unwrap();
    let source = db.get_excerpt(&excerpt.id)?.unwrap();
    aexus_mind::write_xmind_file(&before.1, &path)?;
    let mut roots = HashSet::new();
    roots.insert(before.1.sheets[0].root.id.clone());
    for _ in 0..2 {
        let imported = crate::exporters::import_xmind_as_study(&db, &path)?;
        assert_eq!(imported.document_ids, vec![doc.id.clone()]);
        let (_, book) = db.get_study_workbook(&imported.id)?.unwrap();
        let sheet = &book.sheets[0];
        let root = &sheet.root;
        let child = &root.children[0];
        assert!(roots.insert(root.id.clone()));
        assert_eq!(root.extras[LEGACY], json!(root.id));
        assert_eq!(root.extras[DETAILS]["studySetID"], json!(imported.id));
        assert_eq!(
            root.extras[DETAILS]["bodyText"],
            "Body can mention native-child verbatim"
        );
        assert_eq!(root.extras[DETAILS]["linkedNodeIDs"], json!([child.id]));
        assert_eq!(child.extras[DETAILS]["parentID"], json!(root.id));
        assert_eq!(sheet.relationships[0].source, root.id);
        assert_eq!(sheet.relationships[0].target, child.id);
        assert_eq!(sheet.boundaries[0].topics, vec![child.id.clone()]);
        assert_eq!(root.extras["aexusSources"][0]["topicID"], "native-root");
        assert_eq!(root.excerpt_id(), Some(excerpt.id.as_str()));
        assert_eq!(root.page_index(), Some(3));
        db.with_conn(|c| {
            for node in [root, child] {
                let owner: String = c.query_row(
                    "SELECT study_set_id FROM mindmap_nodes WHERE id=?",
                    [&node.id],
                    |r| r.get(0),
                )?;
                assert_eq!(owner, imported.id);
            }
            Ok(())
        })?;
    }
    assert_eq!(db.get_study_workbook(&study.id)?.unwrap(), before);
    assert_eq!(db.get_excerpt(&excerpt.id)?.unwrap(), source);
    let mut bad = aexus_mind::read_xmind_file(&path)?;
    bad.sheets[0].root.children[0]
        .extras
        .insert(LEGACY.into(), json!("native-root"));
    aexus_mind::write_xmind_file(&bad, &path)?;
    let count = db.list_study_sets(true)?.len();
    assert!(crate::exporters::import_xmind_as_study(&db, &path).is_err());
    assert_eq!(db.list_study_sets(true)?.len(), count);
    Ok(())
}
