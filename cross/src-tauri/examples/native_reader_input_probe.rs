// Manager-only draft. This file has NOT been built or run by the author.
// Temporary macOS Tauri example. AEXUS_PARITY_WEB_PORT must serve the real Vite app.
// Args: FIXTURE_ROOT EXPECTED_DOCUMENT_UUID. Use a NEW isolated DB and webview directory.
// Wait for native-reader-input.ready.json, navigate through the normal isolated CLI,
// then create native-reader-input.arm. Results: native-reader-input.result.json.
// Constructor qualification ONLY. No posting, dispatch, recognizer or in-page mutation.

#[cfg(not(target_os = "macos"))]
fn main() -> anyhow::Result<()> {
    anyhow::bail!("This constructor probe is macOS-only")
}

#[cfg(target_os = "macos")]
fn main() -> anyhow::Result<()> {
    mac::run()
}

#[cfg(target_os = "macos")]
mod mac {
    use aexus_core::AexusDatabase;
    use aexus_reader_desktop_lib::desktop_builder;
    use anyhow::{bail, ensure, Context, Result};
    use objc2::encode::{Encoding, RefEncode};
    use objc2::rc::Retained;
    use objc2::runtime::{AnyObject, Bool};
    use objc2::{class, msg_send, MainThreadMarker};
    use objc2_app_kit::{NSApplication, NSApplicationActivationPolicy, NSEventModifierFlags};
    use objc2_foundation::{NSPoint, NSRect};
    use serde_json::{json, Value};
    use std::ffi::c_void;
    use std::path::PathBuf;
    use std::ptr::{self, NonNull};
    use std::sync::mpsc;
    use std::time::{Duration, Instant};
    use tauri::{Manager, WebviewWindow};

    const READY: &str = "native-reader-input.ready.json";
    const ARM: &str = "native-reader-input.arm";
    const RESULT: &str = "native-reader-input.result.json";
    const SCOPE: &str = "hidden_production_WK_constructor_only_no_dispatch_no_hardware";

    struct Input {
        root: PathBuf,
        document: uuid::Uuid,
        port: std::num::NonZeroU16,
    }

    impl Input {
        fn read() -> Result<Self> {
            let args: Vec<String> = std::env::args().skip(1).collect();
            ensure!(args.len() == 2, "args: FIXTURE_ROOT EXPECTED_DOCUMENT_UUID");
            let root = PathBuf::from(&args[0]).canonicalize().context("isolated fixture root")?;
            let db = root.join("reader.sqlite");
            ensure!(db.is_file() && !db.is_symlink(), "a private fixture reader.sqlite is required");
            for name in [READY, ARM, RESULT, "stop", "webview"] {
                ensure!(!root.join(name).try_exists()?, "not a fresh fixture: {name}");
            }
            let document = uuid::Uuid::parse_str(&args[1]).context("expected document ID")?;
            let port = std::env::var("AEXUS_PARITY_WEB_PORT")
                .context("set AEXUS_PARITY_WEB_PORT to the real frontend server")?
                .parse().context("invalid frontend port")?;
            Ok(Self { root, document, port })
        }
    }

    fn write_json(path: PathBuf, value: &Value) -> Result<()> {
        std::fs::write(path, serde_json::to_vec_pretty(value)?).context("write probe JSON")
    }

    // Available in locked Tauri 2.13.0; no extra JS IPC or native bridge is needed.
    // This function is called only by the background probe thread.
    fn evaluate(main: &WebviewWindow, body: &str) -> Result<Value> {
        let script = format!(
            "(()=>{{try{{return {{ok:true,value:(()=>{{{body}}})()}};}}\
             catch(error){{return {{ok:false,error:String(error),stack:error&&error.stack}};}}}})()"
        );
        let (send, receive) = mpsc::channel();
        main.eval_with_callback(script, move |result| { let _ = send.send(result); })?;
        let raw = receive.recv_timeout(Duration::from_secs(5)).context("JS callback did not complete")?;
        let result: Value = serde_json::from_str(&raw).context("JS callback was not JSON")?;
        ensure!(result["ok"] == true, "JS probe failed: {}", result);
        Ok(result["value"].clone())
    }

    fn check_policy() -> Result<()> {
        let marker = MainThreadMarker::new().context("main AppKit thread required")?;
        let app = NSApplication::sharedApplication(marker);
        if app.activationPolicy() != NSApplicationActivationPolicy::Prohibited {
            let _ = app.setActivationPolicy(NSApplicationActivationPolicy::Prohibited);
        }
        ensure!(app.activationPolicy() == NSApplicationActivationPolicy::Prohibited,
            "AppKit activation is not prohibited");
        Ok(())
    }

    // Public SDK CGEvent.h / CGEventSource.h. Keep +1 Create results scoped
    // to the main-thread callback. No posting or application-event API is linked here.
    #[link(name = "CoreGraphics", kind = "framework")]
    extern "C" {
        fn CGEventSourceCreate(state: i32) -> *mut c_void;
        fn CGEventCreateScrollWheelEvent2(
            source: *mut c_void, units: u32, count: u32, y: i32, x: i32, z: i32,
        ) -> *mut c_void;
        fn CGEventSetFlags(event: *mut c_void, flags: u64);
        fn CGEventGetFlags(event: *mut c_void) -> u64;
        fn CGEventSetTimestamp(event: *mut c_void, time: u64);
        fn CGEventGetTimestamp(event: *mut c_void) -> u64;
        fn CGEventSetLocation(event: *mut c_void, point: NSPoint);
        fn CGEventGetLocation(event: *mut c_void) -> NSPoint;
        fn CGEventGetUnflippedLocation(event: *mut c_void) -> NSPoint;
        fn CGEventSetIntegerValueField(event: *mut c_void, field: u32, value: i64);
        fn CGEventGetIntegerValueField(event: *mut c_void, field: u32) -> i64;
        fn CGEventGetDoubleValueField(event: *mut c_void, field: u32) -> f64;
        fn CGEventGetType(event: *mut c_void) -> u32;
    }

    #[link(name = "CoreFoundation", kind = "framework")]
    extern "C" {
        fn CFRelease(value: *const c_void);
    }

    struct OwnedCF(NonNull<c_void>);
    impl Drop for OwnedCF {
        fn drop(&mut self) {
            // SAFETY: both constructors return a retained non-null CF object.
            unsafe { CFRelease(self.0.as_ptr()) };
        }
    }

    // objc2 checks the Objective-C encoding of +eventWithCGEvent: in debug.
    // CGEventRef is struct __CGEvent*, not an Objective-C id or void*.
    #[repr(C)]
    struct QuartzEvent { _opaque: [u8; 0] }
    // SAFETY: this opaque pointer is only used for Apple's CGEventRef argument.
    unsafe impl RefEncode for QuartzEvent {
        const ENCODING_REF: Encoding = Encoding::Pointer(&Encoding::Struct("__CGEvent", &[]));
    }

    // CGEventTypes.h: 45–76, 188–242, 370–378, 480–484. NSEvent.h: 42, 215–223.
    const PRIVATE_SOURCE: i32 = -1;
    const PIXEL: u32 = 0;
    const SCROLL_WHEEL: u32 = 22;
    const CONTINUOUS: u32 = 88;
    const UNDER_POINTER: u32 = 91;
    const CAN_HANDLE: u32 = 92;
    const SCROLL_PHASE: u32 = 99;
    const LINE_Y: u32 = 11;
    const LINE_X: u32 = 12;
    const FIXED_Y: u32 = 93;
    const FIXED_X: u32 = 94;
    const POINT_Y: u32 = 96;
    const POINT_X: u32 = 97;
    const MOMENTUM_PHASE: u32 = 123;
    const CG_CHANGED: i64 = 2;
    const NS_CHANGED: usize = 4;
    const DY: i32 = 6;
    const EPS: f64 = 1e-6;

    fn xy(p: NSPoint) -> [f64; 2] { [p.x, p.y] }
    fn rect(r: NSRect) -> [f64; 4] { [r.origin.x, r.origin.y, r.size.width, r.size.height] }
    fn distance(a: NSPoint, b: NSPoint) -> f64 { (a.x - b.x).hypot(a.y - b.y) }
    fn finite(v: &Value) -> Result<f64> {
        v.as_f64().filter(|v| v.is_finite()).context("missing finite point or dimension")
    }

    struct Target<'a> {
        window: &'a AnyObject,
        view: &'a AnyObject,
        number: isize,
        local: NSPoint,
        base: NSPoint,
        screen: NSPoint,
        global: NSPoint,
    }

    // No dispatch: read a real factory-created NSEvent and discard it.
    fn construct(target: &Target<'_>, annotate: bool) -> Result<Value> {
        let mut row = json!({
            "variant":if annotate { "B_public_under_pointer_fields" } else { "A_unannotated" },
            "qualified":false
        });
        if annotate && target.number <= 0 {
            row["reason"] = json!("target_window_has_no_positive_number");
            return Ok(row);
        }
        // SAFETY: main thread, SDK-typed CG input and separate retained source/event.
        let source = OwnedCF(NonNull::new(unsafe { CGEventSourceCreate(PRIVATE_SOURCE) })
            .context("CGEventSourceCreate")?);
        let event = OwnedCF(NonNull::new(unsafe {
            CGEventCreateScrollWheelEvent2(source.0.as_ptr(), PIXEL, 2, DY, 0, 0)
        }).context("CGEventCreateScrollWheelEvent2")?);
        let cg = event.0.as_ptr();
        let command = NSEventModifierFlags::Command.0;
        // SAFETY: the created object is typed as a scroll event; only public fields.
        unsafe {
            let process: *mut AnyObject = msg_send![class!(NSProcessInfo), processInfo];
            let uptime: f64 = msg_send![process, systemUptime];
            ensure!(uptime.is_finite() && uptime > 0.0, "invalid system uptime");
            CGEventSetTimestamp(cg, (uptime * 1e9).round() as u64);
            CGEventSetFlags(cg, command as u64);
            CGEventSetLocation(cg, target.global);
            CGEventSetIntegerValueField(cg, CONTINUOUS, 1);
            CGEventSetIntegerValueField(cg, SCROLL_PHASE, CG_CHANGED);
            CGEventSetIntegerValueField(cg, MOMENTUM_PHASE, 0);
            if annotate {
                for field in [UNDER_POINTER, CAN_HANDLE] {
                    CGEventSetIntegerValueField(cg, field, target.number as i64);
                }
            }
            let field = |key| CGEventGetIntegerValueField(cg, key);
            let location = CGEventGetLocation(cg);
            let unflipped = CGEventGetUnflippedLocation(cg);
            let global_error = distance(location, target.global);
            let screen_error = distance(unflipped, target.screen);
            let stamp = CGEventGetTimestamp(cg);
            let cg_type = CGEventGetType(cg);
            let flags = CGEventGetFlags(cg);
            let cg_ok = cg_type == SCROLL_WHEEL && flags == command as u64 && stamp != 0
                && field(CONTINUOUS) == 1 && field(SCROLL_PHASE) == CG_CHANGED
                && field(MOMENTUM_PHASE) == 0 && field(POINT_Y) == i64::from(DY) && field(POINT_X) == 0
                && global_error <= EPS && screen_error <= EPS
                && (!annotate || (field(UNDER_POINTER) == target.number as i64
                    && field(CAN_HANDLE) == target.number as i64));
            row["cg"] = json!({
                "type":cg_type, "timestampNs":stamp, "flags":flags, "continuous":field(CONTINUOUS),
                "scrollPhase":field(SCROLL_PHASE), "momentumPhase":field(MOMENTUM_PHASE),
                "windowUnderPointer":field(UNDER_POINTER), "windowCanHandle":field(CAN_HANDLE),
                "lineDeltaXY":[field(LINE_X),field(LINE_Y)], "pointDeltaXY":[field(POINT_X),field(POINT_Y)],
                "fixedDeltaXY":[CGEventGetDoubleValueField(cg,FIXED_X),CGEventGetDoubleValueField(cg,FIXED_Y)],
                "location":xy(location), "unflipped":xy(unflipped), "globalError":global_error,
                "screenError":screen_error, "readbackMatches":cg_ok
            });
            let ns: Option<Retained<AnyObject>> =
                msg_send![class!(NSEvent), eventWithCGEvent: cg.cast::<QuartzEvent>()];
            let Some(ns) = ns else {
                row["reason"] = json!("no_corresponding_NSEvent");
                return Ok(row);
            };
            let ns = &*ns;
            let kind: usize = msg_send![ns, type];
            row["ns"] = json!({"type":kind});
            if kind != SCROLL_WHEEL as usize {
                row["reason"] = json!("wrong_NSEvent_type");
                return Ok(row);
            }
            let window: *mut AnyObject = msg_send![ns, window];
            let number: isize = msg_send![ns, windowNumber];
            let same_window = ptr::eq(window.cast_const(), target.window);
            let base: NSPoint = msg_send![ns, locationInWindow];
            let modifiers: usize = msg_send![ns, modifierFlags];
            let precise: Bool = msg_send![ns, hasPreciseScrollingDeltas];
            let inverted: Bool = msg_send![ns, isDirectionInvertedFromDevice];
            let phase: usize = msg_send![ns, phase];
            let momentum: usize = msg_send![ns, momentumPhase];
            let dx: f64 = msg_send![ns, scrollingDeltaX];
            let dy: f64 = msg_send![ns, scrollingDeltaY];
            let raw_dx: f64 = msg_send![ns, deltaX];
            let raw_dy: f64 = msg_send![ns, deltaY];
            let timestamp: f64 = msg_send![ns, timestamp];
            let timestamp_error = (timestamp - stamp as f64 / 1e9).abs();
            // Never reinterpret a nil-window event's screen coordinate as a window point.
            let local = same_window.then(|| {
                let p: NSPoint = msg_send![target.view, convertPoint: base, fromView: ptr::null::<AnyObject>()];
                p
            });
            let base_error = same_window.then(|| distance(base, target.base));
            let local_error = local.map(|p| distance(p, target.local));
            let window_ok = same_window && number == target.number && number > 0
                && base_error.is_some_and(|e| e <= EPS)
                && local_error.is_some_and(|e| e <= EPS);
            let fields_ok = modifiers == command && precise.as_bool() && phase == NS_CHANGED
                && momentum == 0 && dx == 0.0 && dy == f64::from(DY) && timestamp_error <= EPS;
            row["ns"] = json!({
                "type":kind, "timestamp":timestamp, "timestampErrorSeconds":timestamp_error,
                "windowIsNil":window.is_null(), "sameWindowPointer":same_window, "windowNumber":number,
                "locationInWindow":xy(base), "convertedLocal":local.map(xy),
                "windowError":base_error, "localError":local_error,
                "modifierFlags":modifiers, "precise":precise.as_bool(), "inverted":inverted.as_bool(),
                "phase":phase, "momentumPhase":momentum, "scrollingDeltaXY":[dx,dy],
                "rawDeltaXY":[raw_dx,raw_dy], "windowAndPointMatch":window_ok, "fieldsMatch":fields_ok
            });
            row["qualified"] = json!(cg_ok && window_ok && fields_ok);
        }
        Ok(row)
    }

    fn native(main: &WebviewWindow, geometry: Option<Value>) -> Result<Value> {
        let (send, receive) = mpsc::channel();
        let original = main.clone();
        main.with_webview(move |platform| {
            let outcome = (|| -> Result<Value> {
                let marker = MainThreadMarker::new().context("AppKit main thread required")?;
                let app = NSApplication::sharedApplication(marker);
                ensure!(app.activationPolicy() == NSApplicationActivationPolicy::Prohibited,
                    "activation policy changed");
                let view_ptr = platform.inner().cast::<AnyObject>();
                let window_ptr = original.ns_window()?.cast::<AnyObject>();
                ensure!(!view_ptr.is_null() && !window_ptr.is_null(), "native view/window unavailable");
                // SAFETY: platform owns both objects for this main-thread callback.
                // Only value snapshots leave it, and no event is dispatched.
                unsafe {
                    let view = &*view_ptr;
                    let window = &*window_ptr;
                    let attached: *mut AnyObject = msg_send![view, window];
                    ensure!(attached == window_ptr, "WKWebView attached to another window");
                    let visible: Bool = msg_send![window, isVisible];
                    let key: Bool = msg_send![window, isKeyWindow];
                    let main_window: Bool = msg_send![window, isMainWindow];
                    ensure!(!visible.as_bool() && !key.as_bool() && !main_window.as_bool(),
                        "expected a hidden, non-key, non-main window");
                    let number: isize = msg_send![window, windowNumber];
                    let frame: NSRect = msg_send![window, frame];
                    let backing: f64 = msg_send![window, backingScaleFactor];
                    let flipped: Bool = msg_send![view, isFlipped];
                    let bounds: NSRect = msg_send![view, bounds];
                    let wk_frame: NSRect = msg_send![view, frame];
                    let page_zoom: f64 = msg_send![view, pageZoom];
                    let magnification: f64 = msg_send![view, magnification];
                    let allows: Bool = msg_send![view, allowsMagnification];
                    let mut result = json!({
                        "activationPolicy":app.activationPolicy().0, "windowVisible":visible.as_bool(),
                        "windowKey":key.as_bool(), "windowMain":main_window.as_bool(),
                        "windowNumber":number, "viewClass":view.class().name().to_string_lossy(),
                        "windowFrame":rect(frame), "backingScaleFactor":backing,
                        "wkFrame":rect(wk_frame), "wkBounds":rect(bounds), "flipped":flipped.as_bool(),
                        "pageZoom":page_zoom, "magnification":magnification,
                        "allowsMagnification":allows.as_bool()
                    });
                    let Some(geometry) = geometry else { return Ok(result); };
                    let x = finite(&geometry["client"][0])?;
                    let y = finite(&geometry["client"][1])?;
                    let width = finite(&geometry["viewport"][0])?;
                    let height = finite(&geometry["viewport"][1])?;
                    let visual = &geometry["visualViewport"];
                    let compatible = page_zoom == 1.0 && magnification == 1.0
                        && visual["scale"].as_f64() == Some(1.0)
                        && visual["offsetLeft"].as_f64() == Some(0.0)
                        && visual["offsetTop"].as_f64() == Some(0.0)
                        && (width - bounds.size.width).abs() <= EPS
                        && (height - bounds.size.height).abs() <= EPS
                        && x > 0.0 && x < width && y > 0.0 && y < height;
                    if !compatible {
                        result["reason"] = json!("unsupported_viewport_geometry");
                        return Ok(result);
                    }
                    let screens: Retained<AnyObject> = msg_send![class!(NSScreen), screens];
                    let first: Option<Retained<AnyObject>> = msg_send![&*screens, firstObject];
                    let Some(first) = first else {
                        result["reason"] = json!("no_zero_screen");
                        return Ok(result);
                    };
                    let zero: NSRect = msg_send![&*first, frame];
                    result["zeroScreen"] = json!(rect(zero));
                    let local = NSPoint::new(bounds.origin.x + x,
                        bounds.origin.y + if flipped.as_bool() { y } else { height - y });
                    let base: NSPoint = msg_send![view, convertPoint: local, toView: ptr::null::<AnyObject>()];
                    let screen: NSPoint = msg_send![window, convertPointToScreen: base];
                    let back: NSPoint = msg_send![window, convertPointFromScreen: screen];
                    let reverse: NSPoint = msg_send![view, convertPoint: back, fromView: ptr::null::<AnyObject>()];
                    let global = NSPoint::new(screen.x, zero.origin.y + zero.size.height - screen.y);
                    result["points"] = json!({
                        "client":[x,y],"local":xy(local),"base":xy(base),"screen":xy(screen),
                        "global":xy(global),"reverseWindow":xy(back),"reverseLocal":xy(reverse),
                        "windowError":distance(back,base),"localError":distance(reverse,local)
                    });
                    if !(xy(global).into_iter().all(f64::is_finite)
                        && distance(back, base) <= EPS && distance(reverse, local) <= EPS) {
                        result["reason"] = json!("invalid_coordinate_round_trip");
                        return Ok(result);
                    }
                    let target = Target { window, view, number, local, base, screen, global };
                    let a = construct(&target, false)?;
                    let b = construct(&target, true)?;
                    result["constructors"] = json!([a,b]);
                    Ok(result)
                }
            })();
            let _ = send.send(outcome);
        })?;
        receive.recv_timeout(Duration::from_secs(5)).context("native callback timed out")?
    }

    const PRODUCTION_READY: &str = r#"
        return {
          tauri: Boolean(window.__TAURI_INTERNALS__),
          url: location.href,
          productionRoot: Boolean(document.querySelector(
            ".al-library,.study-shell,.doc-ws,.rv-workspace,.workbook-window"))
        };
    "#;

    // Read only. Get one actual painted, unobstructed point in the active PDF page.
    const READER: &str = r#"
        const viewport = window.visualViewport;
        const roots = document.querySelectorAll('.ar-reader[data-reader-role="primary"][data-reader-format="pdf"]');
        const out = {
          ready:false, url:location.href, tauri:Boolean(window.__TAURI_INTERNALS__),
          viewport:[innerWidth,innerHeight], visibility:document.visibilityState,
          visualViewport:viewport && {scale:viewport.scale, width:viewport.width, height:viewport.height,
            offsetLeft:viewport.offsetLeft, offsetTop:viewport.offsetTop},
          primaryPDFs:roots.length
        };
        if (!out.tauri || roots.length !== 1) return out;
        const root = roots[0], port = root.querySelector('.ar-reader-scroll');
        const page = root.dataset.committedPageIndex;
        Object.assign(out,{document:root.dataset.documentId, page,
          contentGeneration:root.dataset.contentGeneration, loadError:root.dataset.readerLoadError,
          pendingEdit:root.dataset.readerPendingEdit, transition:port?.dataset.pdfTransition,
          dialogs:[...document.querySelectorAll('dialog[open],[aria-modal=true],[role=menu],[role=dialog]')]
            .filter(e => e.getClientRects().length && getComputedStyle(e).visibility!=='hidden').length});
        if (!port || !page || !/^\d+$/.test(page) || out.pendingEdit!=='false' ||
            out.transition || out.dialogs || out.loadError) return out;
        const box = r => [r.x,r.y,r.width,r.height];
        const p = port.getBoundingClientRect();
        out.port = box(p);
        out.scroll = [port.scrollLeft,port.scrollTop];
        const sheet = port.querySelector('[data-reader-sheet="'+page+'"]');
        out.cropState = sheet?.dataset.cropState;
        if (!sheet || out.cropState === 'loading' || sheet.closest('[inert]')) return out;
        out.crop = sheet.dataset.readerSourceCrop;
        out.sources = [];
        for (const source of sheet.querySelectorAll('.ar-reader-page[data-pdf-primary=true]')) {
          const r = source.getBoundingClientRect(), image = source.querySelector(':scope > img');
          const clip = source.closest('.ar-page-slice')?.getBoundingClientRect() ?? r;
          const width = Number(source.dataset.paperWidth);
          const key = source.dataset.pdfPaintKey;
          const receipt = {source:box(r),clip:box(clip),width,paintKey:key,
            imageKey:image?.dataset.pdfPaintKey,readyKey:image?.dataset.pdfPaintReady,
            imageLoaded:!!image?.complete && image.naturalWidth>0 && image.naturalHeight>0,
            error:source.dataset.tileError,pageIndex:source.dataset.pageIndex};
          out.sources.push(receipt);
          if (receipt.pageIndex !== page || !key || receipt.error || !receipt.imageLoaded ||
              receipt.imageKey !== key || receipt.readyKey !== key || !(width > 0)) continue;
          const left=Math.max(0,p.left,r.left,clip.left),top=Math.max(0,p.top,r.top,clip.top);
          const right=Math.min(innerWidth,p.left+port.clientWidth,r.right,clip.right);
          const bottom=Math.min(innerHeight,p.top+port.clientHeight,r.bottom,clip.bottom);
          if (right-left<32 || bottom-top<32) continue;
          for (const [fx,fy] of [[.5,.5],[.33,.33],[.67,.67]]) {
            const x=Math.round(left+(right-left)*fx),y=Math.round(top+(bottom-top)*fy);
            const hit=document.elementFromPoint(x,y);
            if (!hit || !source.contains(hit) || hit.closest('a,button,input,textarea,[role=button],[contenteditable=true]')) continue;
            return {...out,ready:true,client:[x,y],physicalSourceScale:r.width/width,
              hit:{tag:hit.tagName,className:hit.getAttribute('class')},selectedSource:receipt};
          }
        }
        return out;
    "#;

    fn driver(main: WebviewWindow, input: Input) -> Result<Value> {
        let startup = Instant::now();
        let deadline = startup + Duration::from_secs(30);
        let mut readiness_retries = Vec::new();
        let ready = loop {
            let state = match evaluate(&main, PRODUCTION_READY) {
                Ok(state) => state,
                // Locked Wry queues pre-document scripts without retaining their callback.
                // Only startup may retry that precise disconnected channel; later phases fail.
                Err(error) if matches!(error.downcast_ref::<mpsc::RecvTimeoutError>(),
                    Some(mpsc::RecvTimeoutError::Disconnected)) => {
                    readiness_retries.push(json!({"elapsedMs":startup.elapsed().as_millis(),
                        "reason":format!("{error:#}")}));
                    ensure!(Instant::now() < deadline,
                        "production callback did not become available: {error:#}");
                    std::thread::sleep(Duration::from_millis(100));
                    continue;
                }
                Err(error) => return Err(error.context("production readiness evaluation failed")),
            };
            if state["tauri"] == true && state["productionRoot"] == true { break state; }
            ensure!(Instant::now() < deadline, "production frontend did not mount; relay is not sufficient");
            std::thread::sleep(Duration::from_millis(100));
        };
        let origin = format!("http://127.0.0.1:{}/", input.port);
        ensure!(ready["url"].as_str().is_some_and(|url| url.starts_with(&origin)),
            "unexpected frontend origin: {}", ready["url"]);
        let initial_native = native(&main, None)?;
        write_json(input.root.join(READY), &json!({
            "scope":SCOPE, "ready":ready, "native":initial_native,
            "awaiting":ARM, "document":input.document.to_string(), "readinessRetries":readiness_retries
        }))?;
        let deadline = Instant::now() + Duration::from_secs(120);
        while !input.root.join(ARM).is_file() {
            ensure!(!input.root.join("stop").is_file(), "probe stopped before arming");
            ensure!(Instant::now() < deadline, "arm marker timed out");
            std::thread::sleep(Duration::from_millis(100));
        }
        let deadline = Instant::now() + Duration::from_secs(15);
        let mut previous = Value::Null;
        let before = loop {
            ensure!(!input.root.join("stop").is_file(), "probe stopped");
            let sample = evaluate(&main, READER)?;
            let owner = sample["document"].as_str().and_then(|id| uuid::Uuid::parse_str(id).ok());
            let valid = sample["ready"] == true && sample["url"].as_str().is_some_and(|url| url.starts_with(&origin))
                && owner == Some(input.document);
            if valid && previous == sample { break sample; }
            if Instant::now() >= deadline {
                return Ok(json!({"scope":SCOPE, "result":"unsupported_reader_geometry",
                    "expectedDocument":input.document.to_string(), "before":previous, "last":sample,
                    "native":native(&main,None)?, "dispatched":false}));
            }
            previous = sample;
            std::thread::sleep(Duration::from_millis(100));
        };
        let observed = native(&main, Some(before.clone()))?;
        let after = evaluate(&main, READER)?;
        let final_native = native(&main, None)?;
        let same_geometry = before == after && final_native.as_object().is_some_and(|fields|
            fields.iter().all(|(key,value)| observed.get(key) == Some(value)));
        let eligible = observed["constructors"].as_array().is_some_and(|rows|
            rows.len() == 2 && rows.iter().any(|row| row["qualified"] == true));
        let result = if !same_geometry {
            "owner_or_geometry_changed"
        } else if eligible {
            "constructor_qualified_only"
        } else {
            "unsupported_window_or_coordinate_fixture"
        };
        Ok(json!({
            "scope":SCOPE,"result":result,"dispatched":false,"sameGeometry":same_geometry,
            "expectedDocument":input.document.to_string(), "before":before, "native":observed,
            "after":after, "finalNative":final_native, "expected":{
                "command":true,"units":"pixel","dy":DY,"cgChanged":CG_CHANGED,
                "nsChanged":NS_CHANGED,"momentum":0,"pointTolerance":EPS
            }
        }))
    }

    pub fn run() -> Result<()> {
        let input = Input::read()?;
        let port = input.port;
        let mut context = tauri::generate_context!();
        let config = context.config_mut();
        config.identifier = "com.aexus.reader.native-reader-input-probe".into();
        config.build.dev_url = Some(format!("http://127.0.0.1:{port}").parse()?);
        ensure!(config.app.windows.len() == 1, "probe expects the production single main window");
        let main = config.app.windows.iter_mut().find(|window| window.label == "main")
            .context("production main window config missing")?;
        main.visible = false;
        main.focus = false;
        main.focusable = false;
        main.skip_taskbar = true;
        main.center = false;
        main.x = Some(-24000.);
        main.y = Some(-24000.);
        main.incognito = true;
        main.devtools = Some(false);
        main.background_throttling = Some(tauri::utils::config::BackgroundThrottlingPolicy::Disabled);
        main.data_directory = Some(input.root.join("webview"));
        check_policy()?;
        let mut app = desktop_builder(AexusDatabase::open(input.root.join("reader.sqlite"))?)
            .activate_ignoring_other_apps(false)
            .enable_macos_default_menu(false)
            .build(context)?;
        // Both Tao's eventual launch policy and AppKit's effective pre-window policy.
        app.set_activation_policy(tauri::ActivationPolicy::Prohibited);
        check_policy()?;
        let mut pending = Some(input);
        let code = app.run_return(move |handle, event| {
            if !matches!(event, tauri::RunEvent::Ready) { return; }
            let Some(input) = pending.take() else { return; };
            let Some(main) = handle.get_webview_window("main") else { handle.exit(1); return; };
            let handle = handle.clone();
            let failure_handle = handle.clone();
            let output = input.root.join(RESULT);
            let spawn = std::thread::Builder::new().name("native-reader-input".into()).spawn(move || {
                let (value,code) = match driver(main,input) {
                    Ok(value) => {
                        let code = if value["result"] == "constructor_qualified_only" { 0 } else { 2 };
                        (value,code)
                    }
                    Err(error) => (json!({"scope":SCOPE,"result":"probe_error",
                        "dispatched":false,"error":format!("{error:#}")}),1),
                };
                if let Err(error) = write_json(output,&value) {
                    eprintln!("native reader input JSON: {error:#}");
                    handle.exit(1);
                } else {
                    handle.exit(code);
                }
            });
            if let Err(error) = spawn {
                eprintln!("native reader input worker: {error}");
                failure_handle.exit(1);
            }
        });
        if code != 0 { bail!("native constructor result {code}; inspect {RESULT}"); }
        Ok(())
    }
}
