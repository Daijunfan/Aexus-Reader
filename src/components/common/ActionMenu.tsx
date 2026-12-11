import { Fragment, useEffect, useLayoutEffect, useRef, useState } from "react";
import { canUseNativeContextMenu, showNativeContextMenu, type NativeMenuSpec } from "../../api/nativeContextMenu";
import "./ActionMenu.css";

export interface ActionItem {
  controlId?: string;
  actionKey?: string;
  title: string;
  run: () => void;
  destructive?: boolean;
  disabled?: boolean;
  checked?: boolean;
  toggle?: boolean;
  separatorBefore?: boolean;
  accelerator?: string;
  children?: ActionItem[];
}

const VIEWPORT_INSET = 6;
const ANCHOR_GAP = 3;

function toNativeSpecs(items: ActionItem[], handlers: Map<string, () => void>, prefix = "a"): NativeMenuSpec[] {
  const out: NativeMenuSpec[] = [];
  items.forEach((item, index) => {
    if (item.separatorBefore && out.length > 0) {
      out.push({ kind: "separator" });
    }
    const id = `${prefix}_${index}`;
    if (item.children && item.children.length > 0) {
      out.push({
        kind: "submenu",
        label: item.title,
        enabled: !item.disabled,
        items: toNativeSpecs(item.children, handlers, id),
      });
    } else {
      handlers.set(id, item.run);
      out.push({
        kind: "item",
        id,
        label: item.title,
        enabled: !item.disabled,
        checked: item.checked,
        accelerator: item.accelerator,
      });
    }
  });
  return out;
}

export function ActionMenu({ anchor, items, surface, close }: {
  anchor: DOMRect;
  surface?: string;
  items: ActionItem[];
  close: () => void;
}) {
  const menu = useRef<HTMLDivElement>(null);
  const dismissMenu = useRef(close);
  dismissMenu.current = close;
  const itemsRef = useRef(items);
  itemsRef.current = items;
  const isPointerAnchor = anchor.width === 0 && anchor.height === 0;
  // Genuine OS native menu (NSMenu / TrackPopupMenu) is used for right-click context menus (0x0 pointer anchor);
  // toolbar dropdowns (non-zero button rect) render as themed in-app popovers matching Swift ReaderCustomPopoverButton.
  const [useDomFallback, setUseDomFallback] = useState(() => !isPointerAnchor || !canUseNativeContextMenu());
  const [submenuPath, setSubmenuPath] = useState<number[]>([]);
  const [position, setPosition] = useState({ top: VIEWPORT_INSET, left: VIEWPORT_INSET });

  useEffect(() => {
    if (useDomFallback) return;
    let cancelled = false;
    const handlers = new Map<string, () => void>();
    const specs = toNativeSpecs(itemsRef.current, handlers);
    void showNativeContextMenu(specs, null).then(result => {
      if (cancelled) return;
      if (!result.handled) {
        setUseDomFallback(true);
        return;
      }
      dismissMenu.current();
      if (result.selectedId) {
        handlers.get(result.selectedId)?.();
      }
    });
    return () => {
      cancelled = true;
    };
  }, [anchor, items, useDomFallback]);

  useLayoutEffect(() => {
    if (!useDomFallback) return;
    const element = menu.current;
    if (!element) return;
    const place = () => {
      const { width, height } = element.getBoundingClientRect();
      const below = anchor.bottom + ANCHOR_GAP;
      const preferredTop = below + height <= window.innerHeight - VIEWPORT_INSET
        ? below : anchor.top - height - ANCHOR_GAP;
      const top = Math.max(VIEWPORT_INSET, Math.min(preferredTop, window.innerHeight - height - VIEWPORT_INSET));
      const left = Math.max(VIEWPORT_INSET, Math.min(anchor.left, window.innerWidth - width - VIEWPORT_INSET));
      setPosition(current => current.top === top && current.left === left ? current : { top, left });
    };
    place();
    const observer = new ResizeObserver(place);
    observer.observe(element);
    return () => observer.disconnect();
  }, [anchor, items, useDomFallback]);

  useEffect(() => {
    if (!useDomFallback) return;
    const previous = document.activeElement;
    const element = menu.current;
    (element?.querySelector<HTMLButtonElement>("button:not(:disabled)") ?? element)?.focus({ preventScroll: true });
    function dismiss(event: PointerEvent) {
      if (!element?.contains(event.target as Node)) dismissMenu.current();
    }
    const reposition = () => dismissMenu.current();
    document.addEventListener("pointerdown", dismiss, true);
    window.addEventListener("resize", reposition);
    return () => {
      document.removeEventListener("pointerdown", dismiss, true);
      window.removeEventListener("resize", reposition);
      if (previous instanceof HTMLElement && previous.isConnected && document.activeElement === document.body) {
        previous.focus({ preventScroll: true });
      }
    };
  }, [anchor, useDomFallback]);

  useEffect(() => {
    if (!useDomFallback) return;
    const element = menu.current;
    const active = document.activeElement;
    if (element && (active === element || !element.contains(active))) {
      (element.querySelector<HTMLButtonElement>("button:not(:disabled)") ?? element).focus();
    }
  }, [items, useDomFallback]);

  if (!useDomFallback) {
    return null;
  }

  let currentItems = items;
  let currentHeader: string | null = null;
  for (const idx of submenuPath) {
    const parent = currentItems[idx];
    if (parent?.children?.length) {
      currentHeader = parent.title;
      currentItems = parent.children;
    } else {
      break;
    }
  }

  return <div className="ax-action-menu al-menu" role="menu" tabIndex={-1}
    data-library-menu={surface}
    data-control-id={surface === "library-filter" ? "reader.library.filterPopover" : surface === "library-creation" ? "reader.library.creationPopover" : undefined}
    ref={menu} style={position} onKeyDown={event => {
      if (event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229) return;
      if (event.key === "Escape" || event.key === "Tab") {
        if (event.key === "Escape") { event.preventDefault(); event.stopPropagation(); }
        close();
        return;
      }
      if (event.ctrlKey || event.metaKey || event.altKey) return;
      const entries = Array.from(menu.current?.querySelectorAll<HTMLButtonElement>("button:not(:disabled)") ?? []);
      if (!entries.length) return;
      const index = entries.indexOf(document.activeElement as HTMLButtonElement);
      const next = event.key === "Home" ? 0 : event.key === "End" ? entries.length - 1
        : event.key === "ArrowDown" ? (index + 1) % entries.length
        : event.key === "ArrowUp" ? (index < 0 ? entries.length - 1 : (index + entries.length - 1) % entries.length)
        : null;
      if (next !== null) {
        event.preventDefault();
        event.stopPropagation();
        entries[next].focus();
      }
    }}>
    {currentHeader && <>
      <button type="button" role="menuitem" onClick={() => setSubmenuPath(p => p.slice(0, -1))}>‹ {currentHeader}</button>
      <hr role="separator"/>
    </>}
    {currentItems.map((item, index) => <Fragment key={item.controlId ?? item.actionKey ?? `${item.title}:${index}`}>
      {item.separatorBefore && <hr role="separator"/>}
      <button data-control-id={item.controlId} data-library-action={item.actionKey}
        role={item.toggle ? "menuitemcheckbox" : item.checked === undefined ? "menuitem" : "menuitemradio"} aria-checked={item.checked}
        disabled={item.disabled} className={item.destructive ? "al-danger" : undefined}
        onClick={() => {
          if (item.children?.length) { setSubmenuPath(p => [...p, index]); return; }
          close();
          item.run();
        }}>
        {item.checked && "✓  "}{item.title}{item.children?.length ? "  ›" : ""}
      </button>
    </Fragment>)}
  </div>;
}
