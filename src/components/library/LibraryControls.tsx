import { useText } from "../../store/i18n";
import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import { X } from "lucide-react";
import "./LibraryDialogChrome.css";

export { ActionMenu } from "../common/ActionMenu";
export type { ActionItem as LibraryAction } from "../common/ActionMenu";

type Job = () => Promise<void>;

export function useLibraryJob() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const lock = useRef(false);
  const run = useCallback(async (job: Job) => {
    if (lock.current) return;
    lock.current = true; setBusy(true); setError("");
    try { await job(); } catch (err) { setError(String(err)); }
    finally { lock.current = false; setBusy(false); }
  }, []);
  return { busy, error, run, clearError:()=>setError("") };
}

export function LibraryDialog({ title, children, close, locked = false, className = "", showHeader = true }: {
  title: string; children: ReactNode; close: () => void; locked?: boolean; className?: string; showHeader?: boolean;
}) {
  const t = useText();
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const node = dialog.current;
    node?.showModal();
    return () => node?.close();
  }, []);
  return <dialog className={`al-dialog ${className}`} ref={dialog}
    aria-labelledby={showHeader ? "al-dialog-title" : undefined} aria-label={showHeader ? undefined : title}
    onCancel={event => { event.preventDefault(); if (!locked) close(); }}
    onClick={event => { if (event.target === dialog.current && !locked) {
      const rect = dialog.current.getBoundingClientRect();
      if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) close();
    } }}>
    {showHeader && <header><h2 id="al-dialog-title">{title}</h2><button className="al-icon" aria-label={t("关闭","Close")} disabled={locked} onClick={close}><X size={16}/></button></header>}
    {children}
  </dialog>;
}

export function LibraryDialogActions({ confirmTitle, cancelTitle, close, locked = false, confirmDisabled = false, autoFocusConfirm = false }: {
  confirmTitle: string; cancelTitle?: string; close: () => void; locked?: boolean; confirmDisabled?: boolean; autoFocusConfirm?: boolean;
}) {
  const t = useText();
  return <div className="al-dialog-actions">
    <button type="button" disabled={locked} onClick={close}>{cancelTitle ?? t("取消", "Cancel")}</button>
    <button type="submit" className="al-primary" disabled={locked || confirmDisabled} autoFocus={autoFocusConfirm}>{confirmTitle}</button>
  </div>;
}
