use super::*;
use crate::models::StudySet;
use rusqlite::params;

#[test]
fn catalog_keeps_order_and_only_maps_live_members_of_the_requested_study() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Reader", vec!["shared".into()]);
    let other = StudySet::new("Other", vec!["shared".into()]);
    db.upsert_study_set(&study)?;
    db.upsert_study_set(&other)?;
    let mut first = Excerpt::new(&study.id, "shared", 1, "Original", 3);
    first.created_at = 10.0;
    first.ocr_text = Some("Image text".into());
    first.comment_text = Some("A note".into());
    first.tags = vec!["Tag".into()];
    let mut plain = Excerpt::new(&study.id, "shared", 1, "Unmapped", 2);
    plain.created_at = 20.0;
    let mut mirror = Excerpt::new(&study.id, "shared", 2, "Mirror", 3);
    mirror.created_at = 5.0;
    let foreign = Excerpt::new(&other.id, "shared", 1, "Other study", 3);
    for excerpt in [&mirror, &plain, &foreign, &first] { db.upsert_excerpt(excerpt)?; }
    db.with_transaction(|conn| {
        for (id, owner, page, origin) in [
            (first.id.as_str(), study.id.as_str(), 1, true),
            (mirror.id.as_str(), study.id.as_str(), 2, false),
            (foreign.id.as_str(), other.id.as_str(), 1, false),
            ("orphan-member", study.id.as_str(), 1, false),
        ] {
            conn.execute(
                "INSERT INTO virtual_excerpt_members
                 (excerpt_id,group_id,study_set_id,document_id,page_index,is_origin)
                 VALUES(?1,?2,?3,'shared',?4,?5)",
                params![id, first.id, owner, page, origin],
            )?;
        }
        Ok(())
    })?;
    let changes = || db.with_conn(|conn| {
        Ok(conn.query_row("SELECT total_changes()", [], |row| row.get::<_, i64>(0))?)
    });
    let before = changes()?;
    let catalog = db.study_excerpt_catalog(&study.id)?;
    assert_eq!(changes()?, before);
    assert_eq!(catalog.study_set_id, study.id);
    assert_eq!(catalog.excerpts.iter().map(|item| item.id.as_str()).collect::<Vec<_>>(),
        [first.id.as_str(), plain.id.as_str(), mirror.id.as_str()]);
    let expected = BTreeMap::from([
        (first.id.clone(), first.id.clone()), (mirror.id.clone(), first.id.clone()),
    ]);
    assert_eq!(catalog.virtual_group_by_excerpt_id, expected);
    let wire = serde_json::to_value(&catalog)?;
    assert_eq!(wire["studySetID"], study.id);
    assert_eq!(wire["virtualGroupByExcerptID"], serde_json::to_value(expected)?);
    let excerpts: Vec<Excerpt> = serde_json::from_value(wire["excerpts"].clone())?;
    assert_eq!(excerpts[0].ocr_text, first.ocr_text);
    assert_eq!(excerpts[0].comment_text, first.comment_text);
    assert_eq!(excerpts[0].tags, first.tags);
    Ok(())
}

#[test]
fn empty_catalog_is_distinct_from_missing_trashed_or_corrupt_data() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let mut study = StudySet::new("Active", Vec::new());
    assert!(db.study_excerpt_catalog("").is_err());
    assert!(db.study_excerpt_catalog(&study.id).is_err());
    db.upsert_study_set(&study)?;
    let empty = db.study_excerpt_catalog(&study.id)?;
    assert!(empty.excerpts.is_empty() && empty.virtual_group_by_excerpt_id.is_empty());
    let excerpt = Excerpt::new(&study.id, "source", 0, "Damaged", 0);
    db.upsert_excerpt(&excerpt)?;
    db.with_conn(|conn| {
        conn.execute("UPDATE excerpts SET payload_json='{' WHERE id=?1", [&excerpt.id])?;
        Ok(())
    })?;
    assert!(db.study_excerpt_catalog(&study.id).is_err());
    db.with_conn(|conn| {
        conn.execute("DELETE FROM excerpts WHERE id=?1", [&excerpt.id])?;
        Ok(())
    })?;
    study.is_trashed = true;
    db.upsert_study_set(&study)?;
    assert!(db.study_excerpt_catalog(&study.id).is_err());
    Ok(())
}
