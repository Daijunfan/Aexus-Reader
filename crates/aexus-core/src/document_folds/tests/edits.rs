use super::*;

#[test]
fn independent_edits_preserve_metadata_and_opaque_large_integer_guards() -> Result<()> {
    let Fixture { db, document, _directory } = fixture()?;
    let mut original = payload(&db, &document.id)?;
    original["pdfReadingFolds"][0]["nativeMember"] = json!({"counter": u64::MAX});
    original["pdfReadingFolds"][0]["bands"][0]["obsoleteBandMember"] = json!(true);
    original["pdfReadingFolds"][1]["nativeOtherFold"] = json!([1, 2, 3]);
    original["nativeDocument"] = json!({"counter": u64::MAX});
    original["virtualPDF"] = json!({
        "pages": (0..3).map(|page| json!({
            "id": format!("occurrence-{page}"), "documentID": document.id,
            "pageIndex": page, "sourceExcerptIds": []
        })).collect::<Vec<_>>(),
        "nativeSource": {"counter": u64::MAX}
    });
    replace_payload(&db, &document.id, &original)?;
    let first = capture_fold_snapshot(&db, &document.id, "first")?;
    let wire = serde_json::to_value(&first)?;
    assert_eq!(wire["expected"]["documentID"], document.id);
    assert_eq!(wire["expected"]["foldID"], "first");
    for key in ["source", "previousFold", "fileStamp"] {
        assert!(wire["expected"][key].is_string());
    }
    assert!(wire["expected"]["source"].as_str().context("source guard")?
        .contains(&u64::MAX.to_string()));
    assert!(wire["expected"]["previousFold"].as_str().context("fold guard")?
        .contains(&u64::MAX.to_string()));
    let expected: FoldEditGuard = serde_json::from_str(
        &serde_json::to_string(&wire["expected"])?,
    )?;
    assert_eq!(expected.document_id(), document.id);
    assert_eq!(expected.fold_id(), "first");

    // A separate window edits another fold after this draft was captured.
    let second = capture_fold_snapshot(&db, &document.id, "second")?;
    let mut other = fold("second", 2);
    other.title = "Other window".into();
    upsert_fold(&db, &second.expected, other)?;
    let mut concurrent = payload(&db, &document.id)?;
    concurrent["currentPage"] = json!(2);
    concurrent["readingProgress"] = json!(0.75);
    concurrent["tags"] = json!(["another window"]);
    concurrent["customToc"] = json!([{"id":"toc","title":"New TOC","pageIndex":2,"children":[]}]);
    concurrent["nativeDocument"]["extra"] = json!(true);
    concurrent["updatedAt"] = json!(9_000_000_000_000.0_f64);
    replace_payload(&db, &document.id, &concurrent)?;
    db.with_conn(|conn| {
        conn.execute("UPDATE documents SET updated_at=?2 WHERE id=?1",
            params![document.id, 9_000_000_000_000.0_f64])?;
        Ok(())
    })?;

    let mut draft = fold("first", 1);
    draft.title = "Adjusted".into();
    draft.collapsed = false;
    draft.bands[0].from = 0.1;
    draft.bands[0].to = 0.8;
    let expected_bands = serde_json::to_value(&draft.bands)?;
    let saved = upsert_fold(&db, &expected, draft)?;
    let after = payload(&db, &document.id)?;
    assert_eq!(saved.current_page, 2);
    assert_eq!(saved.reading_progress, 0.75);
    assert!(saved.updated_at > 9_000_000_000_000.0);
    assert_eq!(after["pdfReadingFolds"][0]["title"], "Adjusted");
    assert_eq!(after["pdfReadingFolds"][0]["collapsed"], false);
    assert_eq!(after["pdfReadingFolds"][0]["bands"], expected_bands);
    assert_eq!(after["pdfReadingFolds"][0]["nativeMember"], original["pdfReadingFolds"][0]["nativeMember"]);
    assert_eq!(after["pdfReadingFolds"][1], concurrent["pdfReadingFolds"][1]);
    for key in ["tags", "customToc", "nativeDocument", "virtualPDF"] {
        assert_eq!(after[key], concurrent[key], "{key}");
    }
    Ok(())
}

#[test]
fn independent_insertions_append_and_removal_changes_only_its_target() -> Result<()> {
    let Fixture { db, document, _directory } = fixture()?;
    let third = capture_fold_snapshot(&db, &document.id, "third")?;
    let fourth = capture_fold_snapshot(&db, &document.id, "fourth")?;
    assert!(serde_json::to_value(&third.expected)?["previousFold"].is_null());
    upsert_fold(&db, &fourth.expected, fold("fourth", 0))?;
    upsert_fold(&db, &third.expected, fold("third", 1))?;
    let first = capture_fold_snapshot(&db, &document.id, "first")?;
    let second = capture_fold_snapshot(&db, &document.id, "second")?;
    let mut changed = fold("second", 2);
    changed.title = "Still present".into();
    upsert_fold(&db, &second.expected, changed.clone())?;
    let saved = remove_fold(&db, &first.expected)?;
    let remaining = saved.pdf_reading_folds.context("missing folds")?;
    assert_eq!(remaining.iter().map(|fold| fold.id.as_str()).collect::<Vec<_>>(),
        vec!["second", "fourth", "third"]);
    assert_eq!(remaining[0], changed);
    conflict(remove_fold(&db, &first.expected))?;
    for id in ["second", "fourth", "third"] {
        let snapshot = capture_fold_snapshot(&db, &document.id, id)?;
        remove_fold(&db, &snapshot.expected)?;
    }
    assert!(payload(&db, &document.id)?["pdfReadingFolds"].is_null());
    Ok(())
}
