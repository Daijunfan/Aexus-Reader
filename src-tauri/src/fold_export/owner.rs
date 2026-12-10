use super::types::{FoldJobError, FoldJobErrorKind};
use aexus_core::fold_export::FoldExportControl;
use std::sync::{Arc, Mutex, Weak};
use tauri::{Manager, Resource, ResourceId, ResourceTable, Runtime, Webview, WebviewWindow, Window, WindowEvent};

// The resource table owns this lifetime; jobs only keep weak identity references.
// Some is live, while None is a permanent tombstone for this resource instance.
struct OwnerLife(Mutex<Option<Vec<Weak<FoldExportControl>>>>);

impl OwnerLife {
    fn new() -> Self {
        Self(Mutex::new(Some(Vec::new())))
    }

    fn invalidate(&self) {
        let controls = match self.0.lock() {
            Ok(mut state) => state.take(),
            Err(poisoned) => poisoned.into_inner().take(),
        };
        if let Some(controls) = controls {
            for control in controls.into_iter().filter_map(|control| control.upgrade()) {
                let _ = control.request_cancel();
            }
        }
    }
}

impl Resource for OwnerLife {
    fn close(self: Arc<Self>) {
        self.invalidate();
    }
}

impl Drop for OwnerLife {
    fn drop(&mut self) {
        self.invalidate();
    }
}

fn find_life(table: &ResourceTable) -> Option<(ResourceId, Arc<OwnerLife>)> {
    table.names().find_map(|(id, _)| {
        table.get::<OwnerLife>(id).ok().map(|life| (id, life))
    })
}

fn resource_life<R: Runtime>(surface: &impl Manager<R>) -> Arc<OwnerLife> {
    let mut table = surface.resources_table();
    if let Some((_, life)) = find_life(&table) {
        return life;
    }
    let life = Arc::new(OwnerLife::new());
    table.add_arc(Arc::clone(&life));
    life
}

fn is_alive(life: &Weak<OwnerLife>) -> bool {
    life.upgrade().is_some_and(|life| {
        life.0.lock().is_ok_and(|state| state.is_some())
    })
}

#[derive(Clone)]
pub(super) struct OwnerToken {
    window: Weak<OwnerLife>,
    webview: Weak<OwnerLife>,
}

impl OwnerToken {
    pub(super) fn capture<R: Runtime>(
        caller: &WebviewWindow<R>,
    ) -> Result<Self, FoldJobError> {
        if !crate::presentation::trusted_main(caller) {
            return Err(FoldJobError::new(
                FoldJobErrorKind::HostUnavailable, "Fold export requires the trusted main window",
            ));
        }
        let webview: &Webview<R> = caller.as_ref();
        let parent = webview.window();
        let window_life = resource_life(&parent);
        let webview_life = resource_life(webview);
        let token = Self {
            window: Arc::downgrade(&window_life),
            webview: Arc::downgrade(&webview_life),
        };
        if token.is_alive() {
            Ok(token)
        } else {
            Err(FoldJobError::new(
                FoldJobErrorKind::HostUnavailable, "The fold export owner is no longer available",
            ))
        }
    }

    pub(super) fn matches(&self, other: &Self) -> bool {
        Weak::ptr_eq(&self.window, &other.window)
            && Weak::ptr_eq(&self.webview, &other.webview)
            && self.is_alive()
    }

    pub(super) fn is_alive(&self) -> bool {
        is_alive(&self.window) && is_alive(&self.webview)
    }

    // Both locks precede registration, always in window -> webview order.
    // Invalidation either wins first or sees the registered control.
    pub(super) fn attach(&self, control: &Arc<FoldExportControl>) -> bool {
        let attached = (|| {
            let window = self.window.upgrade()?;
            let webview = self.webview.upgrade()?;
            let mut window_state = window.0.lock().ok()?;
            let mut webview_state = webview.0.lock().ok()?;
            let window_controls = window_state.as_mut()?;
            let webview_controls = webview_state.as_mut()?;
            for controls in [window_controls, webview_controls] {
                controls.retain(|control| control.strong_count() != 0);
                controls.push(Arc::downgrade(control));
            }
            Some(())
        })().is_some();
        if !attached {
            let _ = control.request_cancel();
        }
        attached
    }
}

pub(crate) fn on_window_event<R: Runtime>(window: &Window<R>, event: &WindowEvent) {
    if matches!(event, WindowEvent::Destroyed) {
        // Keep a tombstone even when a delayed command has not captured its owner yet.
        resource_life(window).invalidate();
    }
}

pub(crate) fn on_page_started<R: Runtime>(webview: &Webview<R>) {
    // Tauri resolves this callback by label. Conservatively invalidate the supplied
    // current instance; this is not proof of the event's original page generation.
    let removed = {
        let mut table = webview.resources_table();
        let id = find_life(&table).map(|(id, _)| id);
        id.and_then(|id| table.take::<OwnerLife>(id).ok())
    };
    if let Some(life) = removed {
        life.invalidate();
    }
}
