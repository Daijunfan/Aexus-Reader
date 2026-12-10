use crate::document_ops::reorg_document;
use crate::models::{AexusDocument, DocumentFormat, PdfReadingFold};
use crate::AexusDatabase;
use anyhow::{Context, Result};
use rusqlite::params;
use serde_json::{json, Value};

const SOURCE_ID: &str = "00000000-0000-4000-8000-000000000001";
const TARGET_ID: &str = "00000000-0000-4000-8000-000000000002";
const SOURCE_FOLD_ID: &str = "00000000-0000-4000-8000-000000000003";

fn group() -> String {
    format!("{SOURCE_ID}:{SOURCE_FOLD_ID}")
}

fn legacy_fold() -> Value {
    // Omitted bands are valid PdfReadingFold input. Keep the omission in the
    // stored payload, as lookup preserves native/legacy extension fields.
    json!({
        "id": "legacy-fold",
        "title": "Existing fold",
        "aexusSourceFold": group(),
        "vendorLegacy": {"keep": [1, null, "opaque"]}
    })
}

fn database(source_pages: &[usize], target_folds: Value) -> Result<AexusDatabase> {
    let db = AexusDatabase::open_in_memory()?;
    let mut source = AexusDocument::new(
        "Source", "not-opened-inherit-source.pdf", DocumentFormat::Pdf, 3, 0,
    );
    source.id = SOURCE_ID.into();
    let mut target = AexusDocument::new(
        "Target", "not-opened-inherit-target.pdf", DocumentFormat::Pdf,
        i32::try_from(source_pages.len())?, 0,
    );
    target.id = TARGET_ID.into();
    db.upsert_document(&source)?;
    db.upsert_document(&target)?;

    let mut source = serde_json::to_value(source)?;
    source["pdfReadingFolds"] = json!([{
        "id": SOURCE_FOLD_ID, "title": "Source fold", "chapterID": "source-chapter",
        "bands": (0..3).map(|page| json!({
            "pageIndex": page, "from": 0.1, "to": 0.4,
            "vendorBand": {"originalPage": page}
        })).collect::<Vec<_>>(),
        "vendorFold": {"preserve": true}
    }]);
    let mut target = serde_json::to_value(target)?;
    target["virtualPDF"] = json!({
        "pages": source_pages.iter().enumerate().map(|(index, page)| json!({
            "id": format!("legacy-occurrence-{index}"),
            "documentID": SOURCE_ID, "pageIndex": page, "sourceExcerptIds": []
        })).collect::<Vec<_>>(),
        "vendorLayout": {"keep": "layout"}
    });
    target["pdfReadingFolds"] = target_folds;
    target["vendorDocument"] = json!({"keep": "document"});
    // Update raw payloads after typed insertion so a missing bands key is not
    // silently normalized to []; no PDF, excerpt, note or annotation is needed.
    db.with_transaction(|connection| {
        for (id, payload) in [(SOURCE_ID, &source), (TARGET_ID, &target)] {
            connection.execute(
                "UPDATE documents SET payload_json=?1 WHERE id=?2",
                params![payload.to_string(), id],
            )?;
        }
        Ok(())
    })?;
    Ok(db)
}

fn stored(db: &AexusDatabase, id: &str) -> Result<Value> {
    db.with_conn(|connection| {
        let payload: String = connection.query_row(
            "SELECT payload_json FROM documents WHERE id=?1", [id], |row| row.get(0),
        )?;
        Ok(serde_json::from_str(&payload)?)
    })
}

fn inherit_page(db: &AexusDatabase, page: usize) -> Result<Value> {
    reorg_document(db, "inherit", Some(TARGET_ID), &json!({"page": page, "kind": "selection"}))
}

fn subscriptions(db: &AexusDatabase) -> Result<i64> {
    db.with_conn(|connection| {
        Ok(connection.query_row(
            "SELECT count(*) FROM virtual_excerpt_pages WHERE destination_doc=?1",
            [TARGET_ID], |row| row.get(0),
        )?)
    })
}

#[test]
fn first_selection_preserves_legacy_missing_bands_and_adds_a_distinct_fold() -> Result<()> {
    let legacy = legacy_fold();
    let decoded: PdfReadingFold = serde_json::from_value(legacy.clone())?;
    assert!(decoded.bands.is_empty());
    assert!(legacy.get("bands").is_none() && legacy.get("aexusLastSourcePage").is_none());
    let db = database(&[0], json!([legacy.clone()]))?;
    let source_before = stored(&db, SOURCE_ID)?;
    let result = inherit_page(&db, 0)?;
    let folds = result["pdfReadingFolds"].as_array().context("stored fold array")?;
    assert_eq!(folds.len(), 2);
    assert_eq!(folds[0], legacy);
    assert_ne!(folds[1]["id"], folds[0]["id"]);
    assert_ne!(folds[1]["id"], json!(SOURCE_FOLD_ID));
    assert_eq!(folds[1]["aexusSourceFold"], json!(group()));
    assert_eq!(folds[1]["aexusLastSourcePage"], json!(0));
    assert_eq!(folds[1]["bands"][0]["pageIndex"], json!(0));
    assert_eq!(folds[1]["bands"][0]["vendorBand"], json!({"originalPage": 0}));
    assert_eq!(folds[1]["vendorFold"], json!({"preserve": true}));
    assert!(folds[1]["chapterID"].is_null());
    assert_eq!(result["vendorDocument"], json!({"keep": "document"}));
    assert_eq!(result["virtualPDF"]["vendorLayout"], json!({"keep": "layout"}));
    assert_eq!(result["virtualPDF"]["pages"][0]["recoveredFoldIDs"], json!([SOURCE_FOLD_ID]));
    assert_eq!(subscriptions(&db)?, 1);
    assert_eq!(stored(&db, TARGET_ID)?, result);
    assert_eq!(stored(&db, SOURCE_ID)?, source_before);
    Ok(())
}

#[test]
fn adjacent_source_and_target_pages_continue_the_same_inherited_fold() -> Result<()> {
    let legacy = legacy_fold();
    let db = database(&[0, 1, 2], json!([legacy.clone()]))?;
    let first = inherit_page(&db, 0)?;
    let inherited_id = first["pdfReadingFolds"][1]["id"].clone();
    for page in 1..=2 {
        let result = inherit_page(&db, page)?;
        let folds = result["pdfReadingFolds"].as_array().context("stored fold array")?;
        assert_eq!(folds.len(), 2);
        assert_eq!(folds[0], legacy);
        assert_eq!(folds[1]["id"], inherited_id);
        assert_eq!(folds[1]["aexusLastSourcePage"], json!(page));
        let bands = folds[1]["bands"].as_array().context("inherited bands")?;
        assert_eq!(bands.len(), page + 1);
        for (index, band) in bands.iter().enumerate() {
            assert_eq!(band["pageIndex"], json!(index));
            assert_eq!(band["vendorBand"], json!({"originalPage": index}));
        }
        assert_eq!(stored(&db, TARGET_ID)?, result);
    }
    assert_eq!(subscriptions(&db)?, 3);
    Ok(())
}

#[test]
fn first_source_page_cannot_continue_a_previous_target_fold() -> Result<()> {
    let mut legacy = legacy_fold();
    legacy["bands"] = json!([{"pageIndex": 0, "from": 0.2, "to": 0.6}]);
    // The target has a predecessor but source page zero does not. In particular,
    // a missing aexusLastSourcePage must not compare equal to checked_sub(None).
    let db = database(&[1, 0], json!([legacy.clone()]))?;
    let result = inherit_page(&db, 1)?;
    let folds = result["pdfReadingFolds"].as_array().context("stored fold array")?;
    assert_eq!(folds.len(), 2);
    assert_eq!(folds[0], legacy);
    assert_eq!(folds[1]["aexusLastSourcePage"], json!(0));
    assert_eq!(folds[1]["bands"][0]["pageIndex"], json!(1));
    assert_eq!(subscriptions(&db)?, 1);
    Ok(())
}

#[test]
fn first_target_page_cannot_continue_a_previous_source_fold() -> Result<()> {
    let mut legacy = legacy_fold();
    legacy["aexusLastSourcePage"] = json!(0);
    // Source page one has a predecessor; target page zero still cannot continue
    // a fold whose bands are legitimately absent.
    let db = database(&[1], json!([legacy.clone()]))?;
    let result = inherit_page(&db, 0)?;
    let folds = result["pdfReadingFolds"].as_array().context("stored fold array")?;
    assert_eq!(folds.len(), 2);
    assert_eq!(folds[0], legacy);
    assert_eq!(folds[1]["aexusLastSourcePage"], json!(1));
    assert_eq!(folds[1]["bands"][0]["pageIndex"], json!(0));
    assert_eq!(subscriptions(&db)?, 1);
    Ok(())
}

#[test]
fn invalid_fold_collection_rolls_back_prior_subscription_writes() -> Result<()> {
    let db = database(&[0], json!({"invalid": "fold collection"}))?;
    let target_before = stored(&db, TARGET_ID)?;
    let source_before = stored(&db, SOURCE_ID)?;
    assert_eq!(subscriptions(&db)?, 0);
    let error = inherit_page(&db, 0).expect_err("invalid explicit fold type must fail");
    assert!(error.to_string().contains("document reading folds must be an array"));
    // copy has inserted virtual_excerpt_pages before inspecting target folds.
    // The public transaction must roll it back together with the document.
    assert_eq!(subscriptions(&db)?, 0);
    assert_eq!(stored(&db, TARGET_ID)?, target_before);
    assert_eq!(stored(&db, SOURCE_ID)?, source_before);
    Ok(())
}
