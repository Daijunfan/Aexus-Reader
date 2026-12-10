use super::*;

#[test]
fn scope_precedes_each_kind_budget_and_includes_mounted_document_rows() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let mounted = document(&db, "mounted", &[])?;
    let foreign = document(&db, "foreign", &[])?;
    let target = study(&db, "target", &[&mounted.id])?;
    let other = study(&db, "other", &[&foreign.id])?;
    db.with_conn(|conn| {
        for index in 0..160 {
            add_hit(conn, "documentPage", &format!("a{index:03}"), "", &foreign.id, "needle")?;
            add_hit(conn, "mindMapNode", &format!("b{index:03}"), &other.id, "", "needle")?;
        }
        add_hit(conn, "documentPage", "z-mounted", "", &mounted.id, "needle")?;
        add_hit(conn, "mindMapNode", "z-node", &target.id, "", "needle")?;
        add_hit(conn, "comment", "foreign-study-on-mounted", &other.id, &mounted.id, "needle")
    })?;
    let mut input = request("needle", Some(&target.id));
    input.budgets = OmniSearchBudgets { primary_per_kind: 1, outlines: 0, node_tags: 0, document_tags: 0 };
    let result = db.search_omni(&input)?;
    assert_display(&result);
    assert_eq!(result.primary_hits.len(), 2);
    assert!(result.primary_hits.iter().any(|hit| hit.entity_id == "z-mounted" && hit.study_set_id.is_none()));
    assert!(result.primary_hits.iter().any(|hit| hit.entity_id == "z-node"));
    input.scope.document_id = Some(mounted.id.clone());
    let result = db.search_omni(&input)?;
    assert_eq!(result.primary_hits.len(), 1);
    assert_eq!(result.primary_hits[0].entity_id, "z-mounted");
    for scope in [
        OmniSearchScope { study_set_id: Some("missing".into()), document_id: None },
        OmniSearchScope { study_set_id: None, document_id: Some("missing".into()) },
        OmniSearchScope { study_set_id: Some(target.id.clone()), document_id: Some(foreign.id.clone()) },
    ] {
        input.scope = scope;
        assert!(db.search_omni(&input)?.display_order.is_empty());
    }
    let mut removed = target;
    removed.is_trashed = true;
    db.upsert_study_set(&removed)?;
    input.scope = OmniSearchScope { study_set_id: Some(removed.id), document_id: None };
    assert!(db.search_omni(&input)?.display_order.is_empty());
    Ok(())
}

#[test]
fn structured_outlines_skip_stale_batches_and_never_use_raw_supplements() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = document(&db, "doc", &["needle"])?;
    let owner = study(&db, "owner", &[&doc.id])?;
    let mut root = topic("zlive", "Current outline", "needle", &["needle"]);
    root.extras.insert("aexusDocumentID".into(), json!(doc.id));
    root.extras.insert("aexusPageIndex".into(), json!(3));
    root.children.push(topic("unindexed", "needle", "needle", &["needle"]));
    store_book(&db, &owner, &Workbook::single_sheet(Sheet::new("Sheet", root)))?;
    db.with_conn(|conn| {
        for index in 0..140 {
            add_hit(conn, "mindMapNode", &format!("a{index:03}"), &owner.id, &doc.id, "needle")?;
        }
        add_hit(conn, "mindMapNode", "zlive", &owner.id, &doc.id, "needle")
    })?;
    for query in ["\"needle\"", "file:guide needle"] {
        let mut input = request(query, Some(&owner.id));
        input.budgets = OmniSearchBudgets { primary_per_kind: 0, outlines: 1, node_tags: 4, document_tags: 4 };
        let result = db.search_omni(&input)?;
        assert_eq!(result.query_mode, OmniQueryMode::Structured);
        assert_display(&result);
        assert!(result.primary_hits.is_empty() && result.node_tags.is_empty() && result.document_tags.is_empty());
        assert_eq!(result.outlines.len(), 1);
        let outline = &result.outlines[0];
        assert_eq!(outline.node_id.as_deref(), Some("zlive"));
        assert_eq!(outline.study_set_id.as_deref(), Some(owner.id.as_str()));
        assert_eq!(outline.document_id.as_deref(), Some(doc.id.as_str()));
        assert_eq!(outline.page_index, Some(3));
    }
    Ok(())
}

#[test]
fn structured_display_interleaves_each_real_outline_after_its_primary() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let owner = study(&db, "owner", &[])?;
    let mut root = topic("one", "One", "needle", &[]);
    root.children.push(topic("two", "Two", "needle", &[]));
    store_book(&db, &owner, &Workbook::single_sheet(Sheet::new("Sheet", root)))?;
    db.with_conn(|conn| {
        for id in ["one", "two"] { add_hit(conn, "mindMapNode", id, &owner.id, "", "needle")?; }
        Ok(())
    })?;
    let mut input = request("\"needle\"", Some(&owner.id));
    input.budgets.primary_per_kind = 2;
    input.budgets.outlines = 2;
    let result = db.search_omni(&input)?;
    assert_display(&result);
    assert_eq!(result.primary_hits.len(), 2);
    assert_eq!(result.outlines.len(), 2);
    for pair in result.display_order.chunks_exact(2) {
        assert_eq!(pair[0].source, OmniDisplaySource::Primary);
        assert_eq!(pair[1].source, OmniDisplaySource::Outline);
        assert_eq!(result.outlines[pair[1].index].node_id.as_deref(),
            Some(result.primary_hits[pair[0].index].entity_id.as_str()));
    }
    Ok(())
}

#[test]
fn payload_identity_and_trash_must_agree_with_live_navigation_rows() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let document = document(&db, "doc", &["needle"])?;
    let owner = study(&db, "owner", &[&document.id])?;
    let mut root = topic("root", "needle", "needle", &["needle"]);
    root.extras.insert("aexusDocumentID".into(), json!(document.id));
    root.extras.insert("aexusPageIndex".into(), json!(2));
    store_book(&db, &owner, &Workbook::single_sheet(Sheet::new("Sheet", root)))?;
    let original_study = serde_json::to_string(&owner)?;
    let original_document = serde_json::to_string(&document)?;
    for replacement in [
        json!({"id": "different"}),
        json!({"isTrashed": true}),
    ] {
        db.with_conn(|conn| {
            let mut payload = serde_json::to_value(&owner)?;
            for (key, value) in replacement.as_object().context("object")? {
                payload[key] = value.clone();
            }
            conn.execute("UPDATE study_sets SET payload_json=?1 WHERE id=?2",
                params![serde_json::to_string(&payload)?, owner.id])?;
            Ok(())
        })?;
        let mut input = request("needle", Some(&owner.id));
        assert!(db.search_omni(&input)?.display_order.is_empty());
        input.scope.study_set_id = None;
        input.budgets.document_tags = 0;
        assert!(db.search_omni(&input)?.display_order.is_empty());
        input.query.clear();
        input.active_study_set_id = Some(owner.id.clone());
        assert!(db.search_omni(&input)?.display_order.is_empty());
    }
    db.with_conn(|conn| {
        conn.execute("UPDATE study_sets SET payload_json=?1 WHERE id=?2", params![original_study, owner.id])?;
        Ok(())
    })?;
    for replacement in [
        json!({"id": "different"}),
        json!({"isTrashed": true}),
    ] {
        db.with_conn(|conn| {
            let mut payload = serde_json::to_value(&document)?;
            for (key, value) in replacement.as_object().context("object")? {
                payload[key] = value.clone();
            }
            conn.execute("UPDATE documents SET payload_json=?1 WHERE id=?2",
                params![serde_json::to_string(&payload)?, document.id])?;
            Ok(())
        })?;
        let mut input = request("needle", None);
        input.scope.document_id = Some(document.id.clone());
        assert!(db.search_omni(&input)?.display_order.is_empty());
        input.scope.document_id = None;
        let result = db.search_omni(&input)?;
        assert_eq!(result.outlines.len(), 1);
        assert!(result.outlines[0].document_id.is_none() && result.outlines[0].page_index.is_none());
        assert!(result.document_tags.is_empty());
        assert_display(&result);
    }
    db.with_conn(|conn| {
        conn.execute("UPDATE documents SET payload_json=?1 WHERE id=?2",
            params![original_document, document.id])?;
        Ok(())
    })?;
    let result = db.search_omni(&request("needle", None))?;
    assert_eq!(result.document_tags.len(), 1);
    assert_eq!(result.outlines[0].document_id.as_deref(), Some(document.id.as_str()));
    Ok(())
}
