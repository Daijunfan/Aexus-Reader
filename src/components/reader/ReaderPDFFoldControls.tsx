import { useEffect, useId, useLayoutEffect, useRef, useState, type KeyboardEvent } from "react";
import { createPortal } from "react-dom";
import { ChevronRight } from "lucide-react";
import type { AexusDocument, PdfReadingFold } from "../../types/aexus";
import { useText } from "../../store/i18n";
import type { ReaderFolds } from "./readerFolds";
import "../common/ActionMenu.css";
import "./ReaderPDFFoldControls.css";

const MENU_INSET = 6;
const MENU_GAP = 3;
type MenuItem = {
  id: string;
  title: string;
  disabled?: boolean;
  separatorBefore?: boolean;
} & ({ kind: "submenu"; items: MenuItem[] } | { kind: "action"; run: () => void });
type MenuFocus = { edge: "first" | "last"; serial: number };
interface MenuBranch { itemID: string; anchor: HTMLButtonElement; focus: MenuFocus | null }
interface PanelProps {
  id: string;
  label: string;
  anchor: HTMLElement;
  items: MenuItem[];
  depth: number;
  focus: MenuFocus | null;
  expanded?: string;
  childID: string;
  expand: (id: string, anchor: HTMLButtonElement, focus: boolean) => void;
  closeChildren: () => void;
  back: () => void;
  close: () => void;
  invoke: (action: () => void) => void;
}
function enabledButtons(panel: HTMLElement | null) {
  return Array.from(panel?.querySelectorAll<HTMLButtonElement>("button:not(:disabled)") ?? []);
}
function focusMenuItem(panel: HTMLElement | null, target?: HTMLButtonElement) {
  if (!panel) return;
  (target ?? panel).focus({ preventScroll: true });
  if (!target) return;
  const item = target.getBoundingClientRect(), bounds = panel.getBoundingClientRect();
  const top = bounds.top + panel.clientTop, bottom = top + panel.clientHeight;
  if (item.top < top) panel.scrollTop -= top - item.top;
  else if (item.bottom > bottom) panel.scrollTop += item.bottom - bottom;
}
function focusPanel(panel: HTMLElement | null, edge: "first" | "last" = "first") {
  const buttons = enabledButtons(panel);
  focusMenuItem(panel, edge === "last" ? buttons.at(-1) : buttons[0]);
}
function FoldMenuPanel({ id, label, anchor, items, depth, focus, expanded, childID, expand, closeChildren, back, close, invoke }: PanelProps) {
  const element = useRef<HTMLDivElement>(null), dismiss = useRef(close);
  const [position, setPosition] = useState({ left: MENU_INSET, top: MENU_INSET });
  useLayoutEffect(() => { dismiss.current = close; });
  useLayoutEffect(() => {
    const panel = element.current;
    if (!panel) return;
    const place = () => {
      if (!anchor.isConnected || !anchor.getClientRects().length) { dismiss.current(); return; }
      const source = anchor.getBoundingClientRect(), { width, height } = panel.getBoundingClientRect();
      const nextTo = source.right + MENU_GAP, below = source.bottom + MENU_GAP;
      const left = depth ? (nextTo + width <= window.innerWidth - MENU_INSET ? nextTo : source.left - width - MENU_GAP) : source.left;
      const top = depth ? source.top : below + height <= window.innerHeight - MENU_INSET ? below : source.top - height - MENU_GAP;
      const next = { left: Math.max(MENU_INSET, Math.min(left, window.innerWidth - width - MENU_INSET)),
        top: Math.max(MENU_INSET, Math.min(top, window.innerHeight - height - MENU_INSET)) };
      setPosition(previous => previous.left === next.left && previous.top === next.top ? previous : next);
    };
    place();
    const resize = new ResizeObserver(place); resize.observe(panel); resize.observe(anchor);
    // A clamped parent can move without resizing its opener; follow its committed position.
    const parent = anchor.closest('[role="menu"]'), moves = new MutationObserver(place);
    if (parent) moves.observe(parent, { attributes: true, attributeFilter: ["style"] });
    return () => { resize.disconnect(); moves.disconnect(); };
  }, [anchor, depth]);
  useLayoutEffect(() => { if (focus) focusPanel(element.current, focus.edge); }, [anchor, focus?.serial]);
  useLayoutEffect(() => {
    const active = document.activeElement;
    if (active instanceof HTMLButtonElement && active.disabled && element.current?.contains(active)) focusPanel(element.current);
  }, [items]);
  function activate(item: MenuItem, button: HTMLButtonElement) {
    if (item.disabled) return;
    if (item.kind === "submenu") expand(item.id, button, true); else invoke(item.run);
  }
  function keyDown(event: KeyboardEvent<HTMLDivElement>) {
    if (event.defaultPrevented || event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229) return;
    if (event.key === "Tab") { event.stopPropagation(); close(); return; }
    if (event.key === "Escape") {
      event.preventDefault(); event.stopPropagation(); if (depth) back(); else close(); return;
    }
    if (event.ctrlKey || event.metaKey || event.altKey) return;
    const buttons = enabledButtons(element.current);
    const active = document.activeElement instanceof HTMLButtonElement ? document.activeElement : null;
    const index = active ? buttons.indexOf(active) : -1;
    const item = active && items.find(value => value.id === active.dataset.foldMenuId);
    if (event.key === "ArrowLeft") {
      event.preventDefault(); event.stopPropagation(); if (depth) back(); return;
    }
    if (event.key === "ArrowRight") {
      event.preventDefault(); event.stopPropagation();
      if (active && item?.kind === "submenu" && !item.disabled) expand(item.id, active, true);
      return;
    }
    if ((event.key === "Enter" || event.key === " ") && active && item) {
      event.preventDefault(); event.stopPropagation(); if (!event.repeat) activate(item, active); return;
    }
    if (!buttons.length) return;
    const next = event.key === "Home" ? 0 : event.key === "End" ? buttons.length - 1
      : event.key === "ArrowDown" ? (index + 1) % buttons.length
      : event.key === "ArrowUp" ? (index < 0 ? buttons.length - 1 : (index + buttons.length - 1) % buttons.length) : null;
    if (next !== null) {
      event.preventDefault(); event.stopPropagation();
      focusMenuItem(element.current, buttons[next]);
      if (buttons[next].dataset.foldMenuId !== expanded) closeChildren();
    }
  }
  return <div ref={element} id={id} className="ax-action-menu ar-pdf-fold-menu" role="menu" tabIndex={-1}
    aria-labelledby={anchor.id || undefined} aria-label={anchor.id ? undefined : label} data-fold-menu-depth={depth}
    style={position} onKeyDown={keyDown} onScroll={closeChildren}>
    {items.map((item, index) => <div className="ar-pdf-fold-menu-entry" role="none" key={item.id}>
      {item.separatorBefore && <hr role="separator"/>}
      <button id={id + "-item-" + index} type="button" role="menuitem" tabIndex={-1} data-fold-menu-id={item.id}
        aria-haspopup={item.kind === "submenu" ? "menu" : undefined}
        aria-expanded={item.kind === "submenu" ? expanded === item.id : undefined}
        aria-controls={item.kind === "submenu" && expanded === item.id ? childID : undefined} disabled={item.disabled}
        onPointerEnter={event => {
          if (item.disabled) { closeChildren(); return; }
          event.currentTarget.focus({ preventScroll: true });
          if (item.kind === "submenu") expand(item.id, event.currentTarget, false); else closeChildren();
        }} onClick={event => activate(item, event.currentTarget)}>
        <span>{item.title}</span>{item.kind === "submenu" && <ChevronRight size={12} aria-hidden="true"/>}</button>
    </div>)}
  </div>;
}

export interface ReaderFoldExportActions {
  running: boolean;
  choose: (kind: "pdf" | "png", fold?: PdfReadingFold) => void;
  cancel: () => void;
}
export interface ReaderPDFFoldControlsProps {
  document: AexusDocument;
  page: number;
  scopeKey: string;
  busy: boolean;
  controls: ReaderFolds;
  onEdit: (fold?: PdfReadingFold) => void;
  exportActions?: ReaderFoldExportActions;
}
export function ReaderPDFFoldControls({ document: doc, page, scopeKey, busy, controls, onEdit, exportActions }: ReaderPDFFoldControlsProps) {
  const t = useText(), trigger = useRef<HTMLButtonElement>(null), menuRoot = useRef<HTMLDivElement>(null), serial = useRef(0);
  const [anchor, setAnchor] = useState<{ element: HTMLButtonElement; focus: MenuFocus; scope: string } | null>(null);
  const currentAnchor = anchor?.scope === scopeKey ? anchor : null;
  const [branches, setBranches] = useState<MenuBranch[]>([]);
  const menuID = "reader-pdf-folds-" + useId(), panelID = (depth: number) => menuID + "-level-" + depth;
  function close(restoreFocus = true) {
    const active = document.activeElement;
    if (restoreFocus && (active === document.body || menuRoot.current?.contains(active))) trigger.current?.focus({ preventScroll: true });
    setAnchor(null); setBranches([]);
  }
  function closeChildren(depth: number) {
    const branch = branches[depth], active = document.activeElement;
    const activeDepth = active instanceof HTMLElement ? Number(active.closest<HTMLElement>("[data-fold-menu-depth]")?.dataset.foldMenuDepth ?? -1) : -1;
    if (branch && (active === document.body || menuRoot.current?.contains(active) && activeDepth > depth)) {
      if (branch.anchor.isConnected && !branch.anchor.disabled) branch.anchor.focus({ preventScroll: true });
      else focusPanel(document.getElementById(panelID(depth)));
    }
    setBranches(previous => previous.length > depth ? previous.slice(0, depth) : previous);
  }
  function expand(depth: number, itemID: string, opener: HTMLButtonElement, focus: boolean) {
    if (opener.disabled || !opener.isConnected) return;
    const intent = focus ? { edge: "first" as const, serial: ++serial.current } : null;
    setBranches(previous => {
      const current = previous[depth];
      if (!focus && current?.itemID === itemID && current.anchor === opener) return previous;
      return [...previous.slice(0, depth), { itemID, anchor: opener, focus: intent }];
    });
  }
  function open(edge: "first" | "last") {
    const button = trigger.current;
    if (!button || button.disabled) return;
    setBranches([]); setAnchor({ element: button, focus: { edge, serial: ++serial.current }, scope: scopeKey });
  }
  const invoke = (action: () => void) => {
    trigger.current?.focus({ preventScroll: true });
    close(false); action();
  };
  const foldExport = (fold?: PdfReadingFold): MenuItem => ({
    id: "export", kind: "submenu", title: fold ? t("导出此折叠区域", "Export this folded region") : t("导出折叠后的文档", "Export the folded document"),
    disabled: busy || !exportActions || exportActions.running,
    items: exportActions ? [
      { id: "pdf", kind: "action", title: "PDF…", run: () => exportActions.choose("pdf", fold) },
      { id: "png", kind: "action", title: t("PNG 长图…", "PNG long image…"), run: () => exportActions.choose("png", fold) },
    ] : [],
  });
  const folds = doc.pdfReadingFolds ?? [];
  const items: MenuItem[] = [
    { id: "page", kind: "action", title: t("折叠本页", "Fold this page"), disabled: busy || page < 0 || page >= (doc.virtualPDF?.pages.length ?? doc.pageCount),
      run: () => { void controls.save({ id: crypto.randomUUID(), title: t("第 " + (page + 1) + " 页", "Page " + (page + 1)), collapsed: true, bands: [{ pageIndex: page, from: 0, to: 1 }] }); } },
    { id: "range", kind: "action", title: t("输入折叠范围…", "Enter a fold range…"), disabled: busy, run: () => onEdit() },
    ...(folds.length ? [exportActions?.running
      ? { id: "cancel-export", kind: "action" as const, title: t("取消正在进行的导出", "Cancel the current export"), separatorBefore: true, run: exportActions.cancel }
      : { ...foldExport(), separatorBefore: true }] : []),
    ...folds.map<MenuItem>(fold => ({ id: "fold:" + fold.id, kind: "submenu", title: fold.title, disabled: busy, items: [
      { id: "preview", kind: "action", title: controls.previewed.has(fold.id) ? t("恢复折叠", "Restore fold") : t("展开预览并调整边界", "Expand preview and adjust edges"), disabled: busy,
        run: () => controls.previewed.has(fold.id) ? controls.restore(fold.id) : controls.preview(fold.id) },
      { id: "edit", kind: "action", title: t("调整范围…", "Adjust range…"), disabled: busy, run: () => onEdit(fold) },
      foldExport(fold),
      { id: "remove", kind: "action", title: t("取消折叠", "Remove fold"), disabled: busy, run: () => { void controls.remove(fold); } },
    ] })),
  ];
  const panels: { id: string; label: string; anchor: HTMLElement; items: MenuItem[]; focus: MenuFocus | null }[] = currentAnchor
    ? [{ id: panelID(0), label: t("书页折叠", "Page folds"), anchor: currentAnchor.element, items, focus: currentAnchor.focus }] : [];
  let levelItems = items;
  for (const branch of branches) {
    const item = levelItems.find(value => value.id === branch.itemID);
    if (!item || item.kind !== "submenu" || item.disabled || !branch.anchor.isConnected) break;
    panels.push({ id: panelID(panels.length), label: item.title, anchor: branch.anchor, items: item.items, focus: branch.focus });
    levelItems = item.items;
  }
  useLayoutEffect(() => { close(false); }, [scopeKey]);
  useLayoutEffect(() => {
    if (!currentAnchor) return;
    let current = items, depth = 0;
    for (const branch of branches) {
      const item = current.find(value => value.id === branch.itemID);
      if (!item || item.kind !== "submenu" || item.disabled || !branch.anchor.isConnected || branch.anchor.dataset.foldMenuId !== item.id) break;
      current = item.items; depth++;
    }
    if (depth < branches.length) closeChildren(depth);
  }, [items, branches, currentAnchor]);
  useEffect(() => {
    if (!currentAnchor) return;
    const root = menuRoot.current, button = trigger.current;
    const dismiss = (event: PointerEvent) => { if (!root?.contains(event.target as Node) && !button?.contains(event.target as Node)) close(false); };
    const move = (event: Event) => { if (!root?.contains(event.target as Node)) close(); };
    document.addEventListener("pointerdown", dismiss, true);
    window.addEventListener("resize", move); window.addEventListener("scroll", move, true);
    return () => {
      document.removeEventListener("pointerdown", dismiss, true);
      window.removeEventListener("resize", move); window.removeEventListener("scroll", move, true);
    };
  }, [currentAnchor]);
  return <>
    <button ref={trigger} id={menuID + "-trigger"} type="button" className="ar-pdf-fold-control" disabled={busy || doc.format !== "pdf"}
      data-control-id="reader.drawer.pdfFolds" aria-label={t("书页折叠", "Page folds")} title={t("书页折叠", "Page folds")}
      aria-haspopup="menu" aria-expanded={Boolean(currentAnchor)} aria-controls={currentAnchor ? panelID(0) : undefined}
      onKeyDown={event => {
        if (event.defaultPrevented || event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229 || event.ctrlKey || event.metaKey || event.altKey) return;
        if (event.key === "ArrowDown" || event.key === "ArrowUp") { event.preventDefault(); event.stopPropagation(); open(event.key === "ArrowUp" ? "last" : "first"); }
        else if (event.repeat && (event.key === "Enter" || event.key === " ")) event.preventDefault();
      }} onClick={() => currentAnchor ? close() : open("first")}>
      <svg width="12" height="12" viewBox="0 0 24 24" aria-hidden="true" focusable="false" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round">
        <path d="M5 8H3V3H21V8H19M5 16H3V21H21V16H19M12 2V10M8.5 6.5L12 10L15.5 6.5M12 22V14M8.5 17.5L12 14L15.5 17.5"/>
      </svg>
      <span>{t("折叠", "Folds")}</span>
    </button>
    {currentAnchor && createPortal(<div ref={menuRoot} data-reader-fold-menu>
      {panels.map((panel, depth) => <FoldMenuPanel key={panel.id} {...panel} depth={depth} childID={panelID(depth + 1)}
        expanded={depth + 1 < panels.length ? branches[depth]?.itemID : undefined}
        expand={(id, opener, focus) => expand(depth, id, opener, focus)} closeChildren={() => closeChildren(depth)}
        back={() => closeChildren(depth - 1)} close={() => close()} invoke={invoke}/>)}
    </div>, trigger.current?.closest<HTMLDialogElement>("dialog[open]") ?? document.body)}
  </>;
}
