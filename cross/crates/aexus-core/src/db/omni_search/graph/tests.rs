use super::*;
use crate::db::{rows, AexusDatabase};
use crate::models::{Excerpt, MindMapNode};
use aexus_mind::Sheet;
use anyhow::Context;
use rusqlite::params;
use serde_json::json;

fn fixture() -> Result<(AexusDatabase, StudySet)> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Study", Vec::new());
    db.upsert_study_set(&study)?;
    Ok((db, study))
}

fn topic(id: &str, title: &str) -> Topic {
    let mut topic = Topic::new(title);
    topic.id = id.into();
    topic
}

fn native_row(study: &StudySet, id: &str, title: &str) -> Result<MindMapNode> {
    Ok(serde_json::from_value(json!({
        "id": id, "studySetID": study.id, "title": title,
        "createdAt": 1.0, "updatedAt": 1.0
    }))?)
}

fn store_node(conn: &Connection, node: &MindMapNode) -> Result<()> {
    conn.execute(
        "INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,updated_at,payload_json)
         VALUES(?1,?2,?3,?4,?5,?6)",
        params![node.id, node.study_set_id, node.parent_id, node.sort_order,
            node.updated_at, serde_json::to_string(node)?],
    )?;
    Ok(())
}

fn store_book(conn: &Connection, study: &StudySet, book: &Workbook) -> Result<()> {
    conn.execute(
        "INSERT INTO study_mind_maps(study_set_id,revision,payload_json) VALUES(?1,7,?2)",
        params![study.id, serde_json::to_string(book)?],
    )?;
    Ok(())
}

fn snapshot(db: &AexusDatabase, study: &StudySet) -> Result<GraphSnapshot> {
    db.with_conn(|conn| {
        let tx = conn.transaction()?;
        let graph = load(&tx, study)?;
        tx.commit()?;
        Ok(graph)
    })
}

#[test]
fn stored_projection_hydrates_text_without_writes_or_resource_map() -> Result<()> {
    let (db, study) = fixture()?;
    let mut old = native_row(&study, "legacy", "native before")?;
    old.body_text = "old body".into();
    old.tags = vec!["old tag".into()];
    old.document_id = Some("deleted-document".into());
    old.page_index = Some(4);
    old.color_index = 2;
    let mut current = old.clone();
    current.title = "native after".into();
    current.body_text = "body-only".into();
    current.tags = vec!["native tag".into()];
    current.color_index = 3;
    current.updated_at = 2.0;
    current.comments = serde_json::from_value(json!([{
        "id": "real-comment", "kind": "markdown", "content": "comment-only", "createdAt": 1.0
    }]))?;
    let mut root = topic("canonical", "independent outline title");
    root.labels = vec!["independent tag".into()];
    root.notes = "old body".into();
    root.extras.insert(LEGACY_ID.into(), json!(old.id));
    root.extras.insert(DETAILS.into(), serde_json::to_value(&old)?);
    root.native_fields.insert("image".into(), json!("AAEC"));
    let mut book = Workbook::single_sheet(Sheet::new("Sheet", root));
    book.resources.insert("media.bin".into(), "AAEC".into());
    db.with_conn(|conn| {
        store_node(conn, &current)?;
        store_book(conn, &study, &book)?;
        let before: String = conn.query_row(
            "SELECT payload_json FROM study_mind_maps WHERE study_set_id=?1", [&study.id], |r| r.get(0),
        )?;
        let tx = conn.transaction()?;
        let (revision, text) = rows::read_text_workbook(&tx, &study.id)?.context("text workbook")?;
        assert_eq!(revision, 7);
        assert!(text.resources.is_empty());
        assert_eq!(text.sheets[0].root.native_fields["image"], json!("AAEC"));
        let (_, full) = rows::read_workbook(&tx, &study.id)?.context("full workbook")?;
        assert_eq!(full.resources, book.resources);
        let graph = load(&tx, &study)?;
        assert_eq!(graph.nodes.len(), 1);
        let node = graph.find("legacy").context("proven legacy alias")?;
        assert_eq!(node.node_id, "canonical");
        assert_eq!(node.study_set_id, study.id);
        assert_eq!(node.study_title, study.title);
        assert_eq!(node.title, "independent outline title");
        assert_eq!(node.tags, ["independent tag"]);
        assert_eq!(node.body, "body-only");
        assert_eq!(node.document_id.as_deref(), Some("deleted-document"));
        assert_eq!(node.page_index, Some(4));
        assert_eq!(node.color_index, Some(3));
        assert_eq!(node.comments.len(), 1);
        assert_eq!(node.comments[0].id, "real-comment");
        assert_eq!(node.comments[0].kind, CommentBlockKind::Markdown);
        assert_eq!(node.comments[0].content, "comment-only");
        let after: (i64, String) = tx.query_row(
            "SELECT revision,payload_json FROM study_mind_maps WHERE study_set_id=?1",
            [&study.id], |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        assert_eq!(after, (7, before));
        tx.commit()?;
        Ok(())
    })
}

#[test]
fn stored_tree_order_and_nearest_five_ancestors_preserve_metadata_absence() -> Result<()> {
    let (db, study) = fixture()?;
    let mut chain = topic("leaf", "Leaf");
    chain.notes = "must not replace empty native body".into();
    chain.extras.insert(DETAILS.into(), json!({
        "bodyText": "", "comments": [], "documentID": "old-document", "pageIndex": 4
    }));
    chain.extras.insert("aexusDocumentID".into(), Value::Null);
    chain.extras.insert("aexusPageIndex".into(), json!(i64::MAX));
    for (id, title) in [("root", "Root"), ("one", "One"), ("empty", ""),
        ("three", "Three"), ("four", "Four"), ("five", "Five")].into_iter().rev() {
        let mut parent = topic(id, title);
        parent.children.push(chain);
        chain = parent;
    }
    let mut floating = topic("floating", "Floating");
    floating.foreign_id = Some("unproven-foreign-id".into());
    floating.notes = "plain notes".into();
    let mut sheet = Sheet::new("First", chain);
    sheet.floating.push(floating);
    let book = Workbook::new(vec![sheet, Sheet::new("Second", topic("second", "Second"))]);
    db.with_conn(|conn| store_book(conn, &study, &book))?;
    let graph = snapshot(&db, &study)?;
    assert_eq!(graph.nodes.iter().map(|node| node.node_id.as_str()).collect::<Vec<_>>(),
        ["root", "one", "empty", "three", "four", "five", "leaf", "floating", "second"]);
    let leaf = graph.find("leaf").context("leaf")?;
    assert_eq!(leaf.ancestor_titles, ["One", "Three", "Four", "Five"]);
    assert!(leaf.body.is_empty());
    assert!(leaf.document_id.is_none());
    assert!(leaf.page_index.is_none());
    assert!(leaf.color_index.is_none());
    assert_eq!(graph.find("floating").context("floating")?.body, "plain notes");
    assert!(graph.find("unproven-foreign-id").is_none());
    Ok(())
}

#[test]
fn legacy_projection_keeps_real_rows_in_native_order_without_materializing() -> Result<()> {
    let (db, study) = fixture()?;
    let mut parent = native_row(&study, "legacy-parent", "Parent")?;
    parent.sort_order = 1;
    let mut child = native_row(&study, "legacy-child", "Child")?;
    child.parent_id = Some(parent.id.clone());
    child.updated_at = 2.0;
    let mut earlier = native_row(&study, "legacy-earlier", "Earlier")?;
    earlier.parent_id = Some(parent.id.clone());
    let mut capture = Excerpt::new(&study.id, "missing-document", 2, "Capture only", 0);
    capture.linked_node_id = Some("missing-native-row".into());
    db.with_conn(|conn| {
        for node in [&child, &earlier, &parent] { store_node(conn, node)?; }
        conn.execute(
            "INSERT INTO excerpts(id,study_set_id,document_id,page_index,color_index,created_at,payload_json)
             VALUES(?1,?2,?3,?4,?5,?6,?7)",
            params![capture.id, capture.study_set_id, capture.document_id, capture.page_index,
                capture.color_index, capture.created_at, serde_json::to_string(&capture)?],
        )?;
        Ok(())
    })?;
    let first = snapshot(&db, &study)?;
    let second = snapshot(&db, &study)?;
    assert_eq!(first.nodes.iter().map(|node| node.title.as_str()).collect::<Vec<_>>(),
        ["Earlier", "Child", "Parent"]);
    assert_eq!(first.nodes.iter().map(|node| &node.node_id).collect::<Vec<_>>(),
        second.nodes.iter().map(|node| &node.node_id).collect::<Vec<_>>());
    let child = first.find("legacy-child").context("legacy child")?;
    assert!(uuid::Uuid::parse_str(&child.node_id).is_ok());
    assert_ne!(child.node_id, "legacy-child");
    assert_eq!(child.ancestor_titles, ["Parent"]);
    assert!(child.document_id.is_none());
    assert!(child.page_index.is_none());
    assert!(first.find("missing-native-row").is_none());
    db.with_conn(|conn| {
        let stored: i64 = conn.query_row("SELECT COUNT(*) FROM study_mind_maps", [], |r| r.get(0))?;
        let nodes: i64 = conn.query_row("SELECT COUNT(*) FROM mindmap_nodes", [], |r| r.get(0))?;
        assert_eq!(stored, 0);
        assert_eq!(nodes, 3);
        Ok(())
    })
}

#[test]
fn alias_proof_is_same_study_and_ambiguous_ids_never_pick_a_node() -> Result<()> {
    let (db, study) = fixture()?;
    let other = StudySet::new("Other", Vec::new());
    let mut root = topic("one", "One");
    root.extras.insert(LEGACY_ID.into(), json!("shared-legacy"));
    let mut child = topic("two", "Two");
    child.extras.insert(LEGACY_ID.into(), json!("shared-legacy"));
    let mut foreign = topic("three", "Three");
    foreign.extras.insert(LEGACY_ID.into(), json!("other-study-node"));
    root.children.extend([child, foreign]);
    let mut sheet = Sheet::new("Sheet", root);
    let duplicate = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee";
    sheet.floating.extend([topic(duplicate, "Duplicate lower"),
        topic(&duplicate.to_uppercase(), "Duplicate upper")]);
    let book = Workbook::single_sheet(sheet);
    db.with_conn(|conn| {
        store_node(conn, &native_row(&study, "shared-legacy", "Legacy")?)?;
        store_node(conn, &native_row(&other, "other-study-node", "Foreign")?)?;
        store_book(conn, &study, &book)
    })?;
    let graph = snapshot(&db, &study)?;
    assert_eq!(graph.nodes.len(), 3);
    assert!(graph.find("one").is_some());
    assert!(graph.find("two").is_some());
    assert!(graph.find("three").is_some());
    assert!(graph.find("shared-legacy").is_none());
    assert!(graph.find("other-study-node").is_none());
    assert!(graph.find(duplicate).is_none());
    Ok(())
}
