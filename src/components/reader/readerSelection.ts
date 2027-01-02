import { useLayoutEffect, useMemo, useRef } from "react";

export const READER_SELECTION_CHANGE_EVENT = "aexus:reader-selection-change";

export interface ActiveReaderTextSelection {
  readonly documentId: string;
  readonly pageIndex: number;
  readonly text: string;
}

let activeReaderTextSelection: ActiveReaderTextSelection | null = null;
let activeReaderSelectionOwner: object | null = null;

export function getActiveReaderTextSelection(): ActiveReaderTextSelection | null {
  return activeReaderTextSelection;
}

export function setActiveReaderTextSelection(
  snapshot: ActiveReaderTextSelection | null,
  owner?: object,
): void {
  const normalized = snapshot && snapshot.text.trim()
    ? { documentId: snapshot.documentId, pageIndex: snapshot.pageIndex, text: snapshot.text.trim() }
    : null;
  if (!normalized && owner && activeReaderSelectionOwner && activeReaderSelectionOwner !== owner) return;
  const same = activeReaderTextSelection?.documentId === normalized?.documentId
    && activeReaderTextSelection?.pageIndex === normalized?.pageIndex
    && activeReaderTextSelection?.text === normalized?.text;
  activeReaderSelectionOwner = normalized ? (owner ?? null) : null;
  if (same) return;
  activeReaderTextSelection = normalized;
  if (typeof window !== "undefined") {
    window.dispatchEvent(new CustomEvent<ActiveReaderTextSelection | null>(READER_SELECTION_CHANGE_EVENT, { detail: normalized }));
  }
}

export interface ReaderSelectionToken { readonly scope: object; readonly epoch: number }
export interface ReaderSelectionOwner {
  capture: () => ReaderSelectionToken;
  begin: () => ReaderSelectionToken;
  isCurrent: (token: ReaderSelectionToken) => boolean;
  isScopeCurrent: (token: ReaderSelectionToken) => boolean;
  cancel: (token?: ReaderSelectionToken) => void;
  subscribe: (invalidated: () => void) => () => void;
}

/** Clear only this reader's noneditable text ranges; other panes and editors retain their selection. */
export function clearReaderTextSelection(owner: HTMLElement | null): void {
  if (!owner?.isConnected) return;
  const selection = owner.ownerDocument.getSelection();
  if (!selection) return;
  const editable = 'input,textarea,select,[contenteditable]:not([contenteditable="false"]),[role="textbox"]';
  const active = owner.ownerDocument.activeElement;
  const activeEditable = active instanceof Element && active.closest(".ar-reader") === owner ? active.closest(editable) : null;
  for (let index = selection.rangeCount - 1; index >= 0; index--) {
    const range = selection.getRangeAt(index);
    const start = range.startContainer instanceof Element ? range.startContainer : range.startContainer.parentElement;
    const end = range.endContainer instanceof Element ? range.endContainer : range.endContainer.parentElement;
    if (!start || !end) continue;
    if (activeEditable && (start.contains(activeEditable) || end.contains(activeEditable))) continue;
    if (start.closest(".ar-reader") === owner && end.closest(".ar-reader") === owner
      && !start.closest(editable) && !end.closest(editable)) {
      try { selection.removeRange(range); } catch { /* WKWebView may drop a range transiently when an input holds focus. */ }
    }
  }
}

/** A committed reader scope owns work; a newer user selection supersedes only its pending selection result. */
export function useReaderSelection(sourceKey: string): ReaderSelectionOwner {
  const scope = useRef<object>({}), epoch = useRef(0), listeners = useRef(new Set<() => void>());
  const owner = useMemo<ReaderSelectionOwner>(() => {
    const capture = () => ({ scope: scope.current, epoch: epoch.current });
    const isCurrent = (token: ReaderSelectionToken) => token.scope === scope.current && token.epoch === epoch.current;
    const invalidate = () => { epoch.current++; for (const listener of [...listeners.current]) listener(); };
    return {
      capture,
      begin: () => { invalidate(); return capture(); },
      isCurrent,
      isScopeCurrent: token => token.scope === scope.current,
      cancel: token => { if (!token || isCurrent(token)) invalidate(); },
      subscribe: invalidated => { listeners.current.add(invalidated); return () => { listeners.current.delete(invalidated); }; },
    };
  }, []);
  useLayoutEffect(() => {
    scope.current = {}; owner.cancel();
    return () => { scope.current = {}; owner.cancel(); };
  }, [sourceKey, owner]);
  return owner;
}
