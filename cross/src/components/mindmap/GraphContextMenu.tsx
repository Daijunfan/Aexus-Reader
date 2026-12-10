import { createContext, useContext, useLayoutEffect, useRef, useState, type KeyboardEvent, type ReactNode, type RefObject } from "react";
import { createPortal } from "react-dom";
import type { Point } from "./GraphSurfaceGeometry";

interface Props {
  point: Point;
  width: number;
  height: number;
  label: string;
  onDismiss: () => void;
  children: ReactNode;
}

interface MenuPlacement {
  element: RefObject<HTMLDivElement | null>;
  width: number;
  height: number;
  onDismiss: () => void;
}
const PlacementContext = createContext<MenuPlacement | null>(null);
const MENU_INSET = 4;
const MIN_MENU_WIDTH = 152;
const SUBMENU_GAP = 2;
const MENU_ITEMS = '[role="menuitem"]:not(:disabled),[role="menuitemradio"]:not(:disabled)';

function focusFirst(menu: HTMLDivElement | null) {
  menu?.querySelector<HTMLButtonElement>(MENU_ITEMS)?.focus({ preventScroll: true });
}

function navigateMenu(event: KeyboardEvent<HTMLDivElement>, onDismiss: () => void, onBack?: () => void) {
  event.stopPropagation();
  if (event.defaultPrevented || event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229) return;
  if (onBack && (event.key === "ArrowLeft" || event.key === "Escape")) {
    event.preventDefault(); onBack(); return;
  }
  if (event.key === "Escape") { event.preventDefault(); onDismiss(); return; }
  if (event.key === "Tab") { onDismiss(); return; }
  const buttons = [...event.currentTarget.querySelectorAll<HTMLButtonElement>(MENU_ITEMS)];
  if (!buttons.length) return;
  const current = buttons.findIndex(button => button === document.activeElement);
  let next = -1;
  if (event.key === "ArrowDown") next = (current + 1) % buttons.length;
  if (event.key === "ArrowUp") next = (current < 0 ? buttons.length - 1 : current - 1 + buttons.length) % buttons.length;
  if (event.key === "Home") next = 0;
  if (event.key === "End") next = buttons.length - 1;
  if (event.key.length === 1 && !event.ctrlKey && !event.metaKey && !event.altKey) {
    for (let offset = 1; offset <= buttons.length; offset++) {
      const index = (current + offset + buttons.length) % buttons.length;
      if (buttons[index].textContent?.trim().toLocaleLowerCase().startsWith(event.key.toLocaleLowerCase())) {
        next = index; break;
      }
    }
  }
  if (next < 0) return;
  event.preventDefault();
  buttons[next].focus({ preventScroll: true });
  buttons[next].scrollIntoView({ block: "nearest" });
}

/** Placement and keyboard behavior for the active MapCanvasInteraction NSMenu contract. */
export function GraphContextMenu({ point, width, height, label, onDismiss, children }: Props) {
  const element = useRef<HTMLDivElement>(null);
  const availableWidth = Math.max(1, width - MENU_INSET * 2);
  const availableHeight = Math.max(1, height - MENU_INSET * 2);
  useLayoutEffect(() => {
    const menu = element.current;
    if (!menu) return;
    function place() {
      if (!menu) return;
      const box = menu.getBoundingClientRect();
      menu.style.left = Math.max(MENU_INSET, Math.min(point.x, width - box.width - MENU_INSET)) + "px";
      menu.style.top = Math.max(MENU_INSET, Math.min(point.y, height - box.height - MENU_INSET)) + "px";
    }
    place();
    const observer = new ResizeObserver(place);
    observer.observe(menu);
    return () => observer.disconnect();
  }, [point.x, point.y, width, height]);
  useLayoutEffect(() => { focusFirst(element.current); }, [point.x, point.y]);
  return <PlacementContext.Provider value={{ element, width, height, onDismiss }}>
    <div ref={element} role="menu" aria-label={label} className="gs-menu gs-context"
      onKeyDown={event => navigateMenu(event, onDismiss)}
      style={{ left: point.x, top: point.y, minWidth: Math.min(MIN_MENU_WIDTH, availableWidth),
        maxWidth: availableWidth, maxHeight: availableHeight }}>
      {children}
    </div>
  </PlacementContext.Provider>;
}

interface SubmenuProps {
  id: string;
  label: string;
  anchor: HTMLButtonElement;
  onBack: () => void;
  children: ReactNode;
}

/** Side menus share the canvas surface so its theme and outside-click ownership remain intact. */
export function GraphContextSubmenu({ id, label, anchor, onBack, children }: SubmenuProps) {
  const placement = useContext(PlacementContext);
  const element = useRef<HTMLDivElement>(null);
  const [surface, setSurface] = useState<HTMLElement | null>(null);
  const root = placement?.element;
  const width = placement?.width ?? 0, height = placement?.height ?? 0;
  const availableWidth = Math.max(1, width - MENU_INSET * 2);
  const availableHeight = Math.max(1, height - MENU_INSET * 2);
  useLayoutEffect(() => { setSurface(root?.current?.parentElement ?? null); }, [root]);
  useLayoutEffect(() => {
    const menu = element.current;
    if (!menu || !surface || !anchor.isConnected) return;
    function place() {
      if (!menu || !surface || !anchor.isConnected) return;
      const origin = surface.getBoundingClientRect();
      const owner = anchor.closest('[role="menu"]')?.getBoundingClientRect();
      const row = anchor.getBoundingClientRect(), box = menu.getBoundingClientRect();
      const right = (owner?.right ?? row.right) - origin.left + SUBMENU_GAP;
      const left = (owner?.left ?? row.left) - origin.left - box.width - SUBMENU_GAP;
      const preferred = right + box.width <= width - MENU_INSET ? right : left;
      menu.style.left = Math.max(MENU_INSET, Math.min(preferred, width - box.width - MENU_INSET)) + "px";
      menu.style.top = Math.max(MENU_INSET, Math.min(row.top - origin.top - MENU_INSET, height - box.height - MENU_INSET)) + "px";
      menu.style.visibility = "visible";
    }
    place();
    const observer = new ResizeObserver(place);
    observer.observe(menu);
    surface.addEventListener("scroll", place, true);
    return () => { observer.disconnect(); surface.removeEventListener("scroll", place, true); };
  }, [anchor, surface, width, height]);
  useLayoutEffect(() => { if (surface) focusFirst(element.current); }, [anchor, surface]);
  if (!surface || !placement) return null;
  return createPortal(<div ref={element} id={id} role="menu" aria-label={label}
    className="gs-menu gs-context gnc-submenu" onKeyDown={event => navigateMenu(event, placement.onDismiss, onBack)}
    style={{ left: MENU_INSET, top: MENU_INSET, visibility: "hidden",
      minWidth: Math.min(MIN_MENU_WIDTH, availableWidth), maxWidth: availableWidth, maxHeight: availableHeight }}>
    {children}
  </div>, surface);
}
