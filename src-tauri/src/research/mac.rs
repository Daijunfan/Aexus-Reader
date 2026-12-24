use super::{Bytes,WebState};
use anyhow::{anyhow,ensure,Context,Result};
use block2::RcBlock;
use objc2::rc::Retained;
use objc2::AnyThread;
use objc2_app_kit::{NSApplication,NSBitmapImageFileType,NSBitmapImageRep,NSEvent,NSEventModifierFlags as Flags,NSEventType,NSImage,NSWindow};
use objc2_foundation::{NSAttributedString,NSData,NSDictionary,NSError,NSNumber,NSPoint,NSProcessInfo,NSRect,NSString};
use objc2_web_kit::{WKSnapshotConfiguration,WKWebView};
use serde_json::{json,Value};
use std::ffi::c_void;
use std::time::Duration;
use wry::{WebView,WebViewExtMacOS};

#[derive(serde::Deserialize)]
#[serde(tag = "command", content = "args", rename_all_fields = "camelCase", deny_unknown_fields)]
enum Input {
    #[serde(rename = "app.drag")]
    Drag { from_x: f64, from_y: f64, to_x: f64, to_y: f64, steps: u16, duration_ms: u64 },
    #[serde(rename = "app.wheel")]
    Wheel { dx: f64, dy: f64, x: Option<f64>, y: Option<f64>, precise: bool },
    #[serde(rename = "app.key")]
    Key { key: String, shift: bool, meta: bool, ctrl: bool, alt: bool },
}

pub(crate) fn headless_input<R: tauri::Runtime>(
    host: &tauri::WebviewWindow<R>,
    request: &aexus_core::presentation::ControlRequest,
) -> Result<()> {
    let input: Input = serde_json::from_value(json!({"command": request.command, "args": request.args}))?;
    match input {
        Input::Drag { from_x, from_y, to_x, to_y, steps, duration_ms } => {
            ensure!((1..=240).contains(&steps) && duration_ms <= 5000,
                "drag requires 1..240 steps and at most 5000 ms");
            dispatch(host, move |view, window| {
                point(view, to_x, to_y)?;
                mouse(view, window, NSEventType::LeftMouseDown, from_x, from_y)
            })?;
            let start = std::time::Instant::now();
            let moves = (1..=steps).try_for_each(|step| {
                let fraction = f64::from(step) / f64::from(steps);
                let delay = Duration::from_millis(duration_ms).mul_f64(fraction);
                std::thread::sleep(delay.saturating_sub(start.elapsed()));
                let x = from_x + (to_x - from_x) * fraction;
                let y = from_y + (to_y - from_y) * fraction;
                dispatch(host, move |view, window| mouse(view, window, NSEventType::LeftMouseDragged, x, y))
            });
            let release = dispatch(host, move |view, window| mouse(view, window, NSEventType::LeftMouseUp, to_x, to_y));
            moves.and(release)
        }
        Input::Wheel { dx, dy, x, y, precise } => dispatch(host, move |view, _| {
            let bounds = view.bounds().size;
            let target = match (x, y) {
                (Some(x), Some(y)) => point(view, x, y)?,
                (None, None) => point(view, bounds.width / 2., bounds.height / 2.)?,
                _ => anyhow::bail!("wheel requires both x and y"),
            };
            wheel(view, target, dx, dy, precise)
        }),
        Input::Key { key, shift, meta, ctrl, alt } => dispatch(host, move |view, window| {
            let mut flags = Flags::empty();
            flags.set(Flags::Shift, shift);
            flags.set(Flags::Command, meta);
            flags.set(Flags::Control, ctrl);
            flags.set(Flags::Option, alt);
            press_key(view, window, &key, flags)
        }),
    }
}

fn dispatch<R: tauri::Runtime>(
    host: &tauri::WebviewWindow<R>,
    action: impl FnOnce(&WKWebView, &NSWindow) -> Result<()> + Send + 'static,
) -> Result<()> {
    let (tx, rx) = std::sync::mpsc::channel();
    host.with_webview(move |native| {
        let result = (|| {
            let view = unsafe { native.inner().cast::<WKWebView>().as_ref() }.context("missing WKWebView")?;
            let window = view.window().context("missing headless window")?;
            ensure!(!window.isVisible() && !window.isKeyWindow(), "input requires a hidden window");
            action(view, &window)
        })();
        let _ = tx.send(result);
    })?;
    rx.recv_timeout(Duration::from_secs(3)).context("headless input timed out")?
}

fn point(view: &WKWebView, x: f64, y: f64) -> Result<NSPoint> {
    let size = view.bounds().size;
    ensure!((0.0..size.width).contains(&x) && (0.0..=size.height).contains(&y),
        "coordinates outside webview {}x{}", size.width, size.height);
    let local = NSPoint::new(x, if view.isFlipped() { size.height - y } else { y });
    Ok(view.convertPoint_toView(local, None))
}

fn mouse(view: &WKWebView, window: &NSWindow, kind: NSEventType, x: f64, y: f64) -> Result<()> {
    let event = NSEvent::mouseEventWithType_location_modifierFlags_timestamp_windowNumber_context_eventNumber_clickCount_pressure(
        kind, point(view, x, y)?, Flags::empty(), NSProcessInfo::processInfo().systemUptime(),
        window.windowNumber(), None, 0, 1, if kind == NSEventType::LeftMouseUp { 0. } else { 1. },
    ).context("cannot create mouse event")?;
    match kind {
        NSEventType::LeftMouseDown => view.mouseDown(&event),
        NSEventType::LeftMouseDragged => view.mouseDragged(&event),
        _ => view.mouseUp(&event),
    }
    Ok(())
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGEventCreateScrollWheelEvent2(source: *const c_void, units: u32, count: u32, dy: i32, dx: i32, dz: i32) -> *mut c_void;
    fn CGEventSetFlags(event: *mut c_void, flags: u64);
    fn CGEventSetLocation(event: *mut c_void, point: NSPoint);
    fn CGEventSetTimestamp(event: *mut c_void, timestamp: u64);
    fn CGMainDisplayID() -> u32;
    fn CGDisplayBounds(display: u32) -> NSRect;
    fn CFRelease(value: *const c_void);
}

fn wheel(view: &WKWebView, target: NSPoint, dx: f64, dy: f64, precise: bool) -> Result<()> {
    ensure!(dx.abs() <= 100_000. && dy.abs() <= 100_000. && (dx.round() != 0. || dy.round() != 0.),
        "wheel requires a non-zero delta up to 100000");
    let event: Option<Retained<NSEvent>> = unsafe {
        let cg = CGEventCreateScrollWheelEvent2(std::ptr::null(), u32::from(!precise), 2,
            -dy.round() as i32, -dx.round() as i32, 0);
        ensure!(!cg.is_null(), "cannot create scroll wheel event");
        let height = CGDisplayBounds(CGMainDisplayID()).size.height;
        // A detached NSEvent has no associated NSWindow. WebKit reads locationInWindow directly.
        CGEventSetLocation(cg, NSPoint::new(target.x, height - target.y));
        CGEventSetFlags(cg, 0);
        CGEventSetTimestamp(cg, (NSProcessInfo::processInfo().systemUptime() * 1e9) as u64);
        let event = objc2::msg_send![objc2::class!(NSEvent), eventWithCGEvent: cg];
        CFRelease(cg);
        event
    };
    let event = event.context("cannot convert scroll wheel event")?;
    view.scrollWheel(&event);
    Ok(())
}

fn press_key(view: &WKWebView, window: &NSWindow, key: &str, mut flags: Flags) -> Result<()> {
    let (code, ch) = match key.to_ascii_lowercase().as_str() {
        "arrowleft" => (123, '\u{f702}'),
        "arrowright" => (124, '\u{f703}'),
        "arrowup" => (126, '\u{f700}'),
        "arrowdown" => (125, '\u{f701}'),
        "pageup" => (116, '\u{f72c}'),
        "pagedown" => (121, '\u{f72d}'),
        "home" => (115, '\u{f729}'),
        "end" => (119, '\u{f72b}'),
        "space" | " " => (49, ' '),
        "escape" => (53, '\u{1b}'),
        "enter" => (36, '\r'),
        "tab" => (48, '\t'),
        "backspace" => (51, '\u{7f}'),
        printable => {
            // ANSI virtual key codes from HIToolbox/Events.h, indexed by scan code.
            const ANSI: &str = "asdfhgzxcv bqwerty123465=97-80]ou[ip lj'k;\\,/nm.  `";
            ensure!(printable.len() == 1, "unsupported key: {key}");
            let code = ANSI.find(printable).context("unsupported ANSI key")?;
            (code as u16, printable.as_bytes()[0] as char)
        }
    };
    flags.set(Flags::Function, code >= 115);
    flags.set(Flags::NumericPad, code >= 123);
    let chars = if flags.contains(Flags::Shift) {
        match ch {
            '=' => '+',
            '-' => '_',
            other => other.to_ascii_uppercase(),
        }
    } else {
        ch
    };
    let text = NSString::from_str(&chars.to_string());
    let plain = NSString::from_str(&ch.to_string());
    ensure!(window.makeFirstResponder(Some(view)), "webview could not accept keyboard focus");
    for kind in [NSEventType::KeyDown, NSEventType::KeyUp] {
        let event = NSEvent::keyEventWithType_location_modifierFlags_timestamp_windowNumber_context_characters_charactersIgnoringModifiers_isARepeat_keyCode(
            kind, NSPoint::new(0., 0.), flags, NSProcessInfo::processInfo().systemUptime(),
            window.windowNumber(), None, &text, &plain, false, code,
        ).context("cannot create keyboard event")?;
        if kind == NSEventType::KeyDown {
            view.keyDown(&event);
        } else {
            view.keyUp(&event);
        }
    }
    Ok(())
}

pub(super) fn stop(view:&WebView)->Result<()> {unsafe{view.webview().stopLoading()};Ok(())}
pub(super) fn status(view:&WebView,state:&mut WebState)->Result<()> {
    let wk=view.webview();
    unsafe {
        let native_loading=wk.isLoading();
        if state.loading && !native_loading && !state.loaded && state.error.is_none() && state.requested_at.is_some_and(|t|t.elapsed().as_millis()>500) {
            state.error=Some("WebKit 未能载入此网页，请检查地址后重试".into());
        }
        state.loading=native_loading || (state.loading && !state.loaded && state.error.is_none());
        if let Some(title)=wk.title(){state.title=title.to_string();}
    }
    Ok(())
}

fn native_error(err:*mut NSError)->anyhow::Error {
    unsafe{err.as_ref()}.map(|e|anyhow!("{}",e.localizedDescription())).unwrap_or_else(||anyhow!("WebKit 未返回内容"))
}

pub(super) fn pdf(view:&WebView,tx:Bytes)->Result<()> {
    let callback=RcBlock::new(move |data:*mut NSData,error:*mut NSError|{
        let output=unsafe{data.as_ref()}.map(|d|d.to_vec()).ok_or_else(||native_error(error));
        let _=tx.send(output);
    });
    unsafe {view.webview().createPDFWithConfiguration_completionHandler(None,&callback)};
    Ok(())
}

pub(super) fn capture(native:tauri::webview::PlatformWebview,width_points:Option<f64>,tx:Bytes)->Result<()> {
    // Tauri guarantees that the callback runs on the UI thread with a live WKWebView.
    let wk=unsafe{native.inner().cast::<WKWebView>().as_ref()}.context("缺少 WKWebView")?;
    let callback=RcBlock::new(move |image:*mut NSImage,error:*mut NSError|{
        let output=(|| -> Result<Vec<u8>> {
            let image=unsafe{image.as_ref()}.ok_or_else(||native_error(error))?;
            let tiff=image.TIFFRepresentation().context("无法读取窗口位图")?;
            let rep=NSBitmapImageRep::imageRepWithData(&tiff).context("无效的窗口位图")?;
            let png=unsafe{rep.representationUsingType_properties(NSBitmapImageFileType::PNG,&NSDictionary::new())}
                .context("PNG 编码失败")?;
            Ok(png.to_vec())
        })();
        let _=tx.send(output);
    });
    let config=if let Some(width)=width_points {
        let marker=objc2::MainThreadMarker::new().context("snapshot must run on the AppKit thread")?;
        let config=unsafe{WKSnapshotConfiguration::new(marker)};
        unsafe {
            config.setSnapshotWidth(Some(&NSNumber::numberWithDouble(width)));
            config.setAfterScreenUpdates(true);
        }
        Some(config)
    }else{None};
    unsafe{wk.takeSnapshotWithConfiguration_completionHandler(config.as_deref(),&callback)};
    Ok(())
}

pub(super) fn present_definition(native: tauri::webview::PlatformWebview, term: &str) -> Result<()> {
    let marker = objc2::MainThreadMarker::new().context("系统词典需要在 AppKit 主线程运行")?;
    // The live WKWebView is borrowed only for Tauri's main-thread callback.
    let webview = unsafe { native.inner().cast::<WKWebView>().as_ref() }.context("阅读视图已关闭")?;
    let window = webview.window().context("阅读窗口已关闭")?;
    let app = NSApplication::sharedApplication(marker);
    anyhow::ensure!(app.isActive() && window.isVisible() && window.isKeyWindow(), "系统词典需要前台阅读窗口");
    let content = window.contentView().context("阅读窗口没有内容视图")?;
    let mouse = window.convertPointFromScreen(NSEvent::mouseLocation());
    let anchor = content.convertPoint_fromView(mouse, None);
    let attributed = NSAttributedString::initWithString(NSAttributedString::alloc(), &NSString::from_str(term));
    content.showDefinitionForAttributedString_atPoint(Some(&attributed), anchor);
    Ok(())
}

#[repr(C)]
struct CFRange {location:isize,length:isize}
#[link(name="CoreServices",kind="framework")]
unsafe extern "C" {
    fn DCSCopyTextDefinition(dictionary:*const std::ffi::c_void,term:*const NSString,range:CFRange)->*mut NSString;
}
pub(super) fn dictionary(term: &str) -> Value {
    objc2::rc::autoreleasepool(|_| {
        let range = CFRange { location: 0, length: term.encode_utf16().count() as isize };
        let word = NSString::from_str(term);
        // The Copy rule transfers a retained, toll-free-bridged CFString to this worker.
        let result = unsafe {
            Retained::from_raw(DCSCopyTextDefinition(std::ptr::null(), &*word, range))
        };
        json!({"available":true,"definition":result.map(|s|s.to_string())})
    })
}
