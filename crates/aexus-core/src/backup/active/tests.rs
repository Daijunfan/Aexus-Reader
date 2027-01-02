use super::*;
use crate::backup::{export_library_backup, restore_backup_to_directory, LibraryBackupMode};
use crate::import::import_local_document;
use crate::models::{AexusDocument, DocumentFormat};
use crate::versions::{preview_version_restore, restore_version_if_current, save_document_version};

fn add_document(db: &AexusDatabase, name: &str) -> Result<AexusDocument> {
    let path = db.managed_documents_dir().join(format!("{name}.md"));
    let cover = db.media_dir().join(format!("{name}.png"));
    fs::write(&path, name)?;
    fs::write(&cover, format!("cover-{name}"))?;
    let mut doc = AexusDocument::new(name, path.to_string_lossy(), DocumentFormat::Markdown, 1, 1);
    doc.cover_image_path = Some(cover.to_string_lossy().into_owned());
    db.upsert_document(&doc)?;
    Ok(doc)
}

#[test]
fn replacement_keeps_the_safety_copy_private_across_repeated_exports() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let live = AexusDatabase::open(tmp.path().join("live/reader.sqlite"))?;
    let private = add_document(&live, "private")?;
    let source = AexusDatabase::open(tmp.path().join("source/reader.sqlite"))?;
    let current = add_document(&source, "current")?;
    fs::write(source.media_dir().join("unreferenced.png"), b"old")?;
    let mut bundle = tmp.path().join("first.aexusbackup");
    let original = export_library_backup(&source, LibraryBackupMode::Full, &bundle)?;
    assert!(original
        .entries
        .iter()
        .any(|e| e.path.ends_with("unreferenced.png")));
    for i in 0..2 {
        let report = apply_active_restore(&live, &bundle, ActiveRestoreMode::Replace, None, None)?;
        if i == 0 {
            let safety = AexusDatabase::open(&report.previous_database_path)?;
            let doc = safety.get_document(&private.id)?.unwrap();
            assert_eq!(fs::read(doc.file_path)?, b"private");
            assert_eq!(fs::read(doc.cover_image_path.unwrap())?, b"cover-private");
        }
        bundle = tmp.path().join(format!("next-{i}.aexusbackup"));
        let exported = export_library_backup(&live, LibraryBackupMode::Full, &bundle)?;
        let paths: Vec<_> = exported
            .entries
            .iter()
            .filter(|e| e.kind == "file")
            .map(|e| e.path.as_str())
            .collect();
        assert_eq!(
            paths,
            [
                "Library/ManagedDocuments/current.md",
                "Library/Media/current.png",
                "Library/library.sqlite",
            ]
        );
    }
    let restored = AexusDatabase::open(restore_backup_to_directory(
        &bundle,
        &tmp.path().join("copy"),
    )?)?;
    let doc = restored.get_document(&current.id)?.unwrap();
    assert_eq!(fs::read(doc.file_path)?, b"current");
    assert_eq!(fs::read(doc.cover_image_path.unwrap())?, b"cover-current");
    let local = tmp.path().join("new.md");
    fs::write(&local, "new")?;
    crate::import::import_local_document(&live, &local, None)?;
    fs::remove_file(local)?;
    let last = export_library_backup(&live, LibraryBackupMode::Full, &tmp.path().join("last"))?;
    assert!(last.entries.iter().any(|e| e.path.ends_with("/new.md")));
    Ok(())
}

#[test]
fn replacing_an_older_workbook_invalidates_open_editor_revisions() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let db = AexusDatabase::open(tmp.path().join("live/reader.sqlite"))?;
    let study = db.create_study_set("Original".into(), vec![], None)?;
    let bundle = tmp.path().join("old.aexusbackup");
    export_library_backup(&db, LibraryBackupMode::Full, &bundle)?;
    let (initial, mut book) = db.get_study_workbook(&study.id)?.unwrap();
    book.sheets[0].root.title = "Changed".into();
    let edited = db.save_study_workbook(&study.id, &book, Some(initial))?;
    apply_active_restore(&db, &bundle, ActiveRestoreMode::Replace, None, None)?;
    let (revision, restored) = db.get_study_workbook(&study.id)?.unwrap();
    assert!(revision > edited);
    assert_eq!(restored.sheets[0].root.title, "Original");
    assert!(db
        .save_study_workbook(&study.id, &book, Some(edited))
        .is_err());
    assert!(db.save_study_workbook(&study.id, &book, Some(revision))? > revision);
    Ok(())
}

#[test]
fn merged_document_versions_restore_the_imported_copy_only() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let db = AexusDatabase::open(tmp.path().join("live/reader.sqlite"))?;
    let mut doc = add_document(&db, "notes")?;
    let version = save_document_version(&db, &doc.id, "manual", "")?;
    doc.bookmarks.push(0);
    db.upsert_document(&doc)?;
    let bundle = tmp.path().join("notes.aexusbackup");
    export_library_backup(&db, LibraryBackupMode::Full, &bundle)?;
    let report = apply_active_restore(&db, &bundle, ActiveRestoreMode::Merge, None, None)?;
    let id = &report.version_ids[&version.id];
    let preview = preview_version_restore(&db, id)?;
    restore_version_if_current(&db, id, Some(&preview.current_digest))?;
    let imported = db.get_document(&report.document_ids[&doc.id])?.unwrap();
    assert!(imported.bookmarks.is_empty());
    assert_eq!(db.get_document(&doc.id)?.unwrap().bookmarks, [0]);
    Ok(())
}

#[test]
fn detached_snapshot_sources_follow_their_library_through_active_restore() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let root = tmp.path().canonicalize()?;
    let source = AexusDatabase::open(root.join("source/reader.sqlite"))?;
    let external = root.join("archived.md");
    fs::write(&external, "archived")?;
    let doc = import_local_document(&source, &external, None)?;
    let version = save_document_version(&source, &doc.id, "manual", "")?;
    source.delete_document_permanently(&doc.id)?;
    fs::write(&external, "unrelated external file")?;
    let notes = root.join("history.aexusbackup");
    export_library_backup(&source, LibraryBackupMode::NotesAndHistory, &notes)?;
    let detached = AexusDatabase::open(restore_backup_to_directory(&notes, &root.join("notes"))?)?;
    assert!(preview_version_restore(&detached, &version.id).is_err());
    let bundle = root.join("archive.aexusbackup");
    export_library_backup(&source, LibraryBackupMode::Full, &bundle)?;
    for mode in [ActiveRestoreMode::Merge, ActiveRestoreMode::Replace] {
        let dir = root.join(format!("{mode:?}"));
        let live = AexusDatabase::open(dir.join("reader.sqlite"))?;
        fs::write(
            live.managed_documents_dir().join("archived.md"),
            b"unrelated",
        )?;
        let report = apply_active_restore(&live, &bundle, mode, None, None)?;
        let id = &report.version_ids[&version.id];
        let next = dir.join("next.aexusbackup");
        export_library_backup(&live, LibraryBackupMode::Full, &next)?;
        let copy = AexusDatabase::open(restore_backup_to_directory(&next, &dir.join("copy"))?)?;
        let preview = preview_version_restore(&copy, id)?;
        let saved = restore_version_if_current(&copy, id, Some(&preview.current_digest))?;
        let restored = copy.get_document(&saved.owner_id)?.unwrap();
        assert_eq!(fs::read(&restored.file_path)?, b"archived");
        assert_ne!(restored.original_file_path.as_deref(), external.to_str());
        assert_eq!(preview_version_restore(&copy, id)?.summary, "与当前版本一致");
        let again = dir.join("again.aexusbackup");
        let manifest = export_library_backup(&copy, LibraryBackupMode::Full, &again)?;
        for file in manifest.entries.iter().filter(|e| e.path.ends_with(".md")) {
            assert_ne!(fs::read(again.join(&file.path))?, b"unrelated external file");
        }
    }
    Ok(())
}

#[test]
fn safety_exports_remain_private_across_multiple_replacements() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let root = tmp.path().canonicalize()?;
    let live = AexusDatabase::open(root.join("live/reader.sqlite"))?;
    let prior = root.join("prior.md");
    fs::write(&prior, "prior")?;
    import_local_document(&live, &prior, None)?;
    let mut snapshots = Vec::new();
    for name in ["incoming", "later"] {
        let source = AexusDatabase::open(root.join(name).join("reader.sqlite"))?;
        let document = root.join(format!("{name}.md"));
        fs::write(&document, name)?;
        import_local_document(&source, &document, None)?;
        let bundle = root.join(format!("{name}.aexusbackup"));
        export_library_backup(&source, LibraryBackupMode::Full, &bundle)?;
        let report = apply_active_restore(&live, &bundle, ActiveRestoreMode::Replace, None, None)?;
        snapshots.push(report.previous_database_path);
    }
    snapshots.push(live.db_path.clone());
    for (database, expected) in snapshots.iter().zip(["prior", "incoming", "later"]) {
        let db = AexusDatabase::open(database)?;
        let out = root.join(format!("export-{expected}.aexusbackup"));
        let manifest = export_library_backup(&db, LibraryBackupMode::Full, &out)?;
        let files: Vec<_> = manifest
            .entries
            .iter()
            .filter(|e| e.path.ends_with(".md"))
            .collect();
        assert!(!files.is_empty());
        for file in files {
            assert_eq!(fs::read_to_string(out.join(&file.path))?, expected);
        }
    }
    Ok(())
}

#[test]
fn deleted_imported_document_keeps_its_managed_version_source() -> Result<()> {
    check_deleted_document(false)?;
    check_deleted_document(true)
}

fn check_deleted_document(after_replacement: bool) -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let root = tmp.path().canonicalize()?;
    let db = AexusDatabase::open(root.join("live/reader.sqlite"))?;
    if after_replacement {
        let empty = root.join("empty.aexusbackup");
        export_library_backup(&db, LibraryBackupMode::Full, &empty)?;
        apply_active_restore(&db, &empty, ActiveRestoreMode::Replace, None, None)?;
    }
    let path = root.join("incoming.md");
    fs::write(&path, "archived")?;
    let doc = import_local_document(&db, &path, None)?;
    let unversioned = import_local_document(&db, &path, None)?;
    db.delete_document_permanently(&unversioned.id)?;
    assert!(!Path::new(&unversioned.file_path).exists());
    let version = save_document_version(&db, &doc.id, "manual", "")?;
    db.delete_document(&doc.id, false)?;
    db.empty_trash_partial()?;
    assert_eq!(fs::read(&doc.file_path)?, b"archived");
    fs::write(&path, "private-change")?;
    let bundle = root.join("archive.aexusbackup");
    let result = export_library_backup(&db, LibraryBackupMode::Full, &bundle)?;
    let files: Vec<_> = result
        .entries
        .iter()
        .filter(|e| e.path.ends_with(".md"))
        .collect();
    assert_eq!(files.len(), 1);
    assert_eq!(fs::read(bundle.join(&files[0].path))?, b"archived");
    fs::remove_file(path)?;
    let copy = AexusDatabase::open(restore_backup_to_directory(&bundle, &root.join("copy"))?)?;
    let preview = preview_version_restore(&copy, &version.id)?;
    restore_version_if_current(&copy, &version.id, Some(&preview.current_digest))?;
    let recovered = copy.get_document(&doc.id)?.unwrap();
    assert!(Path::new(&recovered.file_path).starts_with(copy.managed_documents_dir()));
    assert_eq!(fs::read(recovered.file_path)?, b"archived");
    Ok(())
}

#[test]
fn merge_preserves_empty_categories_and_existing_parent_and_remaps_live_original() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let root = tmp.path().canonicalize()?;
    let src = AexusDatabase::open(root.join("src/reader.sqlite"))?;
    let live = AexusDatabase::open(root.join("live/reader.sqlite"))?;
    live.create_library_category("Local", None)?;
    live.create_library_category("Shared", Some("Local"))?;
    src.create_library_category("Imported", None)?;
    for name in ["Shared", "Child", "Empty"] {
        src.create_library_category(name, Some("Imported"))?;
    }
    let path = root.join("incoming.md");
    fs::write(&path, "incoming")?;
    let mut doc = import_local_document(&src, &path, None)?;
    doc.tags = vec!["Child".into()];
    src.upsert_document(&doc)?;
    let version = save_document_version(&src, &doc.id, "manual", "")?;
    let bundle = root.join("incoming.aexusbackup");
    export_library_backup(&src, LibraryBackupMode::Full, &bundle)?;
    fs::remove_file(path)?;
    let replaced = AexusDatabase::open(root.join("replaced/reader.sqlite"))?;
    apply_active_restore(&replaced, &bundle, ActiveRestoreMode::Replace, None, None)?;
    assert_eq!(preview_version_restore(&replaced, &version.id)?.summary, "与当前版本一致");
    let report = apply_active_restore(&live, &bundle, ActiveRestoreMode::Merge, None, None)?;
    let categories: BTreeMap<_, _> = live
        .list_library_categories()?
        .into_iter()
        .map(|c| (c.name, c.parent_name))
        .collect();
    assert_eq!(categories["Shared"].as_deref(), Some("Local"));
    assert_eq!(categories["Empty"].as_deref(), Some("Imported"));
    assert_eq!(categories["Child"].as_deref(), Some("Imported"));
    let preview = preview_version_restore(&live, &report.version_ids[&version.id])?;
    assert_eq!(preview.summary, "与当前版本一致");
    Ok(())
}

#[test]
fn replacement_invalidates_note_edits_even_when_both_branches_have_the_same_revision() -> Result<()> {
    use crate::models::PdfExtendedNote;
    let tmp = tempfile::tempdir()?;
    let live = AexusDatabase::open(tmp.path().join("live/reader.sqlite"))?;
    let source = AexusDatabase::open(tmp.path().join("src/reader.sqlite"))?;
    let doc = AexusDocument::new("Source", "/mock/source.pdf", DocumentFormat::Pdf, 2, 0);
    for db in [&source, &live] {
        db.upsert_document(&doc)?;
    }
    let mut note = PdfExtendedNote {
        document_id: doc.id.clone(),
        ..Default::default()
    };
    let old = live.save_extended_note_checked(note.clone())?;
    note.page_index = 1;
    let incoming = source.save_extended_note_checked(note)?;
    assert_eq!(old.revision, incoming.revision);
    let bundle = tmp.path().join("old.aexusbackup");
    export_library_backup(&source, LibraryBackupMode::NotesOnly, &bundle)?;
    apply_active_restore(&live, &bundle, ActiveRestoreMode::Replace, None, None)?;
    let current = live.list_extended_notes("", &doc.id)?.pop().unwrap();
    assert_eq!(current.page_index, 1);
    assert!(current.revision > old.revision);
    assert!(live.save_extended_note_checked(old).is_err());
    live.save_extended_note_checked(current)?;
    Ok(())
}

#[test]
fn all_schema_tables_are_explicitly_classified_in_backup() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let tables: Vec<String> = db.with_conn(|conn| {
        let mut stmt = conn.prepare(
            "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
        )?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
    })?;
    let mut unclassified = Vec::new();
    for table in tables {
        if table.starts_with("sqlite_")
            || table.starts_with("aexus_fts_")
            || table.starts_with("margin_fts_")
        {
            continue;
        }
        let known = ROWS.contains(&table.as_str())
            || HISTORY.contains(&table.as_str())
            || LOCAL.contains(&table.as_str())
            || SPECIAL_TABLES.contains(&table.as_str());
        if !known {
            unclassified.push(table);
        }
    }
    assert!(
        unclassified.is_empty(),
        "every user SQLite table must be explicitly classified in backup/active.rs, missing: {unclassified:?}"
    );
    Ok(())
}

#[test]
fn replace_and_merge_preserve_and_remap_ai_sessions_and_messages() -> Result<()> {
    use crate::ai_policy::{
        AiCapabilities, AiLiveContext, AiPageScope, AiPageScopeMode, AiPermissionPolicy,
        AiPermissionPreset,
    };
    use crate::db::ai_sessions::{now_iso8601_utc, AiDeepLink, AiMessage, CreateAiSessionInput};

    let tmp = tempfile::tempdir()?;
    let root = tmp.path().canonicalize()?;
    let src = AexusDatabase::open(root.join("src/reader.sqlite"))?;
    let doc = add_document(&src, "paper")?;
    let study = src.create_study_set("AI Study".into(), vec![doc.id.clone()], None)?;

    let doc_session = src.create_ai_session(
        CreateAiSessionInput {
            title: Some("Paper QA".into()),
            scope_kind: Some("document".into()),
            scope_id: Some(doc.id.clone()),
            engine_id: Some("claude".into()),
            model: Some("sonnet".into()),
            permission: Some(AiPermissionPolicy {
                preset: AiPermissionPreset::Scoped,
                page_scope: AiPageScope {
                    mode: AiPageScopeMode::AllowOnly,
                    ranges: "1-5".into(),
                    document_id: Some(doc.id.clone()),
                },
                capabilities: AiCapabilities::all(),
            }),
        },
        "claude",
    )?;
    let perm_json = serde_json::to_string(&doc_session.permission)?;
    src.set_ai_session_native_id_if_matches(
        &doc_session.id,
        "claude",
        &perm_json,
        Some("native-thread-xyz"),
    )?;
    let msg = AiMessage {
        id: Uuid::new_v4().to_string(),
        session_id: doc_session.id.clone(),
        role: "assistant".into(),
        content: "Summary".into(),
        reasoning: None,
        status: "completed".into(),
        error: None,
        context_snapshot: Some(AiLiveContext {
            workspace: "study".into(),
            document_id: Some(doc.id.clone()),
            selection_document_id: Some(doc.id.clone()),
            study_set_id: Some(study.id.clone()),
            selected_node_ids: vec!["node-alpha".into()],
            ..Default::default()
        }),
        tool_calls: vec![],
        deep_links: vec![AiDeepLink {
            kind: "mindmap".into(),
            label: "Jump".into(),
            document_id: Some(doc.id.clone()),
            page_index: Some(0),
            study_set_id: Some(study.id.clone()),
            node_id: Some("node-alpha".into()),
        }],
        created_at: now_iso8601_utc(),
    };
    src.insert_ai_message(&msg)?;

    let bundle = root.join("with-ai.aexusbackup");
    export_library_backup(&src, LibraryBackupMode::Full, &bundle)?;

    // 1. Replace must clear old live AI sessions and restore backup's AI sessions/messages.
    let live_replace = AexusDatabase::open(root.join("live-replace/reader.sqlite"))?;
    let stale = live_replace.create_ai_session(
        CreateAiSessionInput {
            title: Some("Stale Live Session".into()),
            ..Default::default()
        },
        "codex",
    )?;
    apply_active_restore(&live_replace, &bundle, ActiveRestoreMode::Replace, None, None)?;
    assert!(live_replace.get_ai_session(&stale.id)?.is_none());
    let restored_session = live_replace
        .get_ai_session(&doc_session.id)?
        .expect("backup AI session must survive Replace");
    assert_eq!(restored_session.scope_id.as_deref(), Some(doc.id.as_str()));
    assert_eq!(
        restored_session.native_session_id.as_deref(),
        Some("native-thread-xyz")
    );
    let restored_msgs = live_replace.list_ai_messages(&doc_session.id)?;
    assert_eq!(restored_msgs.len(), 1);
    assert_eq!(restored_msgs[0].content, "Summary");

    // 2. Merge must retain local AI session and remap imported AI session/message references.
    let live_merge = AexusDatabase::open(root.join("live-merge/reader.sqlite"))?;
    let local_session = live_merge.create_ai_session(
        CreateAiSessionInput {
            title: Some("Local Session".into()),
            ..Default::default()
        },
        "codex",
    )?;
    let report = apply_active_restore(&live_merge, &bundle, ActiveRestoreMode::Merge, None, None)?;
    let sessions = live_merge.list_ai_sessions(None, None)?;
    assert_eq!(sessions.len(), 2);
    assert!(sessions.iter().any(|s| s.id == local_session.id));
    let merged = sessions
        .iter()
        .find(|s| s.id != local_session.id)
        .expect("merged AI session");
    let mapped_doc = &report.document_ids[&doc.id];
    let mapped_study = &report.study_ids[&study.id];
    assert_ne!(merged.id, doc_session.id);
    assert_eq!(merged.scope_id.as_deref(), Some(mapped_doc.as_str()));
    assert_eq!(
        merged.permission.page_scope.document_id.as_deref(),
        Some(mapped_doc.as_str())
    );
    assert!(
        merged.native_session_id.is_none(),
        "merged copy must not reuse source native_session_id"
    );
    let merged_msgs = live_merge.list_ai_messages(&merged.id)?;
    assert_eq!(merged_msgs.len(), 1);
    assert_ne!(merged_msgs[0].id, msg.id);
    let ctx = merged_msgs[0]
        .context_snapshot
        .as_ref()
        .expect("remapped context");
    assert_eq!(ctx.document_id.as_deref(), Some(mapped_doc.as_str()));
    assert_eq!(ctx.selection_document_id.as_deref(), Some(mapped_doc.as_str()));
    assert_eq!(ctx.study_set_id.as_deref(), Some(mapped_study.as_str()));
    assert_ne!(ctx.selected_node_ids[0], "node-alpha");
    assert_eq!(
        merged_msgs[0].deep_links[0].document_id.as_deref(),
        Some(mapped_doc.as_str())
    );
    assert_eq!(
        merged_msgs[0].deep_links[0].study_set_id.as_deref(),
        Some(mapped_study.as_str())
    );
    assert_eq!(
        merged_msgs[0].deep_links[0].node_id.as_deref(),
        Some(ctx.selected_node_ids[0].as_str())
    );
    Ok(())
}

#[test]
fn merge_followed_by_full_backup_does_not_nest_restored_libraries() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let root = tmp.path().canonicalize()?;
    let src = AexusDatabase::open(root.join("src/reader.sqlite"))?;
    let file = root.join("sample.md");
    fs::write(&file, "hello merge")?;
    import_local_document(&src, &file, None)?;
    let first = root.join("first.aexusbackup");
    export_library_backup(&src, LibraryBackupMode::Full, &first)?;

    let live = AexusDatabase::open(root.join("live/reader.sqlite"))?;
    apply_active_restore(&live, &first, ActiveRestoreMode::Merge, None, None)?;
    let second = root.join("second.aexusbackup");
    let manifest = export_library_backup(&live, LibraryBackupMode::Full, &second)?;
    for entry in &manifest.entries {
        assert!(
            !entry.path.contains("RestoredLibraries"),
            "Merge + Full backup must never nest RestoredLibraries: {}",
            entry.path
        );
    }
    Ok(())
}

#[test]
fn restoring_legacy_unmigrated_backup_migrates_fts_cjk_latin_boundaries() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let root = tmp.path().canonicalize()?;
    let src = AexusDatabase::open(root.join("src/reader.sqlite"))?;
    let doc = add_document(&src, "legacy-fts")?;
    src.with_transaction(|conn| {
        conn.execute(
            "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
             VALUES('documentPage',?1,'',?2,0,'高效PDF手册 · P.1','高效PDF全文批注与FSRS间隔记忆','')",
            params![format!("{}:p0", doc.id), doc.id],
        )?;
        conn.execute(
            "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
             VALUES('documentPage',?1,'',?2,1,'复习手册 · P.2','纯FSRS间隔复习原理说明','')",
            params![format!("{}:p1", doc.id), doc.id],
        )?;
        conn.execute(
            "DELETE FROM app_kv WHERE key = ?1",
            [crate::db::search_index::FTS_CJK_LATIN_MIGRATION_KEY],
        )?;
        Ok(())
    })?;
    let bundle = root.join("legacy-fts.aexusbackup");
    export_library_backup(&src, LibraryBackupMode::Full, &bundle)?;

    for mode in [ActiveRestoreMode::Replace, ActiveRestoreMode::Merge] {
        let live = AexusDatabase::open(root.join(format!("live-{mode:?}/reader.sqlite")))?;
        apply_active_restore(&live, &bundle, mode, None, None)?;

        let pdf_hits = live.search_full_text("PDF", 10)?;
        assert_eq!(pdf_hits.len(), 1, "{mode:?}");
        assert_eq!(pdf_hits[0].page_index, Some(0), "{mode:?}");
        assert!(pdf_hits[0].score > 0.0, "{mode:?}");

        let fsrs_not_pdf = live.search_full_text("FSRS NOT PDF", 10)?;
        assert_eq!(fsrs_not_pdf.len(), 1, "{mode:?}");
        assert_eq!(fsrs_not_pdf[0].page_index, Some(1), "{mode:?}");
    }
    Ok(())
}
