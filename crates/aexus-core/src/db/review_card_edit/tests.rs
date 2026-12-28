use super::*;
use aexus_review::ReviewRating;
use serde_json::json;

fn fields(value: Value) -> Fields { value.as_object().unwrap().clone() }

fn snapshot(card: &Flashcard) -> Result<Fields> {
    let value = serde_json::to_value(card)?;
    Ok(EDITABLE.iter().map(|key| ((*key).to_owned(), value[*key].clone())).collect())
}

fn patch(db: &AexusDatabase, opened: &Flashcard, changes: Value) -> Result<Flashcard> {
    let changes = fields(changes);
    let mut expected = snapshot(opened)?;
    let question = QUESTION.iter().any(|key| changes.contains_key(*key));
    expected.retain(|key, _| changes.contains_key(key) || (question && QUESTION.contains(&key.as_str())));
    db.patch_flashcard_text(&opened.id, &expected, &changes)
}

#[test]
fn editor_preserves_concurrent_ratings_and_only_removes_the_selected_card() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("edit", vec![]);
    db.upsert_study_set(&study)?;
    let excerpt: Excerpt = serde_json::from_value(json!({
        "id":"source", "studySetID":study.id, "documentID":"doc", "pageIndex":1,
        "text":"one", "colorIndex":2, "createdAt":1, "updatedAt":2
    }))?;
    db.upsert_excerpt(&excerpt)?;
    let mut opened = Flashcard::new(&study.id,"original","front","prompt","one");
    opened.source_excerpt_id = Some(excerpt.id.clone());
    opened.color_index = 2;
    db.upsert_flashcard(&opened)?;
    let mut sibling = opened.clone();
    sibling.id.push_str("#c1");
    db.upsert_flashcard(&sibling)?;
    db.rate_flashcard(&opened.id, ReviewRating::Good, 71)?;
    db.rate_flashcard(&sibling.id, ReviewRating::Easy, 50)?;
    let scheduled = db.get_flashcard(&opened.id)?.unwrap();
    let logs = db.list_review_logs(Some(&study.id))?;
    let mut other_edit = excerpt.clone();
    other_edit.tags = vec!["other editor".into()];
    db.upsert_excerpt(&other_edit)?;
    let saved = patch(&db,&opened,json!({"backContent":"two","tags":["tag,#more"],"deckName":" new "}))?;
    assert_eq!(saved.deck_name, "new");
    assert_eq!(saved.tags, ["tag","more"]);
    assert_eq!(saved.is_question_manually_edited, opened.is_question_manually_edited);
    assert_eq!(saved.due_at, scheduled.due_at);
    assert_eq!(saved.reps, scheduled.reps);
    let origin = db.get_excerpt(&excerpt.id)?.unwrap();
    assert_eq!(origin.text, "two");
    assert_eq!(origin.tags, ["other editor"]);
    let changed = patch(&db,&saved,json!({"questionMode":"cloze","clozeMarkup":"==term=="}))?;
    assert_eq!(changed.front_prompt, "[…]");
    assert_eq!(changed.cloze_markup, "{{c1::term}}");
    assert_eq!(changed.is_question_manually_edited, Some(true));
    assert!(db.delete_review_card(&changed.id,&snapshot(&opened)?).is_err());
    assert!(db.delete_review_card(&changed.id,&Fields::new()).is_err());
    db.delete_review_card(&changed.id, &snapshot(&changed)?)?;
    assert!(db.get_flashcard(&changed.id)?.is_none());
    assert!(db.get_flashcard(&sibling.id)?.is_some());
    assert_eq!(db.list_review_logs(Some(&study.id))?,logs);
    db.with_conn(|conn| {
        for sql in ["SELECT count(*) FROM review_undo WHERE card_id=?",
                    "SELECT count(*) FROM aexus_fts WHERE entity_id=? AND entity_kind='flashcard'"] {
            let count = |id: &str| conn.query_row(sql, [id], |r| r.get::<_,i64>(0));
            assert_eq!(count(&changed.id)?,0);
            assert_eq!(count(&sibling.id)?,1);
        }
        Ok(())
    })?;
    let split = patch(&db,&sibling,json!({"backContent":"split answer"}))?;
    assert_eq!(split.is_question_manually_edited, sibling.is_question_manually_edited);
    assert_eq!(db.get_excerpt(&excerpt.id)?.unwrap().text,"two");
    Ok(())
}

#[test]
fn edits_validate_fields_and_do_not_replace_a_newer_source() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("guard", vec![]);
    db.upsert_study_set(&study)?;
    let mut card = Flashcard::new(&study.id,"deck","title","prompt","old");
    card.source_excerpt_id = Some("source".into());
    db.upsert_flashcard(&card)?;
    let ex: Excerpt = serde_json::from_value(json!({
        "id":"source","studySetID":study.id,"documentID":"d","pageIndex":0,
        "text":"new source","createdAt":1,"updatedAt":2
    }))?;
    db.upsert_excerpt(&ex)?;
    for invalid in [json!({"dueAt":1}),json!({"colorIndex":-1}),json!({"tags":"wrong"}),json!({"questionMode":"invalid"})] {
        assert!(patch(&db,&card,invalid).is_err());
    }
    assert!(db.patch_flashcard_text(&card.id, &fields(json!({"frontTitle":"title"})),
        &fields(json!({"frontTitle":"changed"}))).is_err());
    let mut stale = snapshot(&card)?;
    stale.insert("questionMode".into(),json!("cloze"));
    assert!(db.patch_flashcard_text(&card.id,&stale,&fields(json!({"frontTitle":"changed"}))).is_err());
    let updated = patch(&db,&card,json!({"frontPrompt":"  prompt\r\n", "backContent":"card only"}))?;
    assert_eq!(updated.is_question_manually_edited, card.is_question_manually_edited);
    assert_eq!(db.get_excerpt("source")?.unwrap(),ex);
    assert!(patch(&db,&card,json!({"backContent":"older draft"})).is_err());
    Ok(())
}

#[test]
fn native_single_comment_keeps_its_identity_and_composite_sources_stay_intact() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("source", vec![]);
    db.upsert_study_set(&study)?;
    let original = json!({"id":"node","studySetID":study.id,"title":"note","bodyText":"excerpt text",
        "comments":[{"kind":"text","id":"comment","content":"{{c1::answer}}","assetID":"keep"}],
        "mergedExcerptIDs":[],"tags":[],"updatedAt":1,"extension":true});
    db.with_transaction(|conn| {
        conn.execute("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json)
            VALUES('node',?1,NULL,0,0,0,200,100,1,?2)",params![study.id,original.to_string()])?;
        Ok(())
    })?;
    let mut card = Flashcard::new(&study.id,"deck","front","prompt"," answer ");
    card.source_node_id = Some("node".into());
    card.question_mode = FlashcardQuestionMode::ExcerptToComment;
    db.upsert_flashcard(&card)?;
    let saved = patch(&db,&card,json!({"backContent":"edited"}))?;
    let read = || db.with_conn(|conn| {
        let raw: String = conn.query_row("SELECT payload_json FROM mindmap_nodes WHERE id='node'", [], |r| r.get(0))?;
        Ok(serde_json::from_str::<Value>(&raw)?)
    });
    let mut node = read()?;
    assert_eq!(node["comments"][0],json!({"kind":"text","id":"comment","content":"edited","assetID":"keep"}));
    assert_eq!(node["bodyText"],"excerpt text");
    assert_eq!(node["extension"],true);
    node["comments"].as_array_mut().unwrap().push(json!({"kind":"image","id":"another","content":"edited"}));
    db.with_transaction(|conn| {
        conn.execute("UPDATE mindmap_nodes SET payload_json=? WHERE id='node'",[node.to_string()])?;
        Ok(())
    })?;
    patch(&db,&saved,json!({"backContent":"composite"}))?;
    assert_eq!(read()?,node);
    Ok(())
}

#[test]
fn batch_changes_are_atomic_on_conflict_and_preserve_other_fields() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Batch", vec![]);
    db.upsert_study_set(&study)?;
    let mut cards = Vec::new();
    for title in ["Alpha", "Beta", "Gamma"] {
        let card = Flashcard::new(&study.id, "Batch", title, title, "answer");
        db.upsert_flashcard(&card)?;
        cards.push((card.id.clone(), snapshot(&card)?));
    }
    let ids: Vec<_> = cards.iter().map(|c| c.0.clone()).collect();
    db.rate_flashcard(&ids[0], ReviewRating::Good, 90)?;
    let scheduled = db.get_flashcard(&ids[0])?.unwrap();
    let star = |ids: Vec<String>| db.apply_review_batch(&ReviewBatch::Star {ids, starred:true});
    star(vec![ids[2].clone()])?;
    assert!(star(ids.clone()).is_err());
    assert_eq!(db.get_flashcard(&ids[0])?.as_ref(), Some(&scheduled));
    assert!(db.apply_review_batch(&ReviewBatch::Remove {cards:cards.clone()}).is_err());
    for id in &ids { assert!(db.get_flashcard(id)?.is_some()); }
    star(ids[..2].to_vec())?;
    assert_eq!(db.get_flashcard(&ids[0])?.unwrap().reps, scheduled.reps);
    for (_, expected) in &mut cards { expected.insert("isStarred".into(),json!(true)); }
    db.apply_review_batch(&ReviewBatch::Remove {cards})?;
    for id in &ids { assert!(db.get_flashcard(id)?.is_none()); }
    assert!(db.search_full_text("Alpha", 10)?.is_empty());
    assert_eq!(db.list_review_logs(Some(&study.id))?.len(),1);
    Ok(())
}

#[test]
fn flashcard_recolor_syncs_mindmap_topic_fill_and_border() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Recolor", vec![]);
    let palette = crate::highlight_palette();
    let mut topic = aexus_mind::Topic::new("Card");
    topic.set_source_metadata(None, None, None, Some(1));
    topic.style.fill = Some(palette[1].card_header.to_owned());
    topic.style.border = Some(palette[1].branch_wire.to_owned());
    topic.extras.insert(
        "aexus.margin.nodeDetails".into(),
        json!({
            "title": "Card",
            "bodyText": "answer",
            "colorIndex": 1,
            "comments": [],
            "tags": []
        }),
    );
    let tid = topic.id.clone();
    let wb = Workbook::single_sheet(aexus_mind::Sheet::new("Main", topic));
    db.create_study_with_workbook(&study, &wb)?;

    let mut card = Flashcard::new(&study.id, "Deck", "Front", "Prompt", "answer");
    card.source_node_id = Some(tid.clone());
    card.color_index = 1;
    db.upsert_flashcard(&card)?;

    let saved = patch(&db, &card, json!({"colorIndex": 4}))?;
    assert_eq!(saved.color_index, 4);

    let (_, wb_after) = db.get_study_workbook(&study.id)?.context("missing workbook")?;
    let updated = wb_after.sheets[0].find(&tid).context("missing topic")?;
    assert_eq!(updated.color_index(), Some(4));
    assert_eq!(updated.style.fill.as_deref(), Some(palette[4].card_header));
    assert_eq!(updated.style.border.as_deref(), Some(palette[4].branch_wire));
    assert_eq!(updated.extras["aexus.margin.nodeDetails"]["colorIndex"], 4);
    Ok(())
}

#[test]
fn card_removal_and_batch_remove_clean_card_link_origins() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Origins", vec![]);
    db.upsert_study_set(&study)?;

    let c1 = Flashcard::new(&study.id, "Deck", "One", "Q1", "A1");
    let c2 = Flashcard::new(&study.id, "Deck", "Two", "Q2", "A2");
    db.upsert_flashcard(&c1)?;
    db.upsert_flashcard(&c2)?;
    db.with_conn(|conn| {
        for (cid, nid) in [(&c1.id, "node-1"), (&c2.id, "node-2")] {
            conn.execute(
                "INSERT INTO card_link_origins(card_id,study_set_id,original_node_id) VALUES (?1,?2,?3)",
                params![cid, study.id, nid],
            )?;
        }
        Ok(())
    })?;

    db.delete_review_card(&c1.id, &snapshot(&c1)?)?;
    db.apply_review_batch(&ReviewBatch::Remove {
        cards: vec![(c2.id.clone(), snapshot(&c2)?)],
    })?;

    db.with_conn(|conn| {
        let count: i64 = conn.query_row(
            "SELECT COUNT(*) FROM card_link_origins WHERE card_id IN (?1,?2)",
            params![c1.id, c2.id],
            |r| r.get(0),
        )?;
        assert_eq!(count, 0);
        Ok(())
    })?;
    Ok(())
}
