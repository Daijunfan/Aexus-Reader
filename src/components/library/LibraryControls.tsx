import { useText } from "../../store/i18n";
import { useEffect, useRef, type ReactNode } from "react";
import { X } from "lucide-react";

export interface LibraryAction {
  controlId?: string;
  actionKey?: string;
  title: string;
  run: () => void;
  destructive?: boolean;
  disabled?: boolean;
  checked?: boolean;
}

export function ActionMenu({ anchor, items, surface, close }: {
  anchor: DOMRect;
  surface?: string;
  items: LibraryAction[];
  close: () => void;
}) {
  const menu = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const previous = document.activeElement;
    menu.current?.querySelector<HTMLButtonElement>("button:not(:disabled)")?.focus();
    function dismiss(event: PointerEvent) {
      if (!menu.current?.contains(event.target as Node)) close();
    }
    const reposition = () => close();
    document.addEventListener("pointerdown", dismiss, true);
    window.addEventListener("resize", reposition);
    return () => {
      document.removeEventListener("pointerdown", dismiss, true);
      window.removeEventListener("resize", reposition);
      if (previous instanceof HTMLElement && document.activeElement === document.body) previous.focus();
    };
  }, [anchor, close]);
  const height = Math.min(items.length * 32 + 12, window.innerHeight - 20);
  const top = anchor.bottom + height > window.innerHeight - 6 ? Math.max(6, anchor.top - height) : anchor.bottom + 3;
  return <div className="al-menu" role="menu" data-library-menu={surface} data-control-id={surface === "library-filter" ? "reader.library.filterPopover" : surface === "library-creation" ? "reader.library.creationPopover" : undefined} ref={menu} style={{
    top, left: Math.max(6, Math.min(anchor.left, window.innerWidth - 218))
  }} onKeyDown={event => {
    if (event.key === "Escape" || event.key === "Tab") { close(); return; }
    const entries = Array.from(menu.current?.querySelectorAll<HTMLButtonElement>("button:not(:disabled)") ?? []);
    const index = entries.indexOf(document.activeElement as HTMLButtonElement);
    const delta = event.key === "ArrowDown" ? 1 : event.key === "ArrowUp" ? -1 : 0;
    if (delta && entries.length) { event.preventDefault(); entries[(index + entries.length + delta) % entries.length].focus(); }
  }}>
    {items.map(item => <button key={item.controlId ?? item.title} data-control-id={item.controlId} data-library-action={item.actionKey} role={item.checked === undefined ? "menuitem" : "menuitemradio"} aria-checked={item.checked} disabled={item.disabled} className={item.destructive ? "al-danger" : undefined} onClick={() => { close(); item.run(); }}>{item.checked && "✓  "}{item.title}</button>)}
  </div>;
}

export function LibraryDialog({ title, children, close, locked = false }: {
  title: string; children: ReactNode; close: () => void; locked?: boolean;
}) {
  const t = useText();
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const node = dialog.current;
    node?.showModal();
    return () => node?.close();
  }, []);
  return <dialog className="al-dialog" ref={dialog} aria-labelledby="al-dialog-title"
    onCancel={event => { event.preventDefault(); if (!locked) close(); }}
    onClick={event => { if (event.target === dialog.current && !locked) {
      const rect = dialog.current.getBoundingClientRect();
      if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) close();
    } }}>
    <header><h2 id="al-dialog-title">{title}</h2><button className="al-icon" aria-label={t("关闭","Close")} disabled={locked} onClick={close}><X size={16}/></button></header>
    {children}
  </dialog>;
}
