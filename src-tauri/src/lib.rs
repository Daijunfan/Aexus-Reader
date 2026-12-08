mod commands;

use aexus_core::showcase::seed_demo_workspace_if_empty;
use aexus_core::AexusDatabase;
use std::sync::Arc;
use tauri::menu::{MenuBuilder, MenuItemBuilder, PredefinedMenuItem, SubmenuBuilder};
use tauri::Emitter;

pub struct AppState {
    pub db: Arc<AexusDatabase>,
}

fn build_native_menu(app: &tauri::AppHandle) -> tauri::Result<tauri::menu::Menu<tauri::Wry>> {
    // 1. App menu (macOS standard app submenu)
    #[cfg(target_os = "macos")]
    let app_submenu = SubmenuBuilder::new(app, "Aexus-Reader-cross")
        .about(None)
        .separator()
        .services()
        .separator()
        .hide()
        .hide_others()
        .show_all()
        .separator()
        .quit()
        .build()?;

    // 2. 文件 (File) — includes Export StudySet submenu matching AexusMainMenuCommands.swift
    let export_submenu = SubmenuBuilder::new(app, "导出学习集")
        .item(&MenuItemBuilder::with_id("export.md", "导出到 Markdown / Obsidian (.md)…").build(app)?)
        .item(&MenuItemBuilder::with_id("export.apkg", "导出卡片到 Anki (.apkg)…").build(app)?)
        .item(&MenuItemBuilder::with_id("export.opml", "导出到 OPML 大纲 (.opml)…").build(app)?)
        .separator()
        .item(&MenuItemBuilder::with_id("export.xmind", "导出脑图工作簿 (.xmind)…").build(app)?)
        .item(&MenuItemBuilder::with_id("export.svg", "导出矢量脑图 (.svg)…").build(app)?)
        .item(&MenuItemBuilder::with_id("export.opkg", "导出开放学习包 (.opkg)…").build(app)?)
        .build()?;

    let file_submenu = SubmenuBuilder::new(app, "文件")
        .item(
            &MenuItemBuilder::with_id("file.new_study", "新建脑图笔记本…")
                .accelerator("CmdOrCtrl+N")
                .build(app)?,
        )
        .item(
            &MenuItemBuilder::with_id("file.new_folder", "新建文件夹…")
                .accelerator("CmdOrCtrl+Shift+N")
                .build(app)?,
        )
        .item(&MenuItemBuilder::with_id("file.new_notebook", "新建空白笔记本…").build(app)?)
        .separator()
        .item(
            &MenuItemBuilder::with_id("file.import_docs", "导入文档 (PDF / EPUB / Markdown / Office / 图片)…")
                .accelerator("CmdOrCtrl+O")
                .build(app)?,
        )
        .item(
            &MenuItemBuilder::with_id("file.import_pkg", "导入学习包 (.xmind / .opkg / .marginpkg)…")
                .accelerator("CmdOrCtrl+Shift+I")
                .build(app)?,
        )
        .separator()
        .item(&export_submenu)
        .separator()
        .close_window()
        .build()?;

    // 3. 编辑 (Edit)
    let edit_submenu = SubmenuBuilder::new(app, "编辑")
        .item(&PredefinedMenuItem::undo(app, Some("撤销"))?)
        .item(&PredefinedMenuItem::redo(app, Some("重做"))?)
        .separator()
        .item(&PredefinedMenuItem::cut(app, Some("剪切"))?)
        .item(&PredefinedMenuItem::copy(app, Some("复制"))?)
        .item(&PredefinedMenuItem::paste(app, Some("粘贴"))?)
        .item(&PredefinedMenuItem::select_all(app, Some("全选"))?)
        .build()?;

    // 4. 显示 (View — includes 5 Color Themes matching AexusMainMenuCommands.swift:345-375!)
    let theme_picker_submenu = SubmenuBuilder::new(app, "界面模板")
        .item(&MenuItemBuilder::with_id("theme.lightWhite", "浅白").build(app)?)
        .item(&MenuItemBuilder::with_id("theme.warmPaper", "暖纸").build(app)?)
        .item(&MenuItemBuilder::with_id("theme.eyeGreen", "护眼绿").build(app)?)
        .item(&MenuItemBuilder::with_id("theme.softGray", "柔灰").build(app)?)
        .item(&MenuItemBuilder::with_id("theme.darkBlack", "暗黑").build(app)?)
        .separator()
        .item(
            &MenuItemBuilder::with_id("theme.cycle", "切换界面模板")
                .accelerator("CmdOrCtrl+Shift+T")
                .build(app)?,
        )
        .build()?;

    let view_submenu = SubmenuBuilder::new(app, "显示")
        .item(
            &MenuItemBuilder::with_id("nav.documents", "文档")
                .accelerator("CmdOrCtrl+1")
                .build(app)?,
        )
        .item(
            &MenuItemBuilder::with_id("nav.study_sets", "学习集库")
                .accelerator("CmdOrCtrl+2")
                .build(app)?,
        )
        .item(
            &MenuItemBuilder::with_id("nav.review", "复习卡片组")
                .accelerator("CmdOrCtrl+3")
                .build(app)?,
        )
        .item(
            &MenuItemBuilder::with_id("nav.versions", "本地版本库")
                .accelerator("CmdOrCtrl+4")
                .build(app)?,
        )
        .item(
            &MenuItemBuilder::with_id("nav.backup", "备份与恢复")
                .accelerator("CmdOrCtrl+5")
                .build(app)?,
        )
        .separator()
        .item(&theme_picker_submenu)
        .item(
            &MenuItemBuilder::with_id("study.toggle_inspector", "格式与骨架检查器")
                .accelerator("CmdOrCtrl+I")
                .build(app)?,
        )
        .item(&MenuItemBuilder::with_id("study.cycle_split", "切换四向分屏方向").build(app)?)
        .item(
            &MenuItemBuilder::with_id("view.toggle_sidebar", "显示 / 隐藏左侧栏")
                .accelerator("CmdOrCtrl+\\")
                .build(app)?,
        )
        .item(&PredefinedMenuItem::fullscreen(app, Some("进入全屏"))?)
        .build()?;

    // 5. 脑图与摘录 (MindMap & Excerpt)
    let mind_submenu = SubmenuBuilder::new(app, "脑图与摘录")
        .item(&MenuItemBuilder::with_id("study.add_child", "新建子主题 (Tab)").build(app)?)
        .item(&MenuItemBuilder::with_id("study.add_sibling", "新建同级主题 (Return)").build(app)?)
        .separator()
        .item(&MenuItemBuilder::with_id("study.add_boundary", "添加分组外框").build(app)?)
        .item(&MenuItemBuilder::with_id("study.add_summary", "添加分支概要").build(app)?)
        .item(&MenuItemBuilder::with_id("study.add_relationship", "添加跨节点联系").build(app)?)
        .build()?;

    // 6. 复习与搜索 (Review & Search)
    let review_submenu = SubmenuBuilder::new(app, "复习与搜索")
        .item(
            &MenuItemBuilder::with_id("search.omni", "全库闪搜")
                .accelerator("CmdOrCtrl+K")
                .build(app)?,
        )
        .separator()
        .item(&MenuItemBuilder::with_id("review.start_all", "开始 FSRS 科学复习").build(app)?)
        .separator()
        .item(
            &MenuItemBuilder::with_id("help.shortcuts", "快捷键指南")
                .accelerator("CmdOrCtrl+/")
                .build(app)?,
        )
        .build()?;

    // 7. 主题 (MindMap Topic — matches AexusMindApp.swift:434-472!)
    let topic_submenu = SubmenuBuilder::new(app, "主题")
        .item(&MenuItemBuilder::with_id("study.add_sibling", "新建同级主题").build(app)?)
        .item(&MenuItemBuilder::with_id("study.add_child", "新建子主题").build(app)?)
        .separator()
        .item(&MenuItemBuilder::with_id("study.add_relationship", "联系").build(app)?)
        .item(&MenuItemBuilder::with_id("study.add_boundary", "外框").build(app)?)
        .item(&MenuItemBuilder::with_id("study.add_summary", "概要").build(app)?)
        .build()?;

    // 8. 思维导图 (MindMap Modes)
    let mind_modes_submenu = SubmenuBuilder::new(app, "思维导图")
        .item(&MenuItemBuilder::with_id("mind.mode_map", "思维导图画布").build(app)?)
        .item(&MenuItemBuilder::with_id("mind.mode_outline", "大纲视图").build(app)?)
        .item(&MenuItemBuilder::with_id("mind.mode_tasks", "任务看板").build(app)?)
        .item(
            &MenuItemBuilder::with_id("mind.mode_code", "Markdown / Mermaid 实时代码")
                .accelerator("CmdOrCtrl+M")
                .build(app)?,
        )
        .build()?;

    // 9. 窗口 (Window — never hijacks Cmd+M!)
    let window_submenu = SubmenuBuilder::new(app, "窗口")
        .item(&PredefinedMenuItem::maximize(app, Some("缩放窗口"))?)
        .build()?;

    // 10. 帮助 (Help)
    let help_submenu = SubmenuBuilder::new(app, "帮助")
        .item(
            &MenuItemBuilder::with_id("help.shortcuts", "快捷键指南")
                .accelerator("CmdOrCtrl+/")
                .build(app)?,
        )
        .build()?;

    let builder = MenuBuilder::new(app);
    #[cfg(target_os = "macos")]
    let builder = builder.item(&app_submenu);

    builder
        .item(&file_submenu)
        .item(&edit_submenu)
        .item(&view_submenu)
        .item(&mind_submenu)
        .item(&review_submenu)
        .item(&topic_submenu)
        .item(&mind_modes_submenu)
        .item(&window_submenu)
        .item(&help_submenu)
        .build()
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let db_path = AexusDatabase::default_db_path();
    let db = AexusDatabase::open(&db_path).expect("failed to open Aexus Reader SQLite database");
    let _ = seed_demo_workspace_if_empty(&db);

    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_fs::init())
        .plugin(tauri_plugin_shell::init())
        .setup(|app| {
            if let Ok(menu) = build_native_menu(app.handle()) {
                let _ = app.set_menu(menu);
            }
            Ok(())
        })
        .on_menu_event(|app, event| {
            let id = event.id().as_ref().to_string();
            let _ = app.emit("aexus://menu", id);
        })
        .manage(AppState { db: Arc::new(db) })
        .invoke_handler(tauri::generate_handler![
            commands::get_bootstrap_state,
            commands::get_library_stats,
            commands::list_documents,
            commands::import_document,
            commands::create_blank_notebook,
            commands::update_document,
            commands::delete_document,
            commands::list_folders,
            commands::create_folder,
            commands::rename_folder,
            commands::delete_folder,
            commands::list_study_sets,
            commands::create_study_set,
            commands::update_study_set,
            commands::delete_study_set,
            commands::render_pdf_page,
            commands::get_pdf_text_spans,
            commands::get_epub_content,
            commands::get_markdown_content,
            commands::run_ocr_on_region,
            commands::list_excerpts,
            commands::create_excerpt,
            commands::update_excerpt,
            commands::delete_excerpt,
            commands::list_annotations,
            commands::save_annotation,
            commands::delete_annotation,
            commands::list_extended_notes,
            commands::save_extended_note,
            commands::delete_extended_note,
            commands::create_virtual_pdf,
            commands::get_study_workbook,
            commands::save_study_workbook,
            commands::compute_mindmap_layout,
            commands::serialize_mindmap_code,
            commands::parse_mindmap_code,
            commands::get_live_code_templates,
            commands::list_flashcards,
            commands::sync_study_flashcards,
            commands::preview_flashcard_ratings,
            commands::rate_flashcard,
            commands::update_flashcard,
            commands::get_review_stats,
            commands::search_library,
            commands::list_versions,
            commands::save_version,
            commands::preview_version,
            commands::restore_version,
            commands::delete_version,
            commands::get_version_storage,
            commands::compact_versions,
            commands::export_backup,
            commands::inspect_backup,
            commands::restore_backup,
            commands::list_backups,
            commands::get_backup_schedule,
            commands::save_backup_schedule,
            commands::export_study_file,
            commands::import_package_file,
            commands::get_setting,
            commands::set_setting,
            commands::list_settings,
            commands::read_media_base64,
        ])
        .run(tauri::generate_context!())
        .expect("error while running Aexus Reader");
}
