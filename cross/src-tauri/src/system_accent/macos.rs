use super::{Signal, SystemAccentColor};
use block2::StackBlock;
use objc2::rc::Retained;
use objc2::{define_class, msg_send, DefinedClass, MainThreadMarker, MainThreadOnly};
use objc2_app_kit::{
    NSAppearanceCustomization, NSColor, NSColorSpace, NSView, NSWindow,
};
use objc2_foundation::{NSPoint, NSRect};
use std::{cell::Cell, sync::Weak};
use tauri::{Runtime, WebviewWindow};

define_class!(
    #[unsafe(super(NSView))]
    #[thread_kind = MainThreadOnly]
    #[name = "AexusReaderSystemAccentObserver"]
    #[ivars = Weak<Signal>]
    struct AccentObserver;

    impl AccentObserver {
        #[unsafe(method(viewDidChangeEffectiveAppearance))]
        fn appearance_did_change(&self) {
            // AppKit has updated the inherited appearance before this callback.
            unsafe { let _: () = msg_send![super(self), viewDidChangeEffectiveAppearance]; }
            if let Some(signal) = self.ivars().upgrade().filter(|signal| signal.is_alive()) {
                signal.invalidate();
            }
        }

        #[unsafe(method_id(hitTest:))]
        fn hit_test(&self, _point: NSPoint) -> Option<Retained<NSView>> {
            None
        }
    }
);

fn native_window<R: Runtime>(
    window: &WebviewWindow<R>,
    _mtm: MainThreadMarker,
) -> Option<Retained<NSWindow>> {
    let pointer = window.ns_window().ok()?.cast::<NSWindow>();
    // The common service admits Wry before this call; retain its actual native
    // window only for this main-thread operation, never by a later label lookup.
    unsafe { Retained::retain(pointer) }
}

/// Resolve the dynamic accent under the original window's drawing appearance.
pub(super) fn read<R: Runtime>(window: &WebviewWindow<R>) -> Option<SystemAccentColor> {
    let native = native_window(window, MainThreadMarker::new()?)?;
    let result = Cell::new(None);
    let resolve = StackBlock::new(|| {
        let Some(color) = NSColor::controlAccentColor()
            .colorUsingColorSpace(&NSColorSpace::sRGBColorSpace())
        else {
            return;
        };
        let components = [
            color.redComponent(),
            color.greenComponent(),
            color.blueComponent(),
            color.alphaComponent(),
        ];
        if components.iter().all(|component| component.is_finite()) {
            let [r, g, b, a] = components.map(|component| component.clamp(0.0, 1.0));
            result.set(Some(SystemAccentColor { r, g, b, a }));
        }
    });
    native.effectiveAppearance().performAsCurrentDrawingAppearance(&resolve);
    result.get()
}

/// The content view owns this noninteractive observer. It owns only a weak
/// signal, so window teardown releases it without a notification token or cycle.
pub(super) fn observe<R: Runtime>(
    window: &WebviewWindow<R>,
    signal: Weak<Signal>,
) -> Result<(), String> {
    let mtm = MainThreadMarker::new().ok_or("System accent observation requires the AppKit thread")?;
    if !signal.upgrade().is_some_and(|signal| signal.is_alive()) {
        return Err("System accent observation is inactive".into());
    }
    let native = native_window(window, mtm).ok_or("Native window is unavailable")?;
    let content = native.contentView().ok_or("Native content view is unavailable")?;
    // Snapshot before removing stale views; AppKit owns the original child array.
    for subview in content.subviews().to_vec() {
        let Some(observer) = subview.downcast_ref::<AccentObserver>() else {
            continue;
        };
        if Weak::ptr_eq(observer.ivars(), &signal) {
            return Ok(());
        }
        if observer.ivars().upgrade().is_some_and(|signal| signal.is_alive()) {
            return Err("Native window already has an active system accent observer".into());
        }
        observer.removeFromSuperview();
    }
    let allocated = AccentObserver::alloc(mtm).set_ivars(signal);
    let observer: Retained<AccentObserver> =
        unsafe { msg_send![super(allocated), initWithFrame: NSRect::ZERO] };
    content.addSubview(&observer);
    Ok(())
}
