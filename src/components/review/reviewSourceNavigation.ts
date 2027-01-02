import { api } from "../../api/tauri";
import { dispatchLiveCommand, type LiveResult } from "../../store/liveCommands";
import { guardLiveDeparture } from "../../store/liveReaderActions";
import { waitForLiveValue } from "../../store/liveWait";
import { openSourceSearchHit } from "../common/searchSourceNavigation";
import { joinedSourceRects } from "../reader/readerSourceJump";
import { useAexusStore, type AppRoute } from "../../store/useAexusStore";
import type { AexusDocument, CodableRect, Flashcard, Topic } from "../../types/aexus";
import { sourcesFor } from "../mindmap/SourceMerge";
import type { Translate } from "./ReviewContent";
import type { ReviewOptions } from "./ReviewQueueState";
import type { ScratchSession } from "./ReviewScratch";
import type { ReviewBranch } from "./reviewSourceContext";

export interface ReviewRevealState {
  id: string;
  ids: number[];
  back: boolean;
  group?: number;
  flip?: boolean;
}

export interface ReviewReturnSnapshot {
  studySetId: string | null;
  dbPath: string;
  focus: string;
  opt: ReviewOptions;
  mode: string;
  branch: ReviewBranch | null;
  reveal: ReviewRevealState | null;
  scratch: ScratchSession;
  undo: { id: string; logId: string; wasIncorrect: boolean }[];
  reviewed: number;
  cramDone: string[];
  incorrect: string[];
  contextOpen: boolean;
  perspective: string;
}

let activeReturnSnapshot: ReviewReturnSnapshot | null = null;
let snapshotProvider: (() => ReviewReturnSnapshot | null) | null = null;
let cleanupReturnPill: (() => void) | null = null;

export function registerReviewSnapshotProvider(provider: (() => ReviewReturnSnapshot | null) | null): void {
  snapshotProvider = provider;
}

export function consumeReviewReturnSnapshot(studySetId: string | null, dbPath: string): ReviewReturnSnapshot | null {
  if (!activeReturnSnapshot) return null;
  if (activeReturnSnapshot.studySetId !== studySetId || activeReturnSnapshot.dbPath !== dbPath) return null;
  const snap = activeReturnSnapshot;
  activeReturnSnapshot = null;
  return snap;
}

function mountReviewReturnPill(
  origin: Extract<AppRoute, { kind: "review" }>,
  destination: AppRoute,
  dbPath: string,
  t: Translate,
  snapshot: ReviewReturnSnapshot | null,
) {
  cleanupReturnPill?.();
  if (typeof document === "undefined" || !document.body) {
    activeReturnSnapshot = null;
    return;
  }
  activeReturnSnapshot = snapshot;

  const pill = document.createElement("div");
  pill.className = "rv-return-pill";
  pill.setAttribute("role", "region");
  pill.setAttribute("aria-label", t("返回复习", "Return to Review"));

  const backBtn = document.createElement("button");
  backBtn.type = "button";
  backBtn.className = "rv-return-pill-back";
  backBtn.dataset.controlId = "review.returnFromSource";
  backBtn.textContent = "← " + t("返回复习", "Back to Review");

  const dismissBtn = document.createElement("button");
  dismissBtn.type = "button";
  dismissBtn.className = "rv-return-pill-dismiss";
  dismissBtn.setAttribute("aria-label", t("关闭返回提示", "Dismiss return pill"));
  dismissBtn.textContent = "×";

  let returning = false;
  const remove = () => {
    unsubscribe();
    pill.remove();
    if (cleanupReturnPill === remove) cleanupReturnPill = null;
  };
  const unsubscribe = useAexusStore.subscribe(state => {
    if (state.dbPath !== dbPath || state.route !== destination) {
      if (!returning) activeReturnSnapshot = null;
      remove();
    }
  });
  backBtn.addEventListener("click", () => {
    returning = true;
    remove();
    useAexusStore.getState().setRoute(origin);
  });
  dismissBtn.addEventListener("click", () => {
    activeReturnSnapshot = null;
    remove();
  });

  pill.append(backBtn, dismissBtn);
  const host = document.querySelector<HTMLElement>(".aexus-workspace-host") ?? document.body;
  host.appendChild(pill);
  cleanupReturnPill = remove;
}

const NAVIGATION_TIMEOUT = 25000;
const PACKED_PAGE_THRESHOLD = 0x10000, PACKED_PAGE_MASK = 0xff;
let activeNavigation: AbortController | null = null;
const record = (value: unknown): Record<string, unknown> => value && typeof value === "object" && !Array.isArray(value) ? value as Record<string, unknown> : {};
const text = (value: unknown) => typeof value === "string" && value.trim() ? value : undefined;
const integer = (value: unknown) => typeof value === "number" && Number.isSafeInteger(value) ? value : undefined;
const identity = (id: string) => /^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(id) ? id.toLowerCase() : id;

/** Native review cards can retain the packed legacy page address. */
export function reviewSourcePage(raw: number | null | undefined, count: number): number {
  if (raw == null || !Number.isSafeInteger(raw) || raw < 0) return 0;
  const page = raw + 1 >= PACKED_PAGE_THRESHOLD ? Math.max(0, ((raw + 1) & PACKED_PAGE_MASK) - 1) : raw;
  return count > 0 ? Math.min(count - 1, page) : page;
}
function sourceStamp(doc: AexusDocument) {
  return JSON.stringify([doc.id, doc.format, doc.filePath, doc.fileSize, doc.pageCount, doc.virtualPDF?.pages ?? null]);
}
function sourceRect(value: unknown): CodableRect | undefined {
  if (value == null) return;
  const rect = record(value), { x, y, width, height } = rect;
  if (typeof x !== "number" || typeof y !== "number" || typeof width !== "number" || typeof height !== "number" ||
      ![x, y, width, height].every(Number.isFinite) || width <= 0 || height <= 0) throw new Error("The review source rectangle is invalid");
  return { x, y, width, height, isNormalized: typeof rect.isNormalized === "boolean" ? rect.isNormalized : x >= 0 && y >= 0 && x + width <= 1 && y + height <= 1 };
}
async function nodeSource(card: Flashcard) {
  const { workbook } = await api.getStudyWorkbook(card.studySetID), wanted = identity(card.sourceNodeID!);
  const pending = workbook.sheets.flatMap(sheet => [sheet.root, ...sheet.floating]);
  const visited = new Set<Topic>();
  const matchesID = (node: Topic) => [node.id, node.foreignID, node.extras["aexus.margin.legacyNodeID"]]
    .some(id => typeof id === "string" && identity(id) === wanted);
  let matched: Topic | undefined;
  while (pending.length) {
    const topic = pending.pop()!;
    if (visited.has(topic)) continue;
    visited.add(topic); pending.push(...topic.children);
    const projections = sourcesFor(topic);
    const source = matchesID(topic) ? projections[0] ?? topic : projections.find(matchesID);
    if (!source) continue;
    if (matched) throw new Error("The review source node is ambiguous");
    const excerptID = card.sourceExcerptID;
    matched = excerptID ? projections.find(item => {
      const id = text(item.extras.aexusExcerptID);
      return id && identity(id) === identity(excerptID);
    }) ?? source : source;
  }
  const extra = matched?.extras ?? {}, detail = record(extra["aexus.margin.nodeDetails"]);
  const documentID = text(extra.aexusDocumentID), nativeDocumentID = text(detail.documentID);
  const page = integer(extra.aexusPageIndex), nativePage = integer(detail.pageIndex);
  const sameDocument = !documentID || !nativeDocumentID || documentID === nativeDocumentID;
  const samePage = sameDocument && (page == null || nativePage == null || page === nativePage);
  return { documentID: documentID ?? nativeDocumentID, pageIndex: page ?? (sameDocument ? nativePage : undefined),
    highlightRect: extra.highlightRect ?? extra.aexusRect ?? (Array.isArray(extra.rects) ? extra.rects[0] : undefined) ?? (samePage ? detail.highlightRect : undefined) };
}

interface Navigation {
  signal: AbortSignal;
  check: () => void;
  depart: (document?: AexusDocument) => void;
}

/** Only a single transition to the requested destination may outlive the source drawer. */
async function navigate(card: Flashcard, ownsReview: () => boolean, t: Translate, action: (nav: Navigation) => Promise<void>) {
  const state = useAexusStore.getState(), origin = state.route;
  if (origin.kind !== "review" || (origin.studySetId && origin.studySetId !== card.studySetID) || !ownsReview()) return false;
  if (!state.studySets.some(study => study.id === card.studySetID && !study.isTrashed)) {
    state.showToast(t("来源学习集已不可用", "The source study is unavailable"));
    return false;
  }
  activeNavigation?.abort();
  const navigation = new AbortController(); activeNavigation = navigation;
  let departing = false, timedOut = false, destination: AppRoute | null = null, target: AexusDocument | undefined;
  let capturedSnapshot: ReviewReturnSnapshot | null = null;
  const owned = () => {
    const now = useAexusStore.getState();
    if (!now.ready || now.dbPath !== state.dbPath || now.route !== (destination ?? origin) ||
        !now.studySets.some(item => !item.isTrashed && item.id === card.studySetID)) return false;
    const doc = target;
    if (!doc) return true;
    const current = now.documents.find(item => !item.isTrashed && item.id === doc.id);
    return !!current && (current === doc || sourceStamp(current) === sourceStamp(doc));
  };
  const timeout = window.setTimeout(() => { timedOut = true; navigation.abort(); }, NAVIGATION_TIMEOUT);
  const unsubscribe = useAexusStore.subscribe(({ route }) => {
    if (departing && !destination && (target
      ? (route.kind === "document" && route.documentId === target.id)
        || (route.kind === "study" && route.studySetId === card.studySetID)
      : route.kind === "study" && route.studySetId === card.studySetID)) destination = route;
    if (!owned()) navigation.abort();
  });
  function check() {
    if (navigation.signal.aborted || !owned() || (!destination && !ownsReview()))
      throw new DOMException("Review source navigation was superseded", "AbortError");
  }
  function depart(document?: AexusDocument) {
    if (document) {
      const initial = state.documents.find(item => !item.isTrashed && item.id === document.id);
      if (!initial || sourceStamp(initial) !== sourceStamp(document))
        throw new Error(t("原始文档已更改，请重新打开", "The source document changed. Reopen it."));
    }
    target = document;
    check();
    capturedSnapshot = snapshotProvider?.() ?? null;
    departing = true;
  }
  try {
    check();
    await action({ signal: navigation.signal, check, depart });
    check();
    if (destination) {
      mountReviewReturnPill(origin, destination, state.dbPath, t, capturedSnapshot);
    } else {
      capturedSnapshot = null;
      activeReturnSnapshot = null;
    }
    return !!destination;
  } catch (error) {
    capturedSnapshot = null;
    if (activeNavigation === navigation) {
      activeReturnSnapshot = null;
      if (owned() && (!navigation.signal.aborted || timedOut) && (destination || ownsReview()))
        useAexusStore.getState().showToast(timedOut ? t("来源未能及时打开", "The source did not open in time") : error instanceof Error ? error.message : String(error));
    }
    return false;
  } finally {
    unsubscribe(); window.clearTimeout(timeout); if (activeNavigation === navigation) activeNavigation = null;
  }
}

export async function openReviewSource(card: Flashcard, ownsReview: () => boolean, t: Translate): Promise<boolean> {
  return navigate(card, ownsReview, t, async ({ signal, check, depart }) => {
    const id = card.sourceExcerptID;
    const excerpts = id ? (await api.listExcerpts(card.studySetID)).filter(item =>
      item.studySetID === card.studySetID && identity(item.id) === identity(id)) : [];
    check();
    if (excerpts.length > 1) throw new Error(t("摘录来源不明确", "Ambiguous source excerpt"));
    const excerpt = excerpts[0];
    const needsNode = card.sourceNodeID && (!card.documentID && !excerpt?.documentID || card.pageIndex == null && excerpt?.pageIndex == null || !card.highlightRect && !excerpt?.rects[0]);
    const node = needsNode ? await nodeSource(card) : undefined;
    check();
    const documentID = card.documentID ?? excerpt?.documentID ?? node?.documentID;
    const target = useAexusStore.getState().documents.find(doc => doc.id === documentID && !doc.isTrashed);
    if (!target) throw new Error(t("原始文档已删除或不可用", "The original document was removed or is unavailable"));
    const direct = excerpt?.documentID === target.id ? excerpt : undefined;
    const sourceNode = node?.documentID === target.id ? node : undefined;
    const pageIndex = reviewSourcePage(card.pageIndex ?? direct?.pageIndex ?? sourceNode?.pageIndex, target.pageCount);
    const occurrence = target.virtualPDF?.pages[pageIndex];
    const excerptPage = excerpt ? reviewSourcePage(excerpt.pageIndex, target.pageCount) : -1;
    const fromExcerpt = excerpt && (direct ? excerptPage === pageIndex :
      occurrence?.documentID === excerpt.documentID && occurrence.pageIndex === excerptPage && occurrence.sourceExcerptIds?.includes(excerpt.id));
    const fromNode = sourceNode?.pageIndex != null && reviewSourcePage(sourceNode.pageIndex, target.pageCount) === pageIndex;
    const reflow = fromExcerpt && (target.format === "epub" || target.format === "markdown");
    const multiRect = fromExcerpt && excerpt.rects.length > 0 ? joinedSourceRects(excerpt.rects) : undefined;
    const rect = reflow || target.format === "media" ? undefined : sourceRect(multiRect ?? card.highlightRect ??
      (fromNode ? sourceNode?.highlightRect : undefined));
    const args: Record<string, string> = { pageIndex: String(pageIndex) };
    if (fromExcerpt) args.excerptID = excerpt.id;
    // Reflow changes the geometry. Let the mounted reader project the live quote instead.
    if (rect) {
      args.rect = [rect.x, rect.y, rect.width, rect.height].join(","); args.rectNormalized = String(rect.isNormalized);
    }
    const currentState = useAexusStore.getState();
    const boundStudy = currentState.studySets.find(s => s.id === card.studySetID && !s.isTrashed && s.documentIDs.includes(target.id));
    const jumpStudyID = boundStudy ? boundStudy.id : null;
    depart(target);
    const result = await dispatchLiveCommand({ id: crypto.randomUUID(), command: "reader.jump", documentID: target.id, studySetID: jumpStudyID, args, signal });
    check();
    const viewport = result.viewport as LiveResult | undefined;
    if (result.documentID !== target.id || (result.studySetID ?? null) !== jumpStudyID || result.pageIndex !== pageIndex ||
        viewport?.documentID !== target.id || viewport.pageIndex !== pageIndex || args.excerptID && result.excerptID !== args.excerptID)
      throw new Error(t("阅读器未确认原书位置", "The reader did not confirm the original source location"));
    if ((rect || args.excerptID) && target.format !== "media" && (result.pulse as LiveResult | undefined)?.applied !== true)
      throw new Error(t("原文定位标记未显示", "The source highlight did not appear"));
    if (target.format === "media" && args.excerptID && excerpt?.mediaRange &&
        (typeof result.mediaPositionMilliseconds !== "number" || Math.abs(result.mediaPositionMilliseconds - excerpt.mediaRange.startMs) > 150))
      throw new Error(t("媒体未到达原始片段", "The media did not reach the source clip"));
  });
}

export async function openReviewMapNode(card: Flashcard, ownsReview: () => boolean, t: Translate): Promise<boolean> {
  return navigate(card, ownsReview, t, async ({ signal, check, depart }) => {
    const studySetID = card.studySetID, entityID = card.sourceNodeID;
    if (!entityID) throw new Error(t("该卡片未关联脑图节点", "No mind map topic is linked to this card"));
    depart();
    const selected = await openSourceSearchHit({ kind: "mindMapNode", entityID, studySetID }, signal, { selectOnly: true });
    check();
    if (!selected) throw new Error(t("未能定位原卡片", "The original topic could not be selected"));
    const shell = document.querySelector<HTMLElement>(".study-shell");
    const stage = shell?.querySelector<HTMLElement>(".study-stage");
    const map = stage?.querySelector<HTMLElement>(".study-map .mm-workspace");
    const failure = t("脑图位置已更改或不可用", "The map location changed or is unavailable");
    function verify() {
      check();
      if (!shell?.isConnected || shell.dataset.studySetId !== studySetID || !stage?.isConnected || !map?.isConnected ||
          !stage.contains(map) || !map.offsetWidth || !map.offsetHeight) throw new Error(failure);
    }
    const request = { id: crypto.randomUUID(), studySetID, signal, args: {}, command: "mind.status" };
    const guard = () => { verify(); guardLiveDeparture(request, useAexusStore.getState().route); };
    // A visible outline also owns a map workspace. Switch it through the real toolbar without resetting the split ratio.
    async function activate(control: string, expected: string) {
      guard();
      const button = shell?.querySelector<HTMLButtonElement>(`.study-toolbar button[data-control-id="study.view.${control}"]`);
      if (!button?.offsetWidth || button.disabled) throw new Error(failure);
      button.click();
      await waitForLiveValue(() => {
        verify();
        const saved = useAexusStore.getState().studySets.find(item => item.id === studySetID);
        return stage?.dataset.studyMode === expected && saved?.viewMode === expected ? true : null;
      }, signal);
    }
    const outline = stage?.dataset.studyMode === "outlineOnly" || stage?.dataset.studyMode === "splitDocAndOutline";
    if (stage?.dataset.studyMode === "outlineOnly") await activate("document", "splitDocAndOutline");
    if (stage?.dataset.studyMode === "splitDocAndOutline") await activate("outline", "splitDocAndMindMap");
    guard();
    const status = await dispatchLiveCommand(map?.dataset.mapMode === "map" && !outline
      ? request : { ...request, command: "mind.mode", args: { value: "map" } });
    function confirm(receipt: LiveResult) {
      verify();
      if (map?.dataset.mapMode !== "map" || receipt.studySetID !== studySetID || receipt.mode !== "map" || receipt.focusedNodeID !== selected ||
          !Array.isArray(receipt.selectedNodeIDs) || receipt.selectedNodeIDs.length !== 1 || receipt.selectedNodeIDs[0] !== selected)
        throw new Error(failure);
    }
    confirm(status);
    guard();
    const centered = await dispatchLiveCommand({ ...request, command: "mind.center" });
    confirm(centered);
  });
}
