mod commands;
mod workspace_actions;
mod research;
mod backup_timer;
mod headless;
mod speech;
mod pdf_selection;
#[cfg(target_os = "macos")]
mod window_chrome_layout;
mod presentation;
mod menu_context;

use aexus_core::showcase::seed_demo_workspace_if_empty;
use aexus_core::AexusDatabase;
use std::sync::Arc;
use tauri::menu::{MenuBuilder, MenuItemBuilder, PredefinedMenuItem, SubmenuBuilder};
use tauri::{Emitter, Manager};

pub struct AppState {
    pub db: Arc<AexusDatabase>,
}

fn build_native_menu<R: tauri::Runtime>(app: &tauri::AppHandle<R>, language: &str) -> tauri::Result<tauri::menu::Menu<R>> {
    let label = |zh: &'static str, en: &'static str| if language.starts_with("en") { en } else { zh };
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

    let export_submenu = SubmenuBuilder::with_id(app, "context.exports", label("导出学习集", "Export Study Set"))
        .item(&MenuItemBuilder::with_id("export.md", label("导出到 Markdown / Obsidian (.md)…", "Markdown / Obsidian (.md)…")).build(app)?)
        .item(&MenuItemBuilder::with_id("export.apkg", label("导出卡片到 Anki (.apkg)…", "Anki Deck (.apkg)…")).build(app)?)
        .item(&MenuItemBuilder::with_id("export.opml", label("导出到 OPML 大纲 (.opml)…", "OPML Outline (.opml)…")).build(app)?)
        .separator()
        .item(&MenuItemBuilder::with_id("export.xmind", label("导出脑图工作簿 (.xmind)…", "XMind Workbook (.xmind)…")).build(app)?)
        .item(&MenuItemBuilder::with_id("export.svg", label("导出矢量脑图 (.svg)…", "Vector Map (.svg)…")).build(app)?)
        .item(&MenuItemBuilder::with_id("export.opkg", label("导出开放学习包 (.opkg)…", "Open Study Package (.opkg)…")).build(app)?)
        .build()?;

    let file_submenu = SubmenuBuilder::new(app, label("文件", "File"))
        .item(
            &MenuItemBuilder::with_id("file.new_study", label("新建脑图笔记本…", "New Study Set…"))

                .build(app)?,
        )
        .item(
            &MenuItemBuilder::with_id("file.new_folder", label("新建文件夹…", "New Folder…"))

                .build(app)?,
        )
        .item(&MenuItemBuilder::with_id("file.open_mindmap", label("打开独立脑图…", "Open Mind Map…")).build(app)?)
        .item(&MenuItemBuilder::with_id("file.new_notebook", label("新建空白笔记本…", "New Blank Notebook…")).build(app)?)
        .separator()
        .item(
            &MenuItemBuilder::with_id("file.import_docs", label("导入文档 (PDF / EPUB / Markdown / Office / 图片)…", "Import Documents…"))

                .build(app)?,
        )
        .item(
            &MenuItemBuilder::with_id("file.import_pkg", label("导入学习包 (.xmind / .opkg / .marginpkg)…", "Import Study Package…"))

                .build(app)?,
        )
        .separator()
        .item(&export_submenu)
        .item(&MenuItemBuilder::with_id("export.pdf", label("导出批注 PDF…", "Export Annotated PDF…")).build(app)?)
        .separator()
        .close_window()
        .build()?;

    let edit_submenu = SubmenuBuilder::new(app, label("编辑", "Edit"))
        .item(&PredefinedMenuItem::undo(app, Some(label("撤销", "Undo")))?)
        .item(&PredefinedMenuItem::redo(app, Some(label("重做", "Redo")))?)
        .separator()
        .item(&PredefinedMenuItem::cut(app, Some(label("剪切", "Cut")))?)
        .item(&PredefinedMenuItem::copy(app, Some(label("复制", "Copy")))?)
        .item(&PredefinedMenuItem::paste(app, Some(label("粘贴", "Paste")))?)
        .item(&PredefinedMenuItem::select_all(app, Some(label("全选", "Select All")))?)
        .build()?;

    let theme_picker_submenu = SubmenuBuilder::new(app, label("界面模板", "Appearance"))
        .item(&MenuItemBuilder::with_id("theme.lightWhite", label("浅白", "Light")).build(app)?)
        .item(&MenuItemBuilder::with_id("theme.warmParchment", label("暖纸", "Parchment")).build(app)?)
        .item(&MenuItemBuilder::with_id("theme.eyeCareGreen", label("护眼绿", "Eye Care")).build(app)?)
        .item(&MenuItemBuilder::with_id("theme.softGray", label("柔灰", "Soft Gray")).build(app)?)
        .item(&MenuItemBuilder::with_id("theme.darkBlack", label("暗黑", "Dark")).build(app)?)
        .separator()
        .item(
            &MenuItemBuilder::with_id("theme.cycle", label("切换界面模板", "Cycle Appearance"))

                .build(app)?,
        )
        .build()?;

    #[cfg(target_os = "windows")]
    let fullscreen = MenuItemBuilder::with_id("window.fullscreen", label("切换全屏", "Toggle Full Screen"))
        .handler(|item: &tauri::menu::MenuItem<R>, _| {
            if let Some(window) = item.app_handle().get_webview_window("main") {
                if let Err(error) = window.is_fullscreen().and_then(|active| window.set_fullscreen(!active)) {
                    eprintln!("Could not change full-screen mode: {error}");
                }
            }
        })
        .build(app)?;
    #[cfg(not(target_os = "windows"))]
    let fullscreen = PredefinedMenuItem::fullscreen(app, Some(label("进入全屏", "Enter Full Screen")))?;

    let view_submenu = SubmenuBuilder::new(app, label("显示", "View"))
        .item(&MenuItemBuilder::with_id("nav.documents", label("文档", "Documents")).build(app)?)
        .item(&MenuItemBuilder::with_id("nav.study_sets", label("学习集库", "Study Sets")).build(app)?)
        .item(&MenuItemBuilder::with_id("nav.review", label("复习卡片组", "Review Decks")).build(app)?)
        .item(&MenuItemBuilder::with_id("nav.versions", label("本地版本库", "Version History")).build(app)?)
        .item(&MenuItemBuilder::with_id("nav.backup", label("备份与恢复", "Backup and Restore")).build(app)?)
        .separator()
        .item(&theme_picker_submenu)
        .item(
            &MenuItemBuilder::with_id("study.toggle_inspector", label("格式与骨架检查器", "Format and Structure Inspector"))
                .build(app)?,
        )
        .item(&MenuItemBuilder::with_id("study.cycle_split", label("切换四向分屏方向", "Rotate Split View")).build(app)?)
        .item(
            &MenuItemBuilder::with_id("view.toggle_sidebar", label("显示 / 隐藏左侧栏", "Toggle Sidebar"))

                .build(app)?,
        )
        .item(&fullscreen)
        .build()?;

    let review_submenu = SubmenuBuilder::new(app, label("复习与搜索", "Review and Search"))
        .item(
            &MenuItemBuilder::with_id("search.omni", label("全库闪搜", "Search Library"))

                .build(app)?,
        )
        .separator()
        .item(&MenuItemBuilder::with_id("review.start_all", label("开始 FSRS 科学复习", "Review Due Cards")).build(app)?)
        .build()?;

    let topic_submenu = SubmenuBuilder::with_id(app, "context.topics", label("主题", "Topic"))
        .item(&MenuItemBuilder::with_id("study.add_sibling", label("新建同级主题", "New Sibling Topic")).build(app)?)
        .item(&MenuItemBuilder::with_id("study.add_child", label("新建子主题", "New Child Topic")).build(app)?)
        .separator()
        .item(&MenuItemBuilder::with_id("study.add_relationship", label("联系", "Relationship")).build(app)?)
        .item(&MenuItemBuilder::with_id("study.add_boundary", label("外框", "Boundary")).build(app)?)
        .item(&MenuItemBuilder::with_id("study.add_summary", label("概要", "Summary")).build(app)?)
        .build()?;

    let mind_modes_submenu = SubmenuBuilder::with_id(app, "context.mind_modes", label("思维导图", "Mind Map"))
        .item(&MenuItemBuilder::with_id("mind.mode_map", label("思维导图画布", "Map Canvas")).build(app)?)
        .item(&MenuItemBuilder::with_id("mind.mode_outline", label("大纲视图", "Outline")).build(app)?)
        .item(&MenuItemBuilder::with_id("mind.mode_tasks", label("任务看板", "Task Board")).build(app)?)
        .item(
            &MenuItemBuilder::with_id("mind.mode_code", label("Markdown / Mermaid 实时代码", "Markdown / Mermaid Live Code"))
                .build(app)?,
        )
        .build()?;

    let window_submenu = SubmenuBuilder::new(app, label("窗口", "Window"))
        .item(&PredefinedMenuItem::maximize(app, Some(label("缩放窗口", "Zoom")))?)
        .build()?;

    let help_submenu = SubmenuBuilder::new(app, label("帮助", "Help"))
        .item(
            &MenuItemBuilder::with_id("help.shortcuts", label("快捷键指南", "Keyboard Shortcuts"))

                .build(app)?,
        )
        .build()?;

    let builder = MenuBuilder::new(app);
    #[cfg(target_os = "macos")]
    let builder = builder.item(&app_submenu);

    let menu = builder
        .item(&file_submenu)
        .item(&edit_submenu)
        .item(&view_submenu)
        .item(&review_submenu)
        .item(&topic_submenu)
        .item(&mind_modes_submenu)
        .item(&window_submenu)
        .item(&help_submenu)
        .build()?;
    menu_context::apply_current(app, &menu)?;
    Ok(menu)
}

pub fn register_commands<R: tauri::Runtime>(builder: tauri::Builder<R>) -> tauri::Builder<R> {
    register_routed_commands(builder, Default::default())
}

fn register_routed_commands<R: tauri::Runtime>(builder: tauri::Builder<R>, mode: presentation::HostWindowMode) -> tauri::Builder<R> {
    let hidden = mode.hidden;
    let handler: Box<dyn Fn(tauri::ipc::Invoke<R>) -> bool + Send + Sync> = Box::new(tauri::generate_handler![
            menu_context::set_menu_context,
            research::research_web,
            research::research_dictionary,
            speech::detect_review_speech_language,
            research::motion::create_mind_motion_sample,
            research::motion::capture_workbook_transition_layer,
            research::lifecycle::sample_workbook_lifecycle,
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
            commands::move_folder,
            presentation::get_host_window_mode,
            presentation::acknowledge_presentation,
            presentation::acknowledge_control,
            commands::patch_flashcard_text,
            commands::encode_mindmap_file,
            commands::patch_document_progress,
            commands::undo_flashcard_rating,
            commands::open_workbook_file,
            commands::save_workbook_file,
            commands::delete_folder,
            commands::list_study_sets,
            commands::create_study_set,
            commands::update_study_set,
            commands::delete_study_set,
            commands::render_pdf_page,
            commands::get_pdf_text_spans,
            pdf_selection::get_pdf_selection_lines,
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
            workspace_actions::import_quickstart_tutorial,
            workspace_actions::inspect_backup_with_digest,
            workspace_actions::restore_backup_if_package,
            workspace_actions::reorganize_document,
            workspace_actions::set_study_graph_layout,
            workspace_actions::make_mindmap_showcase,
            workspace_actions::get_review_ui_state,
            workspace_actions::queue_snapshot_review_state,
            workspace_actions::list_mindmap_templates,
            workspace_actions::make_mindmap_template,
            workspace_actions::set_node_review_membership,
            workspace_actions::store_card_comment_image,
            workspace_actions::create_manual_review_card,
            workspace_actions::rename_review_deck,
            workspace_actions::generate_review_deck,
            workspace_actions::export_review_package,
            workspace_actions::export_study_outline_configured,
            workspace_actions::create_workbook_file,
            workspace_actions::create_workbook_replay_json,
            workspace_actions::create_outline_json,
            workspace_actions::create_workbook_archive,
            commands::list_flashcards,
            commands::sync_study_flashcards,
            commands::preview_flashcard_ratings,
            commands::rate_flashcard,
            commands::update_flashcard,
            commands::get_review_stats,
            commands::list_library_categories,
            commands::create_library_category,
            commands::apply_library_category_assignments,
            commands::list_review_logs,
            commands::acknowledge_review_ui,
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
            commands::import_notebook_file,
            commands::export_notebook_file,
            commands::export_document_pdf,
            commands::get_setting,
            commands::set_setting,
            commands::list_settings,
            commands::read_media_base64,
        ]);
    builder.manage(mode).manage(menu_context::MenuContext::default()).invoke_handler(move |invoke| {
        if hidden && invoke.message.command() == "research_web" {
            if let tauri::ipc::InvokeBody::Json(args) = invoke.message.payload() {
                if args["action"].as_str() == Some("print") {
                    invoke.resolver.reject("printing needs a visible desktop");
                    return true;
                }
            }
        }
        handler(invoke)
    })
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    match run_desktop() {
        Ok(0) => {}
        Ok(code) => std::process::exit(code),
        Err(error) => {
            eprintln!("Aexus Reader: {error:#}");
            std::process::exit(2);
        }
    }
}

fn run_desktop() -> anyhow::Result<i32> {
    let mut launch = headless::Launch::read()?;
    let db = AexusDatabase::open(&launch.database)?;
    if !launch.headless && launch.explicit_database && std::env::var("AEXUS_READER_DEMO").as_deref() == Ok("1") {
        seed_demo_workspace_if_empty(&db)?;
    }

    let mut context = tauri::generate_context!();
    let profile = headless::configure(&mut context, &db, &launch)?;
    let hidden = launch.hidden;
    let replay_root = if launch.mind_workbook_path.is_some(){
        Some(tempfile::Builder::new().prefix("aexus-workbook-replay-").tempdir()?)
    }else{None};
    let mode = presentation::HostWindowMode {
        hidden, headless: launch.headless, mind_workbook_path: launch.mind_workbook_path.take(),
    };
    let builder = routed_builder(db, launch.endpoint.take(), mode, profile.as_ref().map(|dir| dir.path().to_owned()));
    #[cfg(target_os = "macos")]
    let builder = if hidden { builder.activate_ignoring_other_apps(false) } else { builder };
    let app = builder.build(context)?;
    #[cfg(target_os = "macos")]
    let app = {
        let mut app = app;
        if hidden {
            app.set_activation_policy(tauri::ActivationPolicy::Prohibited);
        }
        app
    };
    if let Some(dir)=&replay_root {app.manage(workspace_actions::ReplayRoot(dir.path().to_owned()));}
    launch.watch_stop(app.handle())?;
    let code = app.run_return(move |handle, event| {
        if hidden && matches!(event, tauri::RunEvent::Ready) {
            if let Err(error) = headless::verify_hidden(handle) {
                eprintln!("Aexus Reader: {error:#}");
                handle.exit(2);
            }
        }
        if matches!(event, tauri::RunEvent::Exit) {
            if let Some(host) = handle.try_state::<Arc<aexus_core::presentation::PresentationHost>>() {
                host.begin_shutdown();
            }
        }
    });
    drop(profile);
    drop(replay_root);
    Ok(code)
}

/// Also used by the native parity harness, which supplies its own window configuration.
pub fn desktop_builder(db: AexusDatabase) -> tauri::Builder<tauri::Wry> {
    routed_builder(db, None, Default::default(), None)
}

fn routed_builder(
    db: AexusDatabase, endpoint: Option<String>, mode: presentation::HostWindowMode, profile_directory: Option<std::path::PathBuf>,
) -> tauri::Builder<tauri::Wry> {
    let hidden = mode.hidden;
    let headless = mode.headless;
    let builder = register_routed_commands(tauri::Builder::default(), mode).plugin(tauri_plugin_fs::init());
    let builder = if headless { builder } else { builder.plugin(tauri_plugin_dialog::init()).plugin(tauri_plugin_shell::init()) };
    builder.setup(move |app| {
            if let Some(directory) = profile_directory {
                let config = app.config().app.windows.iter().find(|w| w.label == "main")
                    .ok_or_else(|| std::io::Error::other("missing main window"))?;
                tauri::WebviewWindowBuilder::from_config(app,config)?.data_directory(directory).build()?;
            }
            if !headless {
                backup_timer::install(app)?;
                let language = aexus_core::PreferenceCatalog::get(&app.state::<AppState>().db, "language")?.unwrap_or_else(|| "zh-CN".into());
                app.set_menu(build_native_menu(app.handle(), &language)?)?;
            }
            #[cfg(target_os = "macos")]
            if let Some(window) = app.get_webview_window("main") {
                window_chrome_layout::install(&window)?;
            }
            if let Err(error) = presentation::install(app,endpoint.as_deref()) {
                if hidden || endpoint.is_some() { return Err(error.into()); }
                eprintln!("Could not start the local presentation host: {error}");
            }
            Ok(())
        })
        .on_menu_event(|app, event| {
            let id = event.id().as_ref().to_string();
            let _ = app.emit("aexus://menu", id);
        })
        .manage(AppState { db: Arc::new(db) })
}
