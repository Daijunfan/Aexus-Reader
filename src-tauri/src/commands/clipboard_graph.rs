use super::{blocking, map_err, CmdResult};
use aexus_mind::clipboard::{
    self, ClipboardCapture, ClipboardIntent, ClipboardPastePlan, ClipboardSelection,
};
use aexus_mind::{Topic, Workbook};

#[tauri::command]
pub async fn capture_clipboard_selection(
    source: Workbook,
    sheet_id: String,
    selected_ids: Vec<String>,
    intent: ClipboardIntent,
) -> CmdResult<Option<ClipboardCapture>> {
    blocking(move || {
        clipboard::capture_clipboard_selection(&source, &sheet_id, &selected_ids, intent)
            .map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn plan_clipboard_paste(
    destination: Workbook,
    sheet_id: String,
    parent_id: Option<String>,
    selection: ClipboardSelection,
) -> CmdResult<ClipboardPastePlan> {
    blocking(move || {
        clipboard::plan_clipboard_paste(
            &destination,
            &sheet_id,
            parent_id.as_deref(),
            &selection,
        )
        .map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn parse_clipboard_forest(text: String) -> CmdResult<Vec<Topic>> {
    blocking(move || clipboard::parse_clipboard_forest(&text).map_err(map_err)).await
}
