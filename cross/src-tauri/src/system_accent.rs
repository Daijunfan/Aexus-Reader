use serde::Serialize;
use std::{
    any::TypeId,
    sync::{atomic::{AtomicBool, Ordering}, Arc, Mutex, Weak},
};
use tauri::{Emitter, EventTarget, Manager, Resource, ResourceTable, Runtime, Webview, WebviewWindow, Window, WindowEvent};

#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "windows")]
mod windows;

const INVALIDATED: &str = "aexus://system-accent-invalidated";

#[derive(Clone, Copy, Serialize)]
pub(crate) struct SystemAccentColor {
    pub(super) r: f64,
    pub(super) g: f64,
    pub(super) b: f64,
    pub(super) a: f64,
}

type Notifier = Arc<dyn Fn() + Send + Sync>;

struct Signal {
    alive: AtomicBool,
    notifier: Mutex<Option<Notifier>>,
}

impl Signal {
    fn new(notifier: Option<Notifier>) -> Self {
        Self { alive: AtomicBool::new(notifier.is_some()), notifier: Mutex::new(notifier) }
    }

    fn is_alive(&self) -> bool {
        self.alive.load(Ordering::Acquire)
    }

    fn invalidate(&self) {
        if !self.is_alive() { return; }
        let notifier = self.notifier.lock().unwrap_or_else(|e| e.into_inner()).clone();
        // Emission may reenter Rust listeners. Never hold the notifier lock across it.
        // A late empty notification may request a fresh read; it never carries old color.
        if let Some(notify) = notifier {
            // A synchronous listener must not unwind into the native appearance callback.
            let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| notify()));
        }
    }

    fn stop(&self) {
        self.alive.store(false, Ordering::Release);
        let notifier = self.notifier.lock().unwrap_or_else(|e| e.into_inner()).take();
        drop(notifier);
    }
}

impl Resource for Signal {
    fn close(self: Arc<Self>) { self.stop(); }
}

impl Drop for Signal {
    fn drop(&mut self) { self.stop(); }
}

#[derive(Default)]
struct Registry {
    closed: bool,
    signals: Vec<Weak<Signal>>,
}

#[derive(Default)]
pub(crate) struct SystemAccentObservers(Mutex<Registry>);

impl SystemAccentObservers {
    fn capture<R: Runtime>(&self, caller: &WebviewWindow<R>) -> Option<Arc<Signal>> {
        let mut registry = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if registry.closed { return None; }
        let webview: &Webview<R> = caller.as_ref();
        let original = webview.window();
        let mut table = original.resources_table();
        if let Some(signal) = find_signal(&table) {
            return signal.is_alive().then_some(signal);
        }
        let app = caller.app_handle().clone();
        let target = EventTarget::webview_window(caller.label());
        let signal = Arc::new(Signal::new(Some(Arc::new(move || {
            let _ = app.emit_to(target.clone(), INVALIDATED, ());
        }))));
        table.add_arc(Arc::clone(&signal));
        registry.signals.retain(|signal| signal.strong_count() != 0);
        registry.signals.push(Arc::downgrade(&signal));
        Some(signal)
    }

    pub(crate) fn shutdown(&self) {
        let signals = {
            let mut registry = self.0.lock().unwrap_or_else(|e| e.into_inner());
            registry.closed = true;
            std::mem::take(&mut registry.signals)
        };
        for signal in signals.into_iter().filter_map(|signal| signal.upgrade()) {
            signal.stop();
        }
    }
}

fn find_signal(table: &ResourceTable) -> Option<Arc<Signal>> {
    table.names().find_map(|(id, _)| table.get::<Signal>(id).ok())
}

pub(crate) fn on_window_event<R: Runtime>(window: &Window<R>, event: &WindowEvent) {
    if !matches!(event, WindowEvent::Destroyed) { return; }
    let signal = {
        let mut table = window.resources_table();
        match find_signal(&table) {
            Some(signal) => signal,
            None => {
                // A delayed first command must not revive a destroyed resource instance.
                let signal = Arc::new(Signal::new(None));
                table.add_arc(Arc::clone(&signal));
                signal
            }
        }
    };
    signal.stop();
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
async fn on_main<R: Runtime, T: Send + 'static>(
    window: &WebviewWindow<R>, action: impl FnOnce(WebviewWindow<R>) -> T + Send + 'static,
) -> Option<T> {
    let original = window.clone();
    let (send, receive) = tokio::sync::oneshot::channel();
    window.run_on_main_thread(move || { let _ = send.send(action(original)); }).ok()?;
    receive.await.ok()
}

#[cfg(target_os = "macos")]
async fn native_read<R: Runtime>(window: &WebviewWindow<R>, signal: Arc<Signal>) -> Option<SystemAccentColor> {
    on_main(window, move |original| {
        if !signal.is_alive() { return None; }
        macos::observe(&original, Arc::downgrade(&signal)).ok()?;
        macos::read(&original)
    }).await.flatten()
}

#[cfg(target_os = "windows")]
async fn native_read<R: Runtime>(window: &WebviewWindow<R>, signal: Arc<Signal>) -> Option<SystemAccentColor> {
    let installed = on_main(window, move |original| {
        signal.is_alive() && windows::observe(&original, Arc::downgrade(&signal)).is_ok()
    }).await?;
    if !installed { return None; }
    tauri::async_runtime::spawn_blocking(windows::read).await.ok().flatten()
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
async fn native_read<R: Runtime>(_window: &WebviewWindow<R>, _signal: Arc<Signal>) -> Option<SystemAccentColor> {
    None
}

#[tauri::command]
pub(crate) async fn get_system_accent_color<R: Runtime>(
    window: WebviewWindow<R>,
) -> Option<SystemAccentColor> {
    // MockRuntime exposes dummy native handles; never interpret them as platform objects.
    if TypeId::of::<R>() != TypeId::of::<tauri::Wry>() || !crate::presentation::trusted_main(&window) {
        return None;
    }
    let signal = window.try_state::<SystemAccentObservers>()?.capture(&window)?;
    let color = native_read(&window, Arc::clone(&signal)).await?;
    (signal.is_alive() && crate::presentation::trusted_main(&window)).then_some(color)
}
