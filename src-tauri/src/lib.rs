mod ai_agent;
mod commands;
mod workspace_actions;
mod research;
mod backup_timer;
mod headless;
mod speech;
mod pdf_selection;
mod document_source;
mod topic_file_link;
#[cfg(target_os = "windows")]
mod windows_sta;
mod reader_translation;
mod mindmap_clipboard;
mod fold_export;
mod system_accent;
#[cfg(target_os = "macos")]
mod window_chrome_layout;
mod presentation;
mod menu_context;
mod native_menu;
mod native_file_drag;
mod open_file;
#[cfg(any(target_os = "windows", target_os = "macos", test))]
mod single_instance;
mod updater;

use aexus_core::showcase::seed_demo_workspace_if_empty;
use aexus_core::AexusDatabase;
use std::sync::Arc;
pub(crate) use native_menu::install_native_menu;
use tauri::{Emitter, Manager};

pub struct AppState {
    pub db: Arc<AexusDatabase>,
}

pub fn register_commands<R: tauri::Runtime>(builder: tauri::Builder<R>) -> tauri::Builder<R> {
    register_routed_commands(builder, Default::default())
}

fn register_routed_commands<R: tauri::Runtime>(builder: tauri::Builder<R>, mode: presentation::HostWindowMode) -> tauri::Builder<R> {
    let hidden = mode.hidden;
    let handler: Box<dyn Fn(tauri::ipc::Invoke<R>) -> bool + Send + Sync> = Box::new(tauri::generate_handler![
            menu_context::set_menu_context,
            native_file_drag::start_native_file_drag,
            open_file::take_pending_open_files,
            open_file::open_external_item,
            updater::get_app_version,
            updater::check_app_update,
            updater::install_app_update,
            system_accent::get_system_accent_color,
            research::research_web,
            research::research_dictionary,
            research::present_reader_definition,
            speech::detect_review_speech_language,
            research::motion::create_mind_motion_sample,
            research::motion::capture_workbook_transition_layer,
            research::lifecycle::sample_workbook_lifecycle,
            commands::library::get_bootstrap_state,
            commands::library::get_library_stats,
            commands::library::library_study_previews,
            commands::library::list_documents,
            document_source::reveal_document_source,
            document_source::reveal_library_database,
            topic_file_link::open_topic_file_link,
            topic_file_link::topic_file_url,
            commands::reader::import_document,
            commands::reader::create_drop_stage,
            commands::reader::append_drop_stage_chunk,
            commands::reader::cleanup_staged_drop,
            commands::reader::create_blank_notebook,
            commands::notebooks::create_attached_notebook,
            commands::notebooks::bind_attached_notebook,
            commands::notebooks::unbind_attached_notebook,
            commands::library::update_document,
            commands::library::patch_library_entries,
            commands::reader::get_bookmark_note,
            commands::reader::set_bookmark_note,
            commands::library::delete_document,
            commands::library::empty_trash,
            commands::library::restore_trash,
            commands::library::list_folders,
            commands::library::create_folder,
            commands::library::rename_folder,
            commands::library::move_folder,
            presentation::get_host_window_mode,
            presentation::set_control_listener_ready,
            presentation::acknowledge_presentation,
            presentation::acknowledge_control,
            commands::review::patch_flashcard_text,
            commands::review::apply_review_batch,
            commands::review::delete_review_card,
            commands::review::set_flashcard_due_date,
            commands::review::schedule_review_deck_due_today,
            commands::review::list_library_review_summaries,
            commands::review::delete_review_deck,
            commands::mindmap::encode_mindmap_file,
            commands::library::patch_document_progress,
            commands::review::undo_flashcard_rating,
            commands::mindmap::open_workbook_file,
            commands::mindmap::save_workbook_file,
            commands::library::delete_folder,
            commands::study::list_study_sets,
            commands::study::create_study_set,
            commands::study::create_study_set_configured,
            commands::study::apply_study_document_selection,
            commands::study::update_study_set,
            commands::study::delete_study_set,
            commands::study::append_study_topic_comment,
            commands::reader::render_pdf_page_bytes,
            commands::reader::get_pdf_page_text,
            commands::reader::get_pdf_pages_text_batch,
            commands::reader::get_epub_asset_bytes,
            commands::reader::get_pdf_text_spans,
            commands::reader::get_pdf_page_links,
            commands::reader::get_document_search_index,
            commands::reader::get_effective_toc,
            commands::reader::insert_toc_item,
            commands::reader::reset_toc,
            commands::toc_edit::get_toc_edit_snapshot,
            commands::toc_edit::replace_toc_items,
            commands::toc_edit::release_toc_snapshot,
            commands::document_folds::get_fold_edit_snapshot,
            commands::document_folds::upsert_document_fold,
            commands::document_folds::remove_document_fold,
            fold_export::start_fold_export,
            fold_export::wait_fold_export,
            fold_export::cancel_fold_export,
            reader_translation::reader_translation_available,
            reader_translation::present_reader_translation,
            reader_translation::dismiss_reader_translation,
            pdf_selection::get_pdf_selection_lines,
            commands::reader::get_epub_content,
            commands::reader::get_markdown_content,
            commands::reader_ocr::list_ocr_languages,
            commands::reader_ocr::get_document_ocr_status,
            commands::reader_ocr::start_document_ocr,
            commands::reader_ocr::cancel_document_ocr,
            commands::reader_ocr::index_ocr_page,
            commands::reader_ocr::run_ocr_on_region,
            commands::excerpts::list_excerpts,
            commands::excerpts::study_excerpt_catalog,
            commands::excerpts::get_excerpt_anchor,
            commands::excerpts::set_excerpt_anchor,
            commands::excerpts::create_excerpt,
            commands::excerpts::attach_excerpt_to_map,
            commands::excerpts::merge_excerpt_into_topic,
            commands::excerpts::update_excerpt,
            commands::excerpts::delete_excerpt,
            commands::excerpts::list_annotations,
            commands::excerpts::save_annotation,
            commands::excerpts::delete_annotation,
            commands::excerpts::apply_annotation_history_step,
            commands::excerpts::list_extended_notes,
            commands::excerpts::save_extended_note,
            commands::excerpts::delete_extended_note,
            commands::mindmap::resolve_card_owner,
            commands::mindmap::get_study_workbook,
            commands::study_history::open_study_history,
            commands::study_history::close_study_history,
            commands::study_history::save_study_workbook_recorded,
            commands::study_history::restore_study_history,
            commands::study_history::append_study_topic_comment_recorded,
            commands::study_history::create_excerpt_recorded,
            commands::study_history::attach_excerpt_to_map_recorded,
            commands::study_history::update_excerpt_recorded,
            commands::study_history::merge_excerpt_into_topic_recorded,
            commands::mindmap::compute_mindmap_layout,
            commands::mindmap::get_skeleton_previews,
            commands::inspector_colors::inspector_automatic_colors,
            commands::mindmap::serialize_mindmap_code,
            commands::mindmap::parse_mindmap_code,
            commands::native_clipboard::encode_native_clipboard,
            commands::native_clipboard::decode_native_clipboard,
            commands::clipboard_graph::capture_clipboard_selection,
            commands::clipboard_graph::plan_clipboard_paste,
            commands::clipboard_graph::parse_clipboard_forest,
            mindmap_clipboard::write_mindmap_clipboard,
            mindmap_clipboard::read_mindmap_clipboard,
            commands::mindmap::get_live_code_templates,
            workspace_actions::import_quickstart_tutorial,
            workspace_actions::inspect_backup_with_digest,
            workspace_actions::restore_backup_if_package,
            workspace_actions::reorganize_document,
            workspace_actions::organizer::prepare_organizer_source,
            workspace_actions::organizer::close_organizer_source,
            workspace_actions::organizer::apply_organizer_batch,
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
            workspace_actions::refresh_existing_review_questions,
            workspace_actions::export_review_package,
            workspace_actions::export_open_package,
            workspace_actions::export_study_outline_configured,
            workspace_actions::create_workbook_file,
            workspace_actions::create_workbook_replay_json,
            workspace_actions::create_workbook_archive,
            commands::review::list_flashcards,
            commands::review::sync_study_flashcards,
            commands::review::add_mindmap_nodes_to_review,
            commands::review::remove_mindmap_nodes_from_review,
            commands::review::get_study_review_membership,
            commands::review::preview_flashcard_ratings,
            commands::review::rate_flashcard,
            commands::review::get_review_stats,
            commands::library::list_library_categories,
            commands::library::create_library_category,
            commands::library::edit_library_category,
            commands::library::apply_library_category_assignments,
            commands::review::list_review_logs,
            commands::review::acknowledge_review_ui,
            commands::library::search_library,
            commands::omni_search::search_omni,
            commands::archive::list_versions,
            commands::archive::version_digest,
            commands::archive::save_version,
            commands::archive::preview_version,
            commands::archive::restore_version,
            commands::archive::delete_version,
            commands::archive::get_version_storage,
            commands::archive::compact_versions,
            commands::archive::export_backup,
            commands::backup::local_backup_schedule,
            commands::backup::preview_active_restore,
            commands::backup::apply_active_restore,
            commands::backup::open_restored_library,
            commands::archive::list_backups,
            commands::archive::save_backup_schedule,
            commands::archive::export_study_file,
            commands::archive::import_notebook_file,
            commands::archive::export_notebook_file,
            commands::archive::export_document_pdf,
            commands::settings::get_setting,
            commands::settings::set_setting,
            commands::ai::ai_list_engines,
            commands::ai::ai_test_engine,
            commands::ai::ai_save_custom_engine,
            commands::ai::ai_delete_custom_engine,
            commands::ai::ai_list_sessions,
            commands::ai::ai_create_session,
            commands::ai::ai_update_session,
            commands::ai::ai_delete_session,
            commands::ai::ai_get_messages,
            commands::ai::ai_send_message,
            commands::ai::ai_cancel_run,
            commands::ai::ai_validate_page_scope,
            commands::reader::read_media_bytes,
            commands::reader::save_note_image,
            get_window_fullscreen,
        ]);
    builder.manage(mode).manage(menu_context::MenuContext::default())
        .manage(commands::toc_edit::TocEditSessions::default())
        .manage(commands::backup::RestoredLibrary::default())
        .manage(Arc::new(commands::reader_ocr::OcrJobRegistry::default()))
        .manage(Arc::new(ai_agent::AiAgentManager::default()))
        .manage(fold_export::FoldExportJobs::default())
        .manage(system_accent::SystemAccentObservers::default())
        .manage(presentation::ControlListener::default())
        .on_page_load(|webview, payload| {
            fold_export::page_load(webview, payload);
            if webview.label() == "main"
                && payload.event() == tauri::webview::PageLoadEvent::Started
            {
                research::close_all(webview.app_handle());
            }
        })
        .on_window_event({
            let last_fullscreen = std::sync::atomic::AtomicBool::new(false);
            move |window, event| {
                fold_export::on_window_event(window, event);
                system_accent::on_window_event(window, event);
                if window.label() == "main" {
                    if matches!(event, tauri::WindowEvent::Resized(_)) {
                        if let Ok(active) = window.is_fullscreen() {
                            let prev = last_fullscreen
                                .swap(active, std::sync::atomic::Ordering::SeqCst);
                            if prev != active {
                                let _ = window.emit("aexus://window-fullscreen", active);
                            }
                        }
                    } else if matches!(event, tauri::WindowEvent::Destroyed) {
                        research::close_all(window.app_handle());
                    }
                }
            }
        })
        .invoke_handler(move |invoke| {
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
#[tauri::command]
fn get_window_fullscreen<R: tauri::Runtime>(window: tauri::WebviewWindow<R>) -> bool {
    window.is_fullscreen().unwrap_or(false)
}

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

fn cleanup_stale_drop_stages() {
    let temp = std::env::temp_dir();
    let Ok(entries) = std::fs::read_dir(&temp) else {
        return;
    };
    let max_age = std::time::Duration::from_secs(3600);
    let now = std::time::SystemTime::now();
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name_str) = name.to_str() else {
            continue;
        };
        if !name_str.starts_with("aexus-drop-") {
            continue;
        }
        let Ok(meta) = entry.metadata() else {
            continue;
        };
        if !meta.is_dir() {
            continue;
        }
        let is_stale = meta
            .modified()
            .ok()
            .and_then(|mtime| now.duration_since(mtime).ok())
            .is_some_and(|age| age >= max_age);
        if is_stale {
            let _ = std::fs::remove_dir_all(entry.path());
        }
    }
}

pub(crate) fn parse_hex_rgb(hex: &str) -> Option<[u8; 3]> {
    let clean = hex.trim().trim_start_matches('#');
    if clean.len() != 6 || !clean.is_ascii() {
        return None;
    }
    let rgb = u32::from_str_radix(clean, 16).ok()?.to_be_bytes();
    Some([rgb[1], rgb[2], rgb[3]])
}

pub(crate) fn apply_window_theme<R: tauri::Runtime>(
    window: &tauri::WebviewWindow<R>,
    preset: aexus_core::ThemePreset,
) {
    let palette = aexus_core::theme_palette(preset);
    let native_theme = if palette.is_dark {
        tauri::Theme::Dark
    } else {
        tauri::Theme::Light
    };
    let _ = window.set_theme(Some(native_theme));
    if let Some([r, g, b]) = parse_hex_rgb(palette.window_background) {
        let _ = window.set_background_color(Some(tauri::window::Color(r, g, b, 255)));
    }
}

#[cfg(any(target_os = "windows", test))]
pub(crate) async fn prepare_background_services_for_windows_update<R: tauri::Runtime>(
    handle: &tauri::AppHandle<R>,
) {
    let fold_jobs = handle
        .try_state::<fold_export::FoldExportJobs>()
        .map(|s| s.inner().clone());
    let ocr_jobs = handle
        .try_state::<Arc<commands::reader_ocr::OcrJobRegistry>>()
        .map(|s| Arc::clone(s.inner()));
    let ai_mgr = handle
        .try_state::<Arc<ai_agent::AiAgentManager>>()
        .map(|s| Arc::clone(s.inner()));

    let fold_fut = async {
        if let Some(jobs) = fold_jobs {
            let _ = jobs.cancel_active().await;
        }
    };
    let ocr_fut = async {
        if let Some(jobs) = ocr_jobs {
            let _ = jobs.cancel_all().await;
        }
    };
    let ai_fut = async {
        if let Some(mgr) = ai_mgr {
            let _ = mgr.cancel_all_for_restore().await;
        }
    };
    tokio::join!(fold_fut, ocr_fut, ai_fut);

    if let Some(state) = handle.try_state::<AppState>() {
        let _ = state
            .db
            .with_conn(|conn| Ok(conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")?));
    }
    #[cfg(any(target_os = "windows", target_os = "macos", test))]
    if let Some(single_instance) = handle.try_state::<single_instance::SingleInstanceGuard>() {
        single_instance.release();
    }
}

pub(crate) fn shutdown_background_services<R: tauri::Runtime>(handle: &tauri::AppHandle<R>) {
    #[cfg(any(target_os = "windows", target_os = "macos", test))]
    if let Some(single_instance) = handle.try_state::<single_instance::SingleInstanceGuard>() {
        single_instance.release();
    }
    if let Some(accents) = handle.try_state::<system_accent::SystemAccentObservers>() {
        accents.shutdown();
    }
    if let Some(jobs) = handle.try_state::<fold_export::FoldExportJobs>() {
        jobs.cancel_all();
    }
    if let Some(ocr_jobs) = handle.try_state::<Arc<commands::reader_ocr::OcrJobRegistry>>() {
        ocr_jobs.request_cancel_all();
    }
    if let Some(ai_mgr) = handle.try_state::<Arc<ai_agent::AiAgentManager>>() {
        ai_mgr.cancel_all();
    }
    if let Some(host) = handle.try_state::<Arc<aexus_core::presentation::PresentationHost>>() {
        host.begin_shutdown();
    }
    if let Some(state) = handle.try_state::<AppState>() {
        let _ = state
            .db
            .with_conn(|conn| Ok(conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")?));
    }
}

fn is_allowed_main_navigation(
    url: &tauri::Url,
    dev_url: Option<&tauri::Url>,
    is_debug: bool,
) -> bool {
    match url.scheme() {
        "about" | "blob" | "data" => true,
        "tauri" => url.host_str() == Some("localhost") && url.port().is_none(),
        "http" | "https" => {
            (url.host_str() == Some("tauri.localhost") && url.port().is_none())
                || (is_debug
                    && dev_url.is_some_and(|dev| {
                        matches!(dev.host_str(), Some("localhost" | "127.0.0.1" | "[::1]"))
                            && dev.origin() == url.origin()
                    }))
        }
        _ => false,
    }
}

#[cfg(target_os = "windows")]
fn disable_windows_browser_accelerator_keys<R: tauri::Runtime>(window: &tauri::WebviewWindow<R>) {
    use webview2_com::Microsoft::Web::WebView2::Win32::ICoreWebView2Settings3;
    use windows::core::Interface;
    let _ = window.with_webview(|webview| unsafe {
        if let Ok(core) = webview.controller().CoreWebView2() {
            if let Ok(settings) = core.Settings() {
                if let Ok(settings3) = settings.cast::<ICoreWebView2Settings3>() {
                    let _ = settings3.SetAreBrowserAcceleratorKeysEnabled(false);
                }
            }
        }
    });
}

fn run_desktop() -> anyhow::Result<i32> {
    let mut launch = headless::Launch::read()?;
    #[cfg(any(target_os = "windows", target_os = "macos"))]
    let single_instance_guard = if single_instance::should_enforce(
        launch.hidden,
        launch.headless,
        launch.endpoint.as_deref(),
    ) {
        match single_instance::acquire_or_forward(&launch.database, &launch.open_files)? {
            single_instance::Acquisition::Primary(guard) => Some(guard),
            single_instance::Acquisition::Forwarded => return Ok(0),
        }
    } else {
        None
    };
    let _ = std::thread::Builder::new()
        .name("aexus-drop-cleanup".into())
        .spawn(|| {
            cleanup_stale_drop_stages();
            native_file_drag::cleanup_stale_drag_stages_default();
        });
    // Warm the existing PDF owner while the library loads; actual PDF work still verifies it.
    let _ = std::thread::Builder::new().name("aexus-pdfium-warmup".into())
        .spawn(aexus_core::pdf_engine::pdfium_available);
    let db = AexusDatabase::open(&launch.database)?;
    if let Err(err) = db.reconcile_interrupted_streaming_messages(None) {
        eprintln!("[ai-agent] failed to reconcile interrupted streaming messages on startup: {err:#}");
    }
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
    let builder = if hidden {
        builder.activate_ignoring_other_apps(false).enable_macos_default_menu(false)
    } else {
        builder
    };
    let app = builder.build(context)?;
    #[cfg(any(target_os = "windows", target_os = "macos"))]
    {
        let managed = single_instance::SingleInstanceGuard::new(single_instance_guard);
        managed.attach(app.handle().clone());
        app.manage(managed);
    }
    #[cfg(target_os = "macos")]
    let app = {
        let mut app = app;
        if hidden {
            app.set_activation_policy(tauri::ActivationPolicy::Prohibited);
            headless::prohibit_activation()?;
        }
        app
    };
    if let Some(dir)=&replay_root {app.manage(workspace_actions::ReplayRoot(dir.path().to_owned()));}
    if !launch.open_files.is_empty() {
        app.state::<open_file::OpenFileQueue>()
            .push_paths(std::mem::take(&mut launch.open_files));
    }
    launch.watch_stop(app.handle())?;
    let code = app.run_return(move |handle, event| {
        #[cfg(any(target_os = "macos", target_os = "ios", target_os = "android"))]
        if !hidden {
            if let tauri::RunEvent::Opened { urls } = &event {
                let paths: Vec<std::path::PathBuf> = urls
                    .iter()
                    .filter_map(|url| url.to_file_path().ok())
                    .collect();
                open_file::enqueue_and_emit(handle, paths);
            }
        }
        // AppKit can reset the policy of a long-lived background instance.
        // Enforce it through the event loop, independently of the capture checks.
        #[cfg(target_os = "macos")]
        if hidden && matches!(event, tauri::RunEvent::MainEventsCleared | tauri::RunEvent::Resumed) {
            if let Err(error) = headless::prohibit_activation() {
                eprintln!("Aexus Reader: hidden session: {error:#}");
                handle.exit(2);
            }
        }
        if hidden && matches!(event, tauri::RunEvent::Ready) {
            if let Err(error) = headless::verify_hidden(handle) {
                eprintln!("Aexus Reader: phase=Ready: {error:#}");
                handle.exit(2);
            }
        }
        if matches!(event, tauri::RunEvent::Exit) {
            shutdown_background_services(handle);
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
    let nav_guard = tauri::plugin::Builder::<tauri::Wry, ()>::new("main-nav-guard")
        .on_navigation(|webview, url| {
            if webview.label() != "main" {
                return true;
            }
            is_allowed_main_navigation(
                url,
                webview.app_handle().config().build.dev_url.as_ref(),
                cfg!(debug_assertions),
            )
        })
        .build();
    let builder = register_routed_commands(tauri::Builder::default(), mode)
        .plugin(nav_guard)
        .plugin(tauri_plugin_fs::init())
        .plugin(tauri_plugin_updater::Builder::new().build());
    let builder = if headless {
        builder
    } else {
        builder
            .plugin(tauri_plugin_dialog::init())
            .plugin(tauri_plugin_shell::init())
    };
    builder.setup(move |app| {
            if let Some(directory) = profile_directory {
                let config = app.config().app.windows.iter().find(|w| w.label == "main")
                    .ok_or_else(|| std::io::Error::other("missing main window"))?;
                let win_builder = tauri::WebviewWindowBuilder::from_config(app,config)?
                    .data_directory(directory);
                #[cfg(target_os = "windows")]
                let win_builder = win_builder.browser_accelerator_keys(false);
                win_builder.build()?;
            }
            if !headless {
                backup_timer::install(app)?;
                let language = aexus_core::PreferenceCatalog::get(&app.state::<AppState>().db, "language")?.unwrap_or_else(|| "zh-CN".into());
                install_native_menu(app.handle(), &language)?;
            }
            if let Some(window) = app.get_webview_window("main") {
                let preset = aexus_core::PreferenceCatalog::get(&app.state::<AppState>().db, "theme")
                    .ok()
                    .flatten()
                    .and_then(|raw| aexus_core::ThemePreset::from_str_loose(&raw))
                    .unwrap_or_default();
                apply_window_theme(&window, preset);
                #[cfg(target_os = "macos")]
                window_chrome_layout::install(&window)?;
                #[cfg(target_os = "windows")]
                disable_windows_browser_accelerator_keys(&window);
            }
            if let Err(error) = presentation::install(app,endpoint.as_deref()) {
                if hidden || endpoint.is_some() { return Err(error.into()); }
                eprintln!("Could not start the local presentation host: {error}");
            }
            Ok(())
        })
        .on_menu_event(|app, event| {
            let id: &str = event.id().as_ref();
            // The predefined macOS Quit action bypasses WebView close handlers.
            if id == "app.quit" && !app.state::<menu_context::MenuContext>().is_workbook() {
                if let Some(window) = app.get_webview_window("main") {
                    if let Err(error) = window.close() { eprintln!("Could not request close: {error}"); }
                }
                return;
            }
            if id == "window.minimize" {
                if let Some(window) = app.webview_windows().into_values().find(|w| w.is_focused().unwrap_or(false)) {
                    if let Err(error) = window.minimize() { eprintln!("Could not minimize window: {error}"); }
                }
                return;
            }
            if id.starts_with("study.split.") || id.starts_with("review.algorithm.")
                || (id.starts_with("theme.") && id != "theme.cycle") || id == "reader.preserve_image_colors"
            {
                // Check items toggle themselves before the workspace commits the choice.
                if let Some(menu) = app.menu() {
                    if let Err(error) = menu_context::apply_current(&menu) {
                        eprintln!("Could not refresh menu checks: {error}");
                    }
                }
            }
            let command = if id == "file.export_document_pdf" { "export.pdf" } else { id };
            let _ = app.emit("aexus://menu", command);
        })
        .manage(open_file::OpenFileQueue::default())
        .manage(updater::UpdaterState::default())
        .manage(AppState { db: Arc::new(db) })
}

#[cfg(test)]
mod nav_guard_tests {
    use super::is_allowed_main_navigation;

    #[test]
    fn main_nav_guard_matches_presentation_release_localhost_policy() {
        let dev = tauri::Url::parse("http://localhost:1420").unwrap();
        let allowed_always = [
            "tauri://localhost/index.html",
            "http://tauri.localhost/index.html",
            "https://tauri.localhost/index.html",
            "about:blank",
            "blob:tauri://localhost/1234",
            "data:text/plain,ok",
        ];
        for raw in allowed_always {
            let url = tauri::Url::parse(raw).unwrap();
            assert!(is_allowed_main_navigation(&url, Some(&dev), false), "release: {raw}");
            assert!(is_allowed_main_navigation(&url, Some(&dev), true), "debug: {raw}");
        }

        let localhost_other = tauri::Url::parse("http://localhost:8080/evil").unwrap();
        let loopback = tauri::Url::parse("http://127.0.0.1:1420/").unwrap();
        let dev_page = tauri::Url::parse("http://localhost:1420/app").unwrap();
        let remote = tauri::Url::parse("https://example.com/").unwrap();

        assert!(!is_allowed_main_navigation(&dev_page, Some(&dev), false));
        assert!(!is_allowed_main_navigation(&localhost_other, Some(&dev), false));
        assert!(!is_allowed_main_navigation(&loopback, Some(&dev), false));
        assert!(!is_allowed_main_navigation(&remote, Some(&dev), false));

        assert!(is_allowed_main_navigation(&dev_page, Some(&dev), true));
        assert!(!is_allowed_main_navigation(&localhost_other, Some(&dev), true));
        assert!(!is_allowed_main_navigation(&loopback, Some(&dev), true));
        assert!(!is_allowed_main_navigation(&remote, Some(&dev), true));
    }
}
