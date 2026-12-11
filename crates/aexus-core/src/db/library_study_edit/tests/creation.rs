use super::{document, input, publication_counts, set_trash, AexusDatabase, CreateStudySetInput};
use crate::models::{MindMapLayoutStyle, StudySet, StudyViewMode};
use aexus_mind::Skeleton;
use anyhow::{Context, Result};
use serde_json::json;

#[test]
fn configured_creation_uses_live_rows_and_persists_all_layouts_and_covers() -> Result<()> {
    let db = AexusDatabase::open_in_memory()?;
    let folder = db.create_folder("Folder".into(), None)?;
    let first = document(&db, "First")?;
    let second = document(&db, "Second")?;
    let indexed_trash = document(&db, "Indexed trash")?;
    let payload_trash = document(&db, "Payload trash")?;
    set_trash(&db, "documents", &indexed_trash.id, true, false)?;
    set_trash(&db, "documents", &payload_trash.id, false, true)?;
    db.upsert_study_set(&StudySet::new("Existing", Vec::new()))?;
    for (indexed, payload) in [(true, false), (false, true)] {
        let study = StudySet::new("Trashed", Vec::new());
        db.upsert_study_set(&study)?;
        set_trash(&db, "study_sets", &study.id, indexed, payload)?;
    }

    for (cover, layout, skeleton) in [
        (0, MindMapLayoutStyle::TreeRight, Skeleton::Tree),
        (1, MindMapLayoutStyle::Framework, Skeleton::Logic),
        (2, MindMapLayoutStyle::TreeDown, Skeleton::Organization),
        (3, MindMapLayoutStyle::Radial, Skeleton::Mindmap),
        (4, MindMapLayoutStyle::Freeform, Skeleton::Tree),
    ] {
        let mut request = input(if cover == 0 { " \t\n " } else { "  Configured  " });
        request.document_ids = vec![
            second.id.clone(), "missing".into(), indexed_trash.id.clone(),
            payload_trash.id.clone(), first.id.clone(), second.id.clone(),
        ];
        request.folder_id = Some(folder.id.clone());
        request.layout_style = layout;
        request.cover_palette_index = cover;
        let study = db.create_study_set_configured(request)?;
        assert_eq!(study.title, if cover == 0 { "未命名学习集 2" } else { "Configured" });
        assert_eq!(study.document_ids, vec![second.id.clone(), first.id.clone()]);
        assert_eq!(study.active_document_id.as_deref(), Some(second.id.as_str()));
        assert_eq!(study.folder_id.as_deref(), Some(folder.id.as_str()));
        assert_eq!(study.layout_style, layout);
        assert_eq!(study.view_mode, StudyViewMode::SplitDocAndMindMap);
        assert_eq!(db.get_study_set(&study.id)?, Some(study.clone()));
        assert_eq!(
            db.get_kv(&format!("reader.studySet.coverPaletteIndex.{}", study.id))?,
            Some(cover.to_string()),
        );
        let (revision, book) = db.get_study_workbook(&study.id)?.context("missing workbook")?;
        let sheet = book.sheets.first().context("missing sheet")?;
        assert_eq!(revision, 1);
        assert_eq!(sheet.skeleton, skeleton);
        assert_eq!(sheet.options.free_position, layout == MindMapLayoutStyle::Freeform);
        assert_eq!(sheet.root.title, study.title);
        assert_eq!(sheet.root.style.font_size, Some(20.0));
        db.with_conn(|conn| {
            let topics: i64 = conn.query_row(
                "SELECT COUNT(*) FROM aexus_fts WHERE study_set_id=?1 AND title=?2",
                [&study.id, &study.title],
                |row| row.get(0),
            )?;
            assert_eq!(topics, 1);
            Ok(())
        })?;
    }
    let empty = db.create_study_set_configured(input(" Empty "))?;
    assert!(empty.document_ids.is_empty());
    assert_eq!(empty.active_document_id, None);
    assert_eq!(empty.view_mode, StudyViewMode::MindMapOnly);
    Ok(())
}

#[test]
fn configuration_input_contract_and_invalid_choices_do_not_publish() -> Result<()> {
    let request: CreateStudySetInput = serde_json::from_value(json!({
        "title": "Empty", "layoutStyle": "framework", "coverPaletteIndex": 3,
    }))?;
    assert!(request.document_ids.is_empty());
    assert_eq!(request.folder_id, None);
    let wire = serde_json::to_value(&request)?;
    assert_eq!(wire["documentIds"], json!([]));
    assert!(wire.get("documentIDs").is_none());
    let mut invalid_layout = wire;
    invalid_layout["layoutStyle"] = json!("treeLeft");
    assert!(serde_json::from_value::<CreateStudySetInput>(invalid_layout).is_err());

    let db = AexusDatabase::open_in_memory()?;
    let before = publication_counts(&db)?;
    for cover in [-1, 5] {
        let mut request = input("Invalid cover");
        request.cover_palette_index = cover;
        assert!(db.create_study_set_configured(request).is_err());
    }
    let mut request = input("Deleted folder");
    request.folder_id = Some("missing".into());
    assert_eq!(
        db.create_study_set_configured(request).expect_err("missing folder").to_string(),
        "目标文件夹已不存在，请关闭后重新选择分类",
    );
    assert_eq!(publication_counts(&db)?, before);
    Ok(())
}

#[test]
fn cover_write_and_readback_failures_roll_back_study_workbook_and_search() -> Result<()> {
    for (action, message) in [
        ("ABORT,'injected cover failure'", "injected cover failure"),
        ("IGNORE", "封面设置未能保存，请重试"),
    ] {
        let db = AexusDatabase::open_in_memory()?;
        let existing = db.create_study_set("Existing".into(), Vec::new(), None)?;
        let before = publication_counts(&db)?;
        db.with_conn(|conn| {
            conn.execute_batch(&format!(
                "CREATE TRIGGER reject_cover BEFORE INSERT ON app_kv
                 WHEN NEW.key GLOB 'reader.studySet.coverPaletteIndex.*'
                 BEGIN SELECT RAISE({action}); END;"
            ))?;
            Ok(())
        })?;
        let error = db.create_study_set_configured(input("Failed"))
            .expect_err("cover must not leave a partial study");
        assert!(error.to_string().contains(message));
        assert_eq!(publication_counts(&db)?, before);
        assert_eq!(db.list_study_sets(true)?, vec![existing]);
    }
    Ok(())
}
