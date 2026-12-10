import { Fragment, useEffect, useLayoutEffect, useRef, useState } from "react";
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
}

const VIEWPORT_INSET = 6;
const ANCHOR_GAP = 3;

export function ActionMenu({ anchor, items, surface, close }: {
  anchor: DOMRect;
  surface?: string;
  items: ActionItem[];
  close: () => void;
}) {
  const menu = useRef<HTMLDivElement>(null);
  const dismissMenu = useRef(close);
  dismissMenu.current = close;
  const [position, setPosition] = useState({ top: VIEWPORT_INSET, left: VIEWPORT_INSET });

  useLayoutEffect(() => {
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
  }, [anchor, items]);

  useEffect(() => {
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
  }, [anchor]);

  useEffect(() => {
    const element = menu.current;
    const active = document.activeElement;
    // A nested menu can replace its items at the same anchor in one React commit.
    if (element && (active === element || !element.contains(active))) {
      (element.querySelector<HTMLButtonElement>("button:not(:disabled)") ?? element).focus();
    }
  }, [items]);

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
    {items.map((item, index) => <Fragment key={item.controlId ?? item.actionKey ?? `${item.title}:${index}`}>
      {item.separatorBefore && <hr role="separator"/>}
      <button data-control-id={item.controlId} data-library-action={item.actionKey}
        role={item.toggle ? "menuitemcheckbox" : item.checked === undefined ? "menuitem" : "menuitemradio"} aria-checked={item.checked}
        disabled={item.disabled} className={item.destructive ? "al-danger" : undefined}
        onClick={() => { close(); item.run(); }}>
        {item.checked && "✓  "}{item.title}
      </button>
    </Fragment>)}
  </div>;
}
