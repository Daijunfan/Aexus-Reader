import { settleReflowLine } from "./readerReflowAnchor";
import { flattenReaderToc } from "./readerTocTree";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, TocItem } from "../../types/aexus";
import type { TocEditResult } from "../../types/toc";

export interface ReaderTocState {
  status: "idle" | "loading" | "ready" | "error";
  items: TocItem[];
  jumpToHeading?: (item: TocItem) => void;
  headingID?: string;
  headingPages?: ReadonlyMap<string, number>;
  error: string | null;
  retry: () => void;
  accept: (edit: TocEditResult) => void;
}

type Result = Omit<ReaderTocState, "retry" | "accept"> & { key: string; scope: string };
const empty: TocItem[] = [];

function tocKey(db: string, doc: AexusDocument, generation: number, attempt: number) {
  return JSON.stringify([db, doc.id, doc.filePath, doc.fileSize, doc.virtualPDF?.pages ?? null, doc.customToc ?? null, generation, attempt]);
}

/** The core resolver owns source, custom and virtual precedence, including an explicit empty tree. */
export function useReaderToc(document: AexusDocument, generation: number, enabled: boolean): ReaderTocState {
  const db = useAexusStore(state => state.dbPath);
  const [attempt, setAttempt] = useState(0);
  const [result, setResult] = useState<Result | null>(null);
  const request = useRef(0);
  const scope = JSON.stringify([db, document.id]);
  const key = useMemo(() => tocKey(db, document, generation, attempt),
    [db, document.id, document.filePath, document.fileSize, document.virtualPDF?.pages, document.customToc, generation, attempt]);
  const retry = useCallback(() => setAttempt(value => value + 1), []);
  const accept = useCallback((edit: TocEditResult) => {
    if (edit.document.id !== document.id) return;
    request.current++;
    setResult({ scope, key: tocKey(db, edit.document, generation, attempt), status: "ready", items: edit.items, error: null });
  }, [scope, db, document.id, generation, attempt]);
  useEffect(() => {
    if (!enabled || result?.key === key && result.status === "ready") return;
    let current = true;
    const id = ++request.current;
    void api.getEffectiveToc(document.id).then(items => {
      if (!current || request.current !== id) return;
      const unchanged = result?.scope === scope && JSON.stringify(result.items) === JSON.stringify(items);
      setResult({ scope, key, status: "ready", items: unchanged ? result.items : items, error: null });
    }).catch(error => {
      if (current && request.current === id) setResult({ scope, key, status: "error", items: empty, error: error instanceof Error ? error.message : String(error) });
    });
    return () => { current = false; };
  }, [key, scope, document.id, enabled]);
  const current = result?.scope === scope && (result.key === key || result.status === "ready") ? result : null;
  return { status: current?.status ?? (enabled ? "loading" : "idle"), items: current?.items ?? empty, error: current?.error ?? null, retry, accept };
}

export function tocPageNumber(toc: ReaderTocState, item: TocItem) {
  return toc.headingPages?.get(item.id) ?? item.pageIndex + 1;
}

export function markdownHeadings(port: HTMLElement | null) {
  return Array.from(port?.querySelectorAll<HTMLElement>(".ar-reader-article :is(h1,h2,h3,h4,h5,h6)") ?? []);
}

export function markdownHeadingText(heading: Element): string {
  let out = "";
  const walk = (node: Node) => {
    if (node.nodeType === Node.TEXT_NODE) {
      out += node.textContent ?? "";
      return;
    }
    if (!(node instanceof Element)) return;
    const mathSource = node.getAttribute("data-reader-math-source");
    if (mathSource !== null) {
      out += mathSource;
      return;
    }
    if (node.classList.contains("katex-html")) return;
    node.childNodes.forEach(walk);
  };
  heading.childNodes.forEach(walk);
  return out;
}

export interface MarkdownHeadingJumpTarget {
  headingId?: string;
  anchor?: string;
  title?: string;
}

function hasMarkdownDomAnchor(port: HTMLElement, anchor: string): boolean {
  const id = "reader-anchor-" + anchor;
  if (typeof CSS !== "undefined" && typeof CSS.escape === "function") {
    return Boolean(port.querySelector(".ar-reader-article #" + CSS.escape(id)));
  }
  return markdownHeadings(port).some(heading => heading.id === id);
}

export function resolveMarkdownHeadingDestination(
  items: TocItem[],
  target: MarkdownHeadingJumpTarget,
  port?: HTMLElement | null,
): TocItem | string | null {
  const rows = flattenReaderToc(items);
  if (target.headingId) {
    const byId = rows.find(row => row.item.id === target.headingId);
    if (byId) return byId.item;
  }
  if (target.anchor) {
    const normalized = target.anchor.replace(/^#/, "");
    const byAnchor = rows.find(row => row.item.anchor?.replace(/^#/, "") === normalized);
    if (byAnchor) return byAnchor.item;
    if (!port || hasMarkdownDomAnchor(port, normalized)) return normalized;
  }
  const cleanTitle = target.title?.trim();
  if (cleanTitle) {
    const titleMatches = rows.filter(row => row.item.title.trim() === cleanTitle);
    if (titleMatches.length === 1 || (!target.headingId && titleMatches.length > 0)) {
      return titleMatches[0].item;
    }
    if (port && rows.length === 0) {
      const domMatches = markdownHeadings(port).filter(
        heading => markdownHeadingText(heading).trim() === cleanTitle || heading.textContent?.trim() === cleanTitle,
      );
      if (domMatches.length === 1 || (!target.headingId && domMatches.length > 0)) {
        const id = domMatches[0].id;
        if (id.startsWith("reader-anchor-")) return id.slice("reader-anchor-".length);
      }
    }
  }
  return null;
}

export function jumpToMarkdownHeading(port:HTMLElement|null,items:TocItem[],destination:TocItem|string,beforeJump:()=>void) {
  const rows=flattenReaderToc(items);
  const headings=markdownHeadings(port);
  let target:HTMLElement|undefined|null;
  if(typeof destination==="string"){
    target=port?.querySelector<HTMLElement>(".ar-reader-article #"+CSS.escape("reader-anchor-"+destination));
  }else{
    const index=rows.findIndex(row=>row.item.id===destination.id);
    const matches=(h:HTMLElement)=>markdownHeadingText(h).trim()===destination.title || h.textContent?.trim()===destination.title;
    target=headings[index];
    if(!target||!matches(target))target=headings.find(matches)??target;
  }
  if(!target)return null;
  beforeJump();
  target.scrollIntoView({block:"start"});
  if(port)settleReflowLine(port);
  return typeof destination==="string"?rows[headings.indexOf(target)]?.item.id:destination.id;
}
