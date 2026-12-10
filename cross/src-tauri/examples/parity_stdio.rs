use std::io::{self, BufRead, Write};
use std::sync::Arc;

use aexus_core::AexusDatabase;
use aexus_reader_desktop_lib::{register_commands, AppState};
use serde::Deserialize;
use serde_json::{json, Value};
use tauri::ipc::{CallbackFn, InvokeBody};
use tauri::test::{get_ipc_response, mock_builder, mock_context, noop_assets, INVOKE_KEY};
use tauri::{webview::InvokeRequest, WebviewWindowBuilder};

#[derive(Deserialize)]
struct Call {
    id: u64,
    cmd: String,
    args: Value,
}

// The caller owns the disposable fixture directory. No default/personal database is opened.
fn main() -> anyhow::Result<()> {
    let db_path = std::env::args_os()
        .nth(1)
        .ok_or_else(|| anyhow::anyhow!("pass an isolated fixture database path"))?;
    let db = AexusDatabase::open(db_path)?;
    let app = register_commands(mock_builder().manage(AppState { db: Arc::new(db) }))
        .build(mock_context(noop_assets()))?;
    let view = WebviewWindowBuilder::new(&app, "main", Default::default()).build()?;
    let mut out = io::BufWriter::new(io::stdout().lock());
    for line in io::stdin().lock().lines() {
        let response = match serde_json::from_str::<Call>(&line?) {
            Err(e) => json!({"id":null,"ok":false,"error":e.to_string()}),
            Ok(call) => {
                let request = InvokeRequest {
                    cmd: call.cmd,
                    callback: CallbackFn(0),
                    error: CallbackFn(1),
                    url: "tauri://localhost".parse()?,
                    body: InvokeBody::Json(call.args),
                    headers: Default::default(),
                    invoke_key: INVOKE_KEY.to_owned(),
                };
                match get_ipc_response(&view, request) {
                    Ok(body) => match body.deserialize::<Value>() {
                        Ok(value) => json!({"id":call.id,"ok":true,"value":value}),
                        Err(e) => json!({"id":call.id,"ok":false,"error":e.to_string()}),
                    },
                    Err(error) => json!({"id":call.id,"ok":false,"error":error}),
                }
            }
        };
        writeln!(out, "{response}")?;
        out.flush()?;
    }
    Ok(())
}
