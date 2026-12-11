use super::{Signal, SystemAccentColor};
use std::{
    marker::PhantomData,
    panic::{catch_unwind, AssertUnwindSafe},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Weak,
    },
};
use tauri::{Runtime, WebviewWindow};
use windows::{
    UI::ViewManagement::{UIColorType, UISettings},
    Win32::{
        Foundation::{HWND, LPARAM, LRESULT, WPARAM},
        System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_MULTITHREADED},
        UI::{
            Shell::{DefSubclassProc, GetWindowSubclass, RemoveWindowSubclass, SetWindowSubclass},
            WindowsAndMessaging::{WM_NCDESTROY, WM_SETTINGCHANGE, WM_SYSCOLORCHANGE},
        },
    },
};

// This address, together with accent_changed, identifies our one hook per HWND.
static SUBCLASS_KEY: u8 = 0;

struct WinRtApartment(PhantomData<*mut ()>);

impl WinRtApartment {
    fn new() -> Option<Self> {
        // SAFETY: the guard stays on this blocking thread, including for S_FALSE.
        unsafe { RoInitialize(RO_INIT_MULTITHREADED) }.ok()?;
        Some(Self(PhantomData))
    }
}

impl Drop for WinRtApartment {
    fn drop(&mut self) {
        // SAFETY: the !Send guard balances successful initialization on this thread.
        unsafe { RoUninitialize() };
    }
}

/// The caller runs the entire query on a blocking thread, without an intervening await.
pub(super) fn read() -> Option<SystemAccentColor> {
    let _apartment = WinRtApartment::new()?;
    let settings = UISettings::new().ok()?;
    let color = settings.GetColorValue(UIColorType::Accent).ok()?;
    // settings is dropped before the apartment; no WinRT object leaves this query.
    Some(SystemAccentColor {
        r: f64::from(color.R) / 255.0,
        g: f64::from(color.G) / 255.0,
        b: f64::from(color.B) / 255.0,
        a: f64::from(color.A) / 255.0,
    })
}

struct Observer {
    signal: Weak<Signal>,
    registered: AtomicBool,
}

/// SAFETY: data must be our live registration's Arc::into_raw pointer.
/// Called only on the owning HWND thread, before that registration is removed.
unsafe fn retain_observer(data: usize) -> Option<Arc<Observer>> {
    let pointer = data as *const Observer;
    if pointer.is_null() {
        return None;
    }
    // A local Arc protects a callback against reentrant destruction or replacement.
    unsafe {
        Arc::increment_strong_count(pointer);
        Some(Arc::from_raw(pointer))
    }
}

/// Called on the original HWND thread. The common layer excludes MockRuntime.
pub(super) fn observe<R: Runtime>(
    window: &WebviewWindow<R>, signal: Weak<Signal>,
) -> Result<(), String> {
    if !signal.upgrade().is_some_and(|signal| signal.is_alive()) {
        return Err("The system accent observer is no longer available".into());
    }
    let native = window.hwnd().map_err(|error| error.to_string())?;
    let hwnd = HWND(native.0);
    let id = std::ptr::addr_of!(SUBCLASS_KEY) as usize;
    let mut data = 0;
    // SAFETY: this callback/id pair is private, and setup runs on the HWND thread.
    if unsafe { GetWindowSubclass(hwnd, Some(accent_changed), id, Some(&mut data)) }.as_bool() {
        let existing = unsafe { retain_observer(data) }
            .ok_or_else(|| "The system accent observer has no native context".to_owned())?;
        if !existing.registered.load(Ordering::Acquire) {
            return Err("The system accent observer is closing".into());
        }
        if Weak::ptr_eq(&existing.signal, &signal) {
            return Ok(());
        }
        if existing.signal.upgrade().is_some_and(|signal| signal.is_alive()) {
            return Err("The native window already has a system accent observer".into());
        }
        // Only an expired/stopped owner may be replaced; never steal a live owner.
        if !unsafe { RemoveWindowSubclass(hwnd, Some(accent_changed), id) }.as_bool() {
            return Err("Could not remove the previous system accent observer".into());
        }
        if existing.registered.swap(false, Ordering::AcqRel) {
            // SAFETY: removal succeeded; return exactly the native registration's Arc.
            unsafe { drop(Arc::from_raw(data as *const Observer)) };
        }
    }
    let context = Arc::new(Observer { signal, registered: AtomicBool::new(true) });
    let pointer = Arc::into_raw(context);
    // SAFETY: the native registration owns this Arc until removal/WM_NCDESTROY.
    if unsafe { SetWindowSubclass(hwnd, Some(accent_changed), id, pointer as usize) }.as_bool() {
        Ok(())
    } else {
        // SAFETY: failed installation never acquired ownership of the supplied Arc.
        unsafe { drop(Arc::from_raw(pointer)) };
        Err("Could not observe changes to the system accent color".into())
    }
}

unsafe extern "system" fn accent_changed(
    hwnd: HWND, message: u32, wparam: WPARAM, lparam: LPARAM, id: usize, data: usize,
) -> LRESULT {
    // SAFETY: Windows supplies the context installed for this callback/id pair.
    let Some(context) = (unsafe { retain_observer(data) }) else {
        return unsafe { DefSubclassProc(hwnd, message, wparam, lparam) };
    };
    // Never unwind across the native callback boundary. Color queries run elsewhere.
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if let Some(signal) = context.signal.upgrade() {
            if message == WM_NCDESTROY {
                signal.stop();
            } else if matches!(message, WM_SETTINGCHANGE | WM_SYSCOLORCHANGE)
                && signal.is_alive()
            {
                signal.invalidate();
            }
        }
    }));
    let closing = message == WM_NCDESTROY;
    // Never remove a replacement registration installed during reentrant handling.
    // SAFETY: all subclass operations remain on this HWND's owning thread.
    let removed = closing && context.registered.load(Ordering::Acquire)
        && registration_matches(hwnd, id, data)
        && unsafe { RemoveWindowSubclass(hwnd, Some(accent_changed), id) }.as_bool();
    // Preserve every message for Tao and the remaining native subclass chain.
    let result = unsafe { DefSubclassProc(hwnd, message, wparam, lparam) };
    // Removal failure may leave refData reachable to an upstream subclass's next
    // reentrant message. Retain it unless the original registration is now absent.
    let detached = closing && (removed || !registration_matches(hwnd, id, data));
    if detached && context.registered.swap(false, Ordering::AcqRel) {
        // SAFETY: the original native registration is gone, and this is its sole
        // release. The temporary callback Arc still protects the current handler.
        unsafe { drop(Arc::from_raw(data as *const Observer)) };
    }
    result
}

fn registration_matches(hwnd: HWND, id: usize, data: usize) -> bool {
    let mut current = 0;
    // SAFETY: called on the HWND thread for our private callback/id pair.
    unsafe { GetWindowSubclass(hwnd, Some(accent_changed), id, Some(&mut current)) }.as_bool()
        && current == data
}
