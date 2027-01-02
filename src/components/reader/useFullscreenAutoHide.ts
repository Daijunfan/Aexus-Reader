import { useEffect, useRef, useState, type RefObject } from "react";
import { invoke, isTauri } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";

const OPEN_TOP_SURFACE_SELECTOR = [
  ".ar-reader-pop",
  ".ar-find-bar",
  ".ar-pen-box",
  ".ar-ocr-panel",
  ".ar-immersive-finder",
  ".doc-ws-pop",
  ".study-popover",
  ".ax-select-menu",
  '[role="menu"]',
  '[role="dialog"]:not(.ar-excerpt-hud)',
].join(",");

const TOP_CHROME_FOCUS_SELECTOR = [
  ".doc-ws-title",
  ".ar-reader-header",
  ".doc-ws-tools",
  ".reader-immersive-top",
  ".study-toolbar",
  ".study-immersive-pill",
].join(",");

function readBrowserFullscreen(): boolean {
  if (typeof document === "undefined") return false;
  if (document.documentElement.dataset.windowFullscreen === "true") return true;
  if (document.documentElement.dataset.windowFullscreen === "false") return false;
  return Boolean(document.fullscreenElement);
}

/** Tracks OS native window fullscreen (Tauri desktop) and DOM fullscreen (browser/tests). */
export function useWindowFullscreen(): boolean {
  const [fullscreen, setFullscreen] = useState<boolean>(() => readBrowserFullscreen());

  useEffect(() => {
    let alive = true;
    const syncBrowser = () => {
      if (alive) setFullscreen(readBrowserFullscreen());
    };
    document.addEventListener("fullscreenchange", syncBrowser);
    const attrObserver = new MutationObserver(syncBrowser);
    attrObserver.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-window-fullscreen"],
    });

    let unlisten: (() => void) | undefined;
    if (isTauri()) {
      void invoke<boolean>("get_window_fullscreen")
        .then((active) => {
          if (alive && document.documentElement.dataset.windowFullscreen === undefined) {
            setFullscreen(Boolean(active));
          }
        })
        .catch(() => {});
      void listen<boolean>("aexus://window-fullscreen", ({ payload }) => {
        if (alive && document.documentElement.dataset.windowFullscreen === undefined) {
          setFullscreen(Boolean(payload));
        }
      })
        .then((stop) => {
          if (alive) unlisten = stop;
          else stop();
        })
        .catch(() => {});
    }

    return () => {
      alive = false;
      document.removeEventListener("fullscreenchange", syncBrowser);
      attrObserver.disconnect();
      unlisten?.();
    };
  }, []);

  return fullscreen;
}

/** Returns true when a top-chrome popover, menu, find bar, or select dropdown is open. */
export function hasOpenTopChromeSurface(host: HTMLElement | null): boolean {
  if (host?.querySelector(OPEN_TOP_SURFACE_SELECTOR)) return true;
  return Boolean(document.querySelector('body > .ax-select-menu, body > [role="menu"]'));
}

function hasTopChromeFocus(host: HTMLElement | null): boolean {
  const active = document.activeElement;
  if (!(active instanceof Element)) return false;
  if (host && !host.contains(active)) return false;
  return Boolean(active.closest(TOP_CHROME_FOCUS_SELECTOR));
}

export interface TopEdgeAutoHideOptions {
  active: boolean;
  host: RefObject<HTMLElement | null>;
  pinned?: boolean;
  revealZonePx?: number;
  holdZonePx?: number;
  hideDelayMs?: number;
}

/**
 * Default-hidden top chrome state machine for fullscreen/immersive PDF reading.
 * Starts hidden whenever `active` engages, reveals on pointer glide to the top edge,
 * stays open while hovering, focused, or while any menu/popover is open, and hides cleanly
 * when the pointer leaves or the user scrolls.
 */
export function useTopEdgeAutoHide({
  active,
  host,
  pinned = false,
  revealZonePx = 24,
  holdZonePx = 118,
  hideDelayMs = 360,
}: TopEdgeAutoHideOptions): boolean {
  const [visible, setVisible] = useState<boolean>(false);
  const visibleRef = useRef(visible);
  visibleRef.current = visible;
  const pinnedRef = useRef(pinned);
  pinnedRef.current = pinned;
  const lastClientY = useRef<number>(Number.POSITIVE_INFINITY);
  const hideTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);

  useEffect(() => {
    const clearTimer = () => {
      if (hideTimer.current !== undefined) {
        clearTimeout(hideTimer.current);
        hideTimer.current = undefined;
      }
    };

    if (!active) {
      clearTimer();
      setVisible(false);
      return;
    }

    // Default hidden on entering fullscreen/immersive unless a menu/popover is already open.
    let alive = true;
    const initiallyPinned = pinnedRef.current || hasOpenTopChromeSurface(host.current);
    setVisible(initiallyPinned);

    const shouldHold = () =>
      pinnedRef.current ||
      hasOpenTopChromeSurface(host.current) ||
      hasTopChromeFocus(host.current);

    const scheduleHide = () => {
      clearTimer();
      if (shouldHold()) return;
      hideTimer.current = setTimeout(() => {
        hideTimer.current = undefined;
        if (!shouldHold() && lastClientY.current > holdZonePx) {
          setVisible(false);
        }
      }, hideDelayMs);
    };

    const onPointerMove = (event: PointerEvent) => {
      const y = event.clientY;
      lastClientY.current = y;
      if (y <= revealZonePx) {
        clearTimer();
        if (!visibleRef.current) setVisible(true);
        return;
      }
      if (visibleRef.current) {
        if (y <= holdZonePx || shouldHold()) {
          clearTimer();
        } else if (hideTimer.current === undefined) {
          scheduleHide();
        }
      }
    };

    const onWheel = () => {
      if (!visibleRef.current) return;
      if (lastClientY.current <= holdZonePx || shouldHold()) return;
      clearTimer();
      setVisible(false);
    };

    const onPointerLeaveWindow = () => {
      lastClientY.current = Number.POSITIVE_INFINITY;
      if (visibleRef.current) scheduleHide();
    };

    const onFocusIn = () => {
      if (hasTopChromeFocus(host.current)) {
        clearTimer();
        setVisible(true);
      }
    };

    const onFocusOut = (event: FocusEvent) => {
      const next = event.relatedTarget instanceof Element ? event.relatedTarget : null;
      if (next && host.current && next.closest(".doc-ws-title, .study-toolbar, .ar-reader-header, .doc-ws-tools, .study-docbar")) return;
      queueMicrotask(() => {
        if (alive && visibleRef.current && lastClientY.current > holdZonePx) {
          scheduleHide();
        }
      });
    };

    const onKeyDown = (event: KeyboardEvent) => {
      if (event.isComposing || event.keyCode === 229) return;
      if (event.key === "Escape" && visibleRef.current) {
        if (!shouldHold()) {
          clearTimer();
          setVisible(false);
        } else {
          queueMicrotask(() => {
            if (alive && visibleRef.current && lastClientY.current > holdZonePx && !shouldHold()) {
              scheduleHide();
            }
          });
        }
      }
    };

    window.addEventListener("pointermove", onPointerMove, { passive: true });
    window.addEventListener("wheel", onWheel, { passive: true });
    document.addEventListener("mouseleave", onPointerLeaveWindow);
    document.addEventListener("focusin", onFocusIn);
    document.addEventListener("focusout", onFocusOut);
    window.addEventListener("keydown", onKeyDown);

    return () => {
      alive = false;
      clearTimer();
      window.removeEventListener("pointermove", onPointerMove);
      window.removeEventListener("wheel", onWheel);
      document.removeEventListener("mouseleave", onPointerLeaveWindow);
      document.removeEventListener("focusin", onFocusIn);
      document.removeEventListener("focusout", onFocusOut);
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [active, host, revealZonePx, holdZonePx, hideDelayMs]);

  useEffect(() => {
    if (!active) return;
    if (pinned) {
      if (hideTimer.current !== undefined) {
        clearTimeout(hideTimer.current);
        hideTimer.current = undefined;
      }
      setVisible(true);
    } else if (visibleRef.current && lastClientY.current > holdZonePx && !hasOpenTopChromeSurface(host.current) && !hasTopChromeFocus(host.current)) {
      if (hideTimer.current !== undefined) clearTimeout(hideTimer.current);
      hideTimer.current = setTimeout(() => {
        hideTimer.current = undefined;
        if (!pinnedRef.current && lastClientY.current > holdZonePx && !hasOpenTopChromeSurface(host.current) && !hasTopChromeFocus(host.current)) {
          setVisible(false);
        }
      }, hideDelayMs);
    }
  }, [active, pinned, holdZonePx, hideDelayMs, host]);

  return active ? visible : true;
}

export function useStudyFullscreenAutoHide(
  docFormat: string | undefined,
  immersive: boolean,
  view: string,
  organizerExpanded: boolean,
  host: RefObject<HTMLElement | null>,
  pinned: boolean,
  headlessHost: boolean,
): { autoHide: boolean; visible: boolean } {
  const windowFullscreen = useWindowFullscreen();
  const isPdf = docFormat === "pdf";
  const autoHide =
    !headlessHost &&
    isPdf &&
    !organizerExpanded &&
    (immersive || (windowFullscreen && view === "docOnly"));
  const visible = useTopEdgeAutoHide({
    active: autoHide,
    host,
    pinned,
    revealZonePx: immersive ? 48 : 24,
    holdZonePx: immersive ? 76 : 96,
  });
  return { autoHide, visible };
}
