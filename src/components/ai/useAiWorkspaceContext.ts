import { useEffect } from "react";
import { useAexusStore } from "../../store/useAexusStore";
import { useAiAgentStore } from "../../store/useAiAgentStore";
import type { AiLiveContext } from "../../types/aiAgent";

const MAX_PINNED_SELECTION_CHARS = 1200;

function parseDomPageIndex(el: Element | null): number | null {
  const host = el?.closest<HTMLElement>("[data-page-index], [data-reader-sheet], .ar-reader-page[data-page]");
  if (!host) return null;
  const raw = host.dataset.pageIndex ?? host.dataset.readerSheet ?? host.dataset.page;
  if (raw === undefined || raw === "") return null;
  const parsed = Number.parseInt(raw, 10);
  return Number.isInteger(parsed) && parsed >= 0 ? parsed : null;
}

function readReaderSelection(): { text: string; documentId: string | null; pageIndex: number | null } | null {
  if (typeof window === "undefined") return null;
  const sel = window.getSelection();
  if (!sel || sel.isCollapsed || sel.rangeCount === 0) return null;
  const anchor = sel.anchorNode instanceof Element ? sel.anchorNode : sel.anchorNode?.parentElement;
  if (!anchor) return null;
  if (anchor.closest('.ai-sidebar, input, textarea, [contenteditable="true"]')) return null;
  if (!anchor.closest(".ar-reader")) return null;
  const text = sel.toString().replace(/\s+/g, " ").trim();
  if (!text) return null;
  const live = useAiAgentStore.getState().liveContext;
  const domPage = parseDomPageIndex(anchor);
  return {
    text: text.length > MAX_PINNED_SELECTION_CHARS ? `${text.slice(0, MAX_PINNED_SELECTION_CHARS)}…` : text,
    documentId: live.documentId ?? null,
    pageIndex: domPage ?? live.pageIndex ?? null,
  };
}

/**
 * Publishes active workspace, document, study set, and sticky reader text selections
 * into useAiAgentStore without requiring edits to DocumentReaderPane.tsx.
 */
export function useAiWorkspaceContext(enabled: boolean) {
  const route = useAexusStore(s => s.route);
  const documents = useAexusStore(s => s.documents);
  const studySets = useAexusStore(s => s.studySets);

  useEffect(() => {
    if (!enabled) return;
    const prev = useAiAgentStore.getState().liveContext;
    if (route.kind === "document") {
      const doc = documents.find(d => d.id === route.documentId && !d.isTrashed);
      const sameDoc = prev.documentId === route.documentId;
      const pageCount = doc ? (doc.virtualPDF?.pages.length ?? doc.pageCount) : null;
      const pageIndex = sameDoc && prev.pageIndex !== null && prev.pageIndex !== undefined
        ? prev.pageIndex
        : (route.initialPage ?? doc?.currentPage ?? 0);
      const keepSelection = sameDoc
        && prev.pageIndex === pageIndex
        && (!prev.selectionDocumentId || prev.selectionDocumentId === route.documentId)
        && (prev.selectionPageIndex == null || prev.selectionPageIndex === pageIndex);
      const next: AiLiveContext = {
        workspace: "document",
        documentId: route.documentId,
        documentTitle: doc?.title ?? null,
        documentFormat: doc?.format ?? null,
        pageIndex,
        pageCount,
        selectionText: keepSelection ? prev.selectionText ?? null : null,
        selectionDocumentId: keepSelection ? prev.selectionDocumentId ?? null : null,
        selectionPageIndex: keepSelection ? prev.selectionPageIndex ?? null : null,
        activeExcerptId: keepSelection ? prev.activeExcerptId ?? null : null,
        activeExcerptText: keepSelection ? prev.activeExcerptText ?? null : null,
        studySetId: null,
        studySetTitle: null,
        selectedNodeIds: [],
        selectedNodeTitles: [],
      };
      useAiAgentStore.getState().replaceLiveContext(next);
      return;
    }

    if (route.kind === "study") {
      const study = studySets.find(s => s.id === route.studySetId && !s.isTrashed);
      const sameStudy = prev.studySetId === route.studySetId;
      const docId = sameStudy && prev.documentId
        ? prev.documentId
        : (route.initialDocId ?? study?.documentIDs[0] ?? null);
      const doc = docId ? documents.find(d => d.id === docId && !d.isTrashed) : undefined;
      const pageCount = doc ? (doc.virtualPDF?.pages.length ?? doc.pageCount) : null;
      const nextPage = sameStudy && prev.documentId === doc?.id && prev.pageIndex != null
        ? prev.pageIndex
        : (route.initialPage ?? doc?.currentPage ?? 0);
      const keepSelection = sameStudy
        && prev.documentId === doc?.id
        && prev.pageIndex === nextPage
        && (!prev.selectionDocumentId || prev.selectionDocumentId === doc?.id)
        && (prev.selectionPageIndex == null || prev.selectionPageIndex === nextPage);
      const next: AiLiveContext = {
        workspace: "study",
        documentId: doc?.id ?? null,
        documentTitle: doc?.title ?? null,
        documentFormat: doc?.format ?? null,
        pageIndex: nextPage,
        pageCount,
        selectionText: keepSelection ? prev.selectionText ?? null : null,
        selectionDocumentId: keepSelection ? prev.selectionDocumentId ?? null : null,
        selectionPageIndex: keepSelection ? prev.selectionPageIndex ?? null : null,
        activeExcerptId: keepSelection ? prev.activeExcerptId ?? null : null,
        activeExcerptText: keepSelection ? prev.activeExcerptText ?? null : null,
        studySetId: route.studySetId,
        studySetTitle: study?.title ?? null,
        selectedNodeIds: sameStudy ? prev.selectedNodeIds ?? [] : [],
        selectedNodeTitles: sameStudy ? prev.selectedNodeTitles ?? [] : [],
      };
      useAiAgentStore.getState().replaceLiveContext(next);
      return;
    }

    if (route.kind === "review") {
      const study = route.studySetId ? studySets.find(s => s.id === route.studySetId && !s.isTrashed) : undefined;
      useAiAgentStore.getState().replaceLiveContext({
        workspace: "review",
        documentId: null,
        documentTitle: null,
        documentFormat: null,
        pageIndex: null,
        pageCount: null,
        selectionText: null,
        selectionDocumentId: null,
        selectionPageIndex: null,
        activeExcerptId: null,
        activeExcerptText: null,
        studySetId: study?.id ?? route.studySetId ?? null,
        studySetTitle: study?.title ?? null,
        selectedNodeIds: [],
        selectedNodeTitles: [],
      });
      return;
    }

    useAiAgentStore.getState().replaceLiveContext({
      workspace: route.kind,
      documentId: null,
      documentTitle: null,
      documentFormat: null,
      pageIndex: null,
      pageCount: null,
      selectionText: null,
      selectionDocumentId: null,
      selectionPageIndex: null,
      activeExcerptId: null,
      activeExcerptText: null,
      studySetId: null,
      studySetTitle: null,
      selectedNodeIds: [],
      selectedNodeTitles: [],
    });
  }, [enabled, route, documents, studySets]);

  useEffect(() => {
    if (!enabled) return;
    let rafId = 0;
    const onSelectionChange = () => {
      window.cancelAnimationFrame(rafId);
      rafId = window.requestAnimationFrame(() => {
        const hit = readReaderSelection();
        if (hit) {
          useAiAgentStore.getState().setLiveContext({
            selectionText: hit.text,
            selectionDocumentId: hit.documentId,
            selectionPageIndex: hit.pageIndex,
          });
        }
      });
    };
    document.addEventListener("selectionchange", onSelectionChange);
    return () => {
      window.cancelAnimationFrame(rafId);
      document.removeEventListener("selectionchange", onSelectionChange);
    };
  }, [enabled]);
}

export function publishAiReaderPage(documentId: string, pageIndex: number, pageCount?: number | null) {
  const store = useAiAgentStore.getState();
  const prev = store.liveContext;
  const doc = useAexusStore.getState().documents.find(d => d.id === documentId && !d.isTrashed);
  const moved = prev.documentId !== documentId || prev.pageIndex !== pageIndex;
  store.setLiveContext({
    documentId,
    documentTitle: doc?.title ?? prev.documentTitle ?? null,
    documentFormat: doc?.format ?? prev.documentFormat ?? null,
    pageIndex,
    pageCount: pageCount ?? (doc ? (doc.virtualPDF?.pages.length ?? doc.pageCount) : prev.pageCount ?? null),
    ...(moved
      ? {
          selectionText: null,
          selectionDocumentId: null,
          selectionPageIndex: null,
          activeExcerptId: null,
          activeExcerptText: null,
        }
      : {}),
  });
}

export function publishAiStudySelection(
  studySetId: string,
  nodeIds: string[],
  nodeTitles: string[],
  activeDocId?: string | null,
) {
  const store = useAiAgentStore.getState();
  const app = useAexusStore.getState();
  const study = app.studySets.find(s => s.id === studySetId && !s.isTrashed);
  const doc = activeDocId ? app.documents.find(d => d.id === activeDocId && !d.isTrashed) : undefined;
  store.setLiveContext({
    workspace: "study",
    studySetId,
    studySetTitle: study?.title ?? store.liveContext.studySetTitle ?? null,
    ...(activeDocId !== undefined
      ? {
          documentId: doc?.id ?? null,
          documentTitle: doc?.title ?? null,
          documentFormat: doc?.format ?? null,
          pageCount: doc ? (doc.virtualPDF?.pages.length ?? doc.pageCount) : null,
        }
      : {}),
    selectedNodeIds: nodeIds,
    selectedNodeTitles: nodeTitles,
  });
}

export function useStudyAiBridge(studyId: string, onCollapseResearch: () => void, onDataRefresh: () => void) {
  useEffect(() => {
    const onAiData = (event: Event) => {
      const detail = (event as CustomEvent<{ domains?: string[]; studySetId?: string | null }>).detail;
      if (detail?.domains?.some(d => d === "excerpts" || d === "mindmap") && (!detail.studySetId || detail.studySetId === studyId)) {
        onDataRefresh();
      }
    };
    const onSidebarOpened = (event: Event) => {
      const detail = (event as CustomEvent<{ narrow?: boolean }>).detail;
      if (detail?.narrow !== false) onCollapseResearch();
    };
    window.addEventListener("aexus-ai-sidebar-opened", onSidebarOpened);
    window.addEventListener("aexus-ai-data-changed", onAiData);
    return () => {
      window.removeEventListener("aexus-ai-sidebar-opened", onSidebarOpened);
      window.removeEventListener("aexus-ai-data-changed", onAiData);
    };
  }, [studyId, onCollapseResearch, onDataRefresh]);
}
