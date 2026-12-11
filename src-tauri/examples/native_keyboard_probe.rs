// Manager-only draft, not compiled or run by the audit agent.
// Copy into the Manager-owned examples area for a temporary example if desired.
// Uses existing dependencies and the real desktop_builder; never replaces setup.
// macOS only. Requires AEXUS_PARITY_WEB_PORT serving the REAL production frontend.
// Args: FIXTURE_ROOT FOCUS_SELECTOR slash|shift-r none|help.shortcuts|review.sync_current [window|webview|menu]
// FIXTURE_ROOT must already contain reader.sqlite and must not contain native-key.arm.
// The probe writes native-key.ready.json. Manager then prepares the real workspace
// via the existing isolated CLI/control channel and creates native-key.arm.
// One process / one native NSEvent. JSON output is native-key.result.json.
// This does not test hardware input, real IME, keyboard layout, or Windows.

#[cfg(not(target_os = "macos"))]
fn main() -> anyhow::Result<()> {
    anyhow::bail!("This isolated native-key component probe is macOS-only")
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
    use objc2::{class, define_class, msg_send, sel, MainThreadMarker, MainThreadOnly};
    use objc2::rc::Retained;
    use objc2::runtime::{AnyObject, Bool};
    use objc2_app_kit::{
        NSApplication, NSApplicationActivationPolicy, NSEvent, NSEventModifierFlags, NSMenu,
        NSMenuDidSendActionNotification, NSMenuItem, NSMenuWillSendActionNotification,
    };
    use objc2_foundation::{NSNotification, NSNotificationCenter, NSObject, NSPoint, NSString};
    use serde_json::{json, Value};
    use std::path::PathBuf;
    use std::sync::{mpsc, Arc, Mutex};
    use std::time::{Duration, Instant};
    use tauri::{Manager, WebviewWindow};

    #[derive(Clone)]
    struct Input {
        root: PathBuf,
        selector: String,
        chord: String,
        expected_menu: String,
        path: String,
    }

    impl Input {
        fn read() -> Result<Self> {
            let args: Vec<String> = std::env::args().skip(1).collect();
            ensure!((4..=5).contains(&args.len()),
                "args: FIXTURE_ROOT FOCUS_SELECTOR slash|shift-r EXPECTED_MENU [window|webview|menu]");
            let root = PathBuf::from(&args[0]).canonicalize().context("fixture root")?;
            ensure!(root.is_dir() && root.join("reader.sqlite").is_file(),
                "an existing isolated fixture reader.sqlite is required");
            ensure!(!root.join("native-key.arm").exists(), "stale native-key.arm; use a fresh case");
            ensure!(!root.join("native-key.result.json").exists(), "result already exists; use a fresh case");
            ensure!(matches!(args[2].as_str(), "slash" | "shift-r"), "invalid chord");
            ensure!(matches!(args[3].as_str(), "none" | "help.shortcuts" | "review.sync_current"),
                "invalid expected native command");
            let path = args.get(4).cloned().unwrap_or_else(|| "window".into());
            ensure!(matches!(path.as_str(), "window" | "webview" | "menu"), "invalid native entry");
            ensure!(!args[1].trim().is_empty(), "a unique real DOM focus selector is required");
            Ok(Self { root, selector: args[1].clone(), chord: args[2].clone(),
                expected_menu: args[3].clone(), path })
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

    #[derive(Clone, Copy)]
    enum NativeStep {
        Prepare,
        Observe,
        Dispatch,
    }

    // One process, one dispatch. Only the timestamp and plain JSON cross threads.
    // None means the observer was not armed. Armed with [] means no sends observed.
    static APPKIT_SENDS: Mutex<Option<(Instant, Vec<Value>)>> = Mutex::new(None);

    fn action_binding(item: &NSMenuItem) -> Value {
        let object: &AnyObject = item;
        let target = item.target();
        json!({
            "title":item.title().to_string(),
            "itemClass":object.class().name().to_string_lossy(),
            "action":item.action().map(|s| s.name().to_string_lossy().into_owned()),
            "targetClass":target.as_deref().map(|t| t.class().name().to_string_lossy().into_owned()),
            "targetIsItem":target.as_deref().is_some_and(|t| std::ptr::eq(t, object))
        })
    }

    define_class!(
        #[unsafe(super(NSObject))]
        #[thread_kind = MainThreadOnly]
        #[name = "AexusNativeKeyProbeMenuObserver"]
        struct MenuObserver;

        impl MenuObserver {
            #[unsafe(method(aexusObserveMenuSend:))]
            fn observe_send(&self, note: &NSNotification) {
                let at = Instant::now();
                let object = note.object();
                let menu = object.as_deref().and_then(|o| o.downcast_ref::<NSMenu>());
                // Match by type, without assuming a private userInfo key or the expected title.
                let mut items = Vec::new();
                if let Some(info) = note.userInfo() {
                    for value in info.to_vecs().1 {
                        if let Some(item) = value.downcast_ref::<NSMenuItem>() {
                            items.push(action_binding(item));
                        }
                    }
                }
                let mut entry = json!({
                    "notification":note.name().to_string(),
                    "menuTitle":menu.map(|m| m.title().to_string()),
                    "items":items
                });
                let Ok(mut slot) = APPKIT_SENDS.lock() else { return; };
                let Some((start, rows)) = slot.as_mut() else { return; };
                entry["elapsedUs"] = json!(at.saturating_duration_since(*start).as_micros());
                rows.push(entry);
            }
        }
    );

    // Exact production titles identify the leaf; the full native tree remains evidence.
    // AppKit canonical Shift+R verified against isolated NSMenu with a single dispatch.
    fn native_menu_snapshot(menu: &NSMenu, chord: &str) -> Result<Value> {
        let (command, titles, equivalent, mask) = if chord == "shift-r" {
            ("review.sync_current", ["同步当前学习集卡片", "Sync Current Study Set Cards"],
                "R", NSEventModifierFlags::Command | NSEventModifierFlags::Shift)
        } else {
            ("help.shortcuts", ["快捷键指南", "Keyboard Shortcuts"],
                "/", NSEventModifierFlags::Command)
        };
        fn visit(menu: &NSMenu, depth: usize, ancestors_enabled: bool, budget: &mut usize,
                 titles: &[&str; 2], matches: &mut Vec<Value>) -> Result<Vec<Value>> {
            ensure!(depth < 12, "Native menu exceeds observation depth limit");
            let count = menu.numberOfItems();
            ensure!(count >= 0 && count as usize <= *budget,
                "Native menu exceeds observation item budget");
            let mut rows = Vec::with_capacity(count as usize);
            for index in 0..count {
                ensure!(*budget > 0, "Native menu exceeds observation item budget");
                *budget -= 1;
                let item = menu.itemAtIndex(index).context("Native menu item disappeared")?;
                let title = item.title().to_string();
                let matches_title = titles.contains(&title.as_str());
                let enabled = item.isEnabled();
                let children = if let Some(submenu) = item.submenu() {
                    visit(&submenu, depth + 1, ancestors_enabled && enabled, budget, titles, matches)?
                } else { Vec::new() };
                let row = json!({
                    "index":index, "title":title, "enabled":enabled,
                    "ancestorsEnabled":ancestors_enabled,
                    "hiddenOrHasHiddenAncestor":item.isHiddenOrHasHiddenAncestor(),
                    "keyEquivalent":item.keyEquivalent().to_string(),
                    "keyEquivalentModifierMask":item.keyEquivalentModifierMask().0,
                    "userKeyEquivalent":item.userKeyEquivalent().to_string(),
                    "children":children,
                });
                if matches_title {
                    let mut observed = row.clone();
                    observed["actionBinding"] = action_binding(&item);
                    observed["menuAutoenablesItems"] = json!(menu.autoenablesItems());
                    matches.push(observed);
                }
                rows.push(row);
            }
            Ok(rows)
        }
        let mut matches = Vec::new();
        let mut budget = 1024;
        let tree = visit(menu, 0, true, &mut budget, &titles, &mut matches)?;
        let ready = if let [item] = matches.as_slice() {
            item["enabled"] == true && item["ancestorsEnabled"] == true
                && item["hiddenOrHasHiddenAncestor"] == false
                && item["keyEquivalent"] == equivalent
                && item["keyEquivalentModifierMask"] == json!(mask.0)
        } else { false };
        Ok(json!({
            "commandForChord":command, "identifiedBy":"exact-production-title",
            "expectedTitles":titles, "expectedKeyEquivalent":equivalent,
            "expectedModifierMask":mask.0, "ready":ready, "matches":matches, "tree":tree,
        }))
    }

    // Runs entirely in Tauri's main-thread with_webview callback. No borrowed native
    // pointer, NSEvent, or retained AppKit object escapes that callback.
    fn native(main: &WebviewWindow, input: &Input, step: NativeStep) -> Result<Value> {
        let (send, receive) = mpsc::channel();
        let original = main.clone();
        let chord = input.chord.clone();
        let path = input.path.clone();
        main.with_webview(move |platform| {
            let result = (|| -> Result<Value> {
                let marker = MainThreadMarker::new().context("native callback is not on AppKit thread")?;
                let app = NSApplication::sharedApplication(marker);
                ensure!(app.activationPolicy() == NSApplicationActivationPolicy::Prohibited,
                    "activation policy changed");
                let view_ptr = platform.inner().cast::<AnyObject>();
                let window_ptr = original.ns_window()?.cast::<AnyObject>();
                ensure!(!view_ptr.is_null() && !window_ptr.is_null(), "native view/window unavailable");
                // SAFETY: Tauri owns these exact objects for the duration of this callback.
                let view = unsafe { &*view_ptr };
                let window = unsafe { &*window_ptr };
                let visible: Bool = unsafe { msg_send![window, isVisible] };
                let key: Bool = unsafe { msg_send![window, isKeyWindow] };
                let main_window: Bool = unsafe { msg_send![window, isMainWindow] };
                ensure!(!visible.as_bool() && !key.as_bool() && !main_window.as_bool(),
                    "probe window became visible/key/main");
                let number: isize = unsafe { msg_send![window, windowNumber] };
                let native_menu = app.mainMenu().context("production main menu is not installed")?;
                ensure!(native_menu.numberOfItems() > 0, "production main menu is empty");
                let mut result = json!({
                    "windowVisible": visible.as_bool(), "windowKey": key.as_bool(),
                    "windowMain": main_window.as_bool(), "windowNumber": number,
                    "viewClass": view.class().name().to_string_lossy(),
                    "windowClass": window.class().name().to_string_lossy(),
                    "activationPolicy": app.activationPolicy().0,
                    "mainMenuItemCount": native_menu.numberOfItems(),
                    "nativeMenu": native_menu_snapshot(&native_menu, &chord)?
                });
                if matches!(step, NativeStep::Prepare) {
                    // Setting this hidden window's first responder does not make it a key window.
                    let accepted: Bool = unsafe { msg_send![window, makeFirstResponder: view] };
                    result["makeFirstResponderAccepted"] = json!(accepted.as_bool());
                    let after_visible: Bool = unsafe { msg_send![window, isVisible] };
                    let after_key: Bool = unsafe { msg_send![window, isKeyWindow] };
                    let after_main: Bool = unsafe { msg_send![window, isMainWindow] };
                    ensure!(!after_visible.as_bool() && !after_key.as_bool() && !after_main.as_bool(),
                        "first-responder preparation activated the window");
                }
                if !matches!(step, NativeStep::Dispatch) { return Ok(result); }
                ensure!(result["nativeMenu"]["ready"] == true,
                    "Native menu precondition changed before the single event: {result}");
                let shift = chord == "shift-r";
                let chars = NSString::from_str(if shift { "R" } else { "/" });
                // charactersIgnoringModifiers preserves Shift (NSEvent.h).
                let ignoring = NSString::from_str(if shift { "R" } else { "/" });
                let flags: usize = (1 << 20) | if shift { 1 << 17 } else { 0 };
                let process: *mut AnyObject = unsafe { msg_send![class!(NSProcessInfo), processInfo] };
                let timestamp: f64 = unsafe { msg_send![process, systemUptime] };
                // NSEvent keyDown = 10; explicit US key-code fixture (slash=44, R=15).
                let event: Option<Retained<AnyObject>> = unsafe {
                    msg_send![class!(NSEvent),
                        keyEventWithType: 10usize,
                        location: NSPoint::new(0.0, 0.0),
                        modifierFlags: flags,
                        timestamp: timestamp,
                        windowNumber: number,
                        context: std::ptr::null::<AnyObject>(),
                        characters: &*chars,
                        charactersIgnoringModifiers: &*ignoring,
                        isARepeat: Bool::NO,
                        keyCode: if shift { 15u16 } else { 44u16 }]
                };
                let event = event.context("NSEvent fixture allocation failed")?;
                let actual_chars: Option<Retained<NSString>> =
                    unsafe { msg_send![&*event, characters] };
                let actual_ignoring: Option<Retained<NSString>> =
                    unsafe { msg_send![&*event, charactersIgnoringModifiers] };
                let actual_flags: usize = unsafe { msg_send![&*event, modifierFlags] };
                let actual_code: u16 = unsafe { msg_send![&*event, keyCode] };
                result["nativeEvent"] = json!({
                    "characters":actual_chars.context("NSEvent has no characters")?.to_string(),
                    "charactersIgnoringModifiers":actual_ignoring
                        .context("NSEvent has no charactersIgnoringModifiers")?.to_string(),
                    "modifierFlags":actual_flags, "keyCode":actual_code,
                });
                ensure!(result["nativeEvent"]["characters"] == chars.to_string()
                    && result["nativeEvent"]["charactersIgnoringModifiers"] == ignoring.to_string()
                    && actual_flags == flags && actual_code == if shift { 15 } else { 44 },
                    "Constructed NSEvent differs from its fixture: {result}");
                // Read the input source's translation, leaving the original event untouched.
                if let Some(key) = event.downcast_ref::<NSEvent>() {
                    let translate = |mods| key.charactersByApplyingModifiers(mods).map(|s| s.to_string());
                    result["inputLayout"] = json!({
                        "base":translate(NSEventModifierFlags::empty()),
                        "shift":translate(NSEventModifierFlags::Shift)
                    });
                }
                if let Ok(mut slot) = APPKIT_SENDS.lock() {
                    *slot = Some((Instant::now(), Vec::new()));
                }
                let consumed: Bool = if path == "menu" {
                    // Separate matching diagnostic; no window/DOM dispatch or fallback.
                    unsafe { msg_send![&*native_menu, performKeyEquivalent: &*event] }
                } else if path == "webview" {
                    unsafe { msg_send![view, performKeyEquivalent: &*event] }
                } else {
                    unsafe { msg_send![window, performKeyEquivalent: &*event] }
                };
                let mut fallback: Option<bool> = None;
                if path != "menu" && !consumed.as_bool() {
                    if let Some(menu) = app.mainMenu() {
                        let answer: Bool = unsafe { msg_send![&*menu, performKeyEquivalent: &*event] };
                        fallback = Some(answer.as_bool());
                    }
                }
                let responder: *mut AnyObject = unsafe { msg_send![window, firstResponder] };
                result["firstResponderClass"] = if responder.is_null() { Value::Null } else {
                    json!(unsafe { &*responder }.class().name().to_string_lossy())
                };
                result["nativeReturn"] = json!(consumed.as_bool());
                result["manualMenuFallbackReturn"] = json!(fallback);
                result["timestamp"] = json!(timestamp);
                result["modifiers"] = json!(flags);
                result["nativeEntry"] = json!(path);
                Ok(result)
            })();
            let _ = send.send(result);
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

    fn install_observer(main: &WebviewWindow, selector: &str) -> Result<Value> {
        let selector_json = serde_json::to_string(selector)?;
        evaluate(main, &format!(r#"
            if (!window.__TAURI_INTERNALS__ ||
                !document.querySelector(".al-library,.study-shell,.doc-ws,.rv-workspace,.workbook-window"))
              throw new Error("Real production frontend is not mounted; relay HTML is not valid");
            const matches = document.querySelectorAll({selector_json});
            if (matches.length !== 1) throw new Error("Focus selector must match exactly one real element");
            const target = matches[0];
            if (!(target instanceof HTMLElement) || !target.isConnected || !target.getClientRects().length)
              throw new Error("Requested production focus target is unavailable");
            if (window.__aexusNativeKeyProbe) throw new Error("Probe observer already installed");
            const probe = window.__aexusNativeKeyProbe = {{events:[], semanticMenus:[]}};
            const snapshot = () => {{
              const map = document.querySelector(".mm-workspace");
              const surface = document.querySelector(".mm-surface");
              const active = document.activeElement;
              return {{
                activeTag: active && active.tagName, activeID: active && active.id,
                focusedRequestedTarget: active === target, documentHasFocus: document.hasFocus(),
                targetValue: "value" in target ? String(target.value) : null,
                mapMode: map && map.dataset.mapMode,
                undoTitle: map && map.dataset.undoTitle,
                pendingRelationship: surface && surface.dataset.relationshipPending,
                studySetID: document.querySelector(".study-shell")?.dataset.studySetId ?? null,
                dialogs: Array.from(document.querySelectorAll("dialog[open],[aria-modal=true]"))
                  .map(node => ({{label:node.getAttribute("aria-label"),className:node.className}}))
              }};
            }};
            probe.snapshot = snapshot;
            document.addEventListener("keydown", event => {{
              const record = phase => probe.events.push({{
                phase, key:event.key, code:event.code, keyCode:event.keyCode,
                meta:event.metaKey, ctrl:event.ctrlKey, alt:event.altKey, shift:event.shiftKey,
                composing:event.isComposing, trusted:event.isTrusted, repeat:event.repeat,
                defaultPrevented:event.defaultPrevented, eventTime:event.timeStamp,
                targetTag:event.target?.tagName, targetID:event.target?.id
              }});
              record("capture");
              queueMicrotask(() => record("microtask"));
              setTimeout(() => record("settled"), 0);
            }}, true);
            window.addEventListener("aexus-menu-action", event => probe.semanticMenus.push(event.detail));
            target.focus({{preventScroll:true}});
            if (document.activeElement !== target) throw new Error("Production target did not take DOM focus");
            return snapshot();
        "#))
    }

    fn install_context_observer(main: &WebviewWindow) -> Result<Value> {
        evaluate(main, r#"
            if (window.__aexusMenuContextProbe) throw new Error("Context observer already installed");
            const descriptor = (object, key) => {
              const d = Object.getOwnPropertyDescriptor(object, key);
              return d ? {own:true, data:"value" in d, writable:d.writable ?? null,
                configurable:d.configurable, enumerable:d.enumerable, callable:typeof d.value === "function"}
                : {own:false};
            };
            const stamp = () => ({at:performance.now(), visibilityState:document.visibilityState, hidden:document.hidden});
            const data = {installedAt:stamp(), timeOrigin:performance.timeOrigin,
              visibility:[], toasts:[], recordingErrors:[],
              raf:{status:"not-instrumented", requests:0, callbacks:0, cancellations:0,
                cancelledTracked:0, untrackedRequests:0, recent:[]}};
            const pending = new Map();
            const bounded = (list, value) => { list.push(value); if (list.length > 32) list.shift(); };
            const record = action => {
              try { action(); } catch (error) { bounded(data.recordingErrors, String(error)); }
            };
            const element = selector => {
              const node = document.querySelector(selector);
              if (!node) return null;
              const style = getComputedStyle(node);
              return {tag:node.tagName, connected:node.isConnected, rectCount:node.getClientRects().length,
                hiddenAncestor:Boolean(node.closest('[inert],[hidden],[aria-hidden="true"]')),
                visibility:style.visibility, display:style.display, opacity:style.opacity,
                dataset:{...node.dataset}};
            };
            let lastToast;
            const toast = () => {
              const text = document.querySelector(".aexus-toast")?.textContent ?? null;
              if (text !== lastToast) { bounded(data.toasts, {...stamp(), text}); lastToast = text; }
            };
            const invokeDescriptor = descriptor(window.__TAURI_INTERNALS__, "invoke");
            const invokeObservation = {status:"not-instrumented", calls:null, settlements:null,
              reason:invokeDescriptor.writable === false && invokeDescriptor.configurable === false
                ? "immutable invoke property; no replacement or redefinition attempted"
                : "this observer does not interpose on IPC",
              descriptor:invokeDescriptor};
            const requestDescriptor = descriptor(window, "requestAnimationFrame");
            const cancelDescriptor = descriptor(window, "cancelAnimationFrame");
            const originalRequest = window.requestAnimationFrame;
            const originalCancel = window.cancelAnimationFrame;
            const snapshot = () => ({
              installed:true, observedAt:stamp(), timeOrigin:data.timeOrigin, installedAt:data.installedAt,
              coverage:"Post-install global rAF calls only; earlier/captured callbacks are not counted",
              retainedHistoryLimit:32, pendingTrackingLimit:128,
              invokeObservation, raf:{...data.raf,
                requests:data.raf.status === "installed" ? data.raf.requests : null,
                callbacks:data.raf.status === "installed" ? data.raf.callbacks : null,
                cancellations:data.raf.status === "installed" ? data.raf.cancellations : null,
                trackedPendingCount:pending.size, pending:[...pending.values()].slice(0,32),
                requestDescriptor, cancelDescriptor},
              visibility:data.visibility, toasts:data.toasts, recordingErrors:data.recordingErrors,
              dom:{url:location.href, readyState:document.readyState, documentHasFocus:document.hasFocus(),
                timelineTime:document.timeline?.currentTime ?? null,
                activeTag:document.activeElement?.tagName ?? null,
                activeClass:document.activeElement?.getAttribute("class") ?? null,
                library:element(".al-library"), study:element(".study-shell"),
                map:element(".mm-workspace"), review:element(".rv-workspace"),
                startup:document.querySelector(".aexus-startup")?.textContent ?? null,
                toast:document.querySelector(".aexus-toast")?.textContent ?? null,
                dialogs:Array.from(document.querySelectorAll('dialog[open],[aria-modal="true"],.modal-backdrop,[role="menu"]:not([hidden])'))
                  .map(node => ({tag:node.tagName, className:node.className, rectCount:node.getClientRects().length}))}
            });
            window.__aexusMenuContextProbe = {snapshot};
            if (requestDescriptor.writable === true && cancelDescriptor.writable === true
                && typeof originalRequest === "function" && typeof originalCancel === "function") {
              const request = function (...args) {
                if (typeof args[0] !== "function") return Reflect.apply(originalRequest, this, args);
                const callback = args[0];
                let id;
                const entry = {id:null};
                const wrapped = function (...callbackArgs) {
                  record(() => {
                    data.raf.callbacks++;
                    Object.assign(entry, {firedAt:performance.now(), frameTimestamp:callbackArgs[0]});
                    pending.delete(id);
                  });
                  return Reflect.apply(callback, this, callbackArgs);
                };
                // Only the callback is observed; native this, other arguments and returned handle are preserved.
                id = Reflect.apply(originalRequest, this, [wrapped, ...args.slice(1)]);
                record(() => {
                  data.raf.requests++;
                  Object.assign(entry, {...stamp(), id,
                    callbackSource:Function.prototype.toString.call(callback).slice(0,240),
                    requestStack:(new Error().stack ?? "").slice(0,1000)});
                  if (pending.size < 128) pending.set(id, entry); else data.raf.untrackedRequests++;
                  bounded(data.raf.recent, entry);
                });
                return id;
              };
              const cancel = function (...args) {
                const result = Reflect.apply(originalCancel, this, args);
                record(() => {
                  data.raf.cancellations++;
                  const entry = pending.get(args[0]);
                  if (entry) {
                    entry.cancelledAt = performance.now();
                    pending.delete(args[0]); data.raf.cancelledTracked++;
                  }
                });
                return result;
              };
              if (!Reflect.set(window, "requestAnimationFrame", request)
                  || !Reflect.set(window, "cancelAnimationFrame", cancel)
                  || window.requestAnimationFrame !== request || window.cancelAnimationFrame !== cancel) {
                data.raf.status = "installation-failed";
                throw new Error("Could not install rAF observation on the writable Web APIs");
              }
              data.raf.status = "installed";
            } else data.raf.status = "not-instrumentable";
            bounded(data.visibility, stamp());
            document.addEventListener("visibilitychange", () => record(() => bounded(data.visibility, stamp())));
            const toastObserver = new MutationObserver(() => record(toast));
            toastObserver.observe(document.body, {subtree:true, childList:true, characterData:true});
            record(toast);
            return snapshot();
        "#)
    }

    fn context_observation(main: &WebviewWindow) -> Result<Value> {
        evaluate(main, r#"
            const observer = window.__aexusMenuContextProbe;
            return observer ? observer.snapshot() : {
              installed:false, reason:"Observer not installed or document replaced",
              invokeObservation:{status:"unavailable",calls:null,settlements:null},
              visibilityState:document.visibilityState, hidden:document.hidden, url:location.href
            };
        "#)
    }

    // Capture evidence even when native readiness fails before any key is sent.
    fn driver(main: WebviewWindow, input: Input, menus: Arc<Mutex<Vec<Value>>>) -> Result<Value> {
        let outcome = driver_observed(main.clone(), input.clone(), menus);
        let evidence = context_observation(&main).and_then(|value| {
            write_json(input.root.join("native-menu-context.final.json"), &value)?;
            Ok(value)
        });
        match (outcome, evidence) {
            (Ok(mut value), Ok(observation)) => {
                value["menuContextObservation"] = observation;
                Ok(value)
            }
            (Err(error), Ok(_)) => Err(error.context("Probe failed; see native-menu-context.final.json")),
            (Ok(_), Err(error)) => Err(error.context("Final context observation failed")),
            (Err(error), Err(observation_error)) => Err(error.context(format!(
                "Final context observation also failed: {observation_error:#}"))),
        }
    }

    fn driver_observed(main: WebviewWindow, input: Input, menus: Arc<Mutex<Vec<Value>>>) -> Result<Value> {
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
        let initial_native = native(&main, &input, NativeStep::Prepare)?;
        // Install before the ready marker lets Manager navigate the real study workspace.
        let context_initial = install_context_observer(&main)?;
        write_json(input.root.join("native-menu-context.initial.json"), &context_initial)?;
        write_json(input.root.join("native-key.ready.json"),
            &json!({"ready":ready,"native":initial_native,"awaiting":"native-key.arm",
                "readinessRetries":readiness_retries,"contextObservation":context_initial}))?;
        // Manager uses the existing isolated CLI/control path to open/select the
        // production workspace, then places this marker. No synthetic key is used.
        let deadline = Instant::now() + Duration::from_secs(120);
        while !input.root.join("native-key.arm").is_file() {
            ensure!(!input.root.join("stop").is_file(), "probe stopped before arming");
            ensure!(Instant::now() < deadline, "arm marker timed out");
            std::thread::sleep(Duration::from_millis(100));
        }
        let before = install_observer(&main, &input.selector)?;
        // Wait for the real producer. Observe never changes focus, context, or menu state.
        // Even expectedMenu=none verifies the available native fallback before canvas consumption.
        let menu_started = Instant::now();
        let menu_deadline = menu_started + Duration::from_secs(5);
        let mut menu_samples = Vec::new();
        loop {
            ensure!(!input.root.join("stop").is_file(), "probe stopped during native menu readiness");
            let sample = match native(&main, &input, NativeStep::Observe) {
                Ok(value) => value,
                Err(error) => {
                    menu_samples.push(json!({"elapsedMs":menu_started.elapsed().as_millis(),
                        "error":format!("{error:#}")}));
                    write_json(input.root.join("native-menu.readiness.json"), &json!(menu_samples))?;
                    return Err(error.context("Native menu readiness observation failed"));
                }
            };
            let menu_ready = sample["nativeMenu"]["ready"] == true;
            menu_samples.push(json!({"elapsedMs":menu_started.elapsed().as_millis(),"native":sample}));
            write_json(input.root.join("native-menu.readiness.json"), &json!(menu_samples))?;
            if menu_ready { break; }
            ensure!(Instant::now() < menu_deadline,
                "Native menu did not become enabled with its exact binding; inspect native-menu.readiness.json");
            std::thread::sleep(Duration::from_millis(100));
        }
        let focus_before_dispatch = evaluate(&main,
            "return window.__aexusNativeKeyProbe.snapshot();")?;
        ensure!(focus_before_dispatch["focusedRequestedTarget"] == true
            && focus_before_dispatch["studySetID"] == before["studySetID"],
            "Focus/study owner changed while awaiting the native menu: {focus_before_dispatch}");
        menus.lock().map_err(|_| anyhow::anyhow!("menu log poisoned"))?.clear();
        let native_dispatch = native(&main, &input, NativeStep::Dispatch)?;
        std::thread::sleep(Duration::from_secs(2));
        let after = evaluate(&main, r#"
            const probe = window.__aexusNativeKeyProbe;
            if (!probe) throw new Error("WebView document changed during the probe");
            return {events:probe.events,semanticMenus:probe.semanticMenus,state:probe.snapshot()};
        "#)?;
        let final_native = native(&main, &input, NativeStep::Prepare)?;
        let actions = menus.lock().map_err(|_| anyhow::anyhow!("menu log poisoned"))?.clone();
        let events = after["events"].as_array().context("DOM event log is unavailable")?;
        let settled: Vec<_> = events.iter().filter(|event|
            event["phase"] == "settled" && event["trusted"] == true).collect();
        let matching: Vec<_> = settled.iter().filter(|event| {
            let key_matches = if input.chord == "slash" {
                event["key"] == "/" && event["shift"] == false
            } else {
                event["key"].as_str().is_some_and(|key| key.eq_ignore_ascii_case("r"))
                    && event["shift"] == true
            };
            key_matches && event["meta"] == true && event["ctrl"] == false
                && event["alt"] == false && event["composing"] == false
        }).collect();
        let consumed = matching.iter().any(|event| event["defaultPrevented"] == true);
        let expected_menu = &input.expected_menu;
        let menu_matches = if expected_menu == "none" {
            actions.is_empty() && consumed
        } else {
            actions.len() == 1 && actions[0]["id"].as_str() == Some(expected_menu.as_str())
        };
        let observed = input.path != "menu" && settled.len() == 1 && matching.len() == 1 && menu_matches;
        Ok(json!({
            "scope":"actual_Tauri_production_frontend_public_native_entry_not_hardware_or_IME",
            "result":if input.path == "menu" {"menu_diagnostic_only"} else if observed {"expected_observation"} else {"inconclusive_or_mismatch"},
            "selector":input.selector,"chord":input.chord,"expectedMenu":input.expected_menu,
            "nativeEntry":input.path,"frontend":ready,"readinessRetries":readiness_retries,
            "before":before,"after":after,"menuReadinessSamples":menu_samples,
            "focusBeforeDispatch":focus_before_dispatch,
            "initialNative":initial_native,"dispatch":native_dispatch,"finalNative":final_native,
            "nativeMenuActions":actions,"trustedSettledCount":settled.len(),
            "matchingChordSettledCount":matching.len(),
            "limitations":[
                "No OS sendEvent, hardware keyboard, real IME, layout or user binding validation",
                "Native returns do not replace trusted DOM and actual menu-action evidence",
                "Model/history assertions belong to the Manager's existing fixture/CLI inspection",
                "Observation interval is bounded; this does not certify every focus/lifecycle race"
            ]
        }))
    }

    pub fn run() -> Result<()> {
        let input = Input::read()?;
        let port: std::num::NonZeroU16 = std::env::var("AEXUS_PARITY_WEB_PORT")
            .context("set AEXUS_PARITY_WEB_PORT to the real frontend server, never the relay fixture")?
            .parse().context("invalid frontend port")?;
        let mut context = tauri::generate_context!();
        let config = context.config_mut();
        config.identifier = "com.aexus.reader.native-key-probe".into();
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
        let menus = Arc::new(Mutex::new(Vec::new()));
        let log = Arc::clone(&menus);
        let started = Instant::now();
        // Adds an observer. The original routed_builder menu callback still runs.
        app.on_menu_event(move |_, event| {
            if let Ok(mut log) = log.lock() {
                log.push(json!({"id":event.id().as_ref(),"elapsedMs":started.elapsed().as_millis()}));
            }
        });
        // Selector observation only. Retain locally throughout run_return and unregister below.
        let marker = MainThreadMarker::new().context("menu observer requires the AppKit thread")?;
        let center = NSNotificationCenter::defaultCenter();
        // SAFETY: MenuObserver is our NSObject subclass. Both notifications originate
        // on the AppKit thread and the selector accepts one NSNotification argument.
        let observer: Retained<MenuObserver> = unsafe { msg_send![MenuObserver::alloc(marker), init] };
        unsafe {
            for name in [NSMenuWillSendActionNotification, NSMenuDidSendActionNotification] {
                center.addObserver_selector_name_object(
                    &observer, sel!(aexusObserveMenuSend:), Some(name), None,
                );
            }
        }
        let mut pending = Some(input);
        let code = app.run_return(move |handle, event| {
            if !matches!(event, tauri::RunEvent::Ready) { return; }
            let Some(input) = pending.take() else { return; };
            let Some(main) = handle.get_webview_window("main") else { handle.exit(1); return; };
            let handle = handle.clone();
            let failure_handle = handle.clone();
            let menus = Arc::clone(&menus);
            let output = input.root.join("native-key.result.json");
            let spawn = std::thread::Builder::new().name("native-key-probe".into()).spawn(move || {
                let result = driver(main, input, menus);
                let (mut value, code) = match result {
                    Ok(value) => {
                        let code = if value["result"] == "expected_observation" { 0 } else { 2 };
                        (value, code)
                    }
                    Err(error) => (json!({"result":"probe_error","error":format!("{error:#}")}), 1),
                };
                // Diagnostic only. Keep the original verdict and exit status, even on mismatch.
                value["appKitSendObservation"] = match APPKIT_SENDS.lock() {
                    Ok(mut slot) => match slot.take() {
                        Some((start, rows)) => json!({"durationUs":start.elapsed().as_micros(), "events":rows}),
                        None => Value::Null,
                    },
                    Err(_) => json!({"error":"AppKit observation lock poisoned"}),
                };
                if let Err(error) = write_json(output, &value) {
                    eprintln!("native-key probe JSON: {error:#}");
                    handle.exit(1);
                } else {
                    handle.exit(code);
                }
            });
            if let Err(error) = spawn {
                eprintln!("native-key probe worker: {error}");
                failure_handle.exit(1);
            }
        });
        // SAFETY: The observer remains retained on the registration thread.
        unsafe { center.removeObserver(&observer); }
        if code != 0 { bail!("native-key probe ended with {code}; inspect the case JSON"); }
        Ok(())
    }
}
