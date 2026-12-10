use super::*;

#[test]
fn literal_preserves_comment_tag_outline_order_and_raw_workbook_storage() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = document(&db, "document", &["#needleDoc"])?;
    let owner = study(&db, "owner", &[&doc.id])?;
    let mut root = topic("root", "needle root", "body only", &["#needleTag"]);
    root.extras.insert("aexusDocumentID".into(), json!(doc.id));
    root.extras.insert("aexusPageIndex".into(), json!(3));
    root.extras.insert("aexusColorIndex".into(), json!(4));
    root.extras.insert("aexus.margin.nodeDetails".into(), json!({
        "bodyText": "body only",
        "comments": [
            {"id": "first", "kind": "plainText", "content": "needle first"},
            {"id": "second", "kind": "markdown", "content": "needle second"}
        ]
    }));
    root.children.push(topic("child", "needle child", "other body", &["#needleSecond"]));
    let mut book = Workbook::single_sheet(Sheet::new("Sheet", root));
    book.resources.insert("unchanged.bin".into(), "AAEC".repeat(100));
    let before = store_book(&db, &owner, &book)?;
    db.with_conn(|conn| add_hit(conn, "documentPage", "page", "", &doc.id, "needle"))?;
    let mut input = request("needle", None);
    input.budgets = OmniSearchBudgets { primary_per_kind: 3, outlines: 2, node_tags: 2, document_tags: 1 };
    input.quick_commands.push(OmniQuickCommandCandidate { id: "command".into(), text: "needle command".into() });
    let result = db.search_omni(&input)?;
    assert_eq!(result.query_mode, OmniQueryMode::Literal);
    assert_display(&result);
    assert_eq!(result.display_order.iter().map(|entry| entry.source).collect::<Vec<_>>(), [
        OmniDisplaySource::Primary, OmniDisplaySource::Primary, OmniDisplaySource::Primary,
        OmniDisplaySource::NodeTag, OmniDisplaySource::Outline,
        OmniDisplaySource::NodeTag, OmniDisplaySource::Outline,
        OmniDisplaySource::DocumentTag, OmniDisplaySource::QuickCommand,
    ]);
    let comments: Vec<_> = result.primary_hits.iter().filter(|hit| hit.kind == SearchHitKind::Comment).collect();
    assert_eq!(comments.len(), 2);
    assert!(comments.iter().all(|hit| hit.entity_id == "root" && hit.document_id.as_deref() == Some(doc.id.as_str())));
    assert_ne!(comments[0].id, comments[1].id);
    assert_eq!(result.primary_presentations.len(), 2);
    for comment in comments {
        let presentation = result.primary_presentations.get(&comment.id).context("comment presentation")?;
        assert_eq!(presentation.breadcrumb, "Study › Guide › needle root");
        assert_eq!(presentation.color_index, Some(4));
    }
    let child = result.outlines.iter().find(|item| item.node_id.as_deref() == Some("child")).context("child outline")?;
    assert_eq!(child.breadcrumb, "Study › needle root › 大纲视图");
    assert!(child.document_id.is_none() && child.page_index.is_none());
    assert_eq!(result.outlines[0].page_index, Some(3));
    assert_eq!(result.document_tags[0].page_index, None);
    db.with_conn(|conn| {
        let after: (i64, String) = conn.query_row(
            "SELECT revision,payload_json FROM study_mind_maps WHERE study_set_id=?1",
            [&owner.id], |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        assert_eq!(after, (7, before));
        Ok(())
    })
}

#[test]
fn tags_and_zero_budgets_keep_sources_independent() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = document(&db, "doc", &["#needleDocument"])?;
    let owner = study(&db, "owner", &[&doc.id])?;
    let root = topic("root", "needle", "needle", &["#needleNode", "#Cafe\u{301}"]);
    store_book(&db, &owner, &Workbook::single_sheet(Sheet::new("Sheet", root)))?;
    let mut input = request("#needle", Some(&owner.id));
    let result = db.search_omni(&input)?;
    assert_eq!(result.query_mode, OmniQueryMode::Tags);
    assert_eq!(result.node_tags.len(), 1);
    assert!(result.primary_hits.is_empty() && result.outlines.is_empty() && result.document_tags.is_empty());
    assert_display(&result);

    input.scope.study_set_id = None;
    input.budgets.node_tags = 0;
    let result = db.search_omni(&input)?;
    assert_eq!(result.document_tags.len(), 1);
    assert!(result.node_tags.is_empty() && result.outlines.is_empty() && result.primary_hits.is_empty());
    assert_display(&result);

    input.query = "needle".into();
    input.budgets = OmniSearchBudgets { primary_per_kind: 0, outlines: 0, node_tags: 1, document_tags: 0 };
    let result = db.search_omni(&input)?;
    assert_eq!(result.node_tags.len(), 1);
    assert!(result.primary_hits.is_empty() && result.outlines.is_empty() && result.document_tags.is_empty());
    assert_display(&result);

    input.query = "#CAFÉ".into();
    let result = db.search_omni(&input)?;
    assert_eq!(result.node_tags[0].tag.as_deref(), Some("Cafe\u{301}"));
    Ok(())
}

#[test]
fn idle_requires_active_study_and_never_materializes_legacy_projection() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let owner = study(&db, "owner", &[])?;
    let other = study(&db, "other", &[])?;
    let mut parent = native(&owner, "parent", "Parent", 1)?;
    parent.tags = vec!["shared".into(), "parent".into()];
    let mut child = native(&owner, "child", "Child", 0)?;
    child.parent_id = Some(parent.id.clone());
    child.tags = vec!["shared".into(), "child".into()];
    child.document_id = Some("deleted-document".into());
    child.page_index = Some(5);
    db.with_conn(|conn| {
        store_native(conn, &parent)?;
        store_native(conn, &child)?;
        store_native(conn, &native(&other, "foreign", "Foreign", 0)?)
    })?;
    let mut input = request("", None);
    assert!(db.search_omni(&input)?.display_order.is_empty());
    input.active_study_set_id = Some(owner.id.clone());
    let result = db.search_omni(&input)?;
    assert_display(&result);
    assert_eq!(result.primary_hits.iter().map(|hit| hit.title.as_str()).collect::<Vec<_>>(), ["Child", "Parent"]);
    assert_eq!(result.outlines.len(), 2);
    assert_eq!(result.primary_presentations.len(), 2);
    let presentation = result.primary_presentations.get(&result.primary_hits[0].id).context("idle presentation")?;
    assert_eq!(presentation.breadcrumb, "Study");
    assert_eq!(presentation.color_index, Some(child.color_index));
    assert_eq!(result.node_tags.iter().map(|tag| tag.tag.as_deref()).collect::<Vec<_>>(),
        [Some("shared"), Some("child"), Some("parent")]);
    assert!(result.primary_hits[0].document_id.is_none() && result.primary_hits[0].page_index.is_none());
    assert!(result.primary_hits.iter().all(|hit| uuid::Uuid::parse_str(&hit.entity_id).is_ok()));
    assert_eq!(result.display_order[0].source, OmniDisplaySource::Primary);
    assert_eq!(result.display_order[1].source, OmniDisplaySource::Primary);
    assert_eq!(result.display_order[2].source, OmniDisplaySource::Outline);
    assert_eq!(result.display_order[3].source, OmniDisplaySource::NodeTag);
    let again = db.search_omni(&input)?;
    assert_eq!(result.primary_hits, again.primary_hits);

    input.budgets.primary_per_kind = 0;
    input.budgets.node_tags = 0;
    let result = db.search_omni(&input)?;
    assert!(result.primary_hits.is_empty());
    assert_eq!(result.outlines.len(), 2);
    assert_display(&result);
    input.scope.study_set_id = Some(other.id);
    assert!(db.search_omni(&input)?.display_order.is_empty());
    db.with_conn(|conn| {
        let count: i64 = conn.query_row("SELECT COUNT(*) FROM study_mind_maps", [], |row| row.get(0))?;
        assert_eq!(count, 0);
        Ok(())
    })
}

#[test]
fn literal_matching_handles_case_cjk_punctuation_and_separate_fields() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let owner = study(&db, "owner", &[])?;
    let mut root = topic("root", "CPUs alpha", "持续精读验证 beta c++", &[]);
    root.children.push(topic("child", "CPU", "unrelated", &[]));
    store_book(&db, &owner, &Workbook::single_sheet(Sheet::new("Sheet", root)))?;
    for (query, expected) in [
        ("cpu", vec!["root", "child"]), ("CPU", vec!["child"]),
        ("精读", vec!["root"]), ("c++", vec!["root"]),
        ("alpha beta", vec![]), ("file:guide cpu", vec![]),
    ] {
        let mut input = request(query, Some(&owner.id));
        input.budgets.primary_per_kind = 0;
        let result = db.search_omni(&input)?;
        assert_eq!(result.outlines.iter().filter_map(|item| item.node_id.as_deref()).collect::<Vec<_>>(),
            expected, "query {query}");
        assert_display(&result);
    }
    Ok(())
}
