use crate::{exporters::{export_notebook_package, import_study_package}, AexusDatabase, StudySet};
use aexus_mind::{Relationship, Sheet, Topic, Workbook};
use anyhow::Result;
use rusqlite::{params, OptionalExtension};
use serde_json::{json, Value};

fn payload(db: &AexusDatabase, table: &str, id: &str) -> Result<Value> {
    db.with_conn(|conn| {
        let raw: Option<String> = conn.query_row(&format!("SELECT payload_json FROM {table} WHERE id=?"),
            [id], |r| r.get(0)).optional()?;
        Ok(raw.map(|v| serde_json::from_str(&v)).transpose()?.unwrap_or(Value::Null))
    })
}

#[test]
fn legacy_relationships_round_trip_and_parallel_edges_keep_native_adjacency() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Main", vec![]);
    let other = StudySet::new("Other", vec![]);
    db.upsert_study_set(&study)?;
    db.upsert_study_set(&other)?;
    db.with_transaction(|tx| {
        for (sid, id, peer, child) in [
            (&study.id, "old-a", "old-b", None), (&study.id, "old-b", "old-a", None),
            (&study.id, "child-c", "child-d", Some("old-a")), (&study.id, "child-d", "child-c", Some("old-a")),
            (&other.id, "other-e", "other-f", None), (&other.id, "other-f", "other-e", None),
        ] {
            let row = json!({"id":id,"studySetID":sid,"title":id,"createdAt":1,"updatedAt":2,
                "childMindMapOwnerID":child,"hasChildMindMap":id=="old-a","linkedNodeIDs":[peer]});
            tx.execute("INSERT INTO mindmap_nodes(id,study_set_id,updated_at,payload_json) VALUES(?,?,2,?)",
                params![id,sid,row.to_string()])?;
        }
        for (sid, id, a, b) in [
            (&study.id,"legacy-edge","old-a","old-b"), (&study.id,"child-edge","child-c","child-d"),
            (&other.id,"other-edge","other-e","other-f"),
        ] {
            let row = json!({"id":id,"studySetID":sid,"sourceNodeID":a,"targetNodeID":b,
                "label":"Original","style":"curvedArrow","controlOffset":{"x":17.5,"y":-8},
                "createdAt":123,"futureAttributes":{"nested":[1,"value"]}});
            tx.execute("INSERT INTO cross_links(id,study_set_id,source_node_id,target_node_id,payload_json) VALUES(?,?,?,?,?)",
                params![id,sid,a,b,row.to_string()])?;
        }
        Ok(())
    })?;
    let native = |id| payload(&db, "cross_links", id);
    let old = native("legacy-edge")?;
    let child = native("child-edge")?;
    let foreign = native("other-edge")?;
    let (revision, mut book) = db.load_or_create_workbook(&study.id)?;
    assert_eq!(native("legacy-edge")?, old);
    assert_eq!(book.sheets[0].relationships.len(), 1);
    let old_graph_id = book.sheets[0].relationships[0].id.clone();
    let mut stale = book.clone();
    stale.sheets[0].relationships.clear();
    let first = &mut book.sheets[0].relationships[0];
    first.title = "Edited".into();
    let from = first.source.clone();
    let to = first.target.clone();
    let mut second = Relationship::new(&from, &to, "Parallel");
    second.native_fields.insert("aexus.margin.colorIndex".into(), json!(3));
    let second_id = second.id.clone();
    book.sheets[0].relationships.push(second);
    let current = db.save_study_workbook(&study.id, &book, Some(revision))?;
    let edited = native("legacy-edge")?;
    assert_eq!(edited["label"], "Edited");
    for key in ["id", "sourceNodeID", "targetNodeID", "controlOffset", "createdAt", "futureAttributes"] {
        assert_eq!(edited[key], old[key], "{key}");
    }
    assert_eq!(native(&second_id)?["sourceNodeID"], "old-a");
    assert!(db.save_study_workbook(&study.id, &stale, Some(revision)).is_err());
    assert_eq!(db.get_study_workbook(&study.id)?.unwrap().0, current);
    assert_eq!(native("legacy-edge")?, edited);
    assert_eq!(native(&second_id)?["label"], "Parallel");

    let dir = tempfile::tempdir()?;
    let path = dir.path().join("relations.marginpkg");
    export_notebook_package(&db, Some(&study.id), None, false, false, &path)?;
    let restored = AexusDatabase::open(dir.path().join("restored/library.sqlite"))?;
    // Force a failure after native rows have been inserted and verify the entire
    // archive import rolls back, including its receipt, before retrying the same file.
    restored.with_conn(|c| {
        c.execute_batch("CREATE TRIGGER fail_workbook BEFORE INSERT ON study_mind_maps
                         BEGIN SELECT RAISE(ABORT,'rollback probe'); END")?;
        Ok(())
    })?;
    assert!(import_study_package(&restored, &path).is_err());
    restored.with_conn(|c| {
        let partial: i64 = c.query_row("SELECT (SELECT count(*) FROM mindmap_nodes) +
            (SELECT count(*) FROM cross_links) + (SELECT count(*) FROM study_sets) +
            (SELECT count(*) FROM app_kv WHERE key LIKE 'import.package.v2/%')", [], |r| r.get(0))?;
        assert_eq!(partial, 0);
        c.execute_batch("DROP TRIGGER fail_workbook")?;
        Ok(())
    })?;
    let imported = import_study_package(&restored, &path)?;
    assert_eq!(import_study_package(&restored, &path)?.id, imported.id);
    assert_eq!(payload(&restored, "cross_links", "legacy-edge")?, edited);
    assert_eq!(restored.load_or_create_workbook(&imported.id)?.1.sheets[0].relationships.len(), 2);

    let mut revised = study.clone();
    revised.title = "Revised source".into();
    db.upsert_study_set(&revised)?;
    let revised_path = dir.path().join("revised.marginpkg");
    export_notebook_package(&db, Some(&study.id), None, false, false, &revised_path)?;
    let copy = import_study_package(&restored, &revised_path)?;
    assert_ne!(copy.id, imported.id);
    let (_, copied_book) = restored.load_or_create_workbook(&copy.id)?;
    let sheet = &copied_book.sheets[0];
    let edge = sheet.relationships.iter().find(|r| r.title == "Edited").unwrap();
    let edge_row = payload(&restored, "cross_links", super::row_key(edge))?;
    assert_eq!(edge_row["studySetID"], copy.id);
    assert_eq!(edge_row["sourceNodeID"], super::row_id(sheet.find(&edge.source).unwrap()));
    assert_eq!(edge_row["targetNodeID"], super::row_id(sheet.find(&edge.target).unwrap()));
    assert_eq!(edge_row["controlOffset"], edited["controlOffset"]);
    assert_eq!(edge_row["futureAttributes"], edited["futureAttributes"]);
    assert_eq!(payload(&restored, "cross_links", "legacy-edge")?, edited);

    book.sheets[0].relationships.retain(|r| r.id != old_graph_id);
    let current = db.save_study_workbook(&study.id, &book, Some(current))?;
    assert!(native("legacy-edge")?.is_null());
    for (id, peer) in [("old-a", "old-b"), ("old-b", "old-a")] {
        assert_eq!(payload(&db, "mindmap_nodes", id)?["linkedNodeIDs"], json!([peer]));
    }
    book.sheets[0].relationships.clear();
    for id in [&from, &to] {
        let details = book.sheets[0].find_mut(id).unwrap().extras.get_mut("aexus.margin.nodeDetails").unwrap();
        details["linkedNodeIDs"] = json!([]);
    }
    db.save_study_workbook(&study.id, &book, Some(current))?;
    assert!(native(&second_id)?.is_null());
    for id in ["old-a", "old-b"] {
        assert_eq!(payload(&db, "mindmap_nodes", id)?["linkedNodeIDs"], json!([]));
    }
    assert_eq!(native("child-edge")?, child);
    assert_eq!(native("other-edge")?, foreign);
    Ok(())
}

#[test]
fn independent_workbook_relationships_do_not_create_native_rows() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Imported", vec![]);
    db.upsert_study_set(&study)?;
    let mut a = Topic::new("A");
    let b = Topic::new("B");
    let relation = Relationship::new(&a.id, &b.id, "Workbook only");
    let mut marked = Relationship::new(&a.id, &b.id, "With imported metadata");
    marked.native_fields.insert(super::ROW.into(), json!(marked.id));
    let ids = [relation.id.clone(), marked.id.clone()];
    a.children.push(b);
    let mut sheet = Sheet::new("Imported", a);
    sheet.relationships.extend([relation, marked]);
    let mut book = Workbook::single_sheet(sheet);
    let revision = db.save_study_workbook(&study.id, &book, Some(0))?;
    for rel in &mut book.sheets[0].relationships { rel.title.push_str(" edited"); }
    db.save_study_workbook(&study.id, &book, Some(revision))?;
    for id in ids { assert!(payload(&db, "cross_links", &id)?.is_null()); }
    Ok(())
}
