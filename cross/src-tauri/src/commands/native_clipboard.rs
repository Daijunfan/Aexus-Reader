use super::{blocking, map_err, CmdResult};
use aexus_core::exporters::{
    self, NativeClipboardFormat, NativeClipboardRepresentations, NativeClipboardSelection,
};

#[tauri::command]
pub async fn encode_native_clipboard(
    selection: NativeClipboardSelection,
) -> CmdResult<NativeClipboardRepresentations> {
    blocking(move || exporters::encode_native_clipboard(&selection).map_err(map_err)).await
}

#[tauri::command]
pub async fn decode_native_clipboard(
    source: String,
    format: NativeClipboardFormat,
) -> CmdResult<NativeClipboardSelection> {
    blocking(move || exporters::decode_native_clipboard(&source, format).map_err(map_err)).await
}
