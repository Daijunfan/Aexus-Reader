use std::sync::Mutex;
use tauri::menu::{Menu, MenuItemKind};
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

#[derive(Clone, Copy, Default, PartialEq, Eq)]
struct Context {
    route: Route,
    has_map: bool,
    has_document: bool,
    editing: bool,
    modal: bool,
}

#[derive(Default)]
pub struct MenuContext(Mutex<Context>);

impl MenuContext {
    pub(crate) fn is_workbook(&self) -> bool {
        self.0.lock().is_ok_and(|state| state.route == Route::Workbook)
    }
}

fn shortcut(id: &str) -> Option<&'static str> {
    Some(match id {
        "file.new_study" => "CmdOrCtrl+N",
        "file.new_folder" => "CmdOrCtrl+Shift+N",
        "file.import_docs" => "CmdOrCtrl+O",
        "file.import_pkg" => "CmdOrCtrl+Shift+I",
        "theme.cycle" => "CmdOrCtrl+Shift+T",
        "view.toggle_sidebar" => "CmdOrCtrl+\\",
        "search.omni" => "CmdOrCtrl+K",
        "help.shortcuts" => "CmdOrCtrl+/",
        "nav.documents" if !cfg!(target_os="windows") => "CmdOrCtrl+1",
        "nav.study_sets" if !cfg!(target_os="windows") => "CmdOrCtrl+2",
        "nav.review" if !cfg!(target_os="windows") => "CmdOrCtrl+3",
        "nav.versions" if !cfg!(target_os="windows") => "CmdOrCtrl+4",
        "nav.backup" if !cfg!(target_os="windows") => "CmdOrCtrl+5",
        _ => return None,
    })
}

impl Context {
    fn enabled(&self, id: &str) -> bool {
        if self.modal { return false; }
        match id {
            "study.cycle_split" | "context.exports" => self.route == Route::Study,
            "context.topics" | "context.mind_modes" | "study.toggle_inspector" => self.has_map,
            "export.pdf" => matches!(self.route,Route::Document | Route::Study) && self.has_document,
            name if name.starts_with("export.") => self.route == Route::Study,
            name if name.starts_with("mind.mode_") || name.starts_with("study.add_") => self.has_map,
            _ => true,
        }
    }

    fn apply<R: Runtime>(&self, menu: &Menu<R>) -> tauri::Result<()> {
        let mut items = menu.items()?;
        while let Some(entry) = items.pop() {
            match entry {
                MenuItemKind::Submenu(sub) => {
                    let id: &str = sub.id().as_ref();
                    if id.starts_with("context.") { sub.set_enabled(self.enabled(id))?; }
                    items.extend(sub.items()?);
                }
                MenuItemKind::MenuItem(item) => {
                    let id: &str = item.id().as_ref();
                    item.set_enabled(self.enabled(id))?;
                    if let Some(binding) = shortcut(id) {
                        item.set_accelerator((!self.editing && !self.modal).then_some(binding))?;
                    }
                }
                _ => {} // System Edit and Window items keep their platform behavior.
            }
        }
        Ok(())
    }
}

pub(super) fn apply_current<R: Runtime>(app: &AppHandle<R>, menu: &Menu<R>) -> tauri::Result<()> {
    let state = app.state::<MenuContext>();
    let context = *state.inner().0.lock().unwrap_or_else(|e| e.into_inner());
    context.apply(menu)
}

#[tauri::command]
pub fn set_menu_context<R: Runtime>(
    app: AppHandle<R>, route: Route, has_map: bool, has_document: bool, editing: bool, modal: bool,
) -> Result<(), String> {
    let state = app.state::<MenuContext>();
    let next = Context { route, has_map, has_document, editing, modal };
    {
        let mut current = state.inner().0.lock().unwrap_or_else(|e| e.into_inner());
        if *current == next { return Ok(()); }
        *current = next;
    }
    if let Some(menu) = app.menu() {
        apply_current(&app,&menu).map_err(|e| e.to_string())?;
    }
    Ok(())
}
