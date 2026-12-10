import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, Excerpt, PageAnnotation, ReaderInkLayerState } from "../../types/aexus";
import { ReaderPDFPageOrganizer, type ReaderOrganizerRequest } from "./ReaderPDFPageOrganizer";
import { ReaderThumbnailImage } from "./ReaderThumbnailImage";
import { readerOrganizerRows, type ReaderOrganizerTab } from "./readerOrganizerRows";
import type { ReaderTocState } from "./readerToc";
import type { ReaderOrganizerHost } from "./useReaderOrganizer";
import type { SourcePageSelection } from "./virtualPageOrder";

const noNotes = new Map<number, string | null>();
const noteConcurrency = 4;

function useBookmarkNotes(doc: AexusDocument, enabled: boolean, scope: string) {
  const [attempt, retry] = useState(0);
  const [result, setResult] = useState<{key: string; notes: typeof noNotes; error?: string}>();
  const count = doc.virtualPDF?.pages.length ?? doc.pageCount;
  const pages = useMemo(() => [...new Set(doc.bookmarks)].filter(p =>
    Number.isSafeInteger(p) && p >= 0 && p < count), [doc.bookmarks, count]);
  const key = JSON.stringify([scope, pages, attempt]);
  const resolved = result?.key === key ? result : undefined;
  useEffect(() => {
    if (!enabled || !pages.length || resolved) return;
    let cancelled = false, next = 0;
    const notes = new Map<number, string | null>();
    async function worker() {
      while (!cancelled && next < pages.length) {
        const page = pages[next++];
        notes.set(page, await api.getBookmarkNote(doc.id, page));
      }
    }
    void Promise.all(Array.from({length: Math.min(noteConcurrency, pages.length)}, worker)).then(() => {
      if (!cancelled) setResult({key, notes});
    }).catch(reason => {
      if (!cancelled) setResult({key, notes: noNotes, error: String(reason)});
      cancelled = true;
    });
    return () => { cancelled = true; };
  }, [doc.id, enabled, pages, key, resolved]);
  return {notes: resolved?.notes ?? noNotes, loading: enabled && !!pages.length && !resolved,
    error: resolved?.error, retry: () => retry(n => n + 1)};
}

interface Props {
  host: ReaderOrganizerHost;
  doc: AexusDocument;
  study: string;
  scope: string;
  tab: ReaderOrganizerTab;
  toc: ReaderTocState;
  ink: PageAnnotation[];
  excerpts: Excerpt[];
  layers?: ReaderInkLayerState | null;
  recalling: boolean;
  busy: boolean;
  rowsReady: boolean;
  rowsError?: string;
  retryRows: () => void;
  onReturn: () => void;
  onOpen: (selections: SourcePageSelection[], target?: AexusDocument) => void;
}

export function ReaderOrganizerContent({host, doc, study, scope, tab, toc, ink, excerpts, layers,
  recalling, busy, rowsReady, rowsError, retryRows, onReturn, onOpen}: Props) {
  const t = useText();
  const platform = useAexusStore(state => state.platform);
  const bookmarks = useBookmarkNotes(doc, tab === "bookmarks", scope);
  const region = tab === "annotations" || tab === "excerpts";
  const error = tab === "toc" ? toc.error : region ? rowsError : bookmarks.error && tab === "bookmarks" ? bookmarks.error : null;
  const loading = tab === "toc" ? toc.status !== "ready" : region ? !rowsReady : bookmarks.loading;
  const rows = useMemo(() => readerOrganizerRows({document: doc, ownerStudySetID: study,
    tab, tocItems: toc.items, bookmarkNotes: bookmarks.notes, annotations: ink, excerpts,
    inkLayers: layers, recalling, text: t}),
  [doc, study, tab, toc.items, bookmarks.notes, ink, excerpts, layers, recalling, t]);
  const ready = !busy && !loading && !error && !region;
  const latest = useRef({host, ready, rows});
  useLayoutEffect(() => { latest.current = {host, ready, rows}; });
  useLayoutEffect(() => () => host.end(), [scope, tab]);

  function submit(request: ReaderOrganizerRequest) {
    const id = request.mode === "append" ? request.targetDocumentID : null;
    if (!latest.current.ready || !host.owns(id) || !request.rows.length) return;
    const target = latest.current.host.targets.find(item => item.id === id);
    if (id !== null && !target) return;
    const selections: SourcePageSelection[] = [];
    const visible = new Map(latest.current.rows.map(row => [row.key, row]));
    for (const {key, title, depth, intent} of request.rows) {
      const item = visible.get(key);
      if (!item || intent.kind === "contents" && (item.intent.kind !== "contents" ||
          item.intent.firstPage !== intent.firstPage || item.intent.lastPage !== intent.lastPage ||
          item.title !== title || item.depth !== depth)) {
        useAexusStore.getState().showToast(t("来源已更改，请重新选择", "The source changed. Select the rows again."));
        return;
      }
      if (intent.kind !== "pages" && intent.kind !== "contents" || intent.documentID !== doc.id) return;
      const {kind, documentID, firstPage, lastPage} = intent;
      selections.push({kind, documentID, firstPage, lastPage});
    }
    onOpen(selections, target);
  }

  return <ReaderPDFPageOrganizer scopeKey={scope} documentID={doc.id} tab={tab} rows={rows}
    targets={host.targets} selectionModifier={platform === "macos" ? "meta" : "ctrl"}
    busy={busy} status={error ? "error" : loading ? "loading" : "ready"} error={error}
    onTabChange={host.show} onReturn={onReturn}
    onRetry={tab === "toc" ? toc.retry : region ? retryRows : bookmarks.retry}
    unavailableReason={region ? t("暂不支持按标注或卡片重组书页。", "Organizing pages from annotations or cards is not available yet.") : undefined}
    renderThumbnail={row => <ReaderThumbnailImage doc={doc} page={row.pageIndex}/>}
    onRequest={ready ? submit : undefined} onDragEnd={host.end}
    onDragStart={ready ? (event, selected) => host.start(event, id => submit(id === null
      ? {mode: "create", rows: selected} : {mode: "append", targetDocumentID: id, rows: selected})) : undefined}/>
}
