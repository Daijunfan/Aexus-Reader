use super::*;
use crate::db::{projected_root::KEY as MARKER, HistoryDirection, StudyHistoryEdit};

const MAIN: &str = "F0000000-0000-4000-8000-000000000001";
const OWNER: &str = "F0000000-0000-4000-8000-000000000002";
const NESTED: &str = "F0000000-0000-4000-8000-000000000003";

fn native_graph(db: &AexusDatabase) -> Result<StudySet> {
    let study = StudySet::new("atlas", Vec::new());
    db.upsert_study_set(&study)?;
    let main = native(&study, MAIN, "atlas main", 0)?;
    let mut owner = native(&study, OWNER, "atlas section", 1)?;
    owner.parent_id = Some(main.id.clone());
    owner.has_child_mind_map = true;
    let mut nested = native(&study, NESTED, "underground", 0)?;
    nested.child_mind_map_owner_id = Some(owner.id.clone());
    db.with_conn(|conn| {
        for node in [&main, &owner, &nested] {
            store_native(conn, node)?;
        }
        Ok(())
    })?;
    Ok(study)
}

fn assert_both_sources(result: &OmniSearchResult, ids: &[&str]) {
    assert_display(result);
    let expected: HashSet<_> = ids.iter().copied().collect();
    assert_eq!(result.primary_hits.len(), expected.len());
    assert_eq!(result.outlines.len(), expected.len());
    assert_eq!(result.display_order.len(), 2 * expected.len());
    assert!(result.primary_hits.iter().all(|hit| hit.kind == SearchHitKind::MindMapNode));
    let primary: HashSet<_> = result.primary_hits.iter().map(|hit| hit.entity_id.as_str()).collect();
    let outline: HashSet<_> = result.outlines.iter().filter_map(|item| item.node_id.as_deref()).collect();
    assert_eq!(primary, expected);
    assert_eq!(outline, expected);
}

#[test]
fn materializing_main_and_child_maps_keeps_real_hits_and_skips_only_empty_containers() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = native_graph(&db)?;
    let mut idle = request("", Some(&study.id));
    idle.active_study_set_id = Some(study.id.clone());
    assert_both_sources(&db.search_omni(&idle)?, &[MAIN, OWNER, NESTED]);
    let literal = request("atlas", None);
    let before = db.search_omni(&literal)?;
    assert!(before.primary_hits.is_empty());
    assert_eq!(before.outlines.iter().filter_map(|item| item.node_id.as_deref()).collect::<HashSet<_>>(),
        HashSet::from([MAIN, OWNER]));

    let (_, book) = db.load_or_create_workbook(&study.id)?;
    assert_eq!(book.sheets.len(), 2);
    assert!(book.sheets.iter().all(|sheet| sheet.extras[MARKER]["nodeID"] == sheet.root.id));
    assert_eq!(book.sheets[1].root.title, "atlas section");
    assert_both_sources(&db.search_omni(&idle)?, &[MAIN, OWNER, NESTED]);
    let result = db.search_omni(&literal)?;
    assert_both_sources(&result, &[MAIN, OWNER]);
    let main = result.outlines.iter().find(|item| item.node_id.as_deref() == Some(MAIN)).context("main outline")?;
    assert_eq!(main.breadcrumb, "atlas › 大纲视图");
    let child = db.search_omni(&request("underground", Some(&study.id)))?;
    assert_both_sources(&child, &[NESTED]);
    assert_eq!(child.outlines[0].breadcrumb, "atlas › 大纲视图");

    for (query, mode) in [("atlas", OmniQueryMode::Literal), ("\"atlas\"", OmniQueryMode::Structured)] {
        let mut input = request(query, Some(&study.id));
        input.budgets.primary_per_kind = 1;
        input.budgets.outlines = 1;
        let limited = db.search_omni(&input)?;
        assert_eq!(limited.query_mode, mode);
        assert_display(&limited);
        assert_eq!(limited.primary_hits.len(), 1);
        assert_eq!(limited.outlines.len(), 1);
        assert!([MAIN, OWNER].contains(&limited.primary_hits[0].entity_id.as_str()));
        assert!([MAIN, OWNER].contains(&limited.outlines[0].node_id.as_deref().context("outline node")?));
    }
    Ok(())
}

#[test]
fn reused_native_and_independent_plain_roots_remain_searchable_with_identical_titles() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("atlas", Vec::new());
    db.upsert_study_set(&study)?;
    let node = native(&study, MAIN, &study.title, 0)?;
    db.with_conn(|conn| store_native(conn, &node))?;
    let (_, native_book) = db.load_or_create_workbook(&study.id)?;
    assert_eq!(native_book.sheets[0].root.id, MAIN);
    assert!(!native_book.sheets[0].extras.contains_key(MARKER));

    let independent = StudySet::new("atlas", Vec::new());
    let plain = Workbook::single_sheet(Sheet::new("atlas", Topic::new("atlas")));
    db.create_study_with_workbook(&independent, &plain)?;
    assert_both_sources(&db.search_omni(&request("atlas", None))?, &[MAIN, &plain.sheets[0].root.id]);
    Ok(())
}

#[test]
fn edited_container_becomes_searchable_and_history_rebuilds_both_sources() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = native_graph(&db)?;
    let (revision, book) = db.load_or_create_workbook(&study.id)?;
    let sheet = &book.sheets[0];
    let scope = db.open_study_history(&study.id)?;
    let edit = StudyHistoryEdit::CardTitle {
        sheet_id: sheet.id.clone(), topic_id: sheet.root.id.clone(),
        expected_title: sheet.root.title.clone(), expected_native: None, next_title: "authored".into(),
    };
    let old = request("atlas", Some(&study.id));
    let new = request("authored", Some(&study.id));
    let saved = db.save_study_workbook_recorded(&scope, &edit, revision, None)?;
    assert_both_sources(&db.search_omni(&new)?, &[&sheet.root.id]);
    let undone = db.restore_study_history(
        &scope, &saved.history.context("title entry")?.token, HistoryDirection::Undo, saved.revision,
    )?;
    assert_both_sources(&db.search_omni(&old)?, &[MAIN, OWNER]);
    assert_both_sources(&db.search_omni(&new)?, &[]);
    let redone = db.restore_study_history(
        &scope, &undone.history.context("redo entry")?.token, HistoryDirection::Redo, undone.revision,
    )?;
    assert_both_sources(&db.search_omni(&new)?, &[&sheet.root.id]);
    assert_both_sources(&db.search_omni(&old)?, &[MAIN, OWNER]);

    // Replacing the root leaves the original sheet's provenance attached to the sheet.
    let mut replaced = redone.workbook;
    let previous = &mut replaced.sheets[0].root;
    let mut replacement = Topic::new("atlas");
    replacement.children = std::mem::take(&mut previous.children);
    *previous = replacement;
    db.save_study_workbook(&study.id, &replaced, Some(redone.revision))?;
    assert_both_sources(&db.search_omni(&old)?, &[MAIN, OWNER, &replaced.sheets[0].root.id]);
    Ok(())
}

#[test]
fn materializing_a_rich_child_makes_the_unchanged_ancestor_a_real_search_target() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let study = native_graph(&db)?;
    let (revision, mut book) = db.load_or_create_workbook(&study.id)?;
    let query = request("atlas", Some(&study.id));
    assert_both_sources(&db.search_omni(&query)?, &[MAIN, OWNER]);
    let mut child = Topic::new("New card");
    child.extras.insert("aexus.margin.nodeDetails".into(), json!({
        "title": child.title, "bodyText": "notes", "comments": [], "tags": [], "colorIndex": 2
    }));
    book.sheets[0].root.children.push(child);
    let root = &book.sheets[0].root;
    let (_, saved) = db.save_study_workbook_canonical(&study.id, &book, Some(revision))?;
    assert_eq!(saved.sheets[0].root.title, root.title);
    assert!(saved.sheets[0].root.extras.is_empty());
    let exists: bool = db.with_conn(|conn| Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM mindmap_nodes WHERE id=?1 AND study_set_id=?2)",
        params![root.id, study.id], |row| row.get(0),
    )?))?;
    assert!(exists);
    assert_both_sources(&db.search_omni(&query)?, &[MAIN, OWNER, &root.id]);
    Ok(())
}
