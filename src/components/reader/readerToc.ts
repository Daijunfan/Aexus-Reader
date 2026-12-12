import { useCallback, useEffect, useRef, useState } from "react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, TocItem } from "../../types/aexus";
import type { TocEditResult } from "../../types/toc";

export interface ReaderTocState {
  status: "idle" | "loading" | "ready" | "error";
  items: TocItem[];
  jumpToHeading?: (item: TocItem) => void;
  headingID?: string;
  error: string | null;
  retry: () => void;
  accept: (edit: TocEditResult) => void;
}

type Result = Omit<ReaderTocState, "retry" | "accept"> & { key: string };
const empty: TocItem[] = [];

/** The core resolver owns source, custom and virtual precedence, including an explicit empty tree. */
export function useReaderToc(document: AexusDocument, generation: number, enabled: boolean): ReaderTocState {
  const db = useAexusStore(state => state.dbPath);
  const [attempt, setAttempt] = useState(0);
  const [result, setResult] = useState<Result | null>(null);
  const request = useRef(0);
  const key = JSON.stringify([db, document.id, document.updatedAt, generation, attempt]);
  const retry = useCallback(() => setAttempt(value => value + 1), []);
  const accept = useCallback((edit: TocEditResult) => {
    if (edit.document.id !== document.id) return;
    request.current++;
    setResult({ key: JSON.stringify([db, document.id, edit.document.updatedAt, generation, attempt]), status: "ready", items: edit.items, error: null });
  }, [db, document.id, generation, attempt]);
  useEffect(() => {
    if (!enabled || result?.key === key && result.status === "ready") return;
    let current = true;
    const id = ++request.current;
    setResult({ key, status: "loading", items: empty, error: null });
    void api.getEffectiveToc(document.id).then(items => {
      if (current && request.current === id) setResult({ key, status: "ready", items, error: null });
    }).catch(error => {
      if (current && request.current === id) setResult({ key, status: "error", items: empty, error: error instanceof Error ? error.message : String(error) });
    });
    return () => { current = false; };
  }, [key, document.id, enabled]);
  const current = result?.key === key ? result : null;
  return { status: current?.status ?? (enabled ? "loading" : "idle"), items: current?.items ?? empty, error: current?.error ?? null, retry, accept };
}
