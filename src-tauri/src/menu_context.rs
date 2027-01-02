#[cfg(target_os = "macos")]
mod macos;

use std::sync::Mutex;
use tauri::menu::{Menu, MenuItem, MenuItemKind, PredefinedMenuItem, Submenu};
use aexus_core::models::SplitOrientation;
use aexus_review::ReviewAlgorithm;
use serde::Deserialize;
use tauri::{AppHandle, Manager, Runtime};

#[derive(Clone, Copy, Default, PartialEq, Eq, serde::Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Route {
    #[default]
    Library,
    Document,
    Study,
    Review,
    Workbook,
}

#[derive(Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Context {
    route: Route,
    #[serde(default)]
    theme: aexus_core::models::ThemePreset,
    preserve_image_colors: Option<bool>,
    has_map: bool,
    has_document: bool,
    #[serde(default)]
    pub has_zoomable_document: bool,
    #[serde(default)]
    pub has_graph_surface: bool,
    #[serde(default)]
    pub map_focused: bool,
    editing: bool,
    modal: bool,
    #[serde(default)]
    global_hud: bool,
    #[serde(default)]
    has_selected_topic: bool,
    #[serde(default)]
    can_undo_rating: bool,
    #[serde(default)]
    has_target_study: bool,
    undo_title: Option<String>,
    redo_title: Option<String>,
    split_orientation: Option<SplitOrientation>,
    review_algorithm: Option<ReviewAlgorithm>,
}

#[derive(Default)]
pub struct MenuContext(Mutex<Context>);

impl MenuContext {
    pub(crate) fn is_workbook(&self) -> bool {
        self.0.lock().is_ok_and(|state| state.route == Route::Workbook)
    }
}

// The macOS main WKWebView lets the focused editor consume Cmd+/ before menu fallback.
fn shortcut(id: &str) -> Option<&'static str> {
    Some(match id {
        "app.quit" if cfg!(target_os = "macos") => "CmdOrCtrl+Q",
        "help.shortcuts" if cfg!(target_os = "macos") => "CmdOrCtrl+/",
        "file.new_study" => "CmdOrCtrl+N",
        "file.new_folder" => "CmdOrCtrl+Shift+N",
        "file.import_docs" => "CmdOrCtrl+O",
        "file.import_pkg" => "CmdOrCtrl+Shift+I",
        "theme.cycle" => "CmdOrCtrl+Shift+T",
        "view.zoom_in" => "CmdOrCtrl+=",
        "view.zoom_out" => "CmdOrCtrl+-",
        "view.zoom_reset" => "CmdOrCtrl+0",
        "view.toggle_sidebar" => "CmdOrCtrl+\\",
        "view.toggle_ai_sidebar" => "CmdOrCtrl+J",
        "window.fullscreen" if cfg!(target_os = "windows") => "F11",
        "study.toggle_card_inspector" => "CmdOrCtrl+Alt+I",
        "review.undo_rating" | "edit.undo" => "CmdOrCtrl+Z",
        "edit.redo" => "CmdOrCtrl+Shift+Z",
        "edit.select_all" if cfg!(target_os = "macos") => "CmdOrCtrl+A",
        "review.sync_current" => "CmdOrCtrl+Shift+R",
        "search.advanced" => "CmdOrCtrl+Shift+F",
        "search.omni" => "CmdOrCtrl+K",
        "nav.documents" if !cfg!(target_os="windows") => "CmdOrCtrl+1",
        "nav.study_sets" if !cfg!(target_os="windows") => "CmdOrCtrl+2",
        "nav.review" if !cfg!(target_os="windows") => "CmdOrCtrl+3",
        "nav.versions" if !cfg!(target_os="windows") => "CmdOrCtrl+4",
        "nav.backup" if !cfg!(target_os="windows") => "CmdOrCtrl+5",
        _ => return None,
    })
}

fn global_hud_command(id: &str) -> bool {
    matches!(id, "search.omni" | "search.advanced" | "help.shortcuts")
}

#[cfg(any(target_os = "windows", test))]
fn windows_shortcut_caption(binding: &str) -> String {
    binding.replace("CmdOrCtrl", "Ctrl")
}

fn apply_shortcut<R: Runtime>(item: &MenuItem<R>, binding: &str, active: bool) -> tauri::Result<()> {
    #[cfg(target_os = "windows")]
    {
        // Preserve each item's Win32 hint while its accelerator table entry is inactive.
        let caption = windows_shortcut_caption(binding);
        let text = item.text()?;
        // The tab is Win32's structural shortcut column, independent of locale.
        let base = text.split_once('\t').map_or(text.as_str(), |(base, _)| base);
        if active {
            // Muda caches set_text; remove our hint before it appends its own.
            item.set_text(base)?;
            return item.set_accelerator(Some(binding));
        }
        item.set_accelerator(None::<&str>)?;
        return item.set_text(format!("{base}\t{caption}"));
    }
    #[cfg(not(target_os = "windows"))]
    item.set_accelerator(active.then_some(binding))
}

impl Context {
    fn shortcut_enabled(&self, id: &str, enabled: bool) -> bool {
        if cfg!(target_os = "macos")
            && matches!(id, "app.quit" | "help.shortcuts" | "edit.select_all")
        {
            true // Disabled AppKit items retain their key-equivalent hint; Select All always stays active.
        } else if id == "view.toggle_ai_sidebar" || id == "window.fullscreen" {
            enabled && !self.modal
        } else if id == "view.zoom_reset" {
            enabled && self.has_zoomable_document && !self.map_focused
        } else if matches!(id, "view.zoom_in" | "view.zoom_out") {
            enabled
        } else if self.global_hud && global_hud_command(id) {
            enabled && !(cfg!(target_os = "windows") && self.route == Route::Study && id == "search.omni")
        } else if id == "review.sync_current"
            || (cfg!(target_os = "windows")
                && matches!(id, "review.undo_rating" | "edit.undo" | "edit.redo"))
        {
            enabled && !self.editing && !self.modal
        } else {
            !self.editing && !self.modal
        }
    }

    fn history_title(&self, id: &str) -> Option<&str> {
        let title = match id {
            "edit.undo" => &self.undo_title,
            "edit.redo" => &self.redo_title,
            _ => return None,
        };
        title.as_deref().filter(|title| !title.trim().is_empty())
    }

    fn enabled(&self, id: &str) -> bool {
        if id == "window.minimize" || id == "edit.select_all" { return true; }
        if self.modal { return self.global_hud && global_hud_command(id); }
        match id {
            "file.new_folder" => self.route == Route::Library,
            "file.export_document_pdf" => self.route == Route::Document && self.has_document,
            "view.toggle_ai_sidebar" => self.route != Route::Workbook,
            "view.zoom_in" | "view.zoom_out" | "view.zoom_reset" => {
                !self.editing && (self.has_zoomable_document || self.has_graph_surface)
            }
            "study.toggle_card_inspector" => self.route == Route::Study && self.has_selected_topic,
            "review.undo_rating" => self.route == Route::Review && !self.editing && self.can_undo_rating,
            "review.redo_disabled" => false,
            "edit.undo" | "edit.redo" => !self.editing && self.route != Route::Review && self.history_title(id).is_some(),
            "review.sync_current" | "context.exports" => self.has_target_study,
            "study.cycle_split" | "context.split" => self.route == Route::Study,
            name if name.starts_with("study.split.") => self.route == Route::Study,
            "context.topics" | "context.mind_modes" | "study.toggle_inspector" => self.has_map,
            name if name.starts_with("export.") => self.has_target_study,
            name if name.starts_with("mind.mode_") || name.starts_with("study.add_") => self.has_map,
            _ => true,
        }
    }

    fn checked(&self, id: &str) -> bool {
        if let Some(key) = id.strip_prefix("theme.") {
            return key == self.theme.as_str();
        }
        if id == "reader.preserve_image_colors" {
            return self.preserve_image_colors.unwrap_or(true);
        }
        let orientation = match id {
            "study.split.leftMapRightDoc" => SplitOrientation::LeftMapRightDoc,
            "study.split.leftDocRightMap" => SplitOrientation::LeftDocRightMap,
            "study.split.topDocBottomMap" => SplitOrientation::TopDocBottomMap,
            "study.split.topMapBottomDoc" => SplitOrientation::TopMapBottomDoc,
            "review.algorithm.fsrs" => return self.review_algorithm.unwrap_or_default() == ReviewAlgorithm::Fsrs,
            "review.algorithm.sm2" => return self.review_algorithm == Some(ReviewAlgorithm::Sm2),
            _ => return false,
        };
        self.route == Route::Study && self.split_orientation == Some(orientation)
    }

    fn configure_history<R: Runtime>(&self, sub: &Submenu<R>, english: bool) -> tauri::Result<()> {
        // Native text input owns the first responder's Undo and Redo, including inside dialogs.
        let existing = sub.items()?;
        let app = sub.app_handle();
        let undo_label = if english { "Undo" } else { "撤销" };
        let redo_label = if english { "Redo" } else { "重做" };
        let (undo, redo) = if self.editing || self.modal {
            if matches!(existing.first(), Some(MenuItemKind::Predefined(_))) { return Ok(()); }
            let undo = PredefinedMenuItem::undo(app, Some(undo_label))?;
            let redo = PredefinedMenuItem::redo(app, Some(redo_label))?;
            (MenuItemKind::Predefined(undo), MenuItemKind::Predefined(redo))
        } else {
            let (undo_id, redo_id, undo_text, redo_text) = if self.route == Route::Review {
                ("review.undo_rating", "review.redo_disabled",
                    if english { "Undo Last Rating" } else { "撤销上次评分" }, redo_label)
            } else {
                ("edit.undo", "edit.redo", self.history_title("edit.undo").unwrap_or(undo_label),
                    self.history_title("edit.redo").unwrap_or(redo_label))
            };
            if let [MenuItemKind::MenuItem(undo), MenuItemKind::MenuItem(redo), ..] = existing.as_slice() {
                if undo.id().as_ref() == undo_id && redo.id().as_ref() == redo_id {
                    undo.set_text(undo_text)?;
                    return redo.set_text(redo_text);
                }
            }
            let undo = MenuItem::with_id(app, undo_id, undo_text, self.enabled(undo_id), shortcut(undo_id))?;
            let redo = MenuItem::with_id(app, redo_id, redo_text, self.enabled(redo_id), shortcut(redo_id))?;
            (MenuItemKind::MenuItem(undo), MenuItemKind::MenuItem(redo))
        };
        let _ = sub.remove_at(1)?;
        let _ = sub.remove_at(0)?;
        sub.insert_items(&[&undo, &redo], 0)
    }

    fn apply_items<R: Runtime>(
        &self,
        items: Vec<MenuItemKind<R>>,
        #[cfg(target_os = "macos")] keys: &mut macos::MacOsKeyEquivalents,
    ) -> tauri::Result<()> {
        for entry in items.into_iter().rev() {
            match entry {
                MenuItemKind::Submenu(sub) => {
                    let id: &str = sub.id().as_ref();
                    if id == "edit.zh" || id == "edit.en" { self.configure_history(&sub, id == "edit.en")?; }
                    if id.starts_with("context.") { sub.set_enabled(self.enabled(id))?; }
                    #[cfg(target_os = "macos")]
                    keys.enter(sub.text()?);
                    self.apply_items(
                        sub.items()?,
                        #[cfg(target_os = "macos")]
                        keys,
                    )?;
                    #[cfg(target_os = "macos")]
                    keys.leave();
                }
                MenuItemKind::MenuItem(item) => {
                    let id: &str = item.id().as_ref();
                    let enabled = self.enabled(id);
                    item.set_enabled(enabled)?;
                    if let Some(binding) = shortcut(id) {
                        let active = self.shortcut_enabled(id, enabled);
                        #[cfg(target_os = "macos")]
                        if keys.collect(&item, binding, active)? { continue; }
                        apply_shortcut(&item, binding, active)?;
                    }
                }
                MenuItemKind::Check(item) => {
                    let id = item.id().as_ref();
                    item.set_enabled(self.enabled(id))?;
                    item.set_checked(self.checked(id))?;
                }
                _ => {}
            }
        }
        Ok(())
    }
}

fn update<R: Runtime>(menu: &Menu<R>, installing: bool) -> tauri::Result<()> {
    let app = menu.app_handle();
    let state = app.state::<MenuContext>();
    let context = state.inner().0.lock().unwrap_or_else(|e| e.into_inner()).clone();
    #[cfg(target_os = "macos")]
    let mut keys = macos::MacOsKeyEquivalents::new(installing);
    context.apply_items(
        menu.items()?,
        #[cfg(target_os = "macos")]
        &mut keys,
    )?;
    if installing { app.set_menu(menu.clone())?; }
    #[cfg(target_os = "macos")]
    keys.apply(menu)?;
    Ok(())
}

pub(super) fn install<R: Runtime>(menu: Menu<R>) -> tauri::Result<()> {
    #[cfg(target_os = "macos")]
    if objc2::MainThreadMarker::new().is_none() {
        // Language changes arrive on a worker. Read the latest context and install
        // the detached tree in one main-thread turn, just as we do during setup.
        let app = menu.app_handle().clone();
        let (send, receive) = std::sync::mpsc::channel();
        app.run_on_main_thread(move || { let _ = send.send(update(&menu, true)); })?;
        return receive.recv().map_err(|_| tauri::Error::FailedToReceiveMessage)?;
    }
    update(&menu, true)
}

pub(super) fn apply_current<R: Runtime>(menu: &Menu<R>) -> tauri::Result<()> {
    update(menu, false)
}

#[tauri::command]
pub fn set_menu_context<R: Runtime>(
    app: AppHandle<R>, request: tauri::ipc::Request<'_>,
) -> Result<(), String> {
    let state = app.state::<MenuContext>();
    let next: Context = crate::commands::json_arguments(&request, "需要菜单上下文 JSON")?;
    // The frontend already deduplicates successful updates. Reapply even an
    // identical context after a partial platform failure or a menu rebuild.
    *state.inner().0.lock().unwrap_or_else(|e| e.into_inner()) = next;
    if let Some(menu) = app.menu() {
        apply_current(&menu).map_err(|e| e.to_string())?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use aexus_core::models::ThemePreset;

    fn assert_zoom(context: &Context, enabled: bool, reset_shortcut: bool) {
        for (id, binding, active) in [
            ("view.zoom_in", "CmdOrCtrl+=", enabled),
            ("view.zoom_out", "CmdOrCtrl+-", enabled),
            ("view.zoom_reset", "CmdOrCtrl+0", reset_shortcut),
        ] {
            assert_eq!(shortcut(id), Some(binding));
            assert_eq!(context.enabled(id), enabled, "{id}");
            assert_eq!(context.shortcut_enabled(id, enabled), active, "{binding}");
        }
    }

    #[test]
    fn reader_zoom_requires_a_zoomable_document_outside_editors_and_modals() {
        let mut context = Context { route: Route::Document, has_document: true, ..Context::default() };
        assert_zoom(&context, false, false);
        context.has_zoomable_document = true;
        assert_zoom(&context, true, true);
        context.editing = true;
        assert_zoom(&context, false, false);
        context.editing = false;
        context.modal = true;
        context.global_hud = true;
        assert_zoom(&context, false, false);
    }

    #[test]
    fn graph_focus_releases_reset_to_fit_without_disabling_actual_size() {
        let mut context: Context = serde_json::from_value(serde_json::json!({
            "route": "study", "hasMap": true, "hasDocument": true, "editing": false,
            "modal": false, "hasZoomableDocument": true, "hasGraphSurface": true, "mapFocused": true
        })).unwrap();
        assert_zoom(&context, true, false);
        context.map_focused = false;
        assert_zoom(&context, true, true);
        context.has_zoomable_document = false;
        context.map_focused = true;
        assert_zoom(&context, true, false);
    }

    #[test]
    fn outline_keeps_map_commands_but_leaves_zoom_to_the_reader() {
        let mut context: Context = serde_json::from_value(serde_json::json!({
            "route": "study", "hasMap": true, "hasDocument": true, "editing": false, "modal": false
        })).unwrap();
        assert!(context.enabled("mind.mode_map"));
        assert_zoom(&context, false, false);
        context.has_zoomable_document = true;
        assert_zoom(&context, true, true);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn quit_keeps_its_shortcut_during_editing_but_respects_modal_state() {
        let mut context = Context { editing: true, ..Context::default() };
        assert_eq!(shortcut("app.quit"), Some("CmdOrCtrl+Q"));
        assert!(context.enabled("app.quit"));
        assert!(context.shortcut_enabled("app.quit", true));
        context.modal = true;
        assert!(!context.enabled("app.quit"));
    }

    #[test]
    fn toggle_ai_sidebar_shortcut_stays_active_while_editing_but_not_in_modal_or_workbook() {
        let mut context = Context { editing: true, modal: false, ..Context::default() };
        assert_eq!(shortcut("view.toggle_ai_sidebar"), Some("CmdOrCtrl+J"));
        assert!(context.enabled("view.toggle_ai_sidebar"));
        assert!(context.shortcut_enabled("view.toggle_ai_sidebar", true));
        context.route = Route::Workbook;
        assert!(!context.enabled("view.toggle_ai_sidebar"));
        assert!(!context.shortcut_enabled("view.toggle_ai_sidebar", false));
        context.route = Route::Library;
        context.modal = true;
        assert!(!context.enabled("view.toggle_ai_sidebar"));
        assert!(!context.shortcut_enabled("view.toggle_ai_sidebar", false));
    }

    #[test]
    fn review_sync_current_shortcut_suspends_during_editing_on_all_platforms() {
        let mut context = Context {
            route: Route::Study,
            has_target_study: true,
            editing: false,
            modal: false,
            ..Context::default()
        };
        assert!(context.enabled("review.sync_current"));
        assert!(context.shortcut_enabled("review.sync_current", true));
        context.editing = true;
        assert!(!context.shortcut_enabled("review.sync_current", true));
        context.editing = false;
        context.modal = true;
        assert!(!context.enabled("review.sync_current"));
        assert!(!context.shortcut_enabled("review.sync_current", false));
    }

    #[test]
    fn exactly_one_theme_is_checked_and_preserve_defaults_on() {
        for &theme in ThemePreset::ALL {
            let context = Context { theme, ..Context::default() };
            for &other in ThemePreset::ALL {
                assert_eq!(context.checked(&format!("theme.{}", other.as_str())), theme == other);
            }
            assert!(!context.checked("theme.cycle"));
            assert!(context.checked("reader.preserve_image_colors"));
        }
        let context = Context { preserve_image_colors: Some(false), ..Context::default() };
        assert!(!context.checked("reader.preserve_image_colors"));
    }

    #[test]
    fn windows_shortcut_caption_maps_cmd_or_ctrl_for_all_bindings() {
        assert_eq!(windows_shortcut_caption("CmdOrCtrl+K"), "Ctrl+K");
        assert_eq!(windows_shortcut_caption("CmdOrCtrl+Shift+N"), "Ctrl+Shift+N");
        assert_eq!(windows_shortcut_caption("CmdOrCtrl+Alt+I"), "Ctrl+Alt+I");
        assert_eq!(windows_shortcut_caption("F11"), "F11");
    }
}
