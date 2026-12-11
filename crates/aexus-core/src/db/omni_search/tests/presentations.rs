use super::*;
use crate::models::Excerpt;
use serde_json::Value;

fn add_excerpt(db: &AexusDatabase, owner: &StudySet, doc: &AexusDocument, id: &str, color: i32) -> Result<()> {
    let mut excerpt = Excerpt::new(&owner.id, &doc.id, 0, "needle", color);
    excerpt.id = id.to_owned();
    db.with_conn(|conn| {
        conn.execute(
            "INSERT INTO excerpts(id,study_set_id,document_id,page_index,color_index,created_at,payload_json)
             VALUES(?1,?2,?3,?4,?5,?6,?7)",
            params![excerpt.id, excerpt.study_set_id, excerpt.document_id, excerpt.page_index,
                excerpt.color_index, excerpt.created_at, serde_json::to_string(&excerpt)?],
        )?;
        add_hit(conn, "excerpt", id, &owner.id, &doc.id, "needle")
    })
}

fn without_presentations(result: &OmniSearchResult) -> Result<Value> {
    let mut wire = serde_json::to_value(result)?;
    wire["primaryPresentations"] = json!({});
    Ok(wire)
}

fn primary_only(query: &str) -> OmniSearchRequest {
    let mut input = request(query, None);
    input.budgets = OmniSearchBudgets {
        primary_per_kind: 120, outlines: 0, node_tags: 0, document_tags: 0,
    };
    input
}

#[test]
fn sparse_and_saturated_queries_preserve_filtered_fallback_hits_and_presentations() -> Result<()> {
    use crate::db::search_index;

    let db = AexusDatabase::open_in_memory()?;
    let doc = document(&db, "doc", &[])?;
    let owner = study(&db, "owner", &[&doc.id])?;
    let other = study(&db, "other", &[&doc.id])?;
    add_excerpt(&db, &owner, &doc, "note", 4)?;
    db.with_conn(|conn| {
        // The excerpt matches only the substring pass. Duplicate ranked rows
        // must not exhaust the unique budget, and the other owner is excluded.
        conn.execute("UPDATE aexus_fts SET body='持续精读' WHERE entity_id='note'", [])?;
        for _ in 0..3 {
            add_hit(conn, "documentPage", "page", "", &doc.id, "精读")?;
        }
        add_hit(conn, "flashcard", "foreign", &other.id, &doc.id, "精读")
    })?;

    let mut input = primary_only("file:guide 精读");
    input.scope.study_set_id = Some(owner.id.clone());
    input.scope.document_id = Some(doc.id.clone());
    input.active_study_set_id = Some(owner.id.clone());
    let plan = search::plan(&input.query)?;
    for limit in [3, 1] {
        input.budgets.primary_per_kind = limit;
        let result = db.search_omni(&input)?;
        assert_display(&result);
        let ids: Vec<_> = result.primary_hits.iter().map(|hit| hit.entity_id.as_str()).collect();
        assert_eq!(ids, ["page", "note"]);
        let presentation = result.primary_presentations.get(&result.primary_hits[1].id)
            .context("missing fallback presentation")?;
        assert_eq!(presentation.color_index, Some(4));
        assert_eq!(presentation.breadcrumb, "Study › Guide");

        db.with_conn(|conn| {
            let scope = Scope::load(conn, &input.scope)?.context("scope unavailable")?;
            let mut collected = Results::new(result.query_mode, input.budgets);
            let mut calls = Vec::new();
            primary::collect_indexed(&mut collected, |kinds, budget| {
                calls.push(kinds.first().copied());
                search_index::indexed_hits(conn, &plan, scope.indexed(), kinds, budget)
            })?;
            assert_eq!(collected.value.primary_hits, result.primary_hits);
            if limit == 3 {
                assert_eq!(calls, [None]);
            } else {
                assert_eq!(calls[0], None);
                assert!(calls.contains(&Some(SearchHitKind::Excerpt)));
                assert!(!calls.contains(&Some(SearchHitKind::DocumentPage)));
            }
            Ok(())
        })?;
    }
    Ok(())
}

#[test]
fn active_primary_colors_preserve_literal_and_structured_results_and_order() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    for (suffix, node_color, excerpt_color) in [("a", 3, 4), ("b", 7, 8)] {
        let mut doc = document(&db, &format!("doc-{suffix}"), &[])?;
        doc.title = format!("Guide {suffix}");
        db.upsert_document(&doc)?;
        let mut owner = study(&db, &format!("study-{suffix}"), &[&doc.id])?;
        owner.title = format!("Study {suffix}");
        db.upsert_study_set(&owner)?;
        let mut root = topic(&format!("node-{suffix}"), "Actual node title", "body", &[]);
        root.extras.insert("aexusDocumentID".into(), json!(doc.id));
        root.extras.insert("aexusColorIndex".into(), json!(node_color));
        store_book(&db, &owner, &Workbook::single_sheet(Sheet::new("Sheet", root)))?;
        add_excerpt(&db, &owner, &doc, &format!("excerpt-{suffix}"), excerpt_color)?;
        db.with_conn(|conn| {
            add_hit(conn, "mindMapNode", &format!("node-{suffix}"), &owner.id, &doc.id, "needle")?;
            // Fill the comment bucket so literal mode has no remaining graph supplement.
            add_hit(conn, "comment", &format!("comment-{suffix}"), &owner.id, &doc.id, "needle")
        })?;
    }
    db.with_conn(|conn| { conn.execute_batch("PRAGMA query_only=ON;")?; Ok(()) })?;
    for (query, outlines) in [("needle", 0), ("\"needle\"", 0), ("\"needle\"", 2)] {
        let mut input = primary_only(query);
        input.budgets.primary_per_kind = 2;
        input.budgets.outlines = outlines;
        let baseline = db.search_omni(&input)?;
        assert_display(&baseline);
        assert!(baseline.primary_presentations.is_empty());
        for (suffix, node_color, excerpt_color) in [("a", 3, 4), ("b", 7, 8)] {
            input.active_study_set_id = Some(format!("study-{suffix}"));
            let result = db.search_omni(&input)?;
            assert_display(&result);
            assert_eq!(without_presentations(&result)?, without_presentations(&baseline)?);
            assert_eq!(result.primary_presentations.len(), 2);
            for (kind, entity, color) in [
                (SearchHitKind::MindMapNode, format!("node-{suffix}"), node_color),
                (SearchHitKind::Excerpt, format!("excerpt-{suffix}"), excerpt_color),
            ] {
                let hit = result.primary_hits.iter().find(|hit| hit.kind == kind && hit.entity_id == entity)
                    .context("missing primary hit")?;
                let presentation = result.primary_presentations.get(&hit.id).context("missing presentation")?;
                assert_eq!(presentation.color_index, Some(color));
                assert_eq!(presentation.breadcrumb, format!("Study {suffix} › Guide {suffix}"));
                assert!(!presentation.breadcrumb.contains("Actual node title"));
            }
        }
        input.active_study_set_id = Some("missing".into());
        let result = db.search_omni(&input)?;
        assert!(result.primary_presentations.is_empty());
        assert_eq!(without_presentations(&result)?, without_presentations(&baseline)?);
    }
    Ok(())
}

#[test]
fn presentations_require_real_scoped_identity_and_do_not_decode_document_tags() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = document(&db, "doc", &[])?;
    let other_doc = document(&db, "other-doc", &[])?;
    let owner = study(&db, "owner", &[&doc.id])?;
    let other = study(&db, "other", &[&other_doc.id])?;
    let canonical = "12345678-1234-4ABC-8DEF-123456789ABC";
    let canonical_lower = canonical.to_ascii_lowercase();
    let mut root = topic(canonical, "Canonical title", "body", &[]);
    root.extras.insert("aexus.margin.legacyNodeID".into(), json!("legacy"));
    root.extras.insert("aexusDocumentID".into(), json!(doc.id));
    root.extras.insert("aexusColorIndex".into(), json!(6));
    let mut foreign_alias = topic("foreign-canonical", "Foreign alias", "", &[]);
    foreign_alias.extras.insert("aexus.margin.legacyNodeID".into(), json!("foreign"));
    foreign_alias.extras.insert("aexusDocumentID".into(), json!(doc.id));
    foreign_alias.extras.insert("aexusColorIndex".into(), json!(12));
    root.children.push(foreign_alias);
    let mut outside = topic("outside", "Outside scope", "", &[]);
    outside.extras.insert("aexusDocumentID".into(), json!(other_doc.id));
    outside.extras.insert("aexusColorIndex".into(), json!(9));
    root.children.push(outside);
    store_book(&db, &owner, &Workbook::single_sheet(Sheet::new("Sheet", root)))?;
    db.with_conn(|conn| {
        store_native(conn, &native(&owner, "legacy", "Legacy", 0)?)?;
        store_native(conn, &native(&other, "foreign", "Other owner's node", 0)?)?;
        for id in ["legacy", canonical_lower.as_str(), "foreign", "stale", "outside"] {
            add_hit(conn, "mindMapNode", id, &owner.id, &doc.id, "needle")?;
        }
        add_hit(conn, "mindMapNode", "other-owner", &other.id, &doc.id, "needle")?;
        conn.execute(
            "UPDATE documents SET payload_json=json_set(payload_json,'$.tags','not an array') WHERE id=?1",
            [&doc.id],
        )?;
        Ok(())
    })?;
    for id in ["good", "bad-color", "missing-color", "large-color", "bad-id", "bad-study", "bad-document", "cross-owner"] {
        add_excerpt(&db, &owner, &doc, id, 5)?;
    }
    db.with_conn(|conn| {
        for (id, path, replacement) in [
            ("bad-color", "$.colorIndex", json!("5")),
            ("large-color", "$.colorIndex", json!(u64::MAX)),
            ("bad-id", "$.id", json!("someone-else")),
            ("bad-study", "$.studySetID", json!(other.id)),
            ("bad-document", "$.documentID", json!(other_doc.id)),
        ] {
            conn.execute("UPDATE excerpts SET payload_json=json_set(payload_json,?2,json(?3)) WHERE id=?1",
                params![id, path, replacement.to_string()])?;
        }
        conn.execute("UPDATE excerpts SET payload_json=json_remove(payload_json,'$.colorIndex') WHERE id='missing-color'", [])?;
        conn.execute("UPDATE excerpts SET study_set_id=?2 WHERE id=?1",
            params!["cross-owner", other.id])?;
        add_hit(conn, "excerpt", "stale-excerpt", &owner.id, &doc.id, "needle")?;
        conn.execute_batch("PRAGMA query_only=ON;")?;
        Ok(())
    })?;
    let mut input = primary_only("\"needle\"");
    input.active_study_set_id = Some(owner.id.clone());
    input.scope.document_id = Some(doc.id.clone());
    let result = db.search_omni(&input)?;
    assert_display(&result);
    assert_eq!(result.primary_presentations.len(), 3);
    for (entity, color) in [("legacy", 6), (canonical_lower.as_str(), 6), ("good", 5)] {
        let hit = result.primary_hits.iter().find(|hit| hit.entity_id == entity).context("missing hit")?;
        let presentation = result.primary_presentations.get(&hit.id).context("missing proven metadata")?;
        assert_eq!(presentation.breadcrumb, "Study › Guide");
        assert_eq!(presentation.color_index, Some(color));
    }
    for hit in &result.primary_hits {
        if !["legacy", canonical_lower.as_str(), "good"].contains(&hit.entity_id.as_str()) {
            assert!(!result.primary_presentations.contains_key(&hit.id), "unproven hit {}", hit.id);
        }
    }
    Ok(())
}

#[test]
fn optional_presentations_skip_unneeded_and_bad_graphs_without_changing_outline_errors() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let doc = document(&db, "doc", &[])?;
    let owner = study(&db, "owner", &[&doc.id])?;
    study(&db, "other", &[])?;
    db.with_conn(|conn| {
        // Valid JSON with an invalid workbook field produces a serde error, not a DB error.
        conn.execute("INSERT INTO study_mind_maps(study_set_id,revision,payload_json)
            VALUES(?1,7,?2)", params![owner.id, json!({"sheets":"bad"}).to_string()])?;
        Ok(())
    })?;
    add_excerpt(&db, &owner, &doc, "good", 2)?;
    let mut input = primary_only("\"needle\"");
    input.active_study_set_id = Some(owner.id.clone());
    let excerpt_only = db.search_omni(&input)?;
    assert_eq!(excerpt_only.primary_presentations.len(), 1);

    db.with_conn(|conn| {
        for id in ["stale-one", "stale-two"] {
            add_hit(conn, "mindMapNode", id, &owner.id, &doc.id, "needle")?;
        }
        conn.execute_batch("PRAGMA query_only=ON;")?;
        Ok(())
    })?;
    input.active_study_set_id = None;
    let baseline = db.search_omni(&input)?;
    assert!(baseline.primary_presentations.is_empty());
    input.active_study_set_id = Some("other".into());
    let foreign = db.search_omni(&input)?;
    assert!(foreign.primary_presentations.is_empty());
    assert_eq!(without_presentations(&foreign)?, without_presentations(&baseline)?);
    input.active_study_set_id = Some(owner.id.clone());
    let result = db.search_omni(&input)?;
    assert_eq!(result.primary_presentations.len(), 1);
    assert_eq!(without_presentations(&result)?, without_presentations(&baseline)?);
    input.budgets.outlines = 1;
    assert!(db.search_omni(&input).is_err());
    Ok(())
}
