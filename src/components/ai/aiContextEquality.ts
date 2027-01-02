import type {
  AiActiveReviewCard,
  AiCustomEngineProfile,
  AiEngineInfo,
  AiLiveContext,
  AiSelectedLibraryItem,
} from "../../types/aiAgent";

function stringArraysEqual(a?: readonly string[], b?: readonly string[]): boolean {
  if (a === b) return true;
  const lenA = a?.length ?? 0;
  const lenB = b?.length ?? 0;
  if (lenA !== lenB) return false;
  for (let i = 0; i < lenA; i++) {
    if (a![i] !== b![i]) return false;
  }
  return true;
}

function selectedItemsEqual(
  a?: readonly AiSelectedLibraryItem[],
  b?: readonly AiSelectedLibraryItem[],
): boolean {
  if (a === b) return true;
  const lenA = a?.length ?? 0;
  const lenB = b?.length ?? 0;
  if (lenA !== lenB) return false;
  for (let i = 0; i < lenA; i++) {
    if (a![i].id !== b![i].id || a![i].kind !== b![i].kind || a![i].title !== b![i].title) {
      return false;
    }
  }
  return true;
}

function activeCardEqual(
  a?: AiActiveReviewCard | null,
  b?: AiActiveReviewCard | null,
): boolean {
  if (a === b) return true;
  if (!a || !b) return false;
  return a.cardId === b.cardId
    && a.deckName === b.deckName
    && a.frontTitle === b.frontTitle
    && a.frontPrompt === b.frontPrompt
    && a.backContent === b.backContent
    && a.clozeMarkup === b.clozeMarkup
    && a.flipped === b.flipped
    && a.sourceNodeId === b.sourceNodeId
    && a.documentId === b.documentId
    && a.pageIndex === b.pageIndex;
}

export function isLiveContextEqual(a: AiLiveContext, b: AiLiveContext): boolean {
  if (a === b) return true;
  return a.workspace === b.workspace
    && (a.librarySection ?? null) === (b.librarySection ?? null)
    && (a.folderId ?? null) === (b.folderId ?? null)
    && (a.folderName ?? null) === (b.folderName ?? null)
    && (a.activeTag ?? null) === (b.activeTag ?? null)
    && (a.documentId ?? null) === (b.documentId ?? null)
    && (a.documentTitle ?? null) === (b.documentTitle ?? null)
    && (a.documentFormat ?? null) === (b.documentFormat ?? null)
    && (a.pageIndex ?? null) === (b.pageIndex ?? null)
    && (a.pageCount ?? null) === (b.pageCount ?? null)
    && (a.selectionText ?? null) === (b.selectionText ?? null)
    && (a.selectionDocumentId ?? null) === (b.selectionDocumentId ?? null)
    && (a.selectionPageIndex ?? null) === (b.selectionPageIndex ?? null)
    && (a.activeExcerptId ?? null) === (b.activeExcerptId ?? null)
    && (a.activeExcerptText ?? null) === (b.activeExcerptText ?? null)
    && (a.studySetId ?? null) === (b.studySetId ?? null)
    && (a.studySetTitle ?? null) === (b.studySetTitle ?? null)
    && (a.reviewDeckName ?? null) === (b.reviewDeckName ?? null)
    && (a.workbookPath ?? null) === (b.workbookPath ?? null)
    && stringArraysEqual(a.selectedNodeIds, b.selectedNodeIds)
    && stringArraysEqual(a.selectedNodeTitles, b.selectedNodeTitles)
    && selectedItemsEqual(a.selectedItems, b.selectedItems)
    && activeCardEqual(a.activeCard, b.activeCard);
}

export function hydrateCustomProfiles(
  prev: Record<string, AiCustomEngineProfile>,
  engines: readonly AiEngineInfo[],
): Record<string, AiCustomEngineProfile> {
  const next: Record<string, AiCustomEngineProfile> = { ...prev };
  for (const eng of engines) {
    if (eng.customProfile) next[eng.id] = eng.customProfile;
  }
  return next;
}

export function resolvePreferredEngine(
  engines: readonly AiEngineInfo[],
  storedDefault?: string | null,
): string {
  if (storedDefault && engines.some(e => e.id === storedDefault)) return storedDefault;
  return engines.find(e => e.status === "ready")?.id ?? engines[0]?.id ?? "claude";
}

export const NEW_SESSION_DRAFT_KEY = "__new__";

export function draftKeyForSession(sessionId?: string | null): string {
  return sessionId ?? NEW_SESSION_DRAFT_KEY;
}

export function restoreCapturedFocus(prior: HTMLElement | null) {
  if (prior?.isConnected && typeof prior.focus === "function") prior.focus({ preventScroll: true });
}
