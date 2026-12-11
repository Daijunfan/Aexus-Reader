use crate::presentation::HostWindowMode;
use serde::Deserialize;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::Duration;
use tauri::menu::{CheckMenuItemBuilder, Menu, MenuBuilder, MenuItemBuilder, SubmenuBuilder};
use tauri::{LogicalPosition, Manager, Position, Runtime, State, WebviewWindow};
use tokio::sync::oneshot;

const CTX_PREFIX: &str = "aexus_ctx:";

#[derive(Default)]
pub struct NativeContextMenuState {
    next_nonce: AtomicU64,
    pending: Mutex<HashMap<u64, oneshot::Sender<String>>>,
}

impl NativeContextMenuState {
    fn register(&self) -> (u64, oneshot::Receiver<String>) {
        let nonce = self.next_nonce.fetch_add(1, Ordering::Relaxed) + 1;
        let (tx, rx) = oneshot::channel();
        if let Ok(mut map) = self.pending.lock() {
            map.insert(nonce, tx);
        }
        (nonce, rx)
    }

    fn cancel(&self, nonce: u64) {
        if let Ok(mut map) = self.pending.lock() {
            map.remove(&nonce);
        }
    }

    pub fn try_handle_menu_event(&self, raw_id: &str) -> bool {
        let Some(rest) = raw_id.strip_prefix(CTX_PREFIX) else {
            return false;
        };
        if let Some((nonce_str, action_id)) = rest.split_once(':') {
            if let Ok(nonce) = nonce_str.parse::<u64>() {
                let sender = self
                    .pending
                    .lock()
                    .ok()
                    .and_then(|mut map| map.remove(&nonce));
                if let Some(tx) = sender {
                    let _ = tx.send(action_id.to_owned());
                }
            }
        }
        true
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum NativeMenuItemSpec {
    Item {
        id: String,
        label: String,
        #[serde(default)]
        enabled: Option<bool>,
        #[serde(default)]
        checked: Option<bool>,
        #[serde(default)]
        accelerator: Option<String>,
    },
    Submenu {
        label: String,
        #[serde(default)]
        enabled: Option<bool>,
        items: Vec<NativeMenuItemSpec>,
    },
    Separator,
}

fn normalize_accelerator(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    // Convert macOS glyph shortcuts (e.g., "⌘C", "⇧⌘B", "⌥⌘V", "↩", "⇥", "⇧↩", "⌘↩", "⌘/", "⌘;")
    // or standard strings ("CmdOrCtrl+C", "Ctrl+Shift+B") into Tauri/muda accelerator syntax.
    if trimmed.contains("CmdOrCtrl")
        || trimmed.contains("Ctrl+")
        || trimmed.contains("Super+")
        || trimmed.contains("Shift+")
        || trimmed.contains("Alt+")
        || trimmed.contains("Control+")
    {
        let normalized = trimmed
            .replace("Ctrl+", "CmdOrCtrl+")
            .replace("Return", "Enter")
            .replace("Del", "Delete");
        let (prefix, last) = match normalized.rsplit_once('+') {
            Some((p, k)) => (Some(p), k),
            None => (None, normalized.as_str()),
        };
        let mapped = match last {
            ";" => "Semicolon",
            "/" => "Slash",
            "," => "Comma",
            "." => "Period",
            "-" => "Minus",
            "=" => "Equal",
            other => other,
        };
        return Some(match prefix {
            Some(p) => format!("{p}+{mapped}"),
            None => mapped.to_string(),
        });
    }
    let mut parts: Vec<String> = Vec::new();
    let mut rest = trimmed;
    loop {
        if let Some(r) = rest.strip_prefix('⌃') {
            parts.push("Control".into());
            rest = r;
        } else if let Some(r) = rest.strip_prefix('⌥') {
            parts.push("Alt".into());
            rest = r;
        } else if let Some(r) = rest.strip_prefix('⇧') {
            parts.push("Shift".into());
            rest = r;
        } else if let Some(r) = rest.strip_prefix('⌘') {
            parts.push("CmdOrCtrl".into());
            rest = r;
        } else {
            break;
        }
    }
    let key = match rest {
        "↩" | "↵" | "Enter" => "Enter",
        "⇥" | "Tab" => "Tab",
        "⌫" | "Backspace" => "Backspace",
        "⌦" | "Delete" => "Delete",
        "⎋" | "Esc" => "Escape",
        "␣" | "Space" => "Space",
        "/" => "Slash",
        ";" => "Semicolon",
        "]" => "BracketRight",
        "[" => "BracketLeft",
        "+" | "=" => "Equal",
        "-" => "Minus",
        other if other.len() == 1 && other.as_bytes()[0].is_ascii_alphanumeric() => other,
        _ => return None,
    };
    parts.push(key.into());
    Some(parts.join("+"))
}

fn add_items_to_menu<R: Runtime>(
    app: &tauri::AppHandle<R>,
    mut builder: MenuBuilder<'_, R, tauri::AppHandle<R>>,
    items: &[NativeMenuItemSpec],
    nonce: u64,
) -> tauri::Result<Menu<R>> {
    for spec in items {
        match spec {
            NativeMenuItemSpec::Separator => {
                builder = builder.separator();
            }
            NativeMenuItemSpec::Item {
                id,
                label,
                enabled,
                checked,
                accelerator,
            } => {
                let full_id = format!("{CTX_PREFIX}{nonce}:{id}");
                let is_enabled = enabled.unwrap_or(true);
                let acc = accelerator.as_deref().and_then(normalize_accelerator);
                if let Some(is_checked) = checked {
                    let mut item = CheckMenuItemBuilder::with_id(&full_id, label)
                        .checked(*is_checked)
                        .enabled(is_enabled);
                    if let Some(a) = &acc {
                        item = item.accelerator(a.as_str());
                    }
                    let built = match item.build(app) {
                        Ok(built) => built,
                        Err(_) => CheckMenuItemBuilder::with_id(&full_id, label)
                            .checked(*is_checked)
                            .enabled(is_enabled)
                            .build(app)?,
                    };
                    builder = builder.item(&built);
                } else {
                    let mut item = MenuItemBuilder::with_id(&full_id, label).enabled(is_enabled);
                    if let Some(a) = &acc {
                        item = item.accelerator(a.as_str());
                    }
                    let built = match item.build(app) {
                        Ok(built) => built,
                        Err(_) => MenuItemBuilder::with_id(&full_id, label)
                            .enabled(is_enabled)
                            .build(app)?,
                    };
                    builder = builder.item(&built);
                }
            }
            NativeMenuItemSpec::Submenu {
                label,
                enabled,
                items: children,
            } => {
                let sub = build_submenu(app, label, enabled.unwrap_or(true), children, nonce)?;
                builder = builder.item(&sub);
            }
        }
    }
    builder.build()
}

fn build_submenu<R: Runtime>(
    app: &tauri::AppHandle<R>,
    label: &str,
    is_enabled: bool,
    items: &[NativeMenuItemSpec],
    nonce: u64,
) -> tauri::Result<tauri::menu::Submenu<R>> {
    let mut builder = SubmenuBuilder::new(app, label).enabled(is_enabled);
    for spec in items {
        match spec {
            NativeMenuItemSpec::Separator => {
                builder = builder.separator();
            }
            NativeMenuItemSpec::Item {
                id,
                label,
                enabled,
                checked,
                accelerator,
            } => {
                let full_id = format!("{CTX_PREFIX}{nonce}:{id}");
                let item_enabled = enabled.unwrap_or(true);
                let acc = accelerator.as_deref().and_then(normalize_accelerator);
                if let Some(is_checked) = checked {
                    let mut item = CheckMenuItemBuilder::with_id(&full_id, label)
                        .checked(*is_checked)
                        .enabled(item_enabled);
                    if let Some(a) = &acc {
                        item = item.accelerator(a.as_str());
                    }
                    let built = match item.build(app) {
                        Ok(built) => built,
                        Err(_) => CheckMenuItemBuilder::with_id(&full_id, label)
                            .checked(*is_checked)
                            .enabled(item_enabled)
                            .build(app)?,
                    };
                    builder = builder.item(&built);
                } else {
                    let mut item = MenuItemBuilder::with_id(&full_id, label).enabled(item_enabled);
                    if let Some(a) = &acc {
                        item = item.accelerator(a.as_str());
                    }
                    let built = match item.build(app) {
                        Ok(built) => built,
                        Err(_) => MenuItemBuilder::with_id(&full_id, label)
                            .enabled(item_enabled)
                            .build(app)?,
                    };
                    builder = builder.item(&built);
                }
            }
            NativeMenuItemSpec::Submenu {
                label: child_label,
                enabled: child_enabled,
                items: grandchildren,
            } => {
                let sub = build_submenu(
                    app,
                    child_label,
                    child_enabled.unwrap_or(true),
                    grandchildren,
                    nonce,
                )?;
                builder = builder.item(&sub);
            }
        }
    }
    builder.build()
}

#[tauri::command]
pub async fn popup_native_context_menu<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, NativeContextMenuState>,
    mode: State<'_, HostWindowMode>,
    items: Vec<NativeMenuItemSpec>,
    x: Option<f64>,
    y: Option<f64>,
) -> Result<Option<String>, String> {
    if mode.hidden || mode.headless {
        return Err("headless".into());
    }
    if items.is_empty() {
        return Ok(None);
    }

    let (nonce, rx) = state.register();
    let app = window.app_handle().clone();
    let menu = add_items_to_menu(&app, MenuBuilder::new(&app), &items, nonce)
        .map_err(|e| format!("Failed to build native context menu: {e}"))?;

    let popup_window = window.clone();
    let popup_res = tokio::task::spawn_blocking(move || match (x, y) {
        (Some(px), Some(py)) if px.is_finite() && py.is_finite() => {
            popup_window.popup_menu_at(&menu, Position::Logical(LogicalPosition::new(px, py)))
        }
        _ => popup_window.popup_menu(&menu),
    })
    .await
    .map_err(|e| format!("Native context menu task failed: {e}"))?;

    if let Err(err) = popup_res {
        state.cancel(nonce);
        return Err(format!("Failed to show native context menu: {err}"));
    }

    match tokio::time::timeout(Duration::from_millis(80), rx).await {
        Ok(Ok(action_id)) => Ok(Some(action_id)),
        _ => {
            state.cancel(nonce);
            Ok(None)
        }
    }
}
