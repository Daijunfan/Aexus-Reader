//! Unified AppKit key-equivalent synchronizer for custom macOS menu items.
//! Muda 0.22 maps Shift+letter accelerators to lowercase (AppKit expects uppercase)
//! and leaves live AppKit `keyEquivalent` intact when `set_accelerator(None)` is called.
use objc2::{rc::Retained, sel, MainThreadMarker};
use objc2_app_kit::{NSApplication, NSEventModifierFlags, NSMenu, NSMenuItem};
use objc2_foundation::NSString;
use tauri::{menu::{Menu, MenuItem}, Runtime};

struct Binding {
    path: Vec<String>,
    title: String,
    key_equiv: String,
    mask: NSEventModifierFlags,
    active: bool,
}

pub(super) struct MacOsKeyEquivalents {
    installing: bool,
    path: Vec<String>,
    bindings: Vec<Binding>,
}

fn parse_macos_shortcut(binding: &str) -> Option<(String, NSEventModifierFlags)> {
    let mut mask = NSEventModifierFlags::empty();
    let mut parts = binding.split('+').peekable();
    let mut key_token = None;
    while let Some(part) = parts.next() {
        if parts.peek().is_none() {
            key_token = Some(part);
            break;
        }
        match part {
            "CmdOrCtrl" | "Command" | "Super" => mask |= NSEventModifierFlags::Command,
            "Shift" => mask |= NSEventModifierFlags::Shift,
            "Alt" | "Option" => mask |= NSEventModifierFlags::Option,
            "Ctrl" | "Control" => mask |= NSEventModifierFlags::Control,
            _ => return None,
        }
    }
    let key = key_token?;
    let mut chars = key.chars();
    let ch = chars.next()?;
    if chars.next().is_some() || !ch.is_ascii_graphic() {
        return None;
    }
    let normalized = if ch.is_ascii_alphabetic() {
        if mask.contains(NSEventModifierFlags::Shift) {
            ch.to_ascii_uppercase()
        } else {
            ch.to_ascii_lowercase()
        }
    } else {
        ch
    };
    Some((normalized.to_string(), mask))
}

impl MacOsKeyEquivalents {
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
        let Some((key_equiv, mask)) = parse_macos_shortcut(binding) else {
            return Ok(false);
        };
        // Prime the accelerator once on the detached tree. Subsequent refreshes sync
        // AppKit's live keyEquivalent directly instead of relying on Muda's set_accelerator(None).
        if self.installing {
            item.set_accelerator(Some(binding))?;
        }
        self.bindings.push(Binding {
            path: self.path.clone(),
            title: item.text()?,
            key_equiv,
            mask,
            active,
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
        if item.action() != Some(sel!(customAction:)) || !item.userKeyEquivalent().is_empty() {
            return;
        }
        let current = item.keyEquivalent().to_string();
        if !current.is_empty() && !current.eq_ignore_ascii_case(&self.key_equiv) {
            return;
        }
        if self.active {
            if item.keyEquivalentModifierMask() != self.mask {
                item.setKeyEquivalentModifierMask(self.mask);
            }
            if current != self.key_equiv {
                item.setKeyEquivalent(&NSString::from_str(&self.key_equiv));
            }
        } else if !current.is_empty() {
            item.setKeyEquivalent(&NSString::from_str(""));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::parse_macos_shortcut;
    use objc2_app_kit::NSEventModifierFlags;

    #[test]
    fn parses_all_app_macos_shortcut_bindings() {
        let cmd = NSEventModifierFlags::Command;
        let shift = NSEventModifierFlags::Shift;
        let opt = NSEventModifierFlags::Option;
        for (binding, expected_key, expected_mask) in [
            ("CmdOrCtrl+Q", "q", cmd),
            ("CmdOrCtrl+/", "/", cmd),
            ("CmdOrCtrl+N", "n", cmd),
            ("CmdOrCtrl+Shift+N", "N", cmd | shift),
            ("CmdOrCtrl+O", "o", cmd),
            ("CmdOrCtrl+Shift+I", "I", cmd | shift),
            ("CmdOrCtrl+Shift+T", "T", cmd | shift),
            ("CmdOrCtrl+=", "=", cmd),
            ("CmdOrCtrl+-", "-", cmd),
            ("CmdOrCtrl+0", "0", cmd),
            ("CmdOrCtrl+\\", "\\", cmd),
            ("CmdOrCtrl+J", "j", cmd),
            ("CmdOrCtrl+Alt+I", "i", cmd | opt),
            ("CmdOrCtrl+Z", "z", cmd),
            ("CmdOrCtrl+Shift+Z", "Z", cmd | shift),
            ("CmdOrCtrl+A", "a", cmd),
            ("CmdOrCtrl+Shift+R", "R", cmd | shift),
            ("CmdOrCtrl+Shift+F", "F", cmd | shift),
            ("CmdOrCtrl+K", "k", cmd),
            ("CmdOrCtrl+1", "1", cmd),
            ("CmdOrCtrl+5", "5", cmd),
        ] {
            let (key, mask) = parse_macos_shortcut(binding)
                .unwrap_or_else(|| panic!("expected valid binding: {binding}"));
            assert_eq!(key, expected_key, "{binding}");
            assert_eq!(mask, expected_mask, "{binding}");
        }
    }
}
