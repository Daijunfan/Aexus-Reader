import type { LiveRequest } from "../../store/liveCommands";
import { useAexusStore, type AppRoute } from "../../store/useAexusStore";
import { accessibleLabel, identifier, importedContent, localRoots } from "./liveElements";
import { onScreen } from "../study/workspaceSnapshotEvidence";
import { rememberCommonDialog } from "../study/workspaceSnapshotDrafts";
import { assertNoOtherSnapshotDialog, excerptOverflow, snapshotAppearanceReady } from "./snapshotPanels";
import { takeSnapshotRegions } from "../../store/liveSnapshotRegions";

const dialogs = {
  "omni-search": "dialog.ax-search[open]",
  "shortcut-hud": "dialog.ax-shortcuts[open]",
  "appearance-panel": "dialog.ax-theme-right[open]",
  "appearance-expanded-panel": "dialog.ax-theme-right[open]",
};
const regions: Record<string,string> = {
  captureRoot: ".aexus-shell",
  librarySidebar: ".al-sidebar", libraryTopBar: ".al-header", libraryStage: ".al-scroll",
  documentWorkspace: ".doc-ws", documentToolbar: ".doc-ws-tools",
  primaryToolbar: ".al-header,.study-toolbar,.doc-ws-tools,.rv-tools",
  reviewTitleRail: ".rv-titlebar", flashcardCard: ".rv-paper",
  splitContainer: ".study-stage", documentPane: ".study-doc", synthesisPane: ".study-map",
  mindMapCanvas: ".gs-canvas", readerDrawer: ".ar-reader-nav", readerProgressRail: ".ar-reader-footer",
  excerptActionBar: ".ar-excerpt-hud", floatingCardEditor: ".study-cards", researchDrawer: ".study-research",
};
const workspaces: Record<AppRoute["kind"], string> = {
  library: ".al-library", document: ".doc-ws", study: ".study-shell", review: ".rv-workspace", workbook: ".workbook-window",
};
const controls = 'button,input:not([type=hidden]),textarea,select,summary,[role],[data-control-id],header,aside,main,nav';
const rounded = (value: number) => Math.round(value * 100) / 100;

function requireHost(request: LiveRequest) {
  const state = useAexusStore.getState();
  if (!state.ready || state.headlessHost !== true || request.signal?.aborted) {
    throw new Error("Snapshot requires an active isolated desktop host.");
  }
  return state;
}

/** Return geometry only for painted product elements inside the requested viewport. */
function visibleRect(el: Element) {
  if (el.closest(importedContent) || !onScreen(el) || Number(getComputedStyle(el).opacity) === 0) return null;
  return el.getBoundingClientRect();
}

function firstVisible(scope: ParentNode, selector: string) {
  return Array.from(scope.querySelectorAll<HTMLElement>(selector)).find(el => Boolean(visibleRect(el)));
}

function box(el: Element, rect: DOMRect) {
  const id = identifier(el);
  const tag = el.tagName.toLowerCase();
  const role = el.getAttribute("role") || tag;
  const label = el.getAttribute("aria-label") || el.getAttribute("title") || (el instanceof HTMLElement && el.matches("button,input,select,textarea,summary,[role=menuitem]") ? accessibleLabel(el) : "");
  return { id, identifier:id, role, label:label?.slice(0,200) ?? "",
    x:rounded(rect.x), y:rounded(rect.y), width:rounded(rect.width), height:rounded(rect.height) };
}

function afterLayoutTask() {
  // Some hidden native WebViews do not schedule animation frames.
  return new Promise<void>(resolve => window.setTimeout(resolve, 40));
}

function phaseReporter(request: LiveRequest, operation: string) {
  const start = performance.now();
  const prefix = `Snapshot '${request.args.scene}' ${operation}`;
  let phase = "";
  return {
    waiting(reason: string): null {
      if (phase !== reason) {
        phase = reason;
        request.reportPhase?.(prefix + ": " + phase);
      }
      return null;
    },
    timeout() {
      return new Error(`${prefix} timed out after ${Math.round(performance.now()-start)} ms: ${phase}`);
    },
  };
}

function requestedDialog(scene: string) {
  return Object.prototype.hasOwnProperty.call(dialogs, scene) ? dialogs[scene as keyof typeof dialogs] : null;
}

let preparedModal: {requestID:string; dialog:HTMLDialogElement} | undefined;

export async function prepareCommonSnapshot(request: LiveRequest) {
  const state = requireHost(request);
  const scene = request.args.scene;
  const selector = requestedDialog(scene);
  const phase = phaseReporter(request, "panel");
  phase.waiting("checking mounted study map and document reader");
  if (!selector || state.route.kind !== "study") throw new Error("The requested study panel is unavailable.");
  if (!firstVisible(document, ".study-map .mm-workspace") || !firstVisible(document, ".study-doc .ar-reader")) {
    throw new Error("The requested panel requires both the mounted study map and the source reader.");
  }
  assertNoOtherSnapshotDialog();
  state.setShowOmniSearch(scene === "omni-search");
  state.setShowShortcuts(scene === "shortcut-hud");
  const appearance = scene === "appearance-panel" || scene === "appearance-expanded-panel";
  const expanded = scene === "appearance-expanded-panel";
  window.dispatchEvent(new CustomEvent("aexus-presentation", {detail:{
    id:crypto.randomUUID(), surface:"appearance", studySetID:state.route.studySetId, isPresented:appearance,
  }}));
  const deadline = performance.now() + 3500;
  let toggled = false;
  do {
    const current = requireHost(request);
    if (current.route.kind !== "study" || current.route.studySetId !== state.route.studySetId) throw new Error("The study changed during panel preparation");
    const dialog = firstVisible(document, selector);
    const openCount = document.querySelectorAll("dialog[open]").length;
    if (!(dialog instanceof HTMLDialogElement) || !dialog.open) {
      phase.waiting("waiting for visible open " + selector);
    } else if (!dialog.matches(":modal") || openCount !== 1) {
      phase.waiting(`waiting for a single modal dialog (open=${openCount}, modal=${dialog.matches(":modal")})`);
    } else {
      assertNoOtherSnapshotDialog(dialog);
      const panelID = identifier(dialog);
      if (!appearance) {
        preparedModal = {requestID:request.id,dialog};
        return {scene,panelID};
      }
      const panel = dialog.querySelector<HTMLElement>("[data-appearance-expanded]");
      const toggle = panel?.querySelector<HTMLButtonElement>('[data-ax-control="appearance-more"]');
      if (!snapshotAppearanceReady(dialog)) {
        phase.waiting("waiting for the actual reader and a single enabled page mode");
      } else if (panel && toggle && visibleRect(toggle) && !toggle.disabled) {
        const value = panel.dataset.appearanceExpanded;
        if (value === String(expanded) && toggle.getAttribute("aria-expanded") === value) {
          preparedModal = {requestID:request.id,dialog};
          return {scene,panelID,appearanceExpanded:expanded};
        }
        phase.waiting(`waiting for expanded=${expanded} (panel=${value}, toggle=${toggle.getAttribute("aria-expanded")})`);
        if (!toggled && value === String(!expanded)) { toggle.click(); toggled = true; }
      } else {
        phase.waiting(!panel ? "waiting for appearance panel" : "waiting for enabled visible appearance-more control");
      }
    }
    await afterLayoutTask();
  } while (performance.now() < deadline);
  throw phase.timeout();
}

function measure(request: LiveRequest, workspaceRegions: ReadonlyMap<string,Element>, waiting: (reason: string) => null) {
  const state = requireHost(request);
  const {scene, theme, width, height} = request.args;
  if (state.theme !== theme || document.documentElement.dataset.theme !== theme)
    return waiting(`theme expected ${theme} (store=${state.theme}, rendered=${document.documentElement.dataset.theme})`);
  if (innerWidth !== Number(width) || innerHeight !== Number(height))
    return waiting(`viewport expected ${width}x${height} (rendered=${innerWidth}x${innerHeight})`);
  const route = state.route;
  const workspace = firstVisible(document, ".aexus-shell " + workspaces[route.kind]);
  if (!workspace) return waiting("waiting for visible " + route.kind + " workspace");
  if (document.fonts.status === "loading") return waiting("waiting for font loading");
  const panelSelector = requestedDialog(scene);
  const commonPanel = panelSelector ? firstVisible(document, panelSelector) : undefined;
  if (panelSelector && !commonPanel) return waiting("waiting for visible " + panelSelector);
  if (commonPanel) {
    if (!(commonPanel instanceof HTMLDialogElement) || !commonPanel.matches(":modal"))
      return waiting("waiting for the current common modal");
    assertNoOtherSnapshotDialog(commonPanel);
  }
  if (scene === "appearance-panel" || scene === "appearance-expanded-panel") {
    const expanded = String(scene === "appearance-expanded-panel");
    if (!commonPanel || !snapshotAppearanceReady(commonPanel)) return waiting("waiting for the reading settings");
    const panel = commonPanel?.querySelector<HTMLElement>("[data-appearance-expanded]");
    if (panel?.dataset.appearanceExpanded !== expanded ||
        panel.querySelector('[data-ax-control="appearance-more"]')?.getAttribute("aria-expanded") !== expanded)
      return waiting("waiting for both appearance expansion markers to read " + expanded);
  }

  const entries = new Map<Element,ReturnType<typeof box>>();
  const record = (el: Element) => {
    const previous = entries.get(el);
    if (previous) return previous;
    const rect = visibleRect(el);
    if (!rect) return undefined;
    const entry = box(el, rect);
    entries.set(el, entry);
    return entry;
  };
  const keyRegions: Record<string,ReturnType<typeof box>> = {};
  for (const [key, selector] of Object.entries(regions)) {
    const el = firstVisible(document, selector);
    const entry = el && record(el);
    if (entry) keyRegions[key] = entry;
  }
  if (route.kind !== "library") {
    for (const [key, node] of workspaceRegions) {
      if (key === "excerptMore" && excerptOverflow(workspace) !== node)
        return waiting("waiting for the expanded reader overflow control and its unique live menu");
      if (!node.isConnected || !node.closest(localRoots)) return waiting("workspace region is outside mounted controls: " + key);
      const entry = record(node);
      if (!entry) return waiting("workspace region is outside visible geometry: " + key);
      keyRegions[key] = entry;
    }
  }
  if (commonPanel) {
    const entry = record(commonPanel);
    if (entry) keyRegions.snapshotSurface = entry;
  }
  for (const root of document.querySelectorAll<HTMLElement>(localRoots)) {
    record(root);
    for (const el of root.querySelectorAll<HTMLElement>(controls)) record(el);
    if (route.kind === "library") for (const cover of root.querySelectorAll<HTMLElement>("[data-cover-ready]")) {
      if (visibleRect(cover) && cover.dataset.coverReady !== "ready")
        return waiting(`library cover ${identifier(cover)} is ${cover.dataset.coverReady}`);
    }
    for (const img of root.querySelectorAll("img")) {
      if (visibleRect(img) && (!img.complete || img.naturalWidth === 0))
        return waiting(`image ${identifier(img)} is ${img.complete ? "missing decoded pixels" : "still loading"}`);
    }
  }

  const directDoc = route.kind === "document" ? workspace.dataset.activeDocument : undefined;
  const studyReader = route.kind === "study" ? firstVisible(workspace, ".study-doc .ar-reader") : undefined;
  const activeDocumentID = directDoc || studyReader?.dataset.readerDocumentId ||
    (studyReader ? workspace.querySelector<HTMLElement>('.study-doc [role=tab][aria-selected=true]')?.dataset.tabDocument : null) || null;
  const activeReviewDeckID = route.kind === "review" ? workspace.dataset.reviewDeckId : null;
  if (route.kind === "document" && (!directDoc || directDoc !== route.documentId))
    return waiting(`document owner expected ${route.documentId} (mounted=${directDoc ?? "none"})`);
  if (route.kind === "review" && (!activeReviewDeckID || activeReviewDeckID !== route.studySetId))
    return waiting(`review deck expected ${route.studySetId} (mounted=${activeReviewDeckID ?? "none"})`);
  if (route.kind === "study" && workspace.dataset.studySetId !== route.studySetId)
    return waiting(`study owner expected ${route.studySetId} (mounted=${workspace.dataset.studySetId ?? "none"})`);
  if (route.kind === "study" && studyReader && !activeDocumentID)
    return waiting("mounted study reader has no active document ID");

  const doc = keyRegions.documentPane, map = keyRegions.synthesisPane;
  let paneArrangement: string | null = null, topDeltaPt: number | null = null;
  let leftDeltaPt: number | null = null, widthDeltaPt: number | null = null;
  if (doc && map) {
    if (doc.y + doc.height <= map.y + 0.5 || map.y + map.height <= doc.y + 0.5) {
      paneArrangement = "stacked";
      leftDeltaPt = rounded(Math.abs(doc.x - map.x));
      widthDeltaPt = rounded(Math.abs(doc.width - map.width));
    } else if (doc.x + doc.width <= map.x + 0.5 || map.x + map.width <= doc.x + 0.5) {
      paneArrangement = "side-by-side";
      topDeltaPt = rounded(Math.abs(doc.y - map.y));
    } else throw new Error(`Snapshot '${scene}' geometry: mounted panes overlap (document=${doc.x},${doc.y},${doc.width}x${doc.height}, map=${map.x},${map.y},${map.width}x${map.height})`);
  }
  const elements = Array.from(entries.values());
  return {
    scene, theme:state.theme, pointWidth:innerWidth, pointHeight:innerHeight, keyRegions, elements, elementCount:elements.length,
    activeRoute:route, activeDocumentID, activeReviewDeckID, isMindMapVisible:Boolean(firstVisible(workspace, ".mm-workspace")),
    paneArrangement, topDeltaPt, leftDeltaPt, widthDeltaPt, issues:[] as string[], coordinateSpace:"content-top-left",
  };
}

type Measurement = NonNullable<ReturnType<typeof measure>>;

function changedSample(previous: Measurement, current: Measurement) {
  if (previous.elementCount !== current.elementCount) return `control count ${previous.elementCount} → ${current.elementCount}`;
  for (const name of new Set([...Object.keys(previous.keyRegions), ...Object.keys(current.keyRegions)])) {
    if (JSON.stringify(previous.keyRegions[name]) !== JSON.stringify(current.keyRegions[name])) return "region " + name;
  }
  for (const [i, entry] of current.elements.entries()) {
    const old = previous.elements[i];
    if (!old || entry.id !== old.id) return "control identity changed near " + entry.id;
    if (entry.x !== old.x || entry.y !== old.y || entry.width !== old.width || entry.height !== old.height)
      return `control ${entry.id} bounds (${entry.x},${entry.y},${entry.width}x${entry.height})`;
    if (entry.label !== old.label || entry.role !== old.role) return "accessibility metadata for " + entry.id;
  }
  return "active workspace, document or pane arrangement";
}

export async function snapshotBounds(request: LiveRequest) {
  requireHost(request);
  const workspaceRegions = takeSnapshotRegions(request.id);
  const deadline = performance.now() + 4500;
  const phase = phaseReporter(request, "bounds");
  phase.waiting("collecting the first visible geometry sample");
  let previous: Measurement | null = null;
  let signature = "";
  do {
    const result = measure(request, workspaceRegions, phase.waiting);
    if (result) {
      const next = JSON.stringify(result);
      if (previous && next === signature) {
        const selector = requestedDialog(request.args.scene);
        if (selector) {
          const dialog = firstVisible(document,selector);
          if (!(dialog instanceof HTMLDialogElement) || preparedModal?.requestID !== request.id ||
            preparedModal.dialog !== dialog || identifier(dialog) !== result.keyRegions.snapshotSurface?.id)
            throw new Error("The common modal changed during geometry capture");
          rememberCommonDialog(request.id,dialog);
          preparedModal = undefined;
        }
        return result;
      }
      phase.waiting(previous ? "geometry samples differ: " + changedSample(previous, result) : "waiting for a second matching geometry sample");
      signature = next;
    }
    previous = result;
    await afterLayoutTask();
  } while (performance.now() < deadline);
  throw phase.timeout();
}
