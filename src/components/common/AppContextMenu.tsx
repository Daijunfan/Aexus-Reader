import "./AppContextMenu.css";
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { Check, ChevronRight } from "lucide-react";
import type { NativeMenuSpec } from "../../api/nativeContextMenu";
import { topLayerPortalHost } from "./AxSelect";

interface MenuRequest {
  items: NativeMenuSpec[];
  x: number;
  y: number;
  resolve: (result: { handled: true; selectedId: string | null }) => void;
}

const VIEWPORT_PAD = 8;

let activeListener: ((req: MenuRequest | null) => void) | null = null;
let currentRequest: MenuRequest | null = null;
let lastPointer = { x: 24, y: 24 };
let pointerTrackingInstalled = false;

function ensurePointerTracking() {
  if (pointerTrackingInstalled || typeof window === "undefined") return;
  pointerTrackingInstalled = true;
  const record = (event: MouseEvent | PointerEvent) => {
    if (Number.isFinite(event.clientX) && Number.isFinite(event.clientY)) {
      lastPointer = { x: event.clientX, y: event.clientY };
    }
  };
  window.addEventListener("contextmenu", record, true);
  window.addEventListener("pointerdown", record, true);
  window.addEventListener("mousedown", record, true);
}

ensurePointerTracking();

export function isAppContextMenuReady(): boolean {
  return typeof document !== "undefined" && Boolean(activeListener);
}

export function openAppContextMenu(
  items: NativeMenuSpec[],
  at?: { x: number; y: number } | null,
): Promise<{ handled: true; selectedId: string | null } | { handled: false }> {
  if (!items.length || !activeListener) {
    return Promise.resolve({ handled: false });
  }
  if (currentRequest) {
    currentRequest.resolve({ handled: true, selectedId: null });
    currentRequest = null;
  }
  return new Promise(resolve => {
    const req: MenuRequest = {
      items,
      x: at && Number.isFinite(at.x) ? at.x : lastPointer.x,
      y: at && Number.isFinite(at.y) ? at.y : lastPointer.y,
      resolve,
    };
    currentRequest = req;
    activeListener?.(req);
  });
}

function clampMenuPosition(x: number, y: number, width: number, height: number) {
  const maxLeft = Math.max(VIEWPORT_PAD, window.innerWidth - width - VIEWPORT_PAD);
  const maxTop = Math.max(VIEWPORT_PAD, window.innerHeight - height - VIEWPORT_PAD);
  const left = x + width <= window.innerWidth - VIEWPORT_PAD ? Math.max(VIEWPORT_PAD, x) : Math.max(VIEWPORT_PAD, Math.min(x - width, maxLeft));
  const top = y + height <= window.innerHeight - VIEWPORT_PAD ? Math.max(VIEWPORT_PAD, y) : Math.max(VIEWPORT_PAD, Math.min(y - height, maxTop));
  return { left, top };
}

function SubmenuPanel({
  items,
  anchorRect,
  onSelect,
  onClose,
}: {
  items: NativeMenuSpec[];
  anchorRect: DOMRect;
  onSelect: (id: string) => void;
  onClose: () => void;
}) {
  const ref = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState({ left: anchorRect.right + 2, top: anchorRect.top - 4 });
  const [openNested, setOpenNested] = useState<{ index: number; rect: DOMRect; trigger: HTMLButtonElement } | null>(null);

  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const { width, height } = el.getBoundingClientRect();
    const openRight = anchorRect.right + 2 + width <= window.innerWidth - VIEWPORT_PAD;
    const left = openRight
      ? anchorRect.right + 2
      : Math.max(VIEWPORT_PAD, anchorRect.left - width - 2);
    const top = Math.max(
      VIEWPORT_PAD,
      Math.min(anchorRect.top - 4, window.innerHeight - height - VIEWPORT_PAD),
    );
    setPos({ left, top });
  }, [anchorRect, items]);

  return (
    <div
      ref={ref}
      className="ax-ctx-menu ax-ctx-submenu"
      role="menu"
      style={{ left: pos.left, top: pos.top }}
      onPointerDown={e => e.stopPropagation()}
      onKeyDown={e => {
        if (e.key === "ArrowLeft") {
          e.preventDefault();
          e.stopPropagation();
          onClose();
        }
      }}
    >
      {items.map((entry, index) => {
        if (entry.kind === "separator") return <hr key={`sep-${index}`} />;
        if (entry.kind === "submenu") {
          const enabled = entry.enabled !== false && entry.items.length > 0;
          const isOpen = openNested?.index === index;
          return (
            <button
              key={`sub-${index}-${entry.label}`}
              type="button"
              role="menuitem"
              aria-haspopup="menu"
              aria-expanded={isOpen}
              disabled={!enabled}
              className={isOpen ? "is-submenu-open" : undefined}
              onMouseEnter={e => {
                if (enabled) setOpenNested({ index, rect: e.currentTarget.getBoundingClientRect(), trigger: e.currentTarget });
              }}
              onClick={e => {
                if (enabled) setOpenNested({ index, rect: e.currentTarget.getBoundingClientRect(), trigger: e.currentTarget });
              }}
              onKeyDown={e => {
                if (enabled && e.key === "ArrowRight") {
                  e.preventDefault();
                  e.stopPropagation();
                  setOpenNested({ index, rect: e.currentTarget.getBoundingClientRect(), trigger: e.currentTarget });
                  requestAnimationFrame(() => {
                    const sub = ref.current?.querySelector<HTMLButtonElement>(":scope > .ax-ctx-submenu > button:not(:disabled)");
                    sub?.focus({ preventScroll: true });
                  });
                }
              }}
            >
              <span className="ax-ctx-check" aria-hidden="true" />
              <span className="ax-ctx-label">{entry.label}</span>
              <ChevronRight size={13} className="ax-ctx-chevron" aria-hidden="true" />
            </button>
          );
        }
        const enabled = entry.enabled !== false;
        const cls = (entry.destructive ? "is-danger " : "") + (entry.checked ? "is-checked" : "");
        return (
          <button
            key={entry.id}
            type="button"
            role="menuitem"
            disabled={!enabled}
            className={cls.trim() || undefined}
            onMouseEnter={() => setOpenNested(null)}
            onClick={() => onSelect(entry.id)}
          >
            <span className="ax-ctx-check" aria-hidden="true">
              {entry.checked ? <Check size={13} strokeWidth={2.3} /> : null}
            </span>
            <span className="ax-ctx-label">{entry.label}</span>
            {entry.accelerator ? <kbd className="ax-ctx-accel">{entry.accelerator}</kbd> : null}
          </button>
        );
      })}
      {openNested && items[openNested.index]?.kind === "submenu" ? (
        <SubmenuPanel
          items={(items[openNested.index] as Extract<NativeMenuSpec, { kind: "submenu" }>).items}
          anchorRect={openNested.rect}
          onSelect={onSelect}
          onClose={() => {
            const trigger = openNested.trigger;
            setOpenNested(null);
            requestAnimationFrame(() => trigger.focus({ preventScroll: true }));
          }}
        />
      ) : null}
    </div>
  );
}

export function AppContextMenuHost() {
  const [request, setRequest] = useState<MenuRequest | null>(null);
  const [pos, setPos] = useState({ left: VIEWPORT_PAD, top: VIEWPORT_PAD });
  const [openSub, setOpenSub] = useState<{ index: number; rect: DOMRect; trigger: HTMLButtonElement } | null>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const previousFocusRef = useRef<HTMLElement | null>(null);

  useEffect(() => {
    ensurePointerTracking();
    activeListener = next => {
      if (next) previousFocusRef.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
      setOpenSub(null);
      setRequest(next);
    };
    return () => {
      if (activeListener) activeListener = null;
      if (currentRequest) {
        currentRequest.resolve({ handled: true, selectedId: null });
        currentRequest = null;
      }
    };
  }, []);

  const finish = (selectedId: string | null) => {
    const pending = currentRequest;
    currentRequest = null;
    setOpenSub(null);
    setRequest(null);
    const prev = previousFocusRef.current;
    previousFocusRef.current = null;
    pending?.resolve({ handled: true, selectedId });
    if (selectedId === null && prev?.isConnected) {
      requestAnimationFrame(() => prev.focus({ preventScroll: true }));
    }
  };

  useLayoutEffect(() => {
    if (!request || !menuRef.current) return;
    const { width, height } = menuRef.current.getBoundingClientRect();
    setPos(clampMenuPosition(request.x, request.y, width, height));
    menuRef.current.focus({ preventScroll: true });
  }, [request]);

  useEffect(() => {
    if (!request) return;
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target as Node | null;
      if (target && (menuRef.current?.contains(target) || (target instanceof Element && target.closest(".ax-ctx-submenu")))) {
        return;
      }
      finish(null);
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        finish(null);
        return;
      }
      if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        const activeMenu = (document.activeElement instanceof Element && document.activeElement.closest(".ax-ctx-menu")) || menuRef.current;
        const buttons = Array.from(activeMenu?.querySelectorAll<HTMLButtonElement>(':scope > button:not(:disabled)') ?? []);
        if (!buttons.length) return;
        event.preventDefault();
        const currentIdx = buttons.indexOf(document.activeElement as HTMLButtonElement);
        const delta = event.key === "ArrowDown" ? 1 : -1;
        const nextIdx = currentIdx < 0 ? (delta > 0 ? 0 : buttons.length - 1) : (currentIdx + delta + buttons.length) % buttons.length;
        buttons[nextIdx]?.focus();
        return;
      }
      if (event.key === "ArrowRight") {
        const active = document.activeElement;
        if (
          active instanceof HTMLButtonElement
          && active.getAttribute("aria-haspopup") === "menu"
          && active.closest(".ax-ctx-menu") === menuRef.current
        ) {
          event.preventDefault();
          active.click();
          requestAnimationFrame(() => {
            const sub = menuRef.current?.querySelector<HTMLButtonElement>(":scope > .ax-ctx-submenu > button:not(:disabled)");
            sub?.focus({ preventScroll: true });
          });
        }
        return;
      }
      if (event.key === "ArrowLeft" && openSub) {
        const activeMenu = document.activeElement instanceof Element ? document.activeElement.closest(".ax-ctx-menu") : null;
        const topSub = menuRef.current?.querySelector(":scope > .ax-ctx-submenu");
        if (activeMenu && activeMenu !== menuRef.current && activeMenu !== topSub) {
          return;
        }
        event.preventDefault();
        const trigger = openSub.trigger;
        setOpenSub(null);
        requestAnimationFrame(() => trigger.focus({ preventScroll: true }));
      }
    };
    const onDismiss = () => finish(null);
    const onScroll = (event: Event) => {
      const target = event.target as Node | null;
      if (target instanceof Element && target.closest(".ax-ctx-menu")) return;
      finish(null);
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown, true);
    window.addEventListener("blur", onDismiss);
    window.addEventListener("resize", onDismiss);
    window.addEventListener("scroll", onScroll, true);
    return () => {
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("keydown", onKeyDown, true);
      window.removeEventListener("blur", onDismiss);
      window.removeEventListener("resize", onDismiss);
      window.removeEventListener("scroll", onScroll, true);
    };
  }, [request, openSub]);

  if (!request) return null;

  const hasAnyCheck = request.items.some(item => item.kind === "item" && item.checked);

  return createPortal(
    <div
      ref={menuRef}
      className="ax-ctx-menu"
      data-unified-context-menu="true"
      role="menu"
      tabIndex={-1}
      style={{ left: pos.left, top: pos.top }}
      onContextMenu={e => e.preventDefault()}
    >
      {request.items.map((entry, index) => {
        if (entry.kind === "separator") return <hr key={`sep-${index}`} />;
        if (entry.kind === "submenu") {
          const enabled = entry.enabled !== false && entry.items.length > 0;
          const isOpen = openSub?.index === index;
          return (
            <button
              key={`sub-${index}-${entry.label}`}
              type="button"
              role="menuitem"
              aria-haspopup="menu"
              aria-expanded={isOpen}
              disabled={!enabled}
              className={isOpen ? "is-submenu-open" : undefined}
              onMouseEnter={e => {
                if (enabled) setOpenSub({ index, rect: e.currentTarget.getBoundingClientRect(), trigger: e.currentTarget });
              }}
              onClick={e => {
                if (enabled) setOpenSub({ index, rect: e.currentTarget.getBoundingClientRect(), trigger: e.currentTarget });
              }}
            >
              {hasAnyCheck ? <span className="ax-ctx-check" aria-hidden="true" /> : null}
              <span className="ax-ctx-label">{entry.label}</span>
              <ChevronRight size={13} className="ax-ctx-chevron" aria-hidden="true" />
            </button>
          );
        }
        const enabled = entry.enabled !== false;
        const isDanger = Boolean(entry.destructive);
        return (
          <button
            key={entry.id}
            type="button"
            role="menuitem"
            disabled={!enabled}
            className={((isDanger ? "is-danger " : "") + (entry.checked ? "is-checked" : "")).trim() || undefined}
            onMouseEnter={() => setOpenSub(null)}
            onClick={() => finish(entry.id)}
          >
            {hasAnyCheck ? (
              <span className="ax-ctx-check" aria-hidden="true">
                {entry.checked ? <Check size={13} strokeWidth={2.3} /> : null}
              </span>
            ) : null}
            <span className="ax-ctx-label">{entry.label}</span>
            {entry.accelerator ? <kbd className="ax-ctx-accel">{entry.accelerator}</kbd> : null}
          </button>
        );
      })}
      {openSub && request.items[openSub.index]?.kind === "submenu" ? (
        <SubmenuPanel
          items={(request.items[openSub.index] as Extract<NativeMenuSpec, { kind: "submenu" }>).items}
          anchorRect={openSub.rect}
          onSelect={id => finish(id)}
          onClose={() => {
            const trigger = openSub.trigger;
            setOpenSub(null);
            requestAnimationFrame(() => trigger.focus({ preventScroll: true }));
          }}
        />
      ) : null}
    </div>,
    topLayerPortalHost(),
  );
}
