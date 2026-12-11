use super::*;
use crate::{db::write_graph_workbook, AexusDatabase, StudySet};
use aexus_mind::Topic;

#[test]
fn frame_bounds_prefer_legacy_rows_and_expand_collapsed_layout_as_fallback() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Frames", vec![]);
    db.upsert_study_set(&study)?;
    let mut root = Topic::new("Root");
    root.collapsed = true;
    let mut child = Topic::new("Child");
    child.extras.insert("aexus.margin.legacyNodeID".into(), json!("old-node"));
    let ids = vec![child.id.clone()];
    root.children.push(child);
    let sheet = Sheet::new("Sheet", root);
    db.with_transaction(|conn| {
        conn.execute("INSERT INTO mindmap_nodes(id,study_set_id,x,y,width,height,updated_at,payload_json)
            VALUES('old-node',?1,10,20,248,108,1,'{}')", [&study.id])?;
        let rect = frame_member_rect(&sheet, &ids, Some((conn, &study.id)))?;
        assert_eq!((rect.x, rect.y, rect.width, rect.height), (-16., -12., 300., 172.));
        let fallback = frame_member_rect(&sheet, &ids, None)?;
        let [x,y,w,h] = expanded_rects(&sheet)[&ids[0]];
        assert_eq!((fallback.x,fallback.y,fallback.width,fallback.height), (x-26.,y-32.,w+52.,h+64.));
        assert_eq!(frame_member_rect(&sheet, &[], None)?.width, 420.);
        Ok(())
    })
}

#[test]
fn frame_cas_is_a_single_native_writer_and_retains_scope_and_unknown_fields() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Frames", vec![]);
    db.upsert_study_set(&study)?;
    let mut sheet = Sheet::new("Child canvas", Topic::new("Card"));
    sheet.extras.insert("aexus.margin.childMapID".into(), json!("owner"));
    sheet.root.extras.insert("aexus.margin.legacyNodeID".into(), json!("old-node"));
    let mut book = Workbook::single_sheet(sheet);
    let revision = db.save_study_workbook(&study.id, &book, Some(0))?;
    db.with_conn(|conn| {
        conn.execute_batch("CREATE TEMP TABLE frame_writes(kind TEXT);
            CREATE TEMP TRIGGER frame_insert AFTER INSERT ON main.mindmap_frames BEGIN INSERT INTO frame_writes VALUES('insert'); END;
            CREATE TEMP TRIGGER frame_update AFTER UPDATE ON main.mindmap_frames BEGIN INSERT INTO frame_writes VALUES('update'); END;")?;
        Ok(())
    })?;
    let mut frame = Boundary::new(vec![book.sheets[0].root.id.clone()], "Frame");
    frame.native_fields.insert(ROW.into(), json!("old-frame"));
    frame.native_fields.insert(COLOR.into(), json!(3));
    book.sheets[0].boundaries.push(frame);
    let rect = CodableRect { x:5.,y:7.,width:250.,height:170.,is_normalized:false };
    let save = |book: &Workbook, revision, edit| db.with_transaction(|c| {
        write_graph_workbook(c,&study.id,book,Some(revision),None,Some(edit))
    });
    let changes = || db.with_conn(|c| {
        Ok(c.query_row("SELECT count(*),count(*) FILTER(WHERE kind='update') FROM frame_writes",[],
            |r| Ok((r.get::<_,usize>(0)?,r.get::<_,usize>(1)?)))?)
    });
    assert!(save(&book,revision-1,GraphAnnotationEdit::CreateFrame("old-frame",rect)).is_err());
    assert_eq!(changes()?,(0,0));
    let next = save(&book,revision,GraphAnnotationEdit::CreateFrame("old-frame",rect))?;
    assert_eq!(changes()?,(1,0));
    let read = || db.with_conn(|c| {
        let raw:String=c.query_row("SELECT payload_json FROM mindmap_frames WHERE id='old-frame'",[],|r|r.get(0))?;
        Ok(serde_json::from_str::<Value>(&raw)?)
    });
    let created=read()?;
    assert_eq!(created["nodeIDs"],json!(["old-node"]));
    assert_eq!(created["childMindMapOwnerID"],"owner");
    assert_eq!(created["rect"]["width"],250.);
    db.with_conn(|c| {
        c.execute("UPDATE mindmap_frames SET payload_json=json_set(payload_json,'$.futureFeature','retained') WHERE id='old-frame'",[])?;
        Ok(())
    })?;
    book.sheets[0].boundaries[0].title="Edited".into();
    book.sheets[0].boundaries[0].native_fields.insert(RECT.into(),json!({"x":11,"y":13,"width":300,"height":180}));
    let next=db.save_study_workbook(&study.id,&book,Some(next))?;
    let edited=read()?;
    assert_eq!(edited["futureFeature"],"retained");
    assert_eq!(edited["createdAt"],created["createdAt"]);
    assert_eq!(edited["rect"]["width"],300.);
    assert_eq!(edited[RECT]["height"],180.);
    book.sheets[0].boundaries.clear();
    assert!(save(&book,next-1,GraphAnnotationEdit::DeleteFrame("old-frame")).is_err());
    assert_eq!(read()?,edited);
    let next=save(&book,next,GraphAnnotationEdit::DeleteFrame("old-frame"))?;
    assert!(read().is_err());
    db.with_conn(|c| {
        c.execute("INSERT INTO mindmap_frames(id,study_set_id,payload_json) VALUES('unprojected',?1,?2)",
            params![study.id,{ let mut raw=created.clone(); raw["id"]=json!("unprojected"); raw.to_string() }])?;
        Ok(())
    })?;
    save(&book,next,GraphAnnotationEdit::DeleteFrame("unprojected"))?;
    assert_eq!(db.with_conn(|c| Ok(c.query_row("SELECT count(*) FROM mindmap_frames",[],|r|r.get::<_,usize>(0))?))?,0);
    Ok(())
}
