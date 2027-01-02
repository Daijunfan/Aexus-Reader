use aexus_core::backup::{
    export_library_backup, inspect_library_backup, restore_backup_to_directory, LibraryBackupMode,
};
use aexus_core::exporters::{
    export_study_markdown, export_study_opkg, export_study_opml, export_study_svg,
    import_study_package, import_xmind_as_study,
};
use aexus_core::import::import_local_document;
use aexus_core::models::*;
use aexus_core::pdf_engine::generate_blank_notebook_pdf;
use aexus_core::preferences::PreferenceCatalog;
use aexus_core::showcase::seed_demo_workspace_if_empty;
use aexus_core::versions::{
    compact_versions, list_versions, preview_version_restore, restore_version, save_document_version,
    save_study_version,
};
use aexus_core::AexusDatabase;
use aexus_mind::{
    compute_sheet_layout, parse_live_code, read_xmind_file, serialize_live_code, write_xmind_file,
    LiveCodeFormat, Skeleton, Topic,
};
use aexus_review::{
    compute_review_stats, export_apkg, ApkgExportOptions, FSRSv5Scheduler, ReviewAlgorithm,
    ReviewRating,
};

#[test]
fn restoring_document_version_restores_the_saved_title() {
    let tmp = tempfile::tempdir().unwrap();
    let db = AexusDatabase::open(tmp.path().join("reader.sqlite")).unwrap();
    let source = tmp.path().join("Original title.md");
    std::fs::write(&source, "Notebook contents").unwrap();
    let mut document = import_local_document(&db, &source, None).unwrap();
    let version = save_document_version(&db, &document.id, "manual", "").unwrap();

    document.title = "Renamed".into();
    db.upsert_document(&document).unwrap();
    restore_version(&db, &version.id).unwrap();

    let restored = db.get_document(&document.id).unwrap().unwrap();
    assert_eq!(restored.title, version.owner_title);
    assert_eq!(restored.file_path, document.file_path);
}

#[test]
fn full_cross_platform_lifecycle_e2e() {
    let tmp = tempfile::tempdir().unwrap();
    let db = AexusDatabase::open(tmp.path().join("reader.sqlite")).unwrap();

    // 1. Seed rich demo library & verify FTS5 boolean search
    assert!(seed_demo_workspace_if_empty(&db).unwrap());
    let stats = db.library_stats().unwrap();
    assert_eq!(stats.document_count, 7);
    assert_eq!(stats.study_set_count, 3);
    assert!(stats.flashcard_count >= 3);

    let hits = db.search_full_text("FSRS AND (记忆 OR 遗忘)", 20).unwrap();
    assert!(!hits.is_empty());

    // 2. Managed import & blank notebook PDF generation
    let nb_pdf = tmp.path().join("notes.pdf");
    generate_blank_notebook_pdf(&nb_pdf, "grid", 8).unwrap();
    let imported = import_local_document(&db, &nb_pdf, None).unwrap();
    assert_eq!(imported.page_count, 8);
    assert_ne!(imported.file_path, nb_pdf.to_string_lossy());
    assert!(std::path::Path::new(&imported.file_path).exists());

    // 3. Mind map 23 skeletons + mixed sub-skeleton + Live Code MD/MMD + .xmind roundtrip
    let studies = db.list_study_sets(false).unwrap();
    let study_id = &studies
        .iter()
        .find(|s| s.title.contains("主动精读"))
        .unwrap_or(&studies[0])
        .id;
    let (rev, mut wb) = db.get_study_workbook(study_id).unwrap().unwrap();
    assert!(rev >= 1);

    for skel in Skeleton::ALL {
        let mut sh = wb.sheets[0].clone();
        sh.skeleton = skel;
        if let Some(first_child) = sh.root.children.first_mut() {
            first_child.skeleton = Some(Skeleton::FishboneLeft);
        }
        let layout = compute_sheet_layout(&sh, false);
        assert!(layout.nodes.len() >= 2);
        let dark_layout = compute_sheet_layout(&sh, true);
        assert_eq!(layout.nodes.len(), dark_layout.nodes.len());
    }

    let md_code = serialize_live_code(&wb.sheets[0], LiveCodeFormat::Markdown);
    let parsed_md = parse_live_code(&md_code, LiveCodeFormat::Markdown, Some(&wb.sheets[0]));
    assert_eq!(parsed_md.sheet.root.title, wb.sheets[0].root.title);

    let mmd_code = serialize_live_code(&wb.sheets[0], LiveCodeFormat::Mermaid);
    let parsed_mmd = parse_live_code(&mmd_code, LiveCodeFormat::Mermaid, Some(&wb.sheets[0]));
    assert_eq!(parsed_mmd.sheet.root.title, wb.sheets[0].root.title);

    let xmind_path = tmp.path().join("export.xmind");
    write_xmind_file(&wb, &xmind_path).unwrap();
    let loaded_wb = read_xmind_file(&xmind_path).unwrap();
    assert_eq!(loaded_wb.sheets[0].root.title, wb.sheets[0].root.title);
    let xmind_study = import_xmind_as_study(&db, &xmind_path).unwrap();
    assert_eq!(xmind_study.title, wb.sheets[0].root.title);

    // 4. Excerpt -> MindMap -> Version snapshot -> Mutation -> Diff Preview -> Safe Restore
    let v1 = save_study_version(&db, study_id, "manual", "V1 baseline").unwrap();
    wb.sheets[0].root.children.push(Topic::new("临时新增节点"));
    let rev2 = db.save_study_workbook(study_id, &wb, Some(rev)).unwrap();
    assert_eq!(rev2, rev + 1);
    let diff = preview_version_restore(&db, &v1.id).unwrap();
    assert!(diff.workbook_changed);
    restore_version(&db, &v1.id).unwrap();
    assert!(list_versions(&db, Some(study_id)).unwrap().len() >= 2);
    let storage = compact_versions(&db).unwrap();
    assert!(storage.deduped_bytes > 0);

    // 5. FSRS v5 & SM-2 review + Anki .apkg + .opkg + Markdown + OPML + SVG export
    let cards = db.list_flashcards(Some(study_id), None).unwrap();
    let existing_logs = db.list_review_logs(Some(study_id)).unwrap();
    let today_before = compute_review_stats(&cards, &existing_logs, now_millis()).reviewed_today;
    let card_id = &cards[0].id;
    let preview = db.rate_flashcard(card_id, ReviewRating::Good, 1400).unwrap();
    assert!(preview.interval_seconds > 0.0);
    let logs = db.list_review_logs(Some(study_id)).unwrap();
    let review_stats = compute_review_stats(&cards, &logs, now_millis());
    assert_eq!(review_stats.reviewed_today, today_before + 1);
    // The native calendar uses 53 complete Sunday-to-Saturday weeks.
    assert_eq!(review_stats.heatmap.len(), 53 * 7);
    assert_eq!(review_stats.forecast.len(), 14);

    let sm2 = FSRSv5Scheduler::new(ReviewAlgorithm::Sm2, 0.90);
    let sm2_p = sm2.schedule(&cards[0], ReviewRating::Easy, None, 1000, now_millis());
    assert_eq!(sm2_p.updated_card.scheduled_days, 4.0);

    let apkg_path = tmp.path().join("deck.apkg");
    let apkg_n = export_apkg(&cards, &apkg_path, &ApkgExportOptions::default()).unwrap();
    assert_eq!(apkg_n, 6, "5 showcase notes expand to 6 Anki cards (multi-group cloze)");
    assert!(apkg_path.is_file());

    let opkg_path = tmp.path().join("study.opkg");
    export_study_opkg(&db, study_id, &opkg_path).unwrap();
    let reimported = import_study_package(&db, &opkg_path).unwrap();
    assert_eq!(reimported.id, *study_id);

    export_study_markdown(&db, study_id, &tmp.path().join("notes.md")).unwrap();
    export_study_opml(&db, study_id, &tmp.path().join("outline.opml")).unwrap();
    export_study_svg(&db, study_id, &tmp.path().join("map.svg"), true).unwrap();

    // 6. Whole-library .aexusbackup export, SHA-256 verification & standalone restore
    let backup_dir = tmp.path().join("snapshot.aexusbackup");
    let manifest = export_library_backup(&db, LibraryBackupMode::Full, &backup_dir).unwrap();
    assert!(!manifest.entries.is_empty());
    let verified = inspect_library_backup(&backup_dir).unwrap();
    assert_eq!(verified.snapshot_id, manifest.snapshot_id);

    let restored_root = tmp.path().join("restored_lib");
    let restored_db_path = restore_backup_to_directory(&backup_dir, &restored_root).unwrap();
    let restored_db = AexusDatabase::open(&restored_db_path).unwrap();
    let restored_stats = restored_db.library_stats().unwrap();
    assert_eq!(restored_stats.study_set_count, db.library_stats().unwrap().study_set_count);

    // 7. Preference validation boundaries
    assert!(PreferenceCatalog::validate("reader.zoom", "1.5").is_ok());
    assert!(PreferenceCatalog::validate("reader.zoom", "99.0").is_err());
    assert!(PreferenceCatalog::validate("review.desired-retention", "0.90").is_ok());
    assert!(PreferenceCatalog::validate("review.desired-retention", "0.20").is_err());
    assert_eq!(
        PreferenceCatalog::validate("theme", "dark").unwrap(),
        "darkBlack"
    );
}
