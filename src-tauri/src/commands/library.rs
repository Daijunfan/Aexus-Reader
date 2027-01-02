use super::{db_work, map_err, CmdResult};
use crate::AppState;
use aexus_core::models::{
    AexusDocument, CategoryFolder, LibraryStats, SearchHit, StudySet, ThemePreset,
    APP_VERSION,
};
use aexus_core::preferences::PreferenceCatalog;
use aexus_mind::Skeleton;
use serde::Serialize;
use std::collections::HashMap;
use tauri::State;

const DEFAULT_SEARCH_LIMIT: usize = 40;

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BootstrapState {
    pub app_version: &'static str,
    pub platform: &'static str,
    pub db_path: String,
    pub theme: ThemePreset,
    pub folders: Vec<CategoryFolder>,
    pub documents: Vec<AexusDocument>,
    pub study_sets: Vec<StudySet>,
    pub stats: LibraryStats,
    pub settings: HashMap<String, String>,
    pub skeletons: Vec<SkeletonDescriptor>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SkeletonDescriptor {
    pub key: &'static str,
    pub title: &'static str,
    pub title_en: &'static str,
    pub supports_tapered: bool,
}

#[tauri::command]
pub async fn get_bootstrap_state(state: State<'_, AppState>) -> CmdResult<BootstrapState> {
    db_work(state, move |db| {
        let settings = PreferenceCatalog::values(db).map_err(map_err)?;
        // PreferenceCatalog owns legacy aliases and defaults. An incompatible
        // catalog must be reported instead of applying a second UI-side default.
        let theme = settings
            .get("theme")
            .and_then(|value| ThemePreset::from_str_loose(value))
            .ok_or_else(|| "invalid theme preference in catalog".to_owned())?;
        let folders = db.list_folders().map_err(map_err)?;
        let documents = db.list_documents(true).map_err(map_err)?;
        let (study_sets, active_study_count) = db.list_study_sets_with_active_count().map_err(map_err)?;
        let stats = db.library_stats_for_loaded_shelf(&documents, active_study_count, folders.len())
            .map_err(map_err)?;
        let skeletons = Skeleton::ALL
            .iter()
            .map(|s| SkeletonDescriptor {
                key: s.as_key(),
                title: s.title_zh(),
                title_en: s.title_en(),
                supports_tapered: s.supports_tapered_branches(),
            })
            .collect();

        Ok(BootstrapState {
            app_version: APP_VERSION,
            platform: std::env::consts::OS,
            db_path: db.db_path.to_string_lossy().to_string(),
            theme,
            folders,
            documents,
            study_sets,
            stats,
            settings,
            skeletons,
        })
    }).await
}

#[tauri::command]
pub async fn library_study_previews(
    state: State<'_, AppState>,
    study_set_ids: Vec<String>,
    include_nodes: Option<bool>,
) -> CmdResult<HashMap<String, aexus_core::db::LibraryStudyPreview>> {
    db_work(state, move |db| {
        db.library_study_previews_with_options(&study_set_ids, include_nodes.unwrap_or(true)).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn get_library_stats(state: State<'_, AppState>) -> CmdResult<LibraryStats> {
    db_work(state, |db| db.library_stats().map_err(map_err)).await
}

#[tauri::command]
pub async fn list_documents(
    state: State<'_, AppState>,
    include_trashed: Option<bool>,
) -> CmdResult<Vec<AexusDocument>> {
    db_work(state, move |db| {
        db
            .list_documents(include_trashed.unwrap_or(false))
            .map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn update_document(
    state: State<'_, AppState>,
    doc: AexusDocument,
) -> CmdResult<AexusDocument> {
    db_work(state, move |db| db.update_document(doc).map_err(map_err)).await
}

#[tauri::command]
pub async fn patch_library_entries(
    state: State<'_, AppState>,
    kind: String,
    ids: Vec<String>,
    patch: aexus_core::db::LibraryEntryPatch,
) -> CmdResult<usize> {
    db_work(state, move |db| {
        db.patch_library_entries(&kind, &ids, &patch)
            .map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn delete_document(
    state: State<'_, AppState>,
    id: String,
    permanent: bool,
) -> CmdResult<()> {
    db_work(state, move |db| db.delete_document(&id, permanent).map_err(map_err)).await
}

#[tauri::command]
pub async fn empty_trash(
    state: State<'_, AppState>,
    selection: Option<aexus_core::db::TrashSelection>,
) -> CmdResult<aexus_core::db::EmptyTrashResult> {
    db_work(state, move |db| db.purge_trash(selection.as_ref()).map_err(map_err)).await
}

#[tauri::command]
pub async fn restore_trash(
    state: State<'_, AppState>,
    selection: aexus_core::db::TrashSelection,
) -> CmdResult<usize> {
    db_work(state, move |db| db.restore_trash(&selection).map_err(map_err)).await
}

#[tauri::command]
pub async fn list_folders(state: State<'_, AppState>) -> CmdResult<Vec<CategoryFolder>> {
    db_work(state, move |db| {
        db.list_folders().map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn create_folder(
    state: State<'_, AppState>,
    name: String,
    parent_id: Option<String>,
) -> CmdResult<CategoryFolder> {
    db_work(state, move |db| db.create_folder(name, parent_id).map_err(map_err)).await
}

#[tauri::command]
pub async fn rename_folder(
    state: State<'_, AppState>,
    id: String,
    name: String,
) -> CmdResult<CategoryFolder> {
    db_work(state, move |db| db.rename_folder(&id, name).map_err(map_err)).await
}

#[tauri::command]
pub async fn move_folder(state: State<'_, AppState>, id: String, parent_id: Option<String>) -> CmdResult<CategoryFolder> {
    db_work(state, move |db| {
        db.move_folder(&id, parent_id.as_deref()).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn delete_folder(state: State<'_, AppState>, id: String) -> CmdResult<()> {
    db_work(state, move |db| {
        db.delete_folder(&id).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn patch_document_progress(
    state: State<'_, AppState>, document_id: String, current_page: i32, reading_progress: f64,
    media_position_milliseconds: Option<i64>, epub_character_offset: Option<u32>,
) -> CmdResult<AexusDocument> {
    db_work(state, move |db| {
        db.patch_reader_position(&document_id, current_page, reading_progress, media_position_milliseconds, epub_character_offset).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn list_library_categories(state: State<'_, AppState>) -> CmdResult<Vec<aexus_core::db::categories::LibraryCategory>> {
    db_work(state, move |db| {
        db.list_library_categories().map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn create_library_category(state: State<'_, AppState>,name:String,parent_name:Option<String>) -> CmdResult<aexus_core::db::categories::LibraryCategory> {
    db_work(state, move |db| {
        db.create_library_category(&name,parent_name.as_deref()).map_err(map_err)
    }).await
}

#[derive(Debug, serde::Deserialize)]
#[serde(tag = "action", rename_all = "camelCase")]
pub enum LibraryCategoryEditRequest {
    #[serde(rename_all = "camelCase")]
    Rename { new_name: String },
    #[serde(rename_all = "camelCase")]
    Move { parent_name: Option<String> },
    #[serde(rename_all = "camelCase")]
    Delete {
        #[serde(default)]
        recursive: bool,
    },
}

#[tauri::command]
pub async fn edit_library_category(
    state: State<'_, AppState>,
    name: String,
    edit: LibraryCategoryEditRequest,
) -> CmdResult<serde_json::Value> {
    db_work(state, move |db| {
        let op = match &edit {
            LibraryCategoryEditRequest::Rename { new_name } => {
                aexus_core::db::categories::CategoryEdit::Rename(new_name)
            }
            LibraryCategoryEditRequest::Move { parent_name } => {
                aexus_core::db::categories::CategoryEdit::Move(parent_name.as_deref())
            }
            LibraryCategoryEditRequest::Delete { recursive } => {
                aexus_core::db::categories::CategoryEdit::Delete {
                    recursive: *recursive,
                }
            }
        };
        db.edit_library_category(&name, op).map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn apply_library_category_assignments(state: State<'_, AppState>,kind:String,ids:Vec<String>,changes:std::collections::BTreeMap<String,bool>) -> CmdResult<usize> {
    db_work(state, move |db| {
        db.apply_library_category_assignments(&kind,&ids,&changes).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn search_library(
    state: State<'_, AppState>,
    query: String,
    limit: Option<usize>,
) -> CmdResult<Vec<SearchHit>> {
    db_work(state, move |db| {
        db
            .search_full_text(&query, limit.unwrap_or(DEFAULT_SEARCH_LIMIT))
            .map_err(map_err)
    }).await
}
