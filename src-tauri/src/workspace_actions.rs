pub(crate) mod organizer;

use crate::{commands::{blocking, db_work, json_arguments, map_err}, presentation::trusted_main, AppState};
use aexus_core::AexusDatabase;
use aexus_core::exporters::{
    export_study_apkg_with_options, export_study_opkg_with_options, AnkiStudyExportOptions,
};
use aexus_mind::Workbook;
use aexus_review::Flashcard;
use serde_json::Value;
use std::path::PathBuf;
use tauri::{Runtime, State, WebviewWindow};

fn require_workspace<R: Runtime>(window: &WebviewWindow<R>) -> Result<(), String> {
    if trusted_main(window) { Ok(()) } else { Err("需要本地工作区".into()) }
}

async fn core_task<T: Send + 'static>(
    work: impl FnOnce() -> anyhow::Result<T> + Send + 'static,
) -> Result<T, String> {
    blocking(move || work().map_err(map_err)).await
}

async fn core_db_task<T: Send + 'static>(
    state: State<'_, AppState>, work: impl FnOnce(&AexusDatabase) -> anyhow::Result<T> + Send + 'static,
) -> Result<T, String> {
    db_work(state, move |db| work(db).map_err(map_err)).await
}

#[tauri::command]
pub async fn import_quickstart_tutorial<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    folder_id: Option<String>,
) -> Result<Value, String> {
    require_workspace(&window)?;
    core_db_task(state, move |db| db.import_quickstart_tutorial(folder_id.as_deref())).await
}

#[tauri::command]
pub async fn inspect_backup_with_digest<R:Runtime>(window:WebviewWindow<R>,bundle_path:PathBuf)->Result<Value,String>{
    require_workspace(&window)?;
    core_task(move || aexus_core::backup::inspect_library_backup_with_digest(&bundle_path)
        .map(|(manifest,digest)| serde_json::json!({"manifest":manifest,"packageDigest":digest}))).await
}

#[tauri::command]
pub async fn restore_backup_if_package<R:Runtime>(window:WebviewWindow<R>, restored:State<'_,crate::commands::backup::RestoredLibrary>,
    bundle_path:PathBuf,target_dir:PathBuf,expected_package_digest:String)->Result<String,String>{
    require_workspace(&window)?;
    if expected_package_digest.len()!=64 || !expected_package_digest.bytes().all(|b|b.is_ascii_hexdigit()){return Err("备份摘要无效".into());}
    let database=core_task(move || aexus_core::backup::restore_backup_to_directory_if_package(&bundle_path,&target_dir,Some(&expected_package_digest))).await?;
    restored.remember(&database);
    Ok(database.to_string_lossy().into_owned())
}

#[tauri::command]
pub async fn reorganize_document<R:Runtime>(window:WebviewWindow<R>,state:State<'_,AppState>,action:String,target_id:Option<String>,options:Value)->Result<Value,String>{
    require_workspace(&window)?;
    core_db_task(state, move |db| aexus_core::document_ops::reorg_document(db, &action, target_id.as_deref(), &options)).await
}

#[tauri::command]
pub async fn set_study_graph_layout<R:Runtime>(
    window:WebviewWindow<R>,state:State<'_,AppState>,study_set_id:String,expected_revision:i64,
    expected_style:aexus_core::MindMapLayoutStyle,style:aexus_core::MindMapLayoutStyle
)->Result<Value,String>{
    require_workspace(&window)?;
    core_db_task(state, move |db| db.set_study_graph_layout(&study_set_id, expected_revision, expected_style, style)
        .map(|(study,revision)| serde_json::json!({"study":study,"revision":revision}))).await
}

#[tauri::command]
pub fn make_mindmap_showcase() -> Workbook {
    aexus_mind::showcase::workbook()
}

#[tauri::command]
pub async fn get_review_ui_state<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
) -> Result<Value, String> {
    require_workspace(&window)?;
    core_db_task(state, |db| db.review_ui_state()).await
}

#[tauri::command]
pub async fn queue_snapshot_review_state<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, crate::presentation::HostWindowMode>,
    host: State<'_, std::sync::Arc<aexus_core::presentation::PresentationHost>>,
    state: State<'_, AppState>,
    snapshot_request_id: String,
    expected_command: Option<String>,
    command: String,
) -> Result<bool, String> {
    if !trusted_main(&window) || !mode.headless {
        return Err("快照复习控制需要隔离窗口".into());
    }
    let host = std::sync::Arc::clone(host.inner());
    core_db_task(state, move |db| {
        // Keep the native owner and its deadline locked through the database transaction.
        host.with_active_reader_snapshot(&snapshot_request_id, |deadline| {
            db.queue_snapshot_review_state(expected_command.as_deref(), &command, deadline)
        })
    })
    .await
}

#[tauri::command]
pub fn list_mindmap_templates() -> Result<Vec<Value>, String> {
    aexus_mind::templates::list(None, None, None, None).map_err(map_err)
}

#[tauri::command]
pub fn make_mindmap_template(id: String) -> Result<Workbook, String> {
    let today = chrono::Local::now().date_naive();
    let date = |days: i64| {
        let delta = chrono::Duration::try_days(days)?;
        today
            .checked_add_signed(delta)
            .map(|day| day.format("%Y-%m-%d").to_string())
    };
    aexus_mind::templates::make(id.trim(), &date)
        .map(|(_, book)| book)
        .map_err(map_err)
}

#[tauri::command]
pub async fn set_node_review_membership<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: String,
    node_id: String,
    expected_revision: i64,
    action: String,
) -> Result<Vec<Flashcard>, String> {
    require_workspace(&window)?;
    core_db_task(state, move |db| {
        db.set_node_review_membership(&study_set_id, &node_id, expected_revision, &action)
    })
    .await
}

#[tauri::command]
pub async fn store_card_comment_image<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: String,
    node_id: String,
    expected_revision: i64,
    png_base64: String,
) -> Result<String, String> {
    require_workspace(&window)?;
    core_db_task(state, move |db| db.store_card_comment_image(&study_set_id, &node_id, expected_revision, &png_base64)).await
}

#[tauri::command]
pub async fn create_manual_review_card<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    request: tauri::ipc::Request<'_>,
) -> Result<Flashcard, String> {
    require_workspace(&window)?;
    let input: aexus_core::db::ManualReviewCardInput = json_arguments(&request, "需要 JSON 参数")?;
    core_db_task(state, move |db| db.create_manual_review_card(&input)).await
}

#[tauri::command]
pub async fn rename_review_deck<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: String,
    old_name: String,
    new_name: String,
) -> Result<usize, String> {
    require_workspace(&window)?;
    core_db_task(state, move |db| {
        db.rename_review_deck(&study_set_id, &old_name, &new_name)
    })
    .await
}

#[tauri::command]
pub async fn refresh_existing_review_questions<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    card_ids: Vec<String>,
) -> Result<aexus_core::db::review_deck::ReviewQuestionRefresh, String> {
    require_workspace(&window)?;
    core_db_task(state, move |db| db.refresh_existing_review_questions(&card_ids)).await
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct GenerateDeckWithOptions {
    study_set_id: String,
    options: aexus_core::db::review_deck::ReviewDeckGenerationOptions,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct GenerateDeck {
    study_set_id: String,
    deck_name: Option<String>,
    branch_node_id: Option<String>,
    preferred_mode: Option<String>,
    only_marked: bool,
    split_cloze: bool,
}

#[tauri::command]
pub async fn generate_review_deck<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    request: tauri::ipc::Request<'_>,
) -> Result<Value, String> {
    require_workspace(&window)?;
    let raw: Value = json_arguments(&request, "需要 JSON 参数")?;
    if raw.get("options").is_some() {
        let input: GenerateDeckWithOptions =
            serde_json::from_value(raw).map_err(|e| format!("无效参数: {e}"))?;
        return core_db_task(state, move |db| {
            let cards = db.generate_review_deck(&input.study_set_id, &input.options)?;
            Ok(serde_json::to_value(cards)?)
        })
        .await;
    }
    let input: GenerateDeck =
        serde_json::from_value(raw).map_err(|e| format!("无效参数: {e}"))?;
    let options = aexus_core::db::review_deck::ReviewDeckGenerationOptions {
        deck_name: input.deck_name,
        branch_node_id: input.branch_node_id,
        preferred_mode: input.preferred_mode,
        only_marked: input.only_marked,
        split_cloze: input.split_cloze,
        ..Default::default()
    };
    core_db_task(state, move |db| {
        db.generate_review_deck(&input.study_set_id, &options)
            .map(|cards| serde_json::json!(cards.len()))
    })
    .await
}

#[tauri::command]
pub async fn create_workbook_file<R: Runtime>(
    window: WebviewWindow<R>,
    path: PathBuf,
    workbook: Workbook,
) -> Result<String, String> {
    if !trusted_main(&window) || !path.is_absolute() {
        return Err("需要本地工作区和绝对文件路径".into());
    }
    core_task(move || aexus_core::exporters::create_workbook_file(&path, &workbook)).await
}

fn standalone_output<R: Runtime>(
    window: &WebviewWindow<R>,
    mode: &crate::presentation::HostWindowMode,
    path: &std::path::Path,
) -> Result<(), String> {
    if !trusted_main(window)
        || !mode.headless
        || mode.mind_workbook_path.is_none()
        || !path.is_absolute()
    {
        return Err("大纲回放输出需要已打开工作簿的独立隐藏窗口和绝对路径".into());
    }
    Ok(())
}

pub(crate) struct ReplayRoot(pub(crate) PathBuf);

#[tauri::command]
pub async fn create_workbook_replay_json<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, crate::presentation::HostWindowMode>,
    root: State<'_, ReplayRoot>,
    workbook: Workbook,
) -> Result<Value, String> {
    standalone_output(&window, &mode, &root.inner().0)?;
    let root = root.inner().0.clone();
    core_task(move || {
        let stage = tempfile::Builder::new()
            .prefix("outline-")
            .tempdir_in(root)?;
        let path = stage.path().join("Native.JSON");
        let revision = aexus_core::exporters::create_workbook_file(&path, &workbook)?;
        let _retained = stage.keep();
        Ok(serde_json::json!({"path":path,"revision":revision}))
    }).await
}

#[tauri::command]
pub async fn create_outline_json<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, crate::presentation::HostWindowMode>,
    path: PathBuf,
    data: Value,
) -> Result<String, String> {
    standalone_output(&window, &mode, &path)?;
    core_task(move || aexus_core::exporters::create_outline_json(&path, &data)).await
}

#[tauri::command]
pub async fn create_workbook_archive<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, crate::presentation::HostWindowMode>,
    path: PathBuf,
    workbook: Workbook,
) -> Result<String, String> {
    standalone_output(&window, &mode, &path)?;
    core_task(move || aexus_core::exporters::create_workbook_archive(&path, &workbook)).await
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct OutlineRequest {
    study_set_id: String,
    file_path: PathBuf,
    format: String,
    #[serde(default, alias = "rootNodeID")]
    root_node_id: Option<String>,
    #[serde(default)]
    options: Value,
}

#[tauri::command]
pub async fn export_study_outline_configured<R: Runtime>(
    window: WebviewWindow<R>, state: State<'_, AppState>, request: tauri::ipc::Request<'_>,
) -> Result<String,String> {
    require_workspace(&window)?;
    let args: OutlineRequest = json_arguments(&request, "需要 JSON 参数")?;
    if !args.file_path.is_absolute() { return Err("请选择绝对导出路径".into()); }
    core_db_task(state, move |db| aexus_core::exporters::export_study_outline_configured(
        db, &args.study_set_id, &args.file_path, &args.format, args.root_node_id.as_deref(), &args.options,
    )).await
}

#[tauri::command]
pub async fn export_review_package<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: String,
    file_path: String,
    options: AnkiStudyExportOptions,
) -> Result<String, String> {
    require_workspace(&window)?;
    let path = checked_export_path(file_path, "apkg")?;
    let report = core_db_task(state, move |db| export_study_apkg_with_options(db, &study_set_id, &path, &options)).await?;
    completed_export_path(report, "未收到 Anki 导出文件路径")
}

#[tauri::command]
pub async fn export_open_package<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: String,
    file_path: String,
    include_documents: bool,
    options: AnkiStudyExportOptions,
) -> Result<String, String> {
    require_workspace(&window)?;
    let path = checked_export_path(file_path, "opkg")?;
    let report = core_db_task(state, move |db| {
        export_study_opkg_with_options(db, &study_set_id, &path, include_documents, &options)
    }).await?;
    completed_export_path(report, "未收到开放包导出文件路径")
}

fn checked_export_path(file_path: String, extension: &str) -> Result<PathBuf, String> {
    let path = PathBuf::from(file_path);
    if !path.is_absolute()
        || !path.extension().is_some_and(|value| value.eq_ignore_ascii_case(extension))
    {
        return Err(format!("请选择绝对 .{extension} 文件路径"));
    }
    Ok(path)
}

fn completed_export_path(report: Value, missing_path: &str) -> Result<String, String> {
    report["outputPath"]
        .as_str()
        .map(str::to_owned)
        .ok_or_else(|| missing_path.to_owned())
}
