//! Muda maps physical Shift+letter accelerators to lowercase. AppKit matches the
//! shifted character instead. Keep the original menu item, target and action.
use objc2::{rc::Retained, sel, MainThreadMarker};
use objc2_app_kit::{NSApplication, NSEventModifierFlags, NSMenu, NSMenuItem};
use objc2_foundation::NSString;
use tauri::{menu::{Menu, MenuItem}, Runtime};

struct Binding {
    path: Vec<String>,
    title: String,
    letter: u8,
    active: bool,
}

pub(super) struct ShiftKeys {
    installing: bool,
    path: Vec<String>,
    bindings: Vec<Binding>,
}

impl ShiftKeys {
    pub(super) fn new(installing: bool) -> Self {
        Self { installing, path: Vec::new(), bindings: Vec::new() }
    }

    pub(super) fn enter(&mut self, title: String) {
        self.path.push(title);
    }

    pub(super) fn leave(&mut self) {
        self.path.pop();
    }

    // Only custom items with a binding from the app's ID registry reach here.
    pub(super) fn collect<R: Runtime>(
        &mut self, item: &MenuItem<R>, binding: &str, active: bool,
    ) -> tauri::Result<bool> {
        let Some(key) = binding.strip_prefix("CmdOrCtrl+Shift+") else { return Ok(false) };
        let [letter] = key.as_bytes() else { return Ok(false) };
        if !letter.is_ascii_uppercase() { return Ok(false); }
        // Prime the default once on the detached tree. A refresh must not reset
        // the live equivalent; Muda also leaves it in place on set_accelerator(None).
        if self.installing { item.set_accelerator(Some(binding))?; }
        self.bindings.push(Binding {
            path: self.path.clone(), title: item.text()?, letter: *letter, active,
        });
        Ok(true)
    }

    pub(super) fn apply<R: Runtime>(self, menu: &Menu<R>) -> tauri::Result<()> {
        let expected = menu.id().clone();
        let app = menu.app_handle().clone();
        // Tauri queues main-menu installation on this same main-thread dispatcher.
        menu.app_handle().run_on_main_thread(move || {
            let Some(mtm) = MainThreadMarker::new() else { return };
            if app.menu().is_none_or(|current| current.id() != &expected) { return; }
            let Some(root) = NSApplication::sharedApplication(mtm).mainMenu() else { return };
            for binding in self.bindings {
                binding.apply(&root);
            }
        })
    }
}

// Tauri does not expose the menu ID on NSMenuItem. Resolve each live title
// within its parent, rejecting ambiguous paths rather than guessing an index.
fn unique_item(menu: &NSMenu, title: &str) -> Option<Retained<NSMenuItem>> {
    let mut found = None;
    for index in 0..menu.numberOfItems() {
        let item = menu.itemAtIndex(index)?;
        if item.title().to_string() != title { continue; }
        if found.is_some() { return None; }
        found = Some(item);
    }
    found
}

impl Binding {
    fn apply(&self, root: &Retained<NSMenu>) {
        let mut menu = root.clone();
        for title in &self.path {
            let Some(child) = unique_item(&menu, title).and_then(|item| item.submenu()) else { return };
            menu = child;
        }
        let Some(item) = unique_item(&menu, &self.title) else { return };
        let mask = NSEventModifierFlags::Command | NSEventModifierFlags::Shift;
        if item.action() != Some(sel!(customAction:))
            || !item.userKeyEquivalent().is_empty()
            || item.keyEquivalentModifierMask() != mask
        {
            return;
        }
        let current = item.keyEquivalent().to_string();
        let upper = char::from(self.letter).to_string();
        // A suspended app shortcut has an empty character but retains its mask.
        if !current.is_empty() && !current.eq_ignore_ascii_case(&upper) { return; }
        let desired = if self.active { upper.as_str() } else { "" };
        if current != desired {
            item.setKeyEquivalent(&NSString::from_str(desired));
        }
    }
}
