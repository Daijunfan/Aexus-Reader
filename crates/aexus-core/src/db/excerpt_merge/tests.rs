use super::*;
use crate::models::{AexusDocument, DocumentFormat, StudySet};
use aexus_mind::Sheet;

const OLD_NATIVE_ID: &str = "legacy-old-card";
const TARGET_NATIVE_ID: &str = "legacy-target-card";

struct Fixture {
    db: AexusDatabase,
    study: StudySet,
    source: Excerpt,
    old: String,
    target: String,
}

fn native_topic(
    study: &StudySet,
    name: &str,
    native_id: &str,
    excerpt: &Excerpt,
    body: &str,
    secondary: &str,
) -> Topic {
    let mut topic = Topic::new(name);
    topic.notes = body.into();
    topic.set_source_metadata(
        Some(&excerpt.id), Some(&excerpt.document_id), Some(excerpt.page_index), Some(excerpt.color_index),
    );
    topic.extras.insert("aexus.margin.legacyNodeID".into(), json!(native_id));
    topic.extras.insert("aexus.margin.excerptIDs".into(), json!([excerpt.id, secondary]));
    topic.extras.insert(DETAILS.into(), json!({
        "id": native_id, "studySetID": study.id, "title": name,
        "bodyText": body, "excerptID": excerpt.id, "mergedExcerptIDs": [secondary],
        "documentID": excerpt.document_id, "pageIndex": excerpt.page_index,
        "comments": [], "tags": [], "colorIndex": excerpt.color_index,
        "createdAt": 1.0, "updatedAt": 1.0,
        "nativeExtension": { "keep": true }
    }));
    topic
}

fn fixture(already_attached: bool, target_image: Option<&str>) -> Result<Fixture> {
    let db = AexusDatabase::open_in_memory()?;
    let document = AexusDocument::new("Source", "/test/source.pdf", DocumentFormat::Pdf, 2, 0);
    db.upsert_document(&document)?;
    let study = StudySet::new("Merge", vec![document.id.clone()]);
    db.upsert_study_set(&study)?;
    let mut source = Excerpt::new(&study.id, &document.id, 0, "source text", 4);
    source.ocr_text = Some("  OCR answer \n".into());
    source.image_path = Some("/test/source.png".into());
    source.comment_text = Some("source comment".into());
    let primary = Excerpt::new(&study.id, &document.id, 1, "target primary", 2);
    let old = native_topic(&study, "Old", OLD_NATIVE_ID, &source, "Old body", "old-secondary");
    let mut target = native_topic(
        &study, "Target", TARGET_NATIVE_ID, &primary, "Target body", "target-secondary",
    );
    let details = target.extras.get_mut(DETAILS).context("missing details")?;
    details["imagePath"] = json!(target_image);
    details["comments"] = json!([{
        "id": "target-comment", "kind": "plainText", "content": "Target comment",
        "imagePath": null, "drawingStrokes": [], "createdAt": 1.0,
    }]);
    target.notes = "Target body\n\nTarget comment".into();
    target.extras.insert("aexusSources".into(), json!([
        { "excerptID": primary.id, "documentID": primary.document_id, "customField": "keep" }
    ]));
    if already_attached {
        target.extras.insert(MERGED_SOURCES.into(), json!([source.id]));
        merged_ids(target.extras.get_mut(DETAILS).context("missing details")?)?.push(json!(source.id));
    }
    source.linked_node_id = Some(old.id.clone());
    db.upsert_excerpt(&source)?;
    db.upsert_excerpt(&primary)?;
    let old_id = old.id.clone();
    let target_id = target.id.clone();
    let mut root = Topic::new("Merge");
    root.children = vec![old, target];
    db.create_study_with_workbook(&study, &Workbook::single_sheet(Sheet::new("Merge", root)))?;
    let source = db.get_excerpt(&source.id)?.context("missing source")?;
    Ok(Fixture { db, study, source, old: old_id, target: target_id })
}

fn workbook(fixture: &Fixture) -> Result<(i64, Workbook)> {
    fixture.db.get_study_workbook(&fixture.study.id)?.context("missing workbook")
}

fn native(db: &AexusDatabase, id: &str) -> Result<Value> {
    db.with_conn(|conn| {
        let raw: String = conn.query_row(
            "SELECT payload_json FROM mindmap_nodes WHERE id=?", [id], |row| row.get(0),
        )?;
        Ok(serde_json::from_str(&raw)?)
    })
}

fn snapshot(db: &AexusDatabase) -> Result<Vec<Vec<String>>> {
    db.with_conn(|conn| {
        [
            "SELECT json_object('id',id,'payload',payload_json) FROM excerpts ORDER BY id",
            "SELECT json_object('id',study_set_id,'revision',revision,'payload',payload_json)
             FROM study_mind_maps ORDER BY study_set_id",
            "SELECT json_object('id',id,'time',updated_at,'payload',payload_json)
             FROM mindmap_nodes ORDER BY id",
            "SELECT json_object('kind',entity_kind,'id',entity_id,'body',body)
             FROM aexus_fts ORDER BY rowid",
        ].into_iter().map(|sql| {
            let mut query = conn.prepare(sql)?;
            let rows = query.query_map([], |row| row.get::<_, String>(0))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        }).collect()
    })
}

#[test]
fn merge_moves_native_primary_and_preserves_target_sources() -> Result<()> {
    let fixture = fixture(false, Some("/test/target.png"))?;
    let (revision, before) = workbook(&fixture)?;
    let primary = before.sheets[0].find(&fixture.target).context("missing target")?
        .excerpt_id().context("missing primary")?.to_owned();
    let saved = fixture.db.merge_excerpt_into_topic(
        &fixture.source.id, fixture.source.updated_at, TARGET_NATIVE_ID, revision,
    )?;
    assert_eq!(saved.linked_node_id.as_deref(), Some(fixture.target.as_str()));
    assert_eq!(saved.text, fixture.source.text);
    assert_eq!(saved.ocr_text, fixture.source.ocr_text);
    assert_eq!(saved.image_path, fixture.source.image_path);
    assert_eq!(saved.comment_text, fixture.source.comment_text);
    assert_eq!(saved.color_index, fixture.source.color_index);
    assert!(saved.updated_at > fixture.source.updated_at);

    let target = native(&fixture.db, TARGET_NATIVE_ID)?;
    assert_eq!(target["bodyText"], "Target body\n\nOCR answer");
    assert_eq!(target["excerptID"], primary);
    assert_eq!(target["imagePath"], "/test/target.png");
    assert_eq!(target["colorIndex"], 2);
    assert_eq!(target["comments"][0]["content"], "Target comment");
    assert_eq!(target["nativeExtension"]["keep"], true);
    assert_eq!(target["mergedExcerptIDs"], json!(["target-secondary", saved.id]));
    let old = native(&fixture.db, OLD_NATIVE_ID)?;
    assert!(old["excerptID"].is_null());
    assert_eq!(old["mergedExcerptIDs"], json!(["old-secondary"]));
    assert_eq!(old["bodyText"], "Old body");

    let (after_revision, book) = workbook(&fixture)?;
    assert_eq!(after_revision, revision + 1);
    let old_topic = book.sheets[0].find(&fixture.old).context("missing old topic")?;
    assert!(old_topic.excerpt_id().is_none());
    assert!(!super::super::review_sync::node_source_ids(old_topic).any(|id| id == saved.id));
    let target_topic = book.sheets[0].find(&fixture.target).context("missing target topic")?;
    assert_eq!(target_topic.notes, "Target body\n\nOCR answer\n\nTarget comment");
    assert_eq!(target_topic.extras["aexusSources"][0]["customField"], "keep");
    fixture.db.with_conn(|conn| {
        let count: i64 = conn.query_row(
            "SELECT COUNT(*) FROM aexus_fts WHERE entity_kind='mindMapNode'
             AND entity_id=? AND body LIKE '%OCR answer%'",
            [&fixture.target], |row| row.get(0),
        )?;
        assert_eq!(count, 1);
        Ok(())
    })?;
    fixture.db.save_study_workbook(&fixture.study.id, &book, Some(after_revision))?;
    assert_eq!(
        fixture.db.get_excerpt(&saved.id)?.context("missing saved source")?.linked_node_id,
        saved.linked_node_id,
    );
    Ok(())
}

#[test]
fn existing_target_source_does_not_duplicate_body_and_only_fills_missing_image() -> Result<()> {
    let fixture = fixture(true, None)?;
    let (revision, _) = workbook(&fixture)?;
    let saved = fixture.db.merge_excerpt_into_topic(
        &fixture.source.id, fixture.source.updated_at, &fixture.target, revision,
    )?;
    let target = native(&fixture.db, TARGET_NATIVE_ID)?;
    assert_eq!(target["bodyText"], "Target body");
    assert_eq!(target["imagePath"], "/test/source.png");
    assert_eq!(
        target["mergedExcerptIDs"].as_array().context("missing sources")?.iter()
            .filter(|id| id.as_str() == Some(saved.id.as_str())).count(),
        1,
    );
    let (revision, _) = workbook(&fixture)?;
    let before = snapshot(&fixture.db)?;
    assert!(fixture.db.merge_excerpt_into_topic(
        &saved.id, saved.updated_at, &fixture.target, revision,
    ).is_err());
    assert_eq!(snapshot(&fixture.db)?, before);
    Ok(())
}

#[test]
fn stale_cross_study_and_late_failures_leave_all_rows_unchanged() -> Result<()> {
    let fixture = fixture(false, None)?;
    let foreign_study = StudySet::new("Other", vec![]);
    let foreign_topic = Topic::new("Other");
    let foreign_id = foreign_topic.id.clone();
    fixture.db.create_study_with_workbook(
        &foreign_study, &Workbook::single_sheet(Sheet::new("Other", foreign_topic)),
    )?;
    let (revision, mut book) = workbook(&fixture)?;
    let before = snapshot(&fixture.db)?;
    for (stamp, expected_revision, target) in [
        (fixture.source.updated_at + 1.0, revision, fixture.target.as_str()),
        (fixture.source.updated_at, revision + 1, fixture.target.as_str()),
        (fixture.source.updated_at, revision, fixture.old.as_str()),
        (fixture.source.updated_at, revision, foreign_id.as_str()),
    ] {
        assert!(fixture.db.merge_excerpt_into_topic(
            &fixture.source.id, stamp, target, expected_revision,
        ).is_err());
        assert_eq!(snapshot(&fixture.db)?, before);
    }
    // This malformed index is detected after native card updates. The enclosing
    // transaction must roll back both those writes and their timestamps.
    book.metadata.insert(SEEN_CAPTURES.into(), json!("invalid capture index"));
    let revision = fixture.db.save_study_workbook(&fixture.study.id, &book, Some(revision))?;
    let before = snapshot(&fixture.db)?;
    assert!(fixture.db.merge_excerpt_into_topic(
        &fixture.source.id, fixture.source.updated_at, &fixture.target, revision,
    ).is_err());
    assert_eq!(snapshot(&fixture.db)?, before);
    Ok(())
}

#[test]
fn virtual_mirror_keeps_the_canonical_origin_link_after_later_workbook_saves() -> Result<()> {
    let fixture = fixture(false, None)?;
    let mut mirror = fixture.source.clone();
    mirror.id = uuid::Uuid::new_v4().to_string().to_uppercase();
    mirror.page_index = 1;
    mirror.linked_node_id = None;
    fixture.db.upsert_excerpt(&mirror)?;
    fixture.db.with_transaction(|conn| {
        for (excerpt, origin) in [(&fixture.source, true), (&mirror, false)] {
            conn.execute(
                "INSERT INTO virtual_excerpt_members
                 (excerpt_id,group_id,study_set_id,document_id,page_index,is_origin,linked_node_id)
                 VALUES(?,?,?,?,?,?,?)",
                params![
                    excerpt.id, fixture.source.id, fixture.study.id, excerpt.document_id,
                    excerpt.page_index, origin, excerpt.linked_node_id.as_deref().unwrap_or(""),
                ],
            )?;
        }
        Ok(())
    })?;
    let (revision, _) = workbook(&fixture)?;
    let saved = fixture.db.merge_excerpt_into_topic(
        &mirror.id, mirror.updated_at, &fixture.target, revision,
    )?;
    assert_eq!(saved.id, mirror.id);
    assert!(saved.linked_node_id.is_none());
    let origin = fixture.db.get_excerpt(&fixture.source.id)?.context("missing origin")?;
    assert_eq!(origin.linked_node_id.as_deref(), Some(fixture.target.as_str()));
    let (revision, book) = workbook(&fixture)?;
    let topic = book.sheets[0].find(&fixture.target).context("missing target")?;
    assert!(super::super::review_sync::node_source_ids(topic).any(|id| id == origin.id));
    fixture.db.save_study_workbook(&fixture.study.id, &book, Some(revision))?;
    assert_eq!(
        fixture.db.get_excerpt(&origin.id)?.context("missing origin")?.linked_node_id,
        origin.linked_node_id,
    );
    assert!(fixture.db.get_excerpt(&mirror.id)?.context("missing mirror")?.linked_node_id.is_none());
    Ok(())
}
