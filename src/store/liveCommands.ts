import { useContext, useLayoutEffect, useRef } from "react";
import { StandaloneOwnerContext } from "./standaloneOwner";
import { isWorkspaceMounted, navigateThen } from "./workspaceNavigation";
import { getUnavailableWorkspaceRoute, useAexusStore, type AppRoute } from "./useAexusStore";
import { resolveThemePreset } from "../types/themePresets";
import { waitForLiveValue } from "./liveWait";
import { guardLiveDeparture, runReaderRouteAction } from "./liveReaderActions";
import { getStandaloneReaderTabIDs } from "../components/reader/DirectReaderControls";
import { librarySelectionKind, librarySelectionSection } from "../components/library/librarySnapshots";

export interface LiveRequest {
  id: string;
  command: string;
  args: Record<string, string>;
  studySetID?: string | null;
  documentID?: string | null;
  nodeID?: string | null;
  folderID?: string | null;
  signal?: AbortSignal;
  reportPhase?: (phase: string) => void;
}

export type LiveResult = Record<string, unknown>;
export type LiveHandler = (request: LiveRequest) => LiveResult | Promise<LiveResult> | undefined;
const handlers = new Set<LiveHandler>();

/** Return undefined synchronously when this mounted component does not own the action. */
export function useLiveCommands(handler: LiveHandler) {
  const current = useRef(handler);
  const documentOwner = useContext(StandaloneOwnerContext);
  useLayoutEffect(() => { current.current = handler; });
  useLayoutEffect(() => {
    const receive: LiveHandler = request => !documentOwner || documentOwner.active() ? current.current(request) : undefined;
    handlers.add(receive);
    return () => { handlers.delete(receive); };
  }, [documentOwner]);
}

function fromOwner(request: LiveRequest) {
  if (request.signal?.aborted) throw new Error("Live command expired");
  for (const receive of handlers) {
    const result = receive(request);
    if (result !== undefined) return result;
  }
  return undefined;
}

async function requireOwner(req: LiveRequest): Promise<LiveResult> {
  const result = fromOwner(req);
  if (result === undefined) throw new Error(`No mounted workspace handles '${req.command}' in this context`);
  return await result;
}

const workspaceSelectors: Record<AppRoute["kind"], string> = {
  library: ".al-library", study: ".study-shell", document: ".doc-ws",
  review: ".rv-workspace", workbook: ".workbook-window",
};

function activeStatus(): LiveResult {
  const state = useAexusStore.getState();
  const route = state.route;
  if (!document.querySelector(workspaceSelectors[route.kind])?.getClientRects().length) {
    throw new Error("The requested workspace has not mounted");
  }
  if (route.kind === "library" && document.querySelector<HTMLElement>(".al-library")?.dataset.librarySection !== route.section) {
    throw new Error("The requested library section has not mounted");
  }
  const studyID = route.kind === "study" || route.kind === "review" ? route.studySetId : null;
  const set = state.studySets.find(s => s.id === studyID);
  return {
    activeRoute: route,
    openReaderDocumentIDs: getStandaloneReaderTabIDs(),
    activeWorkspaceMode: route.kind === "library" ? route.section : route.kind,
    activeStudySetID: studyID ?? null, activeStudySetTitle: set?.title ?? null,
    activeDocumentID: route.kind === "document" ? route.documentId : null,
    activeReviewDeckID: route.kind === "review" ? route.studySetId ?? null : null,
    activeTheme: state.theme,
    isMindMapVisible: Boolean(document.querySelector(".mm-workspace")?.getClientRects().length),
  };
}

function openedDestination(req: LiveRequest): AppRoute {
  const state = useAexusStore.getState();
  const {args} = req;
  const doc = req.documentID || args.doc || args.documentId;
  const study = req.studySetID || args.studyset || args.studySetId;
  const review = args.reviewID || args.review || args.reviewDeckID || args.reviewDeckId;
  const page = args.page === undefined ? undefined : Number(args.page);
  if (page !== undefined && (!Number.isSafeInteger(page) || page < 0)) throw new Error("Invalid zero-based page index");
  if (review && (doc || study)) throw new Error("A review target conflicts with the document or study target");
  if (review) {
    const deck = state.studySets.find(set => !set.isTrashed && set.id === review);
    if (!deck) throw new Error("Review deck not found");
    return {kind:"review", studySetId:deck.id};
  }
  const record = doc ? state.documents.find(d => d.id === doc && !d.isTrashed) : undefined;
  if (doc && !record) throw new Error("Document not found");
  if (study) {
    const set = state.studySets.find(s => s.id === study && !s.isTrashed);
    if (!set || (doc && !set.documentIDs.includes(doc))) throw new Error("Invalid study or document context");
    return {kind:"study",studySetId:set.id,initialDocId:doc,initialPage:page};
  }
  if (doc) return {kind:"document", documentId:doc, initialPage:page};
  if (args.section) {
    const allowed = ["documents","studySets","review","versions","backup","trash"] as const;
    const section = allowed.find(s => s === args.section);
    if (!section) throw new Error("Unknown library section");
    return {kind:"library", section};
  }
  if (page !== undefined) throw new Error("An explicit document or study is required for a page target");
  return state.route;
}

function checkWorkspace(req: LiveRequest, expected: AppRoute, dbPath: string) {
  const state = useAexusStore.getState();
  if (req.signal?.aborted || !state.ready || state.dbPath !== dbPath || state.route !== expected) {
    throw new Error("Workspace navigation changed");
  }
  return state;
}

async function changeRoute(destination: AppRoute, req: LiveRequest) {
  const { route: origin, dbPath } = useAexusStore.getState();
  if (destination !== origin) {
    if (req.command !== "app.snapshot-prepare") guardLiveDeparture(req,origin);
    await new Promise<void>((resolve, reject) => {
      const abort = () => reject(new Error("Workspace navigation was cancelled or expired"));
      if (req.signal?.aborted) { abort(); return; }
      req.signal?.addEventListener("abort", abort, {once:true});
      navigateThen(destination, () => {
        req.signal?.removeEventListener("abort", abort);
        if (req.signal?.aborted) abort(); else resolve();
      }, error => {
        req.signal?.removeEventListener("abort", abort);
        reject(error);
      });
    });
  }
  checkWorkspace(req, destination, dbPath);
}

async function openWorkspace(req: LiveRequest) {
  const { dbPath } = useAexusStore.getState();
  const destination = openedDestination(req);
  await changeRoute(destination, req);
  checkWorkspace(req, destination, dbPath);
  if (destination.kind === "library" && req.args.section) {
    useAexusStore.getState().setActiveFolderId(null);
    await waitForLiveValue(() => {
      if (useAexusStore.getState().route !== destination) throw new Error("Library navigation was replaced");
      const library = document.querySelector<HTMLElement>(".al-library");
      const shelf = library?.querySelector<HTMLElement>(".al-scroll");
      return library?.dataset.librarySection === destination.section && shelf?.getClientRects().length &&
        !shelf.dataset.libraryFolder && !shelf.dataset.libraryTag ? true : null;
    }, req.signal);
  }
  checkWorkspace(req, destination, dbPath);
  const status = activeStatus();
  if (destination.kind === "document" || (destination.kind === "study" && destination.initialPage !== undefined)) {
    const args = destination.initialPage !== undefined ? {value:String(destination.initialPage)} : {};
    const result = fromOwner({...req, args:args as Record<string,string>, command:destination.initialPage !== undefined ? "reader.page" : "reader.viewport"});
    if (result === undefined) throw new Error("The destination reader has not mounted");
    const receipt = await result;
    checkWorkspace(req, destination, dbPath);
    return {...status, ...receipt};
  }
  return status;
}

async function applyTheme(req: LiveRequest): Promise<LiveResult> {
  const preset = resolveThemePreset(req.args.theme);
  if (!preset) throw new Error("Unknown appearance preset");
  await useAexusStore.getState().setTheme(preset);
  if (req.signal?.aborted || useAexusStore.getState().theme !== preset || document.documentElement.dataset.theme !== preset) {
    throw new Error("The active appearance did not match the requested theme");
  }
  return {activeTheme: preset};
}

async function searchWorkspace(req: LiveRequest) {
  if (!req.args.query?.trim()) throw new Error("Search requires a non-empty query");
  if (document.querySelector('dialog[open]:not(.ax-search),[aria-modal="true"]:not(.ax-search)')) throw new Error("Another dialog owns the workspace");
  const { route, dbPath, setShowOmniSearch } = useAexusStore.getState();
  setShowOmniSearch(true);
  // A close and reopen between polls can produce a different dialog on the same route.
  let closed = false;
  const unsubscribe = useAexusStore.subscribe(state => {
    if (!state.showOmniSearch || state.route !== route || state.dbPath !== dbPath) closed = true;
  });
  function currentDialog() {
    if (!checkWorkspace(req, route, dbPath).showOmniSearch || closed) throw new Error("Search was closed");
    const dialog = document.querySelector<HTMLDialogElement>("dialog.ax-search[open]");
    return dialog?.getClientRects().length ? dialog : null;
  }
  try {
    const dialog = await waitForLiveValue(currentDialog, req.signal);
    if (currentDialog() !== dialog) throw new Error("Search was replaced");
    const result = await requireOwner({...req,command:"search.apply"});
    if (currentDialog() !== dialog) throw new Error("Search was replaced");
    return result;
  } finally {
    unsubscribe();
  }
}

async function selectLibraryEntry(req: LiveRequest) {
  const args = req.args;
  if (!args.id?.trim()) throw new Error("A library item ID is required");
  const kind = librarySelectionKind(args.kind);
  if (!kind) throw new Error("Unknown library item type");
  const section = librarySelectionSection(kind);
  const state = useAexusStore.getState();
  const records = section === "documents" ? state.documents : state.studySets;
  if (!records.some(item => item.id === args.id && !item.isTrashed)) throw new Error("Library item not found");
  if (state.route.kind !== "library" || state.route.section !== section) {
    await changeRoute({kind:"library",section},req);
  }
  return {...activeStatus(), ...await requireOwner({...req,command:"library.select"})};
}

async function reloadWorkspace(req: LiveRequest) {
  const state = useAexusStore.getState();
  const start = state.route;
  if (document.querySelector('dialog[open],[aria-modal="true"]')) throw new Error("Finish the open dialog before reloading the workspace");
  let owner: LiveResult = {};
  if (start.kind === "study" || start.kind === "review" || start.kind === "document") {
    owner = await requireOwner({...req,command:start.kind === "study" ? "study.reload-workspace" : "workspace.reload"});
  }
  if (req.signal?.aborted || useAexusStore.getState().route !== start) throw new Error("The workspace changed before reload");
  await state.reloadWorkspace(req.signal);
  if (req.signal?.aborted || useAexusStore.getState().route !== start) throw new Error("The workspace changed during reload");
  // The mounted review owner already consumed and acknowledged its exact queued command.
  if (start.kind !== "review") window.dispatchEvent(new CustomEvent("aexus-workspace-reload"));
  checkWorkspace(req, start, state.dbPath);
  const missing = getUnavailableWorkspaceRoute(start);
  let expected = start;
  if (missing) {
    const next = missing.kind === "document" ? getStandaloneReaderTabIDs()[0] : undefined;
    const fallback: AppRoute = next ? {kind:"document",documentId:next}
      : {kind:"library",section:missing.kind === "document" ? "documents" : missing.kind === "review" ? "review" : "studySets"};
    expected = fallback;
    await changeRoute(fallback,req);
  }
  await waitForLiveValue(() => {
    checkWorkspace(req, expected, state.dbPath);
    return isWorkspaceMounted(expected) && document.querySelector(workspaceSelectors[expected.kind])?.getClientRects().length ? true : null;
  }, req.signal);
  checkWorkspace(req, expected, state.dbPath);
  return {...owner,...activeStatus(), reloaded:true};
}

export async function dispatchLiveCommand(request: LiveRequest): Promise<LiveResult> {
  const state = useAexusStore.getState();
  if (!state.ready) throw new Error("The application is still opening the library");
  const route = state.route;
  const cmd = request.command;
  if (request.signal?.aborted) throw new Error("Live request expired");
  if (!isWorkspaceMounted(route)) await waitForLiveValue(() => isWorkspaceMounted(route) || null, request.signal);
  checkWorkspace(request, route, state.dbPath);
  const readerAction = runReaderRouteAction(request, changeRoute, requireOwner, activeStatus);
  if (readerAction !== undefined) return readerAction;
  if (cmd === "app.open" || cmd === "open") return openWorkspace(request);
  if (cmd === "app.library-select") return selectLibraryEntry(request);
  if (cmd === "app.reload") return reloadWorkspace(request);
  if (cmd === "app.search") return searchWorkspace(request);
  if (cmd === "app.set-theme") return applyTheme(request);
  if (cmd === "app.snapshot-prepare") {
    const { prepareLiveSnapshot } = await import("./liveSnapshots");
    return prepareLiveSnapshot(request, changeRoute, applyTheme, requireOwner);
  }
  const studyID = route.kind === "study" || route.kind === "review" ? route.studySetId : null;
  const otherTab = ["tab-reorder","reader.tab-reorder","reader.tabs-reorder"].includes(cmd);
  if ((request.studySetID && request.studySetID !== studyID)
    || (request.documentID && route.kind === "document" && request.documentID !== route.documentId && !otherTab)) {
    throw new Error("The requested item is outside the current workspace");
  }
  if (cmd === "app.ping" || cmd === "ping") return { ...activeStatus(), version: state.appVersion };
  if (["app.status", "app.inspect", "inspect", "telemetry"].includes(cmd)) {
    const info = activeStatus();
    for (const subcommand of ["inspect-window", "reader.viewport", "undo-status", "verify-linkage"]) {
      const owned = fromOwner({ ...request, command:subcommand });
      if (owned !== undefined) {
        const result = await owned;
        checkWorkspace(request, route, state.dbPath);
        Object.assign(info, result);
      }
    }
    if (!info.window) throw new Error("No active window is available for inspection");
    const vp = info.viewport as {documentID?:string;pageIndex?:number} | undefined;
    if (vp) { info.activeDocumentID = vp.documentID; info.activePageIndex = vp.pageIndex; }
    return info;
  }
  const alias: Record<string,string> = {
    "app.viewport":"reader.viewport", "viewport":"reader.viewport", "app.scroll":"reader.scroll",
    "app.list-controls":"list-controls", "app.controls":"list-controls", "app.click":"click", "app.cursor":"cursor",
    "tab-reorder":"reader.tabs-reorder","reader.tab-reorder":"reader.tabs-reorder",
    "app.highlight":"reader.highlight","app.recolor":"reader.excerpt-recolor","app.delete-highlight":"reader.excerpt-delete",
    "reader.recolor":"reader.excerpt-recolor","excerpt-recolor":"reader.excerpt-recolor","excerpt-delete":"reader.excerpt-delete",
    "app.verify-linkage":"verify-linkage","app.undo-status":"undo-status","app.undo":"undo","app.redo":"redo",
  };
  let command = alias[cmd] ?? cmd;
  if (request.args.context === "mindmap" && ["undo", "redo", "undo-status"].includes(command)) {
    command = "mind." + command;
  }
  const result = fromOwner({...request, command});
  if (result === undefined && (command === "reader.excerpt-recolor" || command === "reader.excerpt-delete") &&
      (route.kind === "study" || route.kind === "document")) throw new Error("Excerpt not found in the mounted document");
  if (result === undefined) throw new Error(`No mounted workspace handles '${cmd}' in this context`);
  return await result;
}
