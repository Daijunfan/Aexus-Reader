use crate::{presentation::trusted_main, AppState};
use aexus_core::exporters::{export_study_apkg_with_options, AnkiStudyExportOptions};
use aexus_mind::Workbook;
use aexus_review::Flashcard;
use serde_json::Value;
use std::path::PathBuf;
use tauri::{Runtime, State, WebviewWindow};

#[tauri::command]
pub async fn import_quickstart_tutorial<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    folder_id: Option<String>,
) -> Result<Value, String> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    let db = state.db.clone();
    tauri::async_runtime::spawn_blocking(move || {
        db.import_quickstart_tutorial(folder_id.as_deref())
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn inspect_backup_with_digest<R:Runtime>(window:WebviewWindow<R>,bundle_path:PathBuf)->Result<Value,String>{
    if !trusted_main(&window){return Err("需要本地工作区".into());}
    tauri::async_runtime::spawn_blocking(move||aexus_core::backup::inspect_library_backup_with_digest(&bundle_path)
        .map(|(manifest,digest)|serde_json::json!({"manifest":manifest,"packageDigest":digest})))
        .await.map_err(|e|e.to_string())?.map_err(|e|e.to_string())
}

#[tauri::command]
pub async fn restore_backup_if_package<R:Runtime>(window:WebviewWindow<R>,bundle_path:PathBuf,target_dir:PathBuf,expected_package_digest:String)->Result<String,String>{
    if !trusted_main(&window){return Err("需要本地工作区".into());}
    if expected_package_digest.len()!=64 || !expected_package_digest.bytes().all(|b|b.is_ascii_hexdigit()){return Err("备份摘要无效".into());}
    tauri::async_runtime::spawn_blocking(move||aexus_core::backup::restore_backup_to_directory_if_package(&bundle_path,&target_dir,Some(&expected_package_digest))
        .map(|p|p.to_string_lossy().into_owned())).await.map_err(|e|e.to_string())?.map_err(|e|e.to_string())
}

#[tauri::command]
pub async fn reorganize_document<R:Runtime>(window:WebviewWindow<R>,state:State<'_,AppState>,action:String,target_id:Option<String>,options:Value)->Result<Value,String>{
    if !trusted_main(&window){return Err("需要本地工作区".into());}
    let db=state.db.clone();
    tauri::async_runtime::spawn_blocking(move ||aexus_core::document_ops::reorg_document(&db,&action,target_id.as_deref(),&options))
        .await.map_err(|e|e.to_string())?.map_err(|e|e.to_string())
}

#[tauri::command]
pub async fn set_study_graph_layout<R:Runtime>(
    window:WebviewWindow<R>,state:State<'_,AppState>,study_set_id:String,expected_revision:i64,
    expected_style:aexus_core::MindMapLayoutStyle,style:aexus_core::MindMapLayoutStyle
)->Result<Value,String>{
    if !trusted_main(&window){return Err("需要本地工作区".into());}
    let db=state.db.clone();
    tauri::async_runtime::spawn_blocking(move||{
        db.set_study_graph_layout(&study_set_id,expected_revision,expected_style,style)
            .map(|(study,revision)|serde_json::json!({"study":study,"revision":revision}))
    }).await.map_err(|e|e.to_string())?.map_err(|e|e.to_string())
}

#[tauri::command]
pub fn make_mindmap_showcase() -> Workbook {
    aexus_mind::showcase::workbook()
}

#[tauri::command]
pub fn get_review_ui_state<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
) -> Result<Value, String> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    state.db.review_ui_state().map_err(|e| e.to_string())
}

#[tauri::command]
pub fn queue_snapshot_review_state<R: Runtime>(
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
    host.with_active_reader_snapshot(&snapshot_request_id, |deadline| {
        state
            .db
            .queue_snapshot_review_state(expected_command.as_deref(), &command, deadline)
    })
    .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn list_mindmap_templates() -> Result<Vec<Value>, String> {
    aexus_mind::templates::list(None, None, None, None).map_err(|e| e.to_string())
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
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn set_node_review_membership<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: String,
    node_id: String,
    expected_revision: i64,
    action: String,
) -> Result<Vec<Flashcard>, String> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    state
        .db
        .set_node_review_membership(&study_set_id, &node_id, expected_revision, &action)
        .map_err(|e| e.to_string())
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
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    let db = state.db.clone();
    tauri::async_runtime::spawn_blocking(move || {
        db.store_card_comment_image(&study_set_id, &node_id, expected_revision, &png_base64)
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn create_manual_review_card<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: Option<String>,
    deck_name: String,
    question_mode: aexus_review::FlashcardQuestionMode,
    front_title: String,
    front_prompt: String,
    back_content: String,
    cloze_markup: String,
    color_index: i32,
) -> Result<Flashcard, String> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    state
        .db
        .create_manual_review_card(
            study_set_id.as_deref().unwrap_or(""),
            &deck_name,
            question_mode,
            &front_title,
            &front_prompt,
            &back_content,
            &cloze_markup,
            color_index,
        )
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn rename_review_deck<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: String,
    old_name: String,
    new_name: String,
) -> Result<usize, String> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    state
        .db
        .rename_review_deck(&study_set_id, &old_name, &new_name)
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn generate_review_deck<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: String,
    deck_name: Option<String>,
    branch_node_id: Option<String>,
    preferred_mode: Option<String>,
    only_marked: bool,
    split_cloze: bool,
) -> Result<usize, String> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    let options = aexus_core::db::review_deck::ReviewDeckGenerationOptions {
        deck_name,
        branch_node_id,
        preferred_mode,
        only_marked,
        split_cloze,
        ..Default::default()
    };
    let db = state.db.clone();
    tauri::async_runtime::spawn_blocking(move || {
        db.generate_review_deck(&study_set_id, &options)
            .map(|cards| cards.len())
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| e.to_string())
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
    tauri::async_runtime::spawn_blocking(move || {
        aexus_core::exporters::create_workbook_file(&path, &workbook)
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| e.to_string())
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
    tauri::async_runtime::spawn_blocking(move || -> anyhow::Result<Value> {
        let stage = tempfile::Builder::new()
            .prefix("outline-")
            .tempdir_in(root)?;
        let path = stage.path().join("Native.JSON");
        let revision = aexus_core::exporters::create_workbook_file(&path, &workbook)?;
        let _retained = stage.keep();
        Ok(serde_json::json!({"path":path,"revision":revision}))
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn create_outline_json<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, crate::presentation::HostWindowMode>,
    path: PathBuf,
    data: Value,
) -> Result<String, String> {
    standalone_output(&window, &mode, &path)?;
    tauri::async_runtime::spawn_blocking(move || {
        aexus_core::exporters::create_outline_json(&path, &data)
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn create_workbook_archive<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, crate::presentation::HostWindowMode>,
    path: PathBuf,
    workbook: Workbook,
) -> Result<String, String> {
    standalone_output(&window, &mode, &path)?;
    tauri::async_runtime::spawn_blocking(move || {
        aexus_core::exporters::create_workbook_archive(&path, &workbook)
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| e.to_string())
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
    if !trusted_main(&window) { return Err("需要本地工作区".into()); }
    let tauri::ipc::InvokeBody::Json(payload) = request.body() else {
        return Err("大纲导出需要 JSON 参数".into());
    };
    let args = <OutlineRequest as serde::Deserialize>::deserialize(payload).map_err(|e| e.to_string())?;
    if !args.file_path.is_absolute() { return Err("请选择绝对导出路径".into()); }
    let db = state.db.clone();
    tauri::async_runtime::spawn_blocking(move || aexus_core::exporters::export_study_outline_configured(
        &db,&args.study_set_id,&args.file_path,&args.format,args.root_node_id.as_deref(),&args.options,
    )).await.map_err(|e|e.to_string())?.map_err(|e|e.to_string())
}

#[tauri::command]
pub async fn export_review_package<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    study_set_id: String,
    file_path: String,
    options: AnkiStudyExportOptions,
) -> Result<String, String> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    let path = PathBuf::from(file_path);
    if !path.is_absolute()
        || !path
            .extension()
            .is_some_and(|v| v.eq_ignore_ascii_case("apkg"))
    {
        return Err("请选择绝对 .apkg 文件路径".into());
    }
    let db = state.db.clone();
    let report = tauri::async_runtime::spawn_blocking(move || {
        export_study_apkg_with_options(&db, &study_set_id, &path, &options)
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| e.to_string())?;
    report["outputPath"]
        .as_str()
        .map(str::to_owned)
        .ok_or_else(|| "未收到 Anki 导出文件路径".to_owned())
}
