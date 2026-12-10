import { useLayoutEffect, useRef, useState } from "react";
import type { AexusDocument, PdfReadingFold } from "../../types/aexus";
import { FoldEditError } from "../../api/documentFolds";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { applyReaderFoldEdit, captureReaderFoldEdit, changeReaderFolds, type ReaderFoldChange, type ReaderFoldEditSession } from "./readerFoldEditing";
import type { ReaderSelectionOwner, ReaderSelectionToken } from "./readerSelection";

export interface PreparedReaderFold extends ReaderFoldEditSession {
  readonly key: string;
  readonly scope: string;
  readonly origin: ReaderSelectionToken;
}
export interface ReaderFolds {
  previewed: ReadonlySet<string>;
  error: string;
  conflict: boolean;
  clearError: () => void;
  prepare: (id: string, previous?: PdfReadingFold, authorize?: () => boolean) => Promise<PreparedReaderFold | null>;
  savePrepared: (session: PreparedReaderFold, fold: PdfReadingFold, authorize?: () => boolean, keepPreview?: boolean) => Promise<boolean>;
  save: (fold: PdfReadingFold, previous?: PdfReadingFold, authorize?: () => boolean) => Promise<boolean>;
  remove: (fold: PdfReadingFold) => Promise<boolean>;
  preview: (id: string, scroll?: boolean) => void;
  restore: (id: string) => void;
}
interface Options {
  document: AexusDocument;
  scopeKey: string;
  owner: ReaderSelectionOwner;
  beforeWrite: () => Promise<void>;
  exclusive: (action: () => Promise<void>) => Promise<void>;
  publish: (document: AexusDocument) => void;
  go: (page: number) => void;
  report: (reason: unknown) => void;
}
const legacyPreviews = (document: AexusDocument) => new Set((document.pdfReadingFolds ?? []).filter(fold => !fold.collapsed).map(fold => fold.id));

/** Preview state and prepared editors belong to one committed reader source. */
export function useReaderFolds({ document, scopeKey, owner, beforeWrite, exclusive, publish, go, report }: Options): ReaderFolds {
  const t = useText(), dbPath = useAexusStore(state => state.dbPath), alive = useRef(false), currentScope = useRef(scopeKey);
  const [previews, setPreviews] = useState(() => ({ scope: scopeKey, ids: legacyPreviews(document) }));
  const [failure, setFailure] = useState<{ scope: string; message: string; conflict: boolean } | null>(null);
  useLayoutEffect(() => {
    currentScope.current = scopeKey; alive.current = true;
    setPreviews({ scope: scopeKey, ids: legacyPreviews(document) }); setFailure(null);
    return () => { alive.current = false; };
  }, [scopeKey]);
  function changePreview(id: string, expanded: boolean) {
    if (!alive.current || currentScope.current !== scopeKey) return;
    setPreviews(previous => {
      const ids = new Set(previous.scope === scopeKey ? previous.ids : legacyPreviews(document));
      if (expanded) ids.add(id); else ids.delete(id);
      return { scope: scopeKey, ids };
    });
  }
  function reportFailure(reason: unknown, allowed: () => boolean) {
    if (!allowed() || reason instanceof DOMException && reason.name === "AbortError") return;
    const conflict = reason instanceof FoldEditError && reason.kind === "conflict";
    let message = t("书页折叠保存失败：", "Could not save the page fold: ") + (reason instanceof Error ? reason.message : String(reason));
    if (conflict) message += t("\n输入已保留。请关闭范围编辑器，重新载入文档并核对最新折叠后再编辑。", "\nYour input is retained. Close the range editor, reload the document, and review the latest fold before editing.");
    else if (reason instanceof FoldEditError && reason.kind === "ipc") message += t("\n保存结果尚未确认；请核对当前折叠。", "\nThe save result is unconfirmed; review the current fold.");
    setFailure({ scope: scopeKey, message, conflict }); report(message);
  }
  async function prepare(id: string, previous?: PdfReadingFold, authorize?: () => boolean): Promise<PreparedReaderFold | null> {
    const origin = owner.capture(), allowed = () => alive.current && currentScope.current === scopeKey
      && useAexusStore.getState().dbPath === dbPath && owner.isScopeCurrent(origin) && (authorize?.() ?? true);
    const result: { session: PreparedReaderFold | null } = { session: null };
    await exclusive(async () => {
      setFailure(null);
      try {
        await beforeWrite();
        if (!allowed()) return;
        const snapshot = await captureReaderFoldEdit(document, id, previous, allowed);
        if (allowed()) result.session = { ...snapshot, key: crypto.randomUUID(), scope: scopeKey, origin };
      } catch (reason) { reportFailure(reason, allowed); }
    });
    return result.session;
  }
  async function mutate(change: ReaderFoldChange, authorize?: () => boolean,
    prepared?: PreparedReaderFold, keepPreview = false): Promise<boolean> {
    const token = owner.capture(), ownsScope = () => alive.current && currentScope.current === scopeKey
      && useAexusStore.getState().dbPath === dbPath && owner.isScopeCurrent(token);
    const allowed = () => ownsScope() && (authorize?.() ?? true);
    let saved = false;
    await exclusive(async () => {
      setFailure(null);
      try {
        await beforeWrite();
        if (!allowed()) return;
        if (prepared && (prepared.scope !== scopeKey || !owner.isScopeCurrent(prepared.origin)))
          throw new FoldEditError("conflict", "The reader source changed after this range was opened.");
        if (!prepared && change.kind === "save" && change.previous)
          throw new FoldEditError("conflict", "Open the fold range before saving an existing fold.");
        const updated = prepared
          ? await applyReaderFoldEdit(prepared, change.kind === "save" ? change.fold : null, allowed)
          : await changeReaderFolds(document, change, allowed);
        saved = true;
        if (ownsScope()) {
          publish(updated);
          if (!keepPreview) changePreview(change.kind === "save" ? change.fold.id : change.previous.id, false);
        }
      } catch (reason) {
        if (saved) {
          if (ownsScope()) report(t("折叠已保存，但阅读器刷新失败：", "The fold was saved, but the reader could not refresh: ") + (reason instanceof Error ? reason.message : String(reason)));
        } else reportFailure(reason, allowed);
      }
    });
    return saved;
  }
  return {
    previewed: previews.scope === scopeKey ? previews.ids : legacyPreviews(document),
    error: failure?.scope === scopeKey ? failure.message : "",
    conflict: failure?.scope === scopeKey && failure.conflict || false,
    clearError: () => setFailure(null),
    prepare,
    savePrepared: (session, fold, authorize, keepPreview) => mutate({ kind: "save", fold, previous: session.previous }, authorize, session, keepPreview),
    save: (fold, previous, authorize) => mutate({ kind: "save", fold, previous }, authorize),
    remove: previous => mutate({ kind: "remove", previous }),
    preview: (id, scroll = true) => {
      const fold = document.pdfReadingFolds?.find(value => value.id === id);
      if (!fold || !alive.current || currentScope.current !== scopeKey) return;
      changePreview(id, true);
      const first = fold.bands.reduce((value, band) => Math.min(value, band.pageIndex), Infinity);
      if (scroll && Number.isInteger(first) && first >= 0) go(first);
    },
    restore: id => changePreview(id, false),
  };
}
