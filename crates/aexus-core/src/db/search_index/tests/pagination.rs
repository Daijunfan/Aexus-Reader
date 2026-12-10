use super::*;
use crate::models::{AexusDocument, DocumentFormat, StudySet};

fn library() -> Result<(AexusDatabase, AexusDocument, StudySet)> {
    let db = AexusDatabase::open_in_memory()?;
    let document = AexusDocument::new("Fixture", "source.pdf", DocumentFormat::Pdf, 1, 0);
    let study = StudySet::new("Owner", vec![document.id.clone()]);
    db.upsert_document(&document)?;
    db.upsert_study_set(&study)?;
    Ok((db, document, study))
}

fn entity_ids(hits: &[SearchHit]) -> Vec<&str> {
    hits.iter().map(|hit| hit.entity_id.as_str()).collect()
}

#[test]
fn small_limits_refill_after_unknown_kinds_and_duplicate_identities_in_order() -> Result<()> {
    let (db, document, study) = library()?;
    db.with_conn(|conn| {
        for index in 0..140 {
            // Both live owners keep this unknown kind in the SQL candidate stream.
            // Equal searchable text makes the stable kind/identity tie order observable.
            add_hit(conn, "!unknown", &format!("bad{index:03}"), &study.id, &document.id, "needle")?;
            add_hit(conn, "documentPage", "a", &study.id, &document.id, "needle")?;
        }
        for id in ["b", "c"] {
            add_hit(conn, "documentPage", id, &study.id, &document.id, "needle")?;
        }
        Ok(())
    })?;
    let expected = ["a", "b", "c"];
    assert_eq!(entity_ids(&db.search_full_text("needle", 500)?), expected);
    for limit in [1, 2, 3] {
        assert_eq!(entity_ids(&db.search_full_text("needle", limit)?).as_slice(), &expected[..limit]);
    }
    db.with_conn(|conn| {
        let scope = IndexedScope {
            study_set_id: Some(study.id.as_str()), document_id: Some(document.id.as_str()),
            ..IndexedScope::default()
        };
        let hits = indexed_hits(conn, &search::plan("needle")?, scope, &[], 2)?;
        assert_eq!(entity_ids(&hits), ["a", "b"]);
        Ok(())
    })
}

#[test]
fn small_limits_reset_literal_pagination_without_losing_ranked_priority() -> Result<()> {
    let (db, document, study) = library()?;
    db.with_conn(|conn| {
        for index in 0..140 {
            add_hit(conn, "documentPage", "z", &study.id, &document.id, "精读批注 chapter")?;
            add_hit(conn, "!unknown", &format!("bad{index:03}"), &study.id, &document.id, "持续精读 chapter")?;
        }
        for id in ["a", "b"] {
            add_hit(conn, "documentPage", id, &study.id, &document.id, "持续精读 chapter")?;
        }
        Ok(())
    })?;
    let expected = ["z", "a", "b"];
    assert_eq!(entity_ids(&db.search_full_text("精读 chapter", 500)?), expected);
    for limit in [1, 2, 3] {
        let hits = db.search_full_text("精读 chapter", limit)?;
        assert_eq!(entity_ids(&hits).as_slice(), &expected[..limit]);
        assert!(hits[0].score > 0.0 && hits[0].snippet.contains('【'));
        assert!(hits.iter().skip(1).all(|hit| hit.score == 0.5));
    }
    Ok(())
}
