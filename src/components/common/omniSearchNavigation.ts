import { api } from "../../api/tauri";
import { dispatchLiveCommand, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import { guardLiveDeparture } from "../../store/liveReaderActions";
import { waitForLiveValue } from "../../store/liveWait";
import { textFor } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { nextThemePreset } from "../../types/themePresets";
import { omniCommands } from "./omniSearchCommands";
import { readOmniActiveOwner } from "./omniSearchContext";
import type { OmniCommandId, OmniContext, OmniItem } from "./omniSearchModel";
import { openSourceSearchHit } from "./searchSourceNavigation";

export function assertOmniContext(context: OmniContext): void {
  const state = useAexusStore.getState(), owner = readOmniActiveOwner(context.route);
  if (!state.ready || state.dbPath !== context.dbPath || state.route !== context.route
      || state.documents !== context.documents || state.studySets !== context.studySets || !owner.mounted
      || owner.studyOwner !== context.studyOwner || owner.activeDocumentId !== context.activeDocumentId
      || owner.referenceDocumentId !== context.referenceDocumentId)
    throw new Error("Search results changed. Search again before opening this item.");
}

/** Called only after the real search dialog has unmounted. Every action keeps its original library owner. */
export async function activateOmniItem(item: OmniItem, context: OmniContext, signal: AbortSignal): Promise<void> {
  let route = context.route;
  const request: LiveRequest = { id: crypto.randomUUID(), command: "", args: {}, signal };
  const library = () => {
    const state = useAexusStore.getState();
    if (signal.aborted || state.dbPath !== context.dbPath || state.showOmniSearch)
      throw new Error("Search navigation was superseded");
    return state;
  };
  const check = () => {
    const state = library();
    if (state.route !== route) throw new Error("The search workspace changed");
    return state;
  };
  const liveStudy = (id: string) => {
    const study = check().studySets.find(value => value.id === id && !value.isTrashed);
    if (!study) throw new Error("The search study is no longer available");
    return study;
  };
  const liveDocument = (id: string) => {
    const document = check().documents.find(value => value.id === id && !value.isTrashed);
    if (!document) throw new Error("The search document is no longer available");
    return document;
  };
  async function call(command: string, options: Partial<LiveRequest> = {}): Promise<LiveResult> {
    check();
    const result = await dispatchLiveCommand({ ...request, ...options, command });
    check();
    return result;
  }
  async function openWorkspace(kind: "study" | "document" | "review", id: string, documentID?: string) {
    check(); guardLiveDeparture(request, route);
    if (kind === "document") liveDocument(id); else liveStudy(id);
    const alreadyOpen = kind === "document" ? route.kind === kind && route.documentId === id
      : route.kind === kind && route.studySetId === id;
    if (alreadyOpen) return;
    await dispatchLiveCommand({ ...request, command: "app.open", args: kind === "review" ? { reviewID: id } : {},
      studySetID: kind === "study" ? id : undefined, documentID: kind === "document" ? id : documentID });
    const next = library().route;
    const opened = kind === "document" ? next.kind === kind && next.documentId === id
      : next.kind === kind && next.studySetId === id;
    if (!opened) throw new Error("The search destination did not open");
    route = next;
    check();
  }
  async function openDocument(documentID: string, studySetID: string | null, page: number | null) {
    const document = liveDocument(documentID);
    if (page !== null && (!Number.isSafeInteger(page) || page < 0 || page >= (document.virtualPDF?.pages.length ?? document.pageCount)))
      throw new Error("This search page is no longer in the document");
    if (studySetID) {
      if (!liveStudy(studySetID).documentIDs.includes(documentID)) throw new Error("The document is no longer mounted in this study");
      await openWorkspace("study", studySetID, documentID);
      await call("study.prepare-source", { studySetID, documentID, args: { studySetID, documentID } });
    } else await openWorkspace("document", documentID);
    if (page !== null) {
      const result = await call("reader.jump", { studySetID, documentID, args: { documentID, pageIndex: String(page) } });
      if (result.documentID !== documentID || result.pageIndex !== page) throw new Error("The reader did not show the matched page");
    } else {
      const result = await call("reader.viewport", { studySetID, documentID });
      const viewport = result.viewport as { documentID?: string } | undefined;
      if (viewport?.documentID !== documentID) throw new Error("The reader did not open the matched document");
    }
  }
  async function command(id: OmniCommandId) {
    const state = check(), active = readOmniActiveOwner(route);
    if (active.studyOwner !== context.studyOwner || active.activeDocumentId !== context.activeDocumentId
        || active.referenceDocumentId !== context.referenceDocumentId || !active.mounted)
      throw new Error("The command's workspace context changed");
    const t = textFor(state.settings.language ?? state.settings["ui.language"]);
    const current = { ...context, ...active, documents: state.documents, studySets: state.studySets };
    if (!omniCommands(current, t).some(value => value.id === id)) throw new Error("This command is no longer available");
    const studyID = route.kind === "study" ? route.studySetId : null;
    if (id === "cmd.cycleTheme") {
      const theme = nextThemePreset(state.theme);
      const result = await call("app.set-theme", { args: { theme } });
      if (result.activeTheme !== theme) throw new Error("The next theme was not applied");
    } else if (id === "cmd.openShortcuts") {
      state.setShowShortcuts(true);
      await waitForLiveValue(() => {
        check();
        return useAexusStore.getState().showShortcuts && document.querySelector<HTMLDialogElement>("dialog.ax-shortcuts[open]")?.getClientRects().length ? true : null;
      }, signal);
    } else if (id === "cmd.openResearch") {
      const result = await call("reader.open-research", { studySetID: studyID, documentID: active.activeDocumentId, args: {} });
      if (result.researchEnabled !== true || typeof result.researchVisible !== "boolean"
          || result.studySetID !== studyID || result.documentID !== active.activeDocumentId)
        throw new Error("The active reader did not confirm its research state");
    } else if (id === "cmd.toggleRecall") {
      if (!active.activeDocumentId) throw new Error("No current document owns recall mode");
      liveDocument(active.activeDocumentId);
      const value = state.settings["excerpt.recall-mask"] !== "true";
      await state.setSetting("excerpt.recall-mask", String(value));
      check();
      if (useAexusStore.getState().settings["excerpt.recall-mask"] !== String(value)) throw new Error("Recall mode was not saved");
      await waitForLiveValue(() => {
        check();
        const owner = readOmniActiveOwner(route);
        if (owner.activeDocumentId !== active.activeDocumentId || owner.studyOwner !== active.studyOwner)
          throw new Error("The recall document changed");
        const readers = Array.from(document.querySelectorAll<HTMLElement>('.ar-reader[data-reader-role="primary"]'))
          .filter(element => element.dataset.readerDocumentId === active.activeDocumentId);
        return readers.every(reader => Array.from(reader.querySelectorAll<HTMLElement>(".ar-reader-page"))
          .every(page => page.dataset.recallEnabled === String(value))) ? true : null;
      }, signal);
    } else if (id === "cmd.startReview") {
      if (!studyID) throw new Error("Review requires the active study workspace");
      guardLiveDeparture(request, route); liveStudy(studyID);
      const cards = await api.listFlashcards(studyID, false);
      check(); liveStudy(studyID);
      if (!cards.length) {
        guardLiveDeparture(request, route);
        await api.syncStudyFlashcards(studyID);
        check(); liveStudy(studyID);
      }
      await openWorkspace("review", studyID);
    } else {
      if (!studyID) throw new Error("This action requires the active study workspace");
      const action = id === "cmd.splitDocMap" ? "splitDocMap" : id === "cmd.splitDocOutline" ? "splitDocOutline" : "biDocCompare";
      const result = await call("study.quick-action", { studySetID: studyID, args: { action } });
      if (result.studySetID !== studyID
          || action === "splitDocMap" && (result.workspaceMode !== "splitDocAndMindMap" || result.splitOrientation !== "leftMapRightDoc" || result.splitRatio !== .54)
          || action === "splitDocOutline" && result.workspaceMode !== "splitDocAndOutline"
          || action === "biDocCompare" && (active.referenceDocumentId ? result.referenceDocumentID !== null : typeof result.referenceDocumentID !== "string"))
        throw new Error("The study did not confirm the requested command");
    }
  }

  check();
  const target = item.target;
  if (target.type === "quickCommand") { await command(target.commandID); return; }
  if (target.type === "documentName" || target.type === "documentTag") {
    await openDocument(target.documentID, target.type === "documentName" ? context.scopedStudySetId : null, null);
    return;
  }
  if (target.type === "outline" || target.type === "nodeTag") {
    await openSourceSearchHit({ kind: "mindMapNode", entityID: target.nodeID, studySetID: target.studySetID,
      documentID: target.documentID, pageIndex: target.pageIndex }, signal, target.type === "outline" ? { presentation: "outline" } : {});
    library(); return;
  }
  if (target.type !== "primary") throw new Error("The search destination is unsupported");
  const hit = target.hit;
  if (target.kind === "excerpt" || target.kind === "comment" || target.kind === "mindMapNode") {
    await openSourceSearchHit({ ...hit, kind: target.kind }, signal);
    library(); return;
  }
  if (target.kind === "flashcard") {
    if (!hit.studySetID) throw new Error("The flashcard has no study owner");
    await openWorkspace("review", hit.studySetID);
    const result = await call("review.select-search-card", { studySetID: hit.studySetID, args: { cardID: hit.entityID } });
    const review = result.review as LiveResult | undefined;
    if (result.activeReviewDeckID !== hit.studySetID || !review || review.tab !== "cramAllStage" || review.cardID !== hit.entityID
        || typeof review.deckName !== "string" || review.isBackRevealed !== false)
      throw new Error("The review did not show the selected flashcard front");
    return;
  }
  if (!hit.documentID) throw new Error("The search result has no source document");
  await openDocument(hit.documentID, hit.studySetID || context.scopedStudySetId, hit.pageIndex ?? null);
}
