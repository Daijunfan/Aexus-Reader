use super::*;
use anyhow::Context;

#[test]
fn duplicate_ids_abort_before_materializing_any_assets() -> Result<()> {
    let root = tempfile::tempdir()?;
    let src = root.path().join("duplicate.marginnotes");
    let db = AexusDatabase::open(root.path().join("target/reader.sqlite"))?;
    let conn = Connection::open(&src)?;
    conn.execute_batch(
        "CREATE TABLE ZBOOKNOTE(ZNOTEID TEXT,ZNOTETITLE TEXT);
        INSERT INTO ZBOOKNOTE VALUES('same','one'),('same','two');
        CREATE TABLE ZMEDIA(ZMD5 TEXT,ZDATA BLOB);
        INSERT INTO ZMEDIA VALUES('sample',X'89504E470D0A1A0A');",
    )?;
    drop(conn);
    let error =
        import(&db, &src, Destination::default()).expect_err("duplicate note must roll back");
    assert!(error.to_string().contains("Duplicate ZNOTEID"));
    assert_eq!(
        db.with_conn(
            |c| Ok(c.query_row("SELECT count(*) FROM study_sets", [], |r| r
                .get::<_, i64>(0))?)
        )?,
        0
    );
    assert_eq!(std::fs::read_dir(db.media_dir())?.count(), 0);
    Ok(())
}

#[test]
fn deeply_nested_native_nodes_keep_collapsed_and_cyclic_positions() -> Result<()> {
    let root = tempfile::tempdir()?;
    let bundle = root.path().join("native.mn4");
    std::fs::create_dir(&bundle)?;
    let conn = Connection::open(bundle.join("PersistentStore.sqlite"))?;
    conn.execute_batch("CREATE TABLE ZBOOKNOTE(ZNOTEID TEXT,ZNOTETITLE TEXT,ZMINDLINKS TEXT,ZMINDCLOSE INTEGER,ZMINDPOS TEXT);
        INSERT INTO ZBOOKNOTE VALUES('r','root','n1|fold',0,NULL),('fold','fold','hidden',1,NULL),
        ('hidden','hidden',NULL,0,'80,120'),('a','a','b',0,'112,160'),('b','b','a',0,'144,192');
        WITH RECURSIVE branch(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM branch WHERE n<2048)
        INSERT INTO ZBOOKNOTE SELECT 'n'||n,'n'||n,CASE WHEN n<2048 THEN 'n'||(n+1) END,0,NULL FROM branch;")?;
    drop(conn);
    let db = AexusDatabase::open(root.path().join("target/reader.sqlite"))?;
    let study = import(&db, &bundle, Destination::default())?;
    db.with_conn(|c|{
        let count:i64=c.query_row("SELECT count(*) FROM mindmap_nodes WHERE study_set_id=?",[&study.id],|r|r.get(0))?;
        assert_eq!(count,2053);
        let mut q=c.prepare("SELECT x,y FROM mindmap_nodes WHERE study_set_id=?1 AND json_extract(payload_json,'$.title')=?2")?;
        for (title,position) in [("root",(72.,99.)),("n1",(270.,64.)),("n2048",(72.+2048.*198.,64.)),
            ("fold",(270.,134.)),("hidden",(20.,30.)),("a",(28.,40.)),("b",(36.,48.))] {
            let actual=q.query_row(params![study.id,title],|r|Ok((r.get::<_,f64>(0)?,r.get::<_,f64>(1)?))).with_context(||title.to_owned())?;
            assert_eq!(actual,position,"{title}");
        }
        Ok(())
    })
}
