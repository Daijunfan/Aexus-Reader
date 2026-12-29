import { useEffect, useRef } from "react";
import { isTauri } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { useLiveCommands, type LiveRequest } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";
import { accessibleLabel as label, identifier, importedContent as contentSelector, localRoots } from "./liveElements";
import { liveCodeInputSelector } from "../mindmap/LiveCodeInputSelector";

const controlSelector = [
  "button", "input:not([type=hidden])", "select", "textarea", "summary", liveCodeInputSelector,
  "[role=button]", "[role=combobox]", "[role=switch]", "[role=tab]", "[role=menuitem]", "[role=menuitemcheckbox]",
  "[role=menuitemradio]", "[role=checkbox]", "[role=radio]", "[role=option]",
].join(",");
function owner(element: Element | null): HTMLElement | null {
  if (!element || element.closest(contentSelector)) return null;
  const target = element.closest(controlSelector);
  if (!(target instanceof HTMLElement) || !target.closest(localRoots)) return null;
  return target;
}

function role(element: HTMLElement) {
  const explicit = element.getAttribute("role");
  if (explicit) return explicit;
  if (element instanceof HTMLInputElement) {
    return ({ checkbox: "checkbox", radio: "radio", range: "slider", button: "button", submit: "button", number: "spinbutton" } as Record<string,string>)[element.type] ?? "textbox";
  }
  return ({ SELECT: "combobox", TEXTAREA: "textbox", SUMMARY: "button" } as Record<string,string>)[element.tagName] ?? "button";
}

function displayed(element: Element) {
  if (!element.getClientRects().length || element.closest('[hidden],[inert],[aria-hidden="true"]')) return false;
  for (let el: Element | null = element; el; el = el.parentElement) {
    const style = getComputedStyle(el);
    if (style.display === "none" || style.visibility !== "visible" || Number(style.opacity) === 0) return false;
  }
  return true;
}

function disabled(element: Element) {
  return element.matches(":disabled") || Boolean(element.closest('[aria-disabled="true"],[inert]'));
}

function frame(rect: DOMRect) {
  return { x: rect.left, y: window.innerHeight - rect.bottom, width: rect.width, height: rect.height, isNormalized: false };
}

function sample(element: HTMLElement) {
  const rect = element.getBoundingClientRect();
  const left = Math.max(0, rect.left), right = Math.min(innerWidth, rect.right);
  const top = Math.max(0, rect.top), bottom = Math.min(innerHeight, rect.bottom);
  const inBounds = right > left && bottom > top;
  const x = (left + right) / 2, y = (top + bottom) / 2;
  const hit = inBounds ? document.elementFromPoint(x, y) : null;
  const shown = displayed(element);
  const hitTestable = shown && !disabled(element) && owner(hit) === element;
  return { rect, x, y, hit, inBounds, shown, hitTestable };
}

function controls() {
  return Array.from(document.querySelectorAll<HTMLElement>(":is(" + localRoots + ") :is(" + controlSelector + ")"))
    .filter(element => owner(element) === element);
}

const popupSelector = "dialog[open],[role=dialog],[role=alertdialog],[role=menu],[role=menubar],[role=listbox],[aria-modal=true]";

function visiblePopups() {
  return Array.from(document.querySelectorAll<HTMLElement>(popupSelector))
    .filter(el => el.closest(localRoots) && !el.closest(contentSelector) && displayed(el));
}

function popoversOpen(visible = visiblePopups()) {
  return visible.filter(el => !visible.some(other => other !== el && other.contains(el))).length;
}

function inventory(filter = "") {
  const needle = filter.toLowerCase();
  const candidates = controls().map(element => {
    const menu = element.closest<HTMLElement>('[role=menu],[role=menubar],[role=listbox],.study-popup');
    return {
      element, accessibilityID: identifier(element), accessibilityLabel: label(element), accessibilityRole: role(element),
      menuID: menu ? identifier(menu) : null, hasPopup: element.getAttribute("aria-haspopup"),
      expanded: element.getAttribute("aria-expanded"), checked: element.getAttribute("aria-checked"),
      viewClass: element.tagName.toLowerCase(), isPopUpButton: element instanceof HTMLSelectElement, enabled: !disabled(element),
    };
  });
  const items = candidates.filter(item => !needle ||
    [item.accessibilityID, item.accessibilityLabel, item.accessibilityRole, item.viewClass].some(value => value?.toLowerCase().includes(needle))
  ).map(({element, ...item}) => {
    const { rect, hit, inBounds, shown, hitTestable } = sample(element);
    return { ...item, ...frame(rect), topY: rect.top,
      isHidden: !shown, isInWindowBounds: inBounds, hitTestable, hitViewClass: hit?.tagName.toLowerCase() ?? null };
  });
  const popups = visiblePopups();
  return {
    windowWidth: innerWidth, windowHeight: innerHeight, popoversOpen: popoversOpen(popups),
    nativePopUpButtonCount: candidates.filter(item => item.isPopUpButton && displayed(item.element)).length,
    coordinateSpace: "window-content-bottom-left", source: "dom",
    menus: popups.filter(el => el.matches('[role=menu],[role=menubar],[role=listbox],.study-popup')).map(el => ({
      id: identifier(el), label: el.getAttribute("aria-label"), role: el.getAttribute("role"),
      ...frame(el.getBoundingClientRect()), itemIDs: candidates.filter(item => item.menuID === identifier(el)).map(item => item.accessibilityID),
    })),
    controls: items,
  };
}

async function windowInfo() {
  const dom = {
    title: document.title, x: window.screenX, y: window.screenY, width: window.outerWidth, height: window.outerHeight,
    isVisible: document.visibilityState === "visible", isKeyWindow: document.hasFocus(), backingScaleFactor: window.devicePixelRatio,
    windowNumber: null, coordinateSpace: "screen-top-left", source: "webview",
  };
  if (!isTauri()) return dom;
  const win = getCurrentWindow();
  const [title, pos, size, scale, visible, focused] = await Promise.all([
    win.title().catch(() => undefined), win.outerPosition().catch(() => undefined), win.outerSize().catch(() => undefined),
    win.scaleFactor().catch(() => undefined), win.isVisible().catch(() => undefined), win.isFocused().catch(() => undefined),
  ]);
  const factor = scale || dom.backingScaleFactor || 1;
  return { ...dom, windowLabel: win.label, title: title ?? dom.title,
    x: pos ? pos.x / factor : dom.x, y: pos ? pos.y / factor : dom.y,
    width: size ? size.width / factor : dom.width, height: size ? size.height / factor : dom.height,
    isVisible: visible ?? dom.isVisible, isKeyWindow: focused ?? dom.isKeyWindow, backingScaleFactor: factor,
    source: pos && size ? "tauri-window" : dom.source };
}

interface Pointer { x: number; y: number; screenX: number; screenY: number }

function cursorState(pointer: Pointer | null) {
  const hit = pointer ? document.elementFromPoint(pointer.x, pointer.y) : null;
  const css = hit ? getComputedStyle(hit).cursor : null;
  const hoveredControl = owner(hit);
  const selection = document.getSelection();
  const range = selection && !selection.isCollapsed && selection.rangeCount ? selection.getRangeAt(0) : null;
  const start = range?.startContainer;
  const startPage = (start instanceof Element ? start : start?.parentElement)?.closest<HTMLElement>(".ar-reader-page");
  const hasSelection = Boolean(range && startPage && startPage.contains(range.endContainer));
  const selectedText = hasSelection ? selection?.toString() : null;
  const bounds = hasSelection ? range?.getBoundingClientRect() : null;
  const pageBounds = startPage?.getBoundingClientRect();
  const state = useAexusStore.getState();
  const route = state.route;
  const study = route.kind === "study" ? state.studySets.find(item => item.id === route.studySetId) : null;
  const docID = startPage?.closest("[data-reader-document-id]")?.getAttribute("data-reader-document-id")
    ?? (route.kind === "document" ? route.documentId : study?.activeDocumentID ?? (route.kind === "study" ? route.initialDocId : null));
  const palette = Array.from(document.querySelectorAll(".ar-excerpt-hud")).find(displayed);
  const paletteBox = palette?.getBoundingClientRect();
  const textTarget = (hit instanceof HTMLElement && hit.isContentEditable) ||
    Boolean(hit?.closest("input,textarea,.ar-pdf-text,.ar-reader-article," + liveCodeInputSelector));
  const kind = css === "text" || css === "vertical-text" ? "iBeam" : css === "pointer" ? "pointingHand" :
    css === "grab" ? "openHand" : css === "grabbing" ? "closedHand" : css === "crosshair" ? "crosshair" :
    css === "default" ? "arrow" : css === "auto" && textTarget ? "iBeam" : css === "auto" ? "arrow" : "other";
  return {
    hasSelection, selectedText, selectionDocumentID: hasSelection ? docID ?? null : null,
    selectionPageIndex: hasSelection && startPage?.dataset.pageIndex !== undefined ? Number(startPage.dataset.pageIndex) : null,
    selectionRect: bounds && pageBounds?.width && pageBounds.height ? {
      x: (bounds.left - pageBounds.left) / pageBounds.width, y: (bounds.top - pageBounds.top) / pageBounds.height,
      width: bounds.width / pageBounds.width, height: bounds.height / pageBounds.height, isNormalized: true,
    } : null,
    floatingPaletteVisible: Boolean(palette), floatingPaletteScreenFrame: paletteBox && pointer ? {
      x: pointer.screenX - pointer.x + paletteBox.left, y: pointer.screenY - pointer.y + paletteBox.top,
      width: paletteBox.width, height: paletteBox.height, isNormalized: false,
    } : null,
    cursorKind: kind, cursorIsIBeam: kind === "iBeam", cursorDescription: css,
    mouseScreenX: pointer?.screenX ?? null, mouseScreenY: pointer?.screenY ?? null,
    mouseWindowX: pointer?.x ?? null, mouseWindowY: pointer ? innerHeight - pointer.y : null,
    hoveredViewClass: hit?.tagName.toLowerCase() ?? null, hoveredAccessibilityID: hoveredControl ? identifier(hoveredControl) : null,
    hoveredOverFloatingPalette: Boolean(hit && palette?.contains(hit)),
  };
}

async function click(request: LiveRequest) {
  const {id, x: rawX, y: rawY} = request.args;
  const byID = Boolean(id?.trim());
  if (byID ? rawX !== undefined || rawY !== undefined : !rawX?.trim() || !rawY?.trim()) {
    throw new Error("Specify one control ID or a pair of window coordinates.");
  }
  let target: HTMLElement | null;
  let x: number, y: number;
  if (byID) {
    const matched = controls().filter(el => identifier(el) === id && displayed(el));
    if (matched.length !== 1) throw new Error("The target control is absent or its ID is ambiguous.");
    target = matched[0];
    const point = sample(target);
    if (!point.hitTestable) throw new Error("The target control is outside the viewport, obscured, or disabled.");
    x = point.x; y = point.y;
  } else {
    x = Number(rawX); y = innerHeight - Number(rawY);
    if (!Number.isFinite(x) || !Number.isFinite(y) || x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) {
      throw new Error("Coordinates are outside the window content.");
    }
    target = owner(document.elementFromPoint(x, y));
    if (!target || !displayed(target) || disabled(target)) throw new Error("The point does not hit an enabled local control.");
  }
  const hiddenUserWindow = document.visibilityState === "hidden" && useAexusStore.getState().headlessHost !== true;
  if (hiddenUserWindow || request.signal?.aborted) throw new Error("The requested window is no longer active.");
  const measured = frame(target.getBoundingClientRect());
  const resultID = identifier(target);
  const hit = document.elementFromPoint(x, y);
  const before = JSON.stringify(useAexusStore.getState().route);
  target.focus({preventScroll: true});
  if (!target.isConnected || disabled(target) || owner(document.elementFromPoint(x, y)) !== target) {
    throw new Error("The target changed before activation.");
  }
  if (target instanceof HTMLSelectElement) {
    const picker = target as HTMLSelectElement & {showPicker?: () => void};
    if (!picker.showPicker) throw new Error("This platform cannot open its native picker through a live command.");
    picker.showPicker();
  } else {
    target.click();
  }
  await new Promise<void>(resolve => window.setTimeout(resolve, 0));
  return { window: await windowInfo(), clickResult: {
    clicked: true, targetID: resultID, clickX: x, clickY: innerHeight - y, hitViewClass: hit?.tagName.toLowerCase(),
    hitAccessibilityID: resultID, frame: measured, routeBefore: before, routeAfter: JSON.stringify(useAexusStore.getState().route),
    popoversOpen: popoversOpen(), message: "Activated local control.",
  }};
}

export function LiveWindow() {
  const lastPointer = useRef<Pointer | null>(null);
  useEffect(() => {
    const update = (e: PointerEvent) => { lastPointer.current = {x:e.clientX,y:e.clientY,screenX:e.screenX,screenY:e.screenY}; };
    const clear = () => { lastPointer.current = null; };
    window.addEventListener("pointermove", update, true);
    window.addEventListener("pointerdown", update, true);
    document.documentElement.addEventListener("pointerleave", clear);
    window.addEventListener("blur", clear);
    return () => {
      window.removeEventListener("pointermove", update, true);
      window.removeEventListener("pointerdown", update, true);
      document.documentElement.removeEventListener("pointerleave", clear);
      window.removeEventListener("blur", clear);
    };
  }, []);
  useLiveCommands(request => {
    switch (request.command) {
      case "inspect-window":
      case "cursor": return windowInfo().then(window => ({window, selectionAndCursor: cursorState(lastPointer.current)}));
      case "controls":
      case "list-controls": return windowInfo().then(window => ({window, controlsInventory: inventory(request.args.filter)}));
      case "click": return click(request);
      case "snapshot-prepare-common":
        return import("./snapshotBounds").then(module => module.prepareCommonSnapshot(request));
      case "snapshot-bounds":
        return import("./snapshotBounds").then(async module => {
          const bounds = await module.snapshotBounds(request);
          return { ...bounds, window: await windowInfo() };
        });
      default: return undefined;
    }
  });
  return null;
}
