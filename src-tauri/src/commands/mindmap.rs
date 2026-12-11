use super::{blocking, db_work, map_err, AppState, CmdResult};
use tauri::State;
use aexus_mind::{
    compute_sheet_layout_for_surface, parse_live_code, serialize_live_code, LiveCodeFormat,
    LiveCodeResult, Sheet, SheetLayout, Workbook, LIVE_CODE_TEMPLATES,
    MIND_MAP_THEMES,
};
use base64::Engine as _;
use serde::Serialize;
use std::collections::HashMap;

#[tauri::command]
pub async fn encode_mindmap_file(workbook: Workbook, sheet_id: String, format: String, dark_mode: bool) -> CmdResult<String> {
    blocking(move || {
        let sheet = workbook.sheets.iter().find(|s| s.id == sheet_id).ok_or("找不到工作表")?;
        match format.as_str() {
            "svg" => Ok(aexus_mind::export_workbook_sheet_svg(&workbook, sheet, &aexus_mind::SvgExportOptions { dark_mode, ..Default::default() })),
            "xmind" => Ok(base64::engine::general_purpose::STANDARD.encode(aexus_mind::write_xmind_bytes(&workbook).map_err(map_err)?)),
            _ => Err("不支持的脑图文件格式".into()),
        }
    }).await
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkbookEnvelope {
    pub revision: i64,
    pub workbook: Workbook,
}

#[tauri::command]
pub async fn get_study_workbook(state: State<'_, AppState>, study_set_id: String) -> CmdResult<WorkbookEnvelope> {
    db_work(state, move |db| {
        let (revision, workbook) = db.load_or_create_workbook(&study_set_id).map_err(map_err)?;
        Ok(WorkbookEnvelope { revision, workbook })
    }).await
}

#[tauri::command]
pub async fn save_study_workbook(
    state: State<'_, AppState>,
    study_set_id: String,
    workbook: Workbook,
    expected_revision: Option<i64>,
) -> CmdResult<i64> {
    db_work(state, move |db| {
        db
            .save_study_workbook(&study_set_id, &workbook, expected_revision)
            .map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn save_study_workbook_canonical(
    state: State<'_, AppState>,
    study_set_id: String,
    workbook: Workbook,
    expected_revision: Option<i64>,
) -> CmdResult<WorkbookEnvelope> {
    db_work(state, move |db| {
        let (revision, canonical) = db
            .save_study_workbook_canonical(&study_set_id, &workbook, expected_revision)
            .map_err(map_err)?;
        Ok(WorkbookEnvelope { revision, workbook: canonical })
    }).await
}

#[tauri::command]
pub async fn compute_mindmap_layout(
    sheet: Sheet,
    is_dark_host: bool,
    resources: Option<HashMap<String, String>>,
    host_paper: Option<String>,
    host_ink: Option<String>,
) -> CmdResult<SheetLayout> {
    blocking(move || {
        Ok(compute_sheet_layout_for_surface(
            &sheet,
            is_dark_host,
            resources.as_ref(),
            host_paper.as_deref(),
            host_ink.as_deref(),
        ))
    }).await
}

#[tauri::command]
pub async fn serialize_mindmap_code(sheet: Sheet, format: LiveCodeFormat) -> CmdResult<String> {
    blocking(move || Ok(serialize_live_code(&sheet, format))).await
}

#[tauri::command]
pub async fn parse_mindmap_code(
    code: String,
    format: LiveCodeFormat,
    base_sheet: Option<Sheet>,
) -> CmdResult<LiveCodeResult> {
    blocking(move || Ok(parse_live_code(&code, format, base_sheet.as_ref()))).await
}

#[tauri::command]
pub fn get_live_code_templates() -> CmdResult<serde_json::Value> {
    Ok(serde_json::json!({
        "templates": LIVE_CODE_TEMPLATES,
        "themes": MIND_MAP_THEMES
    }))
}

#[derive(Serialize)]
pub struct FileWorkbook {
    workbook: Workbook,
    revision: String,
}

#[tauri::command]
pub async fn open_workbook_file(path: String) -> CmdResult<FileWorkbook> {
    blocking(move || {
        let (workbook, revision) = aexus_core::exporters::open_workbook_file(std::path::Path::new(&path)).map_err(map_err)?;
        Ok(FileWorkbook { workbook, revision })
    }).await
}

#[tauri::command]
pub async fn save_workbook_file(path: String, workbook: Workbook, expected_revision: String) -> CmdResult<String> {
    blocking(move || aexus_core::exporters::save_workbook_file(std::path::Path::new(&path), &workbook, &expected_revision).map_err(map_err)).await
}
