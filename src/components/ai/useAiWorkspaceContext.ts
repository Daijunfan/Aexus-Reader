import { useEffect } from "react";
import { getActiveReaderTextSelection, READER_SELECTION_CHANGE_EVENT } from "../reader/readerSelection";
import { useAexusStore } from "../../store/useAexusStore";
import { useAiAgentStore } from "../../store/useAiAgentStore";
import type {
  AiActiveReviewCard,
  AiLibrarySection,
  AiLiveContext,
  AiSelectedLibraryItem,
} from "../../types/aiAgent";

const MAX_PINNED_SELECTION_CHARS = 1200;
const STUDY_BRIDGE_DOMAINS = new Set(["excerpts", "mindmap", "review", "notes", "annotations"]);

function parseDomPageIndex(el: Element | null): number | null {
  const host = el?.closest<HTMLElement>("[data-page-index], [data-reader-sheet], .ar-reader-page[data-page]");
  if (!host) return null;
  const raw = host.dataset.pageIndex ?? host.dataset.readerSheet ?? host.dataset.page;
  if (raw === undefined || raw === "") return null;
  const parsed = Number.parseInt(raw, 10);
  return Number.isInteger(parsed) && parsed >= 0 ? parsed : null;
}

function readWorkspaceSelection(): { text: string; documentId: string | null; pageIndex: number | null } | null {
  if (typeof window === "undefined") return null;
  const sel = window.getSelection();
  if (sel && !sel.isCollapsed && sel.rangeCount > 0) {
    const anchor = sel.anchorNode instanceof Element ? sel.anchorNode : sel.anchorNode?.parentElement;
    if (anchor && !anchor.closest('.ai-sidebar, input, textarea, [contenteditable="true"]')) {
      const inReader = Boolean(anchor.closest(".ar-reader"));
      const inReview = !inReader && Boolean(anchor.closest(".rv-stage, .rv-source"));
      if (inReader || inReview) {
        const text = sel.toString().replace(/\s+/g, " ").trim();
        if (text) {
          const live = useAiAgentStore.getState().liveContext;
          const domPage = parseDomPageIndex(anchor);
          return {
            text: text.length > MAX_PINNED_SELECTION_CHARS ? `${text.slice(0, MAX_PINNED_SELECTION_CHARS)}…` : text,
            documentId: inReview ? (live.activeCard?.documentId ?? live.documentId ?? null) : (live.documentId ?? null),
            pageIndex: domPage ?? (inReview ? (live.activeCard?.pageIndex ?? live.pageIndex ?? null) : (live.pageIndex ?? null)),
          };
        }
      }
    }
  }
  const fallback = getActiveReaderTextSelection();
  if (!fallback) return null;
  const text = fallback.text.replace(/\s+/g, " ").trim();
  if (!text) return null;
  return {
    text: text.length > MAX_PINNED_SELECTION_CHARS ? `${text.slice(0, MAX_PINNED_SELECTION_CHARS)}…` : text,
    documentId: fallback.documentId,
    pageIndex: fallback.pageIndex,
  };
}

function syncWorkspaceContextFromStore() {
  const app = useAexusStore.getState();
  const { route, documents, studySets, folders, activeFolderId, activeTag, standaloneFile } = app;
  const prev = useAiAgentStore.getState().liveContext;

  if (route.kind === "document") {
    const doc = documents.find(d => d.id === route.documentId && !d.isTrashed);
    const sameDoc = prev.workspace === "document" && prev.documentId === route.documentId;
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
      librarySection: null,
      folderId: null,
      folderName: null,
      activeTag: null,
      selectedItems: [],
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
      reviewDeckName: null,
      activeCard: null,
      workbookPath: null,
    };
    useAiAgentStore.getState().replaceLiveContext(next);
    return;
  }

  if (route.kind === "study") {
    const study = studySets.find(s => s.id === route.studySetId && !s.isTrashed);
    const sameStudy = prev.workspace === "study" && prev.studySetId === route.studySetId;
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
      librarySection: null,
      folderId: null,
      folderName: null,
      activeTag: null,
      selectedItems: [],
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
      reviewDeckName: null,
      activeCard: null,
      workbookPath: null,
    };
    useAiAgentStore.getState().replaceLiveContext(next);
    return;
  }

  if (route.kind === "review") {
    const isGlobalReview = route.studySetId == null;
    const routeStudy = route.studySetId ? studySets.find(s => s.id === route.studySetId && !s.isTrashed) : undefined;
    const sameReview = prev.workspace === "review"
      && (isGlobalReview || (prev.studySetId ?? null) === (routeStudy?.id ?? route.studySetId ?? null));
    const activeCard = sameReview ? prev.activeCard ?? null : null;
    const effectiveStudyId = routeStudy?.id ?? route.studySetId ?? (sameReview ? prev.studySetId ?? null : null);
    const effectiveStudy = effectiveStudyId
      ? (routeStudy ?? studySets.find(s => s.id === effectiveStudyId && !s.isTrashed))
      : undefined;
    const cardDocId = activeCard?.documentId ?? null;
    const cardDoc = cardDocId ? documents.find(d => d.id === cardDocId && !d.isTrashed) : undefined;
    const sameCardDoc = Boolean(sameReview && cardDocId && prev.documentId === cardDocId);
    const cardPageCount = cardDoc
      ? (cardDoc.virtualPDF?.pages.length ?? cardDoc.pageCount)
      : (sameCardDoc ? prev.pageCount ?? null : null);
    const deckName = (sameReview ? prev.reviewDeckName : null)
      ?? activeCard?.deckName
      ?? route.initialDeckName
      ?? effectiveStudy?.title
      ?? null;
    useAiAgentStore.getState().replaceLiveContext({
      workspace: "review",
      librarySection: null,
      folderId: null,
      folderName: null,
      activeTag: null,
      selectedItems: [],
      documentId: cardDocId,
      documentTitle: cardDoc?.title ?? (sameCardDoc ? prev.documentTitle ?? null : null),
      documentFormat: cardDoc?.format ?? (sameCardDoc ? prev.documentFormat ?? null : null),
      pageIndex: activeCard?.pageIndex ?? null,
      pageCount: cardPageCount,
      selectionText: sameReview ? prev.selectionText ?? null : null,
      selectionDocumentId: sameReview ? prev.selectionDocumentId ?? null : null,
      selectionPageIndex: sameReview ? prev.selectionPageIndex ?? null : null,
      activeExcerptId: null,
      activeExcerptText: null,
      studySetId: effectiveStudyId,
      studySetTitle: effectiveStudy?.title ?? (sameReview ? prev.studySetTitle ?? null : null),
      selectedNodeIds: [],
      selectedNodeTitles: [],
      reviewDeckName: deckName,
      activeCard,
      workbookPath: null,
    });
    return;
  }

  if (route.kind === "library") {
    const folder = activeFolderId ? folders.find(f => f.id === activeFolderId) : undefined;
    const sameShelf = prev.workspace === "library"
      && prev.librarySection === route.section
      && (prev.folderId ?? null) === (activeFolderId ?? null)
      && (prev.activeTag ?? null) === (activeTag ?? null);
    useAiAgentStore.getState().replaceLiveContext({
      workspace: "library",
      librarySection: route.section,
      folderId: activeFolderId ?? null,
      folderName: folder?.name ?? null,
      activeTag: activeTag ?? null,
      selectedItems: sameShelf ? (prev.selectedItems ?? []) : [],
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
      reviewDeckName: null,
      activeCard: null,
      workbookPath: null,
    });
    return;
  }

  useAiAgentStore.getState().replaceLiveContext({
    workspace: "workbook",
    librarySection: null,
    folderId: null,
    folderName: null,
    activeTag: null,
    selectedItems: [],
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
    selectedNodeIds: prev.workspace === "workbook" ? prev.selectedNodeIds ?? [] : [],
    selectedNodeTitles: prev.workspace === "workbook" ? prev.selectedNodeTitles ?? [] : [],
    reviewDeckName: null,
    activeCard: null,
    workbookPath: standaloneFile?.filePath ?? route.path ?? null,
  });
}

/**
 * Imperatively observes useAexusStore without subscribing the calling component
 * to global `documents` or `studySets` React renders (eliminates root re-render storms).
 */
export function useAiWorkspaceContext(enabled: boolean) {
  useEffect(() => {
    if (!enabled) return;
    syncWorkspaceContextFromStore();
    const unsub = useAexusStore.subscribe((state, prev) => {
      if (
        state.route !== prev.route
        || state.documents !== prev.documents
        || state.studySets !== prev.studySets
        || state.folders !== prev.folders
        || state.activeFolderId !== prev.activeFolderId
        || state.activeTag !== prev.activeTag
        || state.standaloneFile !== prev.standaloneFile
      ) {
        syncWorkspaceContextFromStore();
      }
    });
    return unsub;
  }, [enabled]);

  useEffect(() => {
    if (!enabled) return;
    let rafId = 0;
    const onSelectionChange = () => {
      window.cancelAnimationFrame(rafId);
      rafId = window.requestAnimationFrame(() => {
        const hit = readWorkspaceSelection();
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
    window.addEventListener(READER_SELECTION_CHANGE_EVENT, onSelectionChange);
    return () => {
      window.cancelAnimationFrame(rafId);
      document.removeEventListener("selectionchange", onSelectionChange);
      window.removeEventListener(READER_SELECTION_CHANGE_EVENT, onSelectionChange);
    };
  }, [enabled]);
}

/** Renderless leaf component wrapper for mounting workspace context sync cleanly in App.tsx. */
export function AiWorkspaceContextObserver({ enabled }: { enabled: boolean }) {
  useAiWorkspaceContext(enabled);
  return null;
}

export interface PublishAiLibraryContextInput {
  section?: AiLibrarySection | string | null;
  folderId?: string | null;
  folderName?: string | null;
  activeTag?: string | null;
  selectedItems?: AiSelectedLibraryItem[];
}

export function publishAiLibraryContext(input: PublishAiLibraryContextInput) {
  const store = useAiAgentStore.getState();
  const app = useAexusStore.getState();
  const folderId = input.folderId !== undefined ? input.folderId : (store.liveContext.folderId ?? app.activeFolderId ?? null);
  const resolvedFolderName = input.folderName !== undefined
    ? input.folderName
    : (folderId ? (app.folders.find(f => f.id === folderId)?.name ?? null) : null);
  store.setLiveContext({
    workspace: "library",
    ...(input.section !== undefined ? { librarySection: input.section } : {}),
    folderId,
    folderName: resolvedFolderName,
    ...(input.activeTag !== undefined ? { activeTag: input.activeTag } : {}),
    ...(input.selectedItems !== undefined ? { selectedItems: input.selectedItems.slice() } : {}),
  });
}

export function publishAiReviewCard(
  card: AiActiveReviewCard | null,
  options?: { studySetId?: string | null; reviewDeckName?: string | null },
) {
  const store = useAiAgentStore.getState();
  const prev = store.liveContext;
  const app = useAexusStore.getState();
  const nextStudyId = options?.studySetId !== undefined ? options.studySetId : prev.studySetId ?? null;
  const study = nextStudyId ? app.studySets.find(s => s.id === nextStudyId && !s.isTrashed) : undefined;
  const doc = card?.documentId ? app.documents.find(d => d.id === card.documentId && !d.isTrashed) : undefined;
  const cardChanged = (prev.activeCard?.cardId ?? null) !== (card?.cardId ?? null);
  store.setLiveContext({
    workspace: "review",
    studySetId: nextStudyId,
    studySetTitle: study?.title ?? prev.studySetTitle ?? null,
    reviewDeckName: options?.reviewDeckName !== undefined
      ? options.reviewDeckName
      : (card?.deckName ?? study?.title ?? prev.reviewDeckName ?? null),
    activeCard: card ? { ...card } : null,
    documentId: card?.documentId ?? null,
    documentTitle: doc?.title ?? null,
    documentFormat: doc?.format ?? null,
    pageIndex: card?.pageIndex ?? null,
    pageCount: doc ? (doc.virtualPDF?.pages.length ?? doc.pageCount) : null,
    ...(cardChanged
      ? {
          selectionText: null,
          selectionDocumentId: null,
          selectionPageIndex: null,
        }
      : {}),
  });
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
  const seen = new Set<string>();
  const dedupedIds: string[] = [];
  const dedupedTitles: string[] = [];
  for (let i = 0; i < nodeIds.length; i++) {
    const id = nodeIds[i];
    if (!id || seen.has(id)) continue;
    seen.add(id);
    dedupedIds.push(id);
    const title = nodeTitles[i]?.trim();
    if (title) dedupedTitles.push(title);
  }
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
    selectedNodeIds: dedupedIds,
    selectedNodeTitles: dedupedTitles.length > 0 ? dedupedTitles : nodeTitles.filter(Boolean),
  });
}

export function useStudyAiBridge(studyId: string, onCollapseResearch: () => void, onDataRefresh: () => void) {
  useEffect(() => {
    const onAiData = (event: Event) => {
      const detail = (event as CustomEvent<{ domains?: string[]; studySetId?: string | null }>).detail;
      if (detail?.domains?.some(d => STUDY_BRIDGE_DOMAINS.has(d)) && (!detail.studySetId || detail.studySetId === studyId)) {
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
