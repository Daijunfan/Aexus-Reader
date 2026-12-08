mod commands;

use aexus_core::showcase::seed_demo_workspace_if_empty;
use aexus_core::AexusDatabase;
use std::sync::Arc;

pub struct AppState {
    pub db: Arc<AexusDatabase>,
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
