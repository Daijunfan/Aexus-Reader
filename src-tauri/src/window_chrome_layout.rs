use anyhow::{Context, Result};
use objc2::ffi::{
    objc_getAssociatedObject, objc_setAssociatedObject, OBJC_ASSOCIATION_RETAIN_NONATOMIC,
};
use objc2::rc::Retained;
use objc2::runtime::AnyObject;
use objc2::{define_class, msg_send, sel, ClassType, MainThreadMarker, MainThreadOnly};
use objc2_app_kit::{
    NSPanel, NSWindow, NSWindowButton, NSWindowDidExitFullScreenNotification,
    NSWindowDidResizeNotification, NSWindowStyleMask, NSWindowWillCloseNotification,
};
use objc2_foundation::{
    NSNotification, NSNotificationCenter, NSObject, NSObjectNSDelayedPerforming, NSObjectProtocol,
    NSPoint,
};
use std::{any::TypeId, ptr};
use tauri::{Runtime, WebviewWindow};

// This address identifies our own association independently of other AppKit clients.
static OBSERVER_KEY: u8 = 0;

fn align(window: &NSWindow) {
    let style = window.styleMask();
    if !style.contains(NSWindowStyleMask::Titled)
        || style.contains(NSWindowStyleMask::FullScreen)
        || window.isKindOfClass(NSPanel::class())
    {
        return;
    }

    // ReaderUnifiedWindowChromeConfigurator.alignTrafficLights in the shipping Mac app.
    for (kind, center_x) in [
        (NSWindowButton::CloseButton, 20.0),
        (NSWindowButton::MiniaturizeButton, 40.0),
        (NSWindowButton::ZoomButton, 60.0),
    ] {
        let Some(button) = window.standardWindowButton(kind) else {
            continue;
        };
        // The button and its current superview are both retained on the AppKit thread.
        let Some(parent) = (unsafe { button.superview() }) else {
            continue;
        };
        let frame = button.frame();
        if frame.size.width <= 0.0 || frame.size.height <= 0.0 {
            continue;
        }
        let x = (center_x - frame.size.width * 0.5).round();
        let center_y = if parent.isFlipped() {
            16.0
        } else {
            parent.bounds().size.height - 16.0
        };
        let y = (center_y - frame.size.height * 0.5).round();
        if x >= 0.0
            && y >= 0.0
            && ((frame.origin.x - x).abs() > 0.5 || (frame.origin.y - y).abs() > 0.5)
        {
            button.setFrameOrigin(NSPoint::new(x, y));
        }
    }
}

define_class!(
    #[unsafe(super(NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "AexusReaderNativeWindowLayoutObserver"]
    struct LayoutObserver;

    impl LayoutObserver {
        #[unsafe(method(aexusLayoutDidChange:))]
        fn layout_did_change(&self, notification: &NSNotification) {
            let Some(object) = notification.object() else {return;};
            if let Some(window) = object.downcast_ref::<NSWindow>() {
                self.refresh(window);
            }
        }

        #[unsafe(method(aexusAlignWindow:))]
        fn align_window(&self, window:&NSWindow) {
            align(window);
        }

        #[unsafe(method(aexusLayoutWillClose:))]
        fn will_close(&self, notification:&NSNotification) {
            if let Some(object) = notification.object() {
                // Never keep a closing window alive for a delayed post-layout pass.
                unsafe { NSObject::cancelPreviousPerformRequestsWithTarget_selector_object(
                    self,sel!(aexusAlignWindow:),Some(&object)); }
            }
        }
    }
);

impl LayoutObserver {
    fn refresh(&self, window: &NSWindow) {
        align(window);
        // Some AppKit configurations finish positioning titlebar controls after posting
        // didResize / didExitFullScreen. Reapply after that layout turn, coalescing live resize.
        let target = sel!(aexusAlignWindow:);
        unsafe {
            NSObject::cancelPreviousPerformRequestsWithTarget_selector_object(
                self,
                target,
                Some(window),
            );
            self.performSelector_withObject_afterDelay(target, Some(window), 0.0);
        }
    }
}

/// Called during desktop setup, after the production main WebviewWindow has been created.
/// The NSWindow retains this observer, which never retains the window between layout events.
/// Foundation uses a zeroing reference for selector observers on supported macOS releases.
pub(crate) fn install<R: Runtime>(window: &WebviewWindow<R>) -> Result<()> {
    // Wry supplies a genuine NSWindow. Tauri's unit-test MockRuntime supplies a dummy raw handle.
    if window.label() != "main" || TypeId::of::<R>() != TypeId::of::<tauri::Wry>() {
        return Ok(());
    }
    let mtm = MainThreadMarker::new().context("install window layout on the main AppKit thread")?;
    let pointer = window.ns_window()?.cast::<NSWindow>();
    let native = unsafe { pointer.as_ref() }.context("main window has no AppKit handle")?;
    let key = ptr::addr_of!(OBSERVER_KEY).cast();
    let object = pointer.cast::<AnyObject>();
    // A repeat setup for this same native window is idempotent, while a replacement
    // window receives its own observer and never shares notification registrations.
    if !unsafe { objc_getAssociatedObject(object, key) }.is_null() {
        align(native);
        return Ok(());
    }
    let observer: Retained<LayoutObserver> = unsafe { msg_send![LayoutObserver::alloc(mtm), init] };
    let center = NSNotificationCenter::defaultCenter();
    unsafe {
        objc_setAssociatedObject(
            object,
            key,
            Retained::as_ptr(&observer).cast::<AnyObject>().cast_mut(),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC,
        );
        for name in [
            NSWindowDidResizeNotification,
            NSWindowDidExitFullScreenNotification,
        ] {
            center.addObserver_selector_name_object(
                &observer,
                sel!(aexusLayoutDidChange:),
                Some(name),
                Some(native),
            );
        }
        center.addObserver_selector_name_object(
            &observer,
            sel!(aexusLayoutWillClose:),
            Some(NSWindowWillCloseNotification),
            Some(native),
        );
    }
    observer.refresh(native);
    Ok(())
}
