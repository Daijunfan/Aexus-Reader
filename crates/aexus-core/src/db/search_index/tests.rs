use super::*;
use crate::AexusDatabase;

mod pagination;

#[test]
fn cjk_prefix_ranks_before_literal_and_duplicate_rows_do_not_starve_results() -> Result<()> {
    let temp = tempfile::tempdir()?;
    let db = AexusDatabase::open(temp.path().join("search.sqlite"))?;
    db.with_conn(|conn| {
        conn.execute_batch(
            "INSERT INTO documents(id,title,file_path,format,updated_at,payload_json)
             VALUES ('d','Guide','guide.pdf','pdf',0,'{}'),('gone','Trash','gone.pdf','pdf',0,'{}');
             UPDATE documents SET is_trashed=1 WHERE id='gone';"
        )?;
        for (id, doc, body) in [
            ("z", "d", "精读批注验证 chapter"),
            ("z", "d", "精读批注验证 chapter"),
            ("a", "d", "持续精读验证 chapter"),
            ("b", "d", "持续精读验证 subchapter"),
            ("hidden", "gone", "精读批注验证 chapter"),
        ] {
            conn.execute(
                "INSERT INTO aexus_fts(entity_kind,entity_id,document_id,page_index,title,body)
                 VALUES('documentPage',?1,?2,0,'Page',?3)", (id, doc, body)
            )?;
        }
        let hits = search(conn, "精读 chapter file:guide", 2)?;
        assert_eq!(hits.iter().map(|h| h.entity_id.as_str()).collect::<Vec<_>>(), ["z", "a"]);
        assert!(hits[0].score > 0.0 && hits[0].snippet.contains('【'));
        assert_eq!(hits[1].score, 0.5);
        assert_eq!(search(conn, "精读", 1)?[0].entity_id, "z");
        assert_eq!(search(conn, "精读 OR missing", 8)?.len(), 3);
        assert_eq!(search(conn, "\"精读\"", 8)?.len(), 3);
        assert!(search(conn, "%_", 8)?.is_empty());
        Ok(())
    })
}

#[test]
fn per_atom_cjk_uppercase_boolean_symbol_and_study_metadata_search() -> Result<()> {
    use crate::models::{AexusDocument, DocumentFormat, StudySet};

    let db = AexusDatabase::open_in_memory()?;
    let doc = AexusDocument::new("PDF Guide", "guide.pdf", DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&doc)?;
    let mut study = StudySet::new("系统架构学习集", vec![doc.id.clone()]);
    study.tags = vec!["算法专题".into()];
    db.upsert_study_set(&study)?;

    db.with_conn(|conn| {
        add_hit(conn, "documentPage", "p1", "", &doc.id, "高效PDF全文批注与FSRS间隔记忆")?;
        add_hit(conn, "documentPage", "p2", "", &doc.id, "现代 AI 系统架构设计与遗忘曲线")?;
        add_hit(conn, "documentPage", "p3", "", &doc.id, "Modern C++ 内存模型详解")?;
        add_hit(conn, "documentPage", "p4", "", &doc.id, "Option C 内存模型")?;

        let pdf_hits = search(conn, "PDF 批注", 10)?;
        assert_eq!(pdf_hits.iter().map(|h| h.entity_id.as_str()).collect::<Vec<_>>(), ["p1"]);

        let fsrs_hits = search(conn, "FSRS 记忆", 10)?;
        assert_eq!(fsrs_hits.iter().map(|h| h.entity_id.as_str()).collect::<Vec<_>>(), ["p1"]);

        let ai_hits = search(conn, "AI 架构", 10)?;
        assert_eq!(ai_hits.iter().map(|h| h.entity_id.as_str()).collect::<Vec<_>>(), ["p2"]);

        let or_hits = search(conn, "记忆 OR 遗忘", 10)?;
        let mut or_ids: Vec<_> = or_hits.iter().map(|h| h.entity_id.as_str()).collect();
        or_ids.sort_unstable();
        assert_eq!(or_ids, ["p1", "p2"]);

        let not_hits = search(conn, "记忆 NOT 遗忘", 10)?;
        assert_eq!(not_hits.iter().map(|h| h.entity_id.as_str()).collect::<Vec<_>>(), ["p1"]);

        let cpp_hits = search(conn, "C++", 10)?;
        assert_eq!(cpp_hits.iter().map(|h| h.entity_id.as_str()).collect::<Vec<_>>(), ["p3"]);

        let cpp_cjk = search(conn, "C++ 内存", 10)?;
        assert_eq!(cpp_cjk.iter().map(|h| h.entity_id.as_str()).collect::<Vec<_>>(), ["p3"]);

        // Study set title/tag metadata fallback when not yet in FTS.
        let study_hits = search(conn, "算法专题", 10)?;
        assert_eq!(study_hits.len(), 1);
        assert_eq!(study_hits[0].study_set_id.as_deref(), Some(study.id.as_str()));

        // Malformed queries degrade cleanly instead of returning errors.
        assert_eq!(search(conn, "\"PDF 批注", 10)?.len(), 1);
        assert_eq!(search(conn, "(AI 架构", 10)?.len(), 1);
        Ok(())
    })
}

#[test]
fn fts_projection_spaces_cjk_latin_boundaries_for_pure_latin_and_not_queries() -> Result<()> {
    use crate::models::{AexusDocument, DocumentFormat};

    let db = AexusDatabase::open_in_memory()?;
    let doc = AexusDocument::new("阅读指南", "guide.pdf", DocumentFormat::Pdf, 2, 0);
    db.upsert_document(&doc)?;
    db.upsert_document_page(&doc.id, 0, &doc.title, "高效PDF全文批注与FSRS间隔记忆", "")?;
    db.upsert_document_page(&doc.id, 1, &doc.title, "纯FSRS间隔复习原理说明", "")?;

    // Pure English query hits CJK-embedded ASCII word via ranked FTS5 pass.
    let pdf_only = db.search_full_text("PDF", 10)?;
    assert_eq!(pdf_only.len(), 1);
    assert_eq!(pdf_only[0].page_index, Some(0));
    assert!(pdf_only[0].score > 0.0, "pure English hit should come from ranked FTS5");

    // Binary NOT accurately excludes CJK-embedded PDF instead of falsely matching.
    let fsrs_not_pdf = db.search_full_text("FSRS NOT PDF", 10)?;
    assert_eq!(fsrs_not_pdf.len(), 1);
    assert_eq!(fsrs_not_pdf[0].page_index, Some(1));

    // Mixed CJK+ASCII query without spaces still matches projected rows.
    let mixed = db.search_full_text("高效PDF", 10)?;
    assert_eq!(mixed.len(), 1);
    assert_eq!(mixed[0].page_index, Some(0));
    let mixed_and = db.search_full_text("高效PDF AND FSRS", 10)?;
    assert_eq!(mixed_and.len(), 1);
    assert_eq!(mixed_and[0].page_index, Some(0));
    Ok(())
}

#[test]
fn legacy_fts_rows_migrate_cjk_latin_boundaries_on_reopen_idempotently() -> Result<()> {
    use crate::models::{AexusDocument, DocumentFormat};

    let tmp = tempfile::tempdir()?;
    let path = tmp.path().join("legacy.sqlite");
    let doc = AexusDocument::new("阅读指南", "guide.pdf", DocumentFormat::Pdf, 2, 0);
    {
        let db = AexusDatabase::open(&path)?;
        db.upsert_document(&doc)?;
        db.with_transaction(|conn| {
            conn.execute(
                "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
                 VALUES('documentPage',?1,'',?2,0,'高效PDF标题','高效PDF全文批注与FSRS间隔记忆','标签PDF标签')",
                rusqlite::params![format!("{}:p0", doc.id), doc.id],
            )?;
            conn.execute(
                "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
                 VALUES('documentPage',?1,'',?2,1,'复习标题','纯FSRS间隔复习原理说明',NULL)",
                rusqlite::params![format!("{}:p1", doc.id), doc.id],
            )?;
            conn.execute(
                "DELETE FROM app_kv WHERE key = ?1",
                [FTS_CJK_LATIN_MIGRATION_KEY],
            )?;
            Ok(())
        })?;
    }

    let reopened = AexusDatabase::open(&path)?;
    let marker: Option<String> = reopened.with_conn(|conn| {
        crate::db::read_setting(conn, FTS_CJK_LATIN_MIGRATION_KEY)
    })?;
    assert_eq!(marker.as_deref(), Some("1"));

    let pdf_hits = reopened.search_full_text("PDF", 10)?;
    assert_eq!(pdf_hits.len(), 1);
    assert_eq!(pdf_hits[0].page_index, Some(0));
    assert!(pdf_hits[0].score > 0.0);

    let fsrs_not_pdf = reopened.search_full_text("FSRS NOT PDF", 10)?;
    assert_eq!(fsrs_not_pdf.len(), 1);
    assert_eq!(fsrs_not_pdf[0].page_index, Some(1));

    drop(reopened);
    let reopened_again = AexusDatabase::open(&path)?;
    assert_eq!(reopened_again.search_full_text("PDF", 10)?.len(), 1);
    assert_eq!(reopened_again.search_full_text("FSRS NOT PDF", 10)?.len(), 1);
    Ok(())
}

fn add_hit(
    conn: &Connection,
    kind: &str,
    id: &str,
    study: &str,
    document: &str,
    body: &str,
) -> Result<()> {
    conn.execute(
        "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
         VALUES(?1,?2,?3,?4,0,'Hit',?5,'')",
        rusqlite::params![kind, id, study, document, body],
    )?;
    Ok(())
}

#[test]
fn scope_owner_and_kind_filters_apply_before_the_indexed_budget() -> Result<()> {
    use crate::models::{AexusDocument, DocumentFormat, StudySet};

    let db = AexusDatabase::open_in_memory()?;
    let mounted = AexusDocument::new("Mounted", "mounted.pdf", DocumentFormat::Pdf, 1, 0);
    let foreign = AexusDocument::new("Foreign", "foreign.pdf", DocumentFormat::Pdf, 1, 0);
    let mut removed = AexusDocument::new("Removed", "removed.pdf", DocumentFormat::Pdf, 1, 0);
    removed.is_trashed = true;
    for document in [&mounted, &foreign, &removed] {
        db.upsert_document(document)?;
    }
    let study = StudySet::new("Target", vec![mounted.id.clone()]);
    let other = StudySet::new("Other", vec![foreign.id.clone()]);
    let mut trashed = StudySet::new("Trashed", vec![mounted.id.clone()]);
    trashed.is_trashed = true;
    for study in [&study, &other, &trashed] {
        db.upsert_study_set(study)?;
    }
    let mounted_ids = vec![mounted.id.clone()];
    let scope = IndexedScope {
        study_set_id: Some(study.id.as_str()),
        document_id: None,
        mounted_document_ids: &mounted_ids,
    };
    db.with_conn(|conn| {
        for index in 0..160 {
            add_hit(conn, "documentPage", &format!("foreign{index}"), "", &foreign.id, "needle 精读 chapter")?;
            add_hit(conn, "excerpt", &format!("otherkind{index}"), &study.id, &mounted.id, "needle")?;
        }
        add_hit(conn, "documentPage", "mounted-local", "", &mounted.id, "needle 持续精读 chapter")?;
        add_hit(conn, "mindMapNode", "wanted", &study.id, "", "needle")?;
        add_hit(conn, "mindMapNode", "removed-source", &study.id, &removed.id, "needle")?;
        add_hit(conn, "comment", "other-on-mounted", &other.id, &mounted.id, "needle")?;
        add_hit(conn, "mindMapNode", "dead-owner", &trashed.id, &mounted.id, "needle")?;
        add_hit(conn, "documentPage", "dead-document", "", &removed.id, "needle")?;
        let plan = search::plan("needle")?;
        let nodes = indexed_hits(conn, &plan, scope, &[SearchHitKind::MindMapNode], 2)?;
        let mut ids: Vec<_> = nodes.iter().map(|hit| hit.entity_id.as_str()).collect();
        ids.sort_unstable();
        assert_eq!(ids, ["removed-source", "wanted"]);
        let source_removed = nodes.iter().find(|hit| hit.entity_id == "removed-source")
            .context("graph with a removed optional source")?;
        assert_eq!(source_removed.document_id, None);
        assert_eq!(source_removed.page_index, None);

        let document_scope = IndexedScope { document_id: Some(mounted.id.as_str()), ..scope };
        for query in ["needle", "精读 chapter"] {
            let hits = indexed_hits(
                conn, &search::plan(query)?, document_scope, &[SearchHitKind::DocumentPage], 1,
            )?;
            assert_eq!(hits.len(), 1);
            assert_eq!(hits[0].entity_id, "mounted-local");
            assert_eq!(hits[0].study_set_id, None);
            assert_eq!(hits[0].document_id.as_deref(), Some(mounted.id.as_str()));
            if query == "精读 chapter" { assert_eq!(hits[0].score, 0.5); }
        }
        assert!(indexed_hits(
            conn, &plan, IndexedScope { document_id: Some(foreign.id.as_str()), ..scope }, &[], 10,
        )?.is_empty());
        for study_id in ["missing", trashed.id.as_str()] {
            assert!(indexed_hits(
                conn, &plan, IndexedScope { study_set_id: Some(study_id), ..scope }, &[], 10,
            )?.is_empty());
        }
        assert!(indexed_hits(
            conn, &plan,
            IndexedScope { document_id: Some(removed.id.as_str()), ..IndexedScope::default() },
            &[], 10,
        )?.is_empty());
        Ok(())
    })
}

#[test]
fn visitor_can_skip_stale_nodes_across_batches_and_reach_literal_fallback() -> Result<()> {
    use crate::models::StudySet;

    let db = AexusDatabase::open_in_memory()?;
    let study = StudySet::new("Graph", Vec::new());
    db.upsert_study_set(&study)?;
    db.with_conn(|conn| {
        for index in 0..140 {
            add_hit(conn, "mindMapNode", &format!("a{index:03}"), &study.id, "", "精读批注 chapter")?;
        }
        add_hit(conn, "mindMapNode", "zlive", &study.id, "", "持续精读 chapter")?;
        let mut visited = 0;
        let mut accepted = Vec::new();
        visit_indexed_hits(
            conn, &search::plan("精读 chapter")?,
            IndexedScope { study_set_id: Some(study.id.as_str()), ..IndexedScope::default() },
            &[SearchHitKind::MindMapNode],
            |hit| {
                visited += 1;
                if hit.entity_id == "zlive" {
                    accepted.push(hit);
                    return Ok(false);
                }
                Ok(true)
            },
        )?;
        assert!(visited > INDEXED_BATCH_SIZE);
        assert_eq!(accepted.len(), 1);
        assert_eq!(accepted[0].entity_id, "zlive");
        assert_eq!(accepted[0].score, 0.5);
        Ok(())
    })
}

#[test]
fn pure_indexed_queries_leave_document_metadata_fallback_to_legacy_search() -> Result<()> {
    use crate::models::{AexusDocument, DocumentFormat};

    let db = AexusDatabase::open_in_memory()?;
    let document = AexusDocument::new("unindexedneedle", "fixture.pdf", DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&document)?;
    db.with_conn(|conn| {
        let plan = search::plan("unindexedneedle")?;
        assert!(indexed_hits(conn, &plan, IndexedScope::default(), &[], 10)?.is_empty());
        let legacy = search(conn, "unindexedneedle", 10)?;
        assert_eq!(legacy.len(), 1);
        assert_eq!(legacy[0].entity_id, document.id);
        assert_eq!(legacy[0].id, format!("doc:{}", document.id));
        assert_eq!(legacy[0].score, 0.0);
        Ok(())
    })
}

#[test]
fn omni_payload_owner_validation_is_strict_and_keeps_legacy_columns_mode() -> Result<()> {
    use crate::models::{AexusDocument, DocumentFormat, StudySet};
    use serde_json::{json, Value as JsonValue};

    for fault in ["trash", "identity", "trash-type", "identity-type", "missing-identity", "malformed"] {
        let db = AexusDatabase::open_in_memory()?;
        let valid_doc = AexusDocument::new("Valid", "valid.pdf", DocumentFormat::Pdf, 1, 0);
        let invalid_doc = AexusDocument::new("Invalid", "invalid.pdf", DocumentFormat::Pdf, 1, 0);
        db.upsert_document(&valid_doc)?;
        db.upsert_document(&invalid_doc)?;
        let valid_study = StudySet::new("Valid owner", Vec::new());
        let invalid_study = StudySet::new("Invalid owner", vec![valid_doc.id.clone()]);
        db.upsert_study_set(&valid_study)?;
        db.upsert_study_set(&invalid_study)?;
        let corrupt = |mut value: JsonValue| -> Result<String> {
            match fault {
                "trash" => value["isTrashed"] = json!(true),
                "identity" => value["id"] = json!("another-record"),
                "trash-type" => value["isTrashed"] = json!("false"),
                "identity-type" => value["id"] = json!(7),
                "missing-identity" => {
                    value.as_object_mut().context("owner payload object")?.remove("id");
                }
                "malformed" => return Ok("{".into()),
                _ => anyhow::bail!("unknown owner fixture"),
            }
            Ok(value.to_string())
        };
        db.with_conn(|conn| {
            conn.execute(
                "UPDATE documents SET payload_json=?1 WHERE id=?2",
                rusqlite::params![corrupt(serde_json::to_value(&invalid_doc)?)?, invalid_doc.id],
            )?;
            conn.execute(
                "UPDATE study_sets SET payload_json=?1 WHERE id=?2",
                rusqlite::params![corrupt(serde_json::to_value(&invalid_study)?)?, invalid_study.id],
            )?;
            add_hit(conn, "documentPage", "abad", "", &invalid_doc.id, "needle")?;
            add_hit(conn, "documentPage", "zvalid", "", &valid_doc.id, "needle")?;
            add_hit(conn, "mindMapNode", "optional-source", &valid_study.id, &invalid_doc.id, "needle")?;
            add_hit(conn, "mindMapNode", "bad-owner", &invalid_study.id, &valid_doc.id, "needle")?;
            let plan = search::plan("needle")?;
            let documents = indexed_hits(
                conn, &plan, IndexedScope::default(), &[SearchHitKind::DocumentPage], 1,
            )?;
            assert_eq!(documents.len(), 1, "{fault}");
            assert_eq!(documents[0].entity_id, "zvalid", "{fault}");
            let nodes = indexed_hits(
                conn, &plan, IndexedScope::default(), &[SearchHitKind::MindMapNode], 10,
            )?;
            assert_eq!(nodes.len(), 1, "{fault}");
            assert_eq!(nodes[0].entity_id, "optional-source", "{fault}");
            assert_eq!(nodes[0].document_id, None, "{fault}");
            assert_eq!(nodes[0].page_index, None, "{fault}");
            let mounted = vec![valid_doc.id.clone()];
            assert!(indexed_hits(
                conn, &plan,
                IndexedScope {
                    study_set_id: Some(invalid_study.id.as_str()),
                    document_id: None, mounted_document_ids: &mounted,
                },
                &[], 10,
            )?.is_empty(), "{fault}");
            let mut visited = Vec::new();
            visit_indexed_hits(
                conn, &plan, IndexedScope::default(), &[SearchHitKind::DocumentPage],
                |hit| { visited.push(hit.entity_id); Ok(true) },
            )?;
            assert_eq!(visited, ["zvalid"], "{fault}");
            let legacy = search(conn, "needle", 10)?;
            assert!(legacy.iter().any(|hit| hit.entity_id == "abad"), "{fault}");
            assert!(legacy.iter().any(|hit| hit.entity_id == "bad-owner"), "{fault}");
            Ok(())
        })?;
    }
    Ok(())
}
