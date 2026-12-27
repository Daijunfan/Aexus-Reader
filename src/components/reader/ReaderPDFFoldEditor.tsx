import { useId, useLayoutEffect, useRef, useState, type FormEvent, type KeyboardEvent } from "react";
import type { PdfReadingFold } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import "./ReaderPDFFoldEditor.css";

export interface ReaderPDFFoldEditorProps {
  scopeKey: string;
  pageCount: number;
  page: number;
  initial?: PdfReadingFold;
  newFoldID?: string;
  busy: boolean;
  error?: string;
  conflict?: boolean;
  onSave: (fold: PdfReadingFold, previous?: PdfReadingFold) => Promise<boolean>;
  onClose: () => void;
  onPending?: (pending: boolean) => void;
}
type NumericField = "firstPage" | "lastPage" | "fromPercent" | "toPercent";
interface Draft {
  scopeKey: string; id: string; previous?: PdfReadingFold; title: string;
  firstPage: string; lastPage: string; fromPercent: string; toPercent: string;
}
function initialDraft(scopeKey: string, initial: PdfReadingFold | undefined, page: number, newFoldID?: string): Draft {
  const previous = initial ? structuredClone(initial) : undefined;
  const bands = [...(previous?.bands ?? [])].sort((a, b) => a.pageIndex - b.pageIndex);
  return {
    scopeKey, id: previous?.id ?? newFoldID ?? crypto.randomUUID(), previous, title: previous?.title ?? "",
    firstPage: String((bands[0]?.pageIndex ?? page) + 1),
    lastPage: String((bands.at(-1)?.pageIndex ?? page) + 1),
    fromPercent: String(Math.round((bands[0]?.from ?? 0) * 100)),
    toPercent: String(Math.round((bands.at(-1)?.to ?? 1) * 100))
  };
}
const integer = (value: string) => /^[+-]?\d+$/.test(value.trim()) ? Number(value.trim()) : NaN;

export function ReaderPDFFoldEditor({ scopeKey, pageCount, page, initial, newFoldID, busy, error, conflict = false, onSave, onClose, onPending }: ReaderPDFFoldEditorProps) {
  const t = useText(), identity = useId(), dialog = useRef<HTMLDialogElement>(null);
  const [draft, setDraft] = useState(() => initialDraft(scopeKey, initial, page, newFoldID));
  const [pending, setPending] = useState(false), [failure, setFailure] = useState("");
  const owner = useRef<object | null>(null), composing = useRef(false);
  const saving = useRef<{ token: object; finish: () => void } | null>(null);
  // Keep the original fold while editing. A live replacement is checked by the caller against previous.
  useLayoutEffect(() => {
    const token = {};
    owner.current = token; composing.current = false;
    setDraft(value => value.scopeKey === scopeKey ? value : initialDraft(scopeKey, initial, page, newFoldID));
    setPending(false); setFailure("");
    const element = dialog.current, opener = document.activeElement, reader = element?.closest(".ar-reader");
    if (element && !element.open) element.showModal();
    return () => {
      if (owner.current === token) owner.current = null;
      if (saving.current?.token === token) {
        const settle = saving.current.finish; saving.current = null; settle();
      }
      const restore = element?.contains(document.activeElement) || document.activeElement === document.body;
      element?.close();
      const target = [opener, reader?.querySelector<HTMLElement>('[data-control-id="reader.drawer.pdfFolds"]')]
        .find((candidate): candidate is HTMLElement => candidate instanceof HTMLElement
          && candidate !== document.body && candidate !== document.documentElement && candidate.isConnected
          && candidate.getClientRects().length > 0 && !candidate.matches(":disabled")
          && !candidate.closest("[inert],[hidden]") && getComputedStyle(candidate).visibility === "visible");
      if (restore) target?.focus({ preventScroll: true });
    };
  }, [scopeKey]);
  const first = integer(draft.firstPage), last = integer(draft.lastPage);
  const from = integer(draft.fromPercent), to = integer(draft.toPercent);
  const countValid = Number.isSafeInteger(pageCount) && pageCount > 0;
  const firstValid = countValid && Number.isSafeInteger(first) && first >= 1 && first <= pageCount;
  const lastValid = firstValid && Number.isSafeInteger(last) && last >= first && last <= pageCount;
  const fromValid = Number.isSafeInteger(from) && from >= 0 && from < 100;
  const toValid = Number.isSafeInteger(to) && to > 0 && to <= 100;
  const samePageValid = first !== last || from < to;
  const valid = draft.scopeKey === scopeKey && firstValid && lastValid && fromValid && toValid && samePageValid;
  const locked = busy || pending;
  const current = (token: object) => owner.current === token;
  function change(field: NumericField | "title", value: string) {
    if (locked) return;
    setDraft(previous => ({ ...previous, [field]: value })); setFailure("");
  }
  function close() { if (!locked && !saving.current && owner.current) onClose(); }
  const ime = useDialogImeGuard(close);
  async function submit(event: FormEvent) {
    event.preventDefault();
    const token = owner.current;
    if (!token || locked || conflict || saving.current || composing.current || !valid) return;
    const label = first === last ? t("第 " + first + " 页", "Page " + first)
      : t("第 " + first + "–" + last + " 页", "Pages " + first + "–" + last);
    const fold: PdfReadingFold = {
      ...draft.previous, id: draft.id, title: draft.title.trim() || label, collapsed: true,
      bands: Array.from({ length: last - first + 1 }, (_, index) => ({
        pageIndex: first + index - 1, from: index === 0 ? from / 100 : 0, to: first + index === last ? to / 100 : 1
      }))
    };
    saving.current = { token, finish: () => onPending?.(false) };
    setPending(true); setFailure(""); onPending?.(true);
    try {
      const accepted = await onSave(fold, draft.previous);
      if (!current(token)) return;
      if (accepted) onClose();
      else setFailure(t("折叠未能保存，输入已保留。请重试。", "The fold could not be saved. Your input is retained; please retry."));
    } catch (reason) {
      if (current(token)) setFailure(reason instanceof Error ? reason.message : String(reason));
    } finally {
      if (saving.current?.token === token) {
        const settle = saving.current.finish; saving.current = null; settle();
        if (current(token)) setPending(false);
      }
    }
  }
  function keyboard(event: KeyboardEvent<HTMLDialogElement>) {
    event.stopPropagation();
    if (ime.isImeActive(event)) {
      if (event.key === "Enter" || event.key === "Escape") event.preventDefault();
      return;
    }
    if (event.key === "Escape") { event.preventDefault(); close(); return; }
    if (event.key !== "Tab" || event.ctrlKey || event.metaKey || event.altKey) return;
    const controls = Array.from(event.currentTarget.querySelectorAll<HTMLElement>("input,button"))
      .filter(element => !element.matches(":disabled") && element.getClientRects().length > 0);
    const firstControl = controls[0], lastControl = controls.at(-1), active = document.activeElement;
    if (!firstControl) { event.preventDefault(); event.currentTarget.focus(); return; }
    if (!event.currentTarget.contains(active) || event.shiftKey && active === firstControl || !event.shiftKey && active === lastControl) {
      event.preventDefault(); (event.shiftKey ? lastControl : firstControl)?.focus();
    }
  }
  const field = (key: NumericField, label: string, invalid: boolean) => <input id={identity + "-" + key}
    inputMode="numeric" value={draft[key]} readOnly={locked} aria-label={label} aria-invalid={invalid}
    onChange={event => change(key, event.target.value)}/>;
  return <dialog ref={dialog} className="ar-pdf-fold-editor" tabIndex={-1} aria-modal="true"
    aria-labelledby={identity + "-title"}
    onCompositionStartCapture={() => { composing.current = true; ime.onCompositionStart(); }}
    onCompositionEndCapture={() => { composing.current = false; ime.onCompositionEnd(); }}
    onCancel={ime.onCancel} onKeyDown={keyboard}>
    <form onSubmit={event => { void submit(event); }} data-control-id="reader.pdfFold.editor" aria-busy={locked}>
      <h2 id={identity + "-title"}>{t("书页折叠范围", "Page fold range")}</h2>
      <input className="ar-pdf-fold-name" aria-label={t("名称（可选）", "Name (optional)")} placeholder={t("名称（可选）", "Name (optional)")}
        value={draft.title} readOnly={locked} onChange={event => change("title", event.target.value)}/>
      <div className="ar-pdf-fold-grid">
        <label htmlFor={identity + "-firstPage"}>{t("起始页", "Start page")}</label>
        <label htmlFor={identity + "-lastPage"}>{t("结束页", "End page")}</label>
        {field("firstPage", t("起始页", "Start page"), !firstValid)}
        {field("lastPage", t("结束页", "End page"), !lastValid)}
        <label htmlFor={identity + "-fromPercent"}>{t("起始位置 (%)", "Start position (%)")}</label>
        <label htmlFor={identity + "-toPercent"}>{t("结束位置 (%)", "End position (%)")}</label>
        {field("fromPercent", t("起始位置百分比", "Start position percent"), !fromValid || !samePageValid)}
        {field("toPercent", t("结束位置百分比", "End position percent"), !toValid || !samePageValid)}
      </div>
      <p className="ar-pdf-fold-hint">{t("位置从页顶计算，0% 是页顶，100% 是页底。", "Positions start at the top of the page: 0% is the top and 100% is the bottom.")}</p>
      {(error || failure) && <p className="ar-pdf-fold-error" role="alert">{error || failure}</p>}
      <div className="ar-pdf-fold-actions">
        <button type="button" disabled={locked} onClick={close}>{t("取消", "Cancel")}</button>
        <button type="submit" className="ar-pdf-fold-save" disabled={locked || conflict || !valid}>{t("折叠", "Fold")}</button>
      </div>
    </form>
  </dialog>;
}
