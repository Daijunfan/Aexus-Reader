use super::*;
use aexus_mind::{Sheet, Topic};
use serde_json::{json, Value};

const STUDY: &str = "canonical-save-study";
const DETAILS: &str = "aexus.margin.nodeDetails";
const BASE: &str = "aexus.margin.richCardReadBase";

fn rich_topic(title: &str, timestamp: f64) -> Topic {
    let mut topic = Topic::new(title);
    topic.notes = "original body".into();
    topic.labels = vec!["kept tag".into()];
    topic.extras.insert(DETAILS.into(), json!({
        "title": title, "bodyText": "original body", "comments": [], "tags": ["kept tag"],
        "colorIndex": 2, "createdAt": 12.25, "updatedAt": timestamp,
        "nativeExtension": {"nested": ["keep", 7]}
    }));
    topic.extras.insert("unrelatedExtension".into(), json!({"keep": true}));
    topic
}

fn fixture(timestamp: f64) -> Result<(AexusDatabase, i64, Workbook)> {
    let db = AexusDatabase::open_in_memory()?;
    let mut root = rich_topic("Original title", timestamp);
    root.children.push(rich_topic("Untouched child", 0.0));
    let mut book = Workbook::new(vec![Sheet::new("Reader", root)]);
    book.metadata.insert("extension".into(), json!({"keep": [1, 2]}));
    let revision = db.save_study_workbook(STUDY, &book, Some(0))?;
    let (stored_revision, canonical) = db.get_study_workbook(STUDY)?.context("missing fixture")?;
    assert_eq!(stored_revision, revision);
    Ok((db, revision, canonical))
}

fn set_title(book: &mut Workbook, title: &str) {
    let root = &mut book.sheets[0].root;
    root.title = title.into();
    root.extras.get_mut(DETAILS).expect("rich fixture")["title"] = json!(title);
}

fn native_row(db: &AexusDatabase, id: &str) -> Result<(f64, Value)> {
    db.with_conn(|conn| {
        let (time, raw): (f64, String) = conn.query_row(
            "SELECT updated_at,payload_json FROM mindmap_nodes WHERE study_set_id=?1 AND id=?2",
            params![STUDY, id], |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        Ok((time, serde_json::from_str(&raw)?))
    })
}

fn persisted_book(db: &AexusDatabase) -> Result<Value> {
    db.with_conn(|conn| {
        let raw: String = conn.query_row(
            "SELECT payload_json FROM study_mind_maps WHERE study_set_id=?1",
            [STUDY], |row| row.get(0),
        )?;
        Ok(serde_json::from_str(&raw)?)
    })
}

fn persisted_state(db: &AexusDatabase) -> Result<Value> {
    db.with_conn(|conn| {
        let collect = |sql: &str| -> Result<Vec<String>> {
            let mut query = conn.prepare(sql)?;
            let rows = query.query_map([STUDY], |row| row.get::<_, String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        };
        Ok(json!({
            "workbook": collect("SELECT json_object('revision',revision,'payload',payload_json)
                FROM study_mind_maps WHERE study_set_id=?1")?,
            "native": collect("SELECT json_object('id',id,'updatedAt',updated_at,'payload',payload_json)
                FROM mindmap_nodes WHERE study_set_id=?1 ORDER BY id")?,
            "fts": collect("SELECT json_object('rowid',rowid,'kind',entity_kind,'id',entity_id,
                'study',study_set_id,'document',document_id,'page',page_index,
                'title',title,'body',body,'tags',tags) FROM aexus_fts
                WHERE study_set_id=?1 ORDER BY rowid")?
        }))
    })
}

#[test]
fn canonical_title_receipt_preserves_fields_and_fractional_native_time() -> Result<()> {
    let future = now_millis() + 86_400_000.25;
    let (db, first, before) = fixture(future)?;
    let id = before.sheets[0].root.id.clone();
    let (old_time, mut expected_native) = native_row(&db, &id)?;
    assert_eq!(old_time.fract(), 0.25);
    let mut submitted = before.clone();
    set_title(&mut submitted, "Saved title");
    let (revision, canonical) =
        db.save_study_workbook_canonical(STUDY, &submitted, Some(first))?;
    assert_eq!(revision, first + 1);

    let mut expected = serde_json::to_value(&submitted)?;
    expected["sheets"][0]["root"]["extras"][DETAILS]["updatedAt"] = json!(old_time + 1.0);
    assert_eq!(serde_json::to_value(&canonical)?, expected);
    assert_eq!(submitted.sheets[0].root.extras[DETAILS]["updatedAt"], json!(old_time));
    expected_native["title"] = json!("Saved title");
    expected_native["updatedAt"] = json!(old_time + 1.0);
    assert_eq!(native_row(&db, &id)?, (old_time + 1.0, expected_native));

    let (read_revision, read) = db.get_study_workbook(STUDY)?.context("missing saved book")?;
    assert_eq!(read_revision, revision);
    assert_eq!(serde_json::to_value(read)?, expected);

    // Existing Rust callers still receive one revision; a no-op does not touch native time.
    let legacy_revision = db.save_study_workbook(STUDY, &canonical, Some(revision))?;
    assert_eq!(legacy_revision, revision + 1);
    let (read_revision, read) = db.get_study_workbook(STUDY)?.context("missing legacy save")?;
    assert_eq!(read_revision, legacy_revision);
    assert_eq!(serde_json::to_value(read)?, expected);
    Ok(())
}

#[test]
fn canonical_receipt_preserves_native_body_for_supported_title_baselines() -> Result<()> {
    for accept_canonical_first in [false, true] {
        let (db, first, before) = fixture(0.0)?;
        let id = before.sheets[0].root.id.clone();
        db.with_conn(|conn| {
            conn.execute(
                "UPDATE mindmap_nodes SET payload_json=json_set(payload_json,
                    '$.bodyText','native body','$.updatedAt',updated_at+1000),
                    updated_at=updated_at+1000 WHERE id=?1",
                [&id],
            )?;
            Ok(())
        })?;
        let mut submitted = before.clone();
        set_title(&mut submitted, "First title");
        let (second, receipt) =
            db.save_study_workbook_canonical(STUDY, &submitted, Some(first))?;
        let details = &receipt.sheets[0].root.extras;
        assert_eq!(details[DETAILS]["bodyText"], "native body");
        assert_eq!(details[BASE]["bodyText"], "native body");
        assert_eq!(details[BASE]["workbookRevision"], json!(second));
        let stored = persisted_book(&db)?;
        let stored_extras = &stored["sheets"][0]["root"]["extras"];
        assert_eq!(stored_extras[DETAILS]["bodyText"], "original body");
        assert_eq!(stored_extras[DETAILS]["updatedAt"], before.sheets[0].root.extras[DETAILS]["updatedAt"]);
        assert!(stored_extras.get(BASE).is_none());

        let (current_revision, prior_title) = if accept_canonical_first {
            // Once the native body is adopted, subsequent title history starts from that receipt.
            let (third, accepted) =
                db.save_study_workbook_canonical(STUDY, &receipt, Some(second))?;
            assert!(!accepted.sheets[0].root.extras.contains_key(BASE));
            let mut next = accepted.clone();
            set_title(&mut next, "Second title");
            let (fourth, _) = db.save_study_workbook_canonical(STUDY, &next, Some(third))?;
            (fourth, accepted)
        } else {
            // Before adoption, the original submitted title baseline matches the deferred view.
            (second, before)
        };
        let (revision, restored_title) =
            db.save_study_workbook_canonical(STUDY, &prior_title, Some(current_revision))?;
        assert_eq!(restored_title.sheets[0].root.title, prior_title.sheets[0].root.title);
        assert_eq!(restored_title.sheets[0].root.extras[DETAILS]["bodyText"], "native body");
        assert_eq!(native_row(&db, &id)?.1["bodyText"], "native body");

        let mut next = restored_title;
        set_title(&mut next, "Later title");
        let (_, saved) = db.save_study_workbook_canonical(STUDY, &next, Some(revision))?;
        assert_eq!(saved.sheets[0].root.extras[DETAILS]["bodyText"], "native body");
        assert_eq!(native_row(&db, &id)?.1["bodyText"], "native body");
    }
    Ok(())
}

#[test]
fn canonical_read_failure_rolls_back_revision_native_rows_and_fts() -> Result<()> {
    for (mutation, malformed) in [
        ("payload_json=json_set(payload_json,'$.sheets','unreadable')", true),
        ("revision=NEW.revision+1", false),
    ] {
        let (db, revision, before) = fixture(0.0)?;
        let original_state = persisted_state(&db)?;
        // The write and FTS sync finish using the in-memory book. Only the canonical read
        // observes this poisoned persisted view, so its failure must roll back that whole write.
        db.with_conn(|conn| {
            conn.execute_batch(&format!(
                "CREATE TEMP TRIGGER poison_canonical_read AFTER INSERT ON main.study_mind_maps
                 WHEN NEW.study_set_id='canonical-save-study' BEGIN
                 UPDATE study_mind_maps SET {mutation} WHERE study_set_id=NEW.study_set_id; END;"
            ))?;
            Ok(())
        })?;
        let mut submitted = before.clone();
        set_title(&mut submitted, "Must roll back");
        let error = db.save_study_workbook_canonical(STUDY, &submitted, Some(revision))
            .err().context("canonical read should fail")?;
        if malformed {
            assert!(error.downcast_ref::<serde_json::Error>().is_some(), "{error:#}");
        } else {
            assert_eq!(error.to_string(), "工作簿保存后版本不一致");
        }
        assert_eq!(persisted_state(&db)?, original_state);
        db.with_conn(|conn| {
            conn.execute_batch("DROP TRIGGER poison_canonical_read;")?;
            Ok(())
        })?;
        let (next_revision, saved) =
            db.save_study_workbook_canonical(STUDY, &submitted, Some(revision))?;
        assert_eq!(next_revision, revision + 1);
        assert_eq!(saved.sheets[0].root.title, "Must roll back");
    }
    Ok(())
}
