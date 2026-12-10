import { api } from "../api/tauri";
import type { AexusDocument } from "../types/aexus";
import { requireThemePreset } from "../types/themePresets";
import { eligibleStudyExcerptIDs, findStudyMapSceneTarget } from "../components/mindmap/StudyMapSceneTargets";
import { dismissPreparedWorkspaceSnapshot, prepareWorkspaceSnapshot } from "../components/study/workspaceSnapshots";
import { librarySnapshotSection, recordLibraryReviewReturn } from "../components/library/librarySnapshots";
import { useAexusStore, type AppRoute } from "./useAexusStore";
import type { LiveRequest, LiveResult } from "./liveCommands";
import { waitForLiveValue } from "./liveWait";
import sceneCatalog from "./snapshotSceneCatalog.json";

// This catalog is also consumed by the standalone reader CLI without starting a WebView.
const nativeScenes = new Set(sceneCatalog.map(entry => entry.scene));
const commonScenes = new Set(["omni-search", "shortcut-hud", "appearance-panel", "appearance-expanded-panel"]);
const reviewScenes = new Set(["library-review-session","export-configuration-panel","export-deck-picker-panel"]);

// Reference-only composition is separate from the product route actually captured.
// Native's offscreen modal chrome also wraps several real anchored popovers.
interface NativeSurfaceComposition {
  source: string;
  backgroundReviewTab: "deckHome" | "cramAllStage";
  presentation: "offscreen-modal" | "offscreen-anchored-popover";
  nativeProductPresentation: "anchored-popover" | "sheet";
  parentExportSheetIncluded?: false;
}

function reviewSurfaceComposition(
  surface: string,
  nativeProductPresentation: NativeSurfaceComposition["nativeProductPresentation"],
  backgroundReviewTab: NativeSurfaceComposition["backgroundReviewTab"] = "deckHome",
): NativeSurfaceComposition {
  return {
    source: "ReviewStudioView.snapshotSurface." + surface,
    backgroundReviewTab,
    presentation: "offscreen-modal",
    nativeProductPresentation,
  };
}

const nativeSurfaceCompositions: Readonly<Partial<Record<string, NativeSurfaceComposition>>> = {
  "review-filters": reviewSurfaceComposition("filters", "anchored-popover"),
  "review-settings": reviewSurfaceComposition("settings", "anchored-popover"),
  "review-statistics-panel": reviewSurfaceComposition("statistics", "anchored-popover"),
  "review-generate-deck": reviewSurfaceComposition("generateDeck", "anchored-popover"),
  "review-new-card": reviewSurfaceComposition("newCard", "anchored-popover"),
  "review-rename-deck": reviewSurfaceComposition("renameDeck", "sheet"),
  // Native's content preparation selects a real card in the cram queue before mounting its base.
  "review-edit-card": reviewSurfaceComposition("editCard", "anchored-popover", "cramAllStage"),
  "export-configuration-panel": reviewSurfaceComposition("exportConfiguration", "sheet"),
  "export-deck-picker-panel": {
    source: "AexusExportSheetView.deckPickerSnapshot",
    backgroundReviewTab: "deckHome", presentation: "offscreen-anchored-popover",
    nativeProductPresentation: "anchored-popover",
    parentExportSheetIncluded: false,
  },
};

const recordScenes = new Set([
  "mindmap-node-editor","mindmap-cross-link-editor","mindmap-frame-editor",
  "mindmap-hierarchy-row-options-panel","outline-batch-color-panel",
]);

async function excerptSource(scope: string, candidates: AexusDocument[], req: LiveRequest, geometry: boolean) {
  for (const candidate of candidates) {
    if (req.signal?.aborted) throw new Error("Snapshot expired");
    const rows = await api.listExcerpts(scope,candidate.id);
    const match = rows.some(row => row.studySetID === scope && row.documentID === candidate.id &&
      (!geometry || (row.text.trim().length > 0 && Number.isInteger(row.pageIndex) &&
        row.pageIndex >= 0 && row.pageIndex < candidate.pageCount &&
        row.rects.some(rect => [rect.x,rect.y,rect.width,rect.height].every(Number.isFinite) && rect.width > 0 && rect.height > 0))));
    if (match) return candidate;
  }
}

async function sceneRoute(scene: string, req: LiveRequest): Promise<AppRoute> {
  const state = useAexusStore.getState();
  if (scene.startsWith("library-") && scene !== "library-review-session") {
    const section = librarySnapshotSection(scene);
    if (!section) throw new Error(`Library scene '${scene}' is unavailable`);
    return {kind:"library",section};
  }
  const documents = state.documents.filter(doc => !doc.isTrashed);
  if (scene === "document-reader" || scene.startsWith("document-reader-")) {
    const epub = scene.startsWith("document-reader-epub");
    const virtual = scene === "document-reader-virtual-pdf-editor";
    const candidates = documents.filter(doc => doc.format === (epub ? "epub" : "pdf") && (!virtual || doc.pageCount > 0));
    let chosen = candidates[0];
    if (!chosen) throw new Error(`No suitable ${epub ? "EPUB" : "PDF"} source exists for '${scene}'`);
    if (scene === "document-reader-excerpt-bar") {
      const source = await excerptSource("",candidates,req,true);
      if (!source) throw new Error("No PDF has a document-owned text excerpt with visible page geometry");
      chosen = source;
    } else if (!epub && candidates.length > 1) {
      chosen = await excerptSource("",candidates,req,false) ?? chosen;
    }
    return {kind:"document",documentId:chosen.id,...(virtual ? {initialPage:0} : {})};
  }
  const studies = state.studySets.filter(study => !study.isTrashed);
  let study = studies.find(item => item.title.includes("主动精读与认知重构")) ?? studies[0];
  if (!study) throw new Error("The snapshot requires an existing study set");
  if (recordScenes.has(scene)) {
    const scopes = new Set([req.studySetID,req.args.studySetID,req.args.studySetId,req.args.studyset].filter(Boolean));
    if (scopes.size > 1) throw new Error("Conflicting study scopes for the workbook snapshot");
    const ordered = scopes.size ? studies.filter(item => scopes.has(item.id)) : [study,...studies.filter(item => item.id !== study.id)];
    const readable = new Set(documents.filter(doc => doc.format === "pdf" || doc.format === "epub").map(doc => doc.id));
    let chosen: typeof study | undefined;
    for (const target of ordered) {
      if (req.signal?.aborted) throw new Error("Snapshot expired");
      if (scene === "outline-batch-color-panel" && !target.documentIDs.some(id => readable.has(id))) continue;
      let excerptIDs: Set<string> | undefined;
      if (scene === "mindmap-node-editor") {
        const rows = await api.listExcerpts(target.id, null);
        if (req.signal?.aborted) throw new Error("Snapshot expired");
        const current = useAexusStore.getState();
        if (current.dbPath !== state.dbPath || current.route !== state.route) throw new Error("Snapshot workspace changed");
        const owner = current.studySets.find(item => item.id === target.id);
        if (!owner) continue;
        excerptIDs = eligibleStudyExcerptIDs(owner, current.documents, rows);
        if (!excerptIDs.size) continue;
      }
      const {workbook} = await api.getStudyWorkbook(target.id);
      if (req.signal?.aborted) throw new Error("Snapshot expired");
      if (findStudyMapSceneTarget(workbook, scene, undefined, excerptIDs)) {
        chosen = target;
        break;
      }
    }
    if (!chosen) throw new Error(`No study in the requested scope contains the workbook records required for '${scene}'`);
    study = chosen;
  }
  if (scene.startsWith("review-") || reviewScenes.has(scene)) {
    const cards = await api.listFlashcards(study.id);
    if (req.signal?.aborted) throw new Error("Snapshot expired");
    if (!cards.length) {
      await api.syncStudyFlashcards(study.id);
      if (req.signal?.aborted) throw new Error("Snapshot expired");
      await state.refreshLibrary();
    }
    return {kind:"review",studySetId:study.id};
  }
  if (scene.startsWith("mindmap-")) return {kind:"study",studySetId:study.id};

  const comparison = scene === "study-comparison" || scene === "reader-secondary-page-jump-panel";
  const excerpt = ["study-excerpt-bar","study-excerpt-palette","reader-excerpt-overflow-panel"].includes(scene);
  const pdfOnly = comparison || excerpt || scene === "study-thumbnails" || scene === "export-page-selection-thumbnails";
  const byID = new Map(documents.filter(doc => doc.format === "pdf" || (!pdfOnly && doc.format === "epub")).map(doc => [doc.id,doc]));
  const eligibleStudies = comparison || excerpt ? [study,...studies.filter(item => item.id !== study.id)] : [study];
  for (const target of eligibleStudies) {
    const ids = new Set(target.documentIDs);
    const active = target.activeDocumentID;
    const ordered = active && ids.delete(active) ? [active,...ids] : [...ids];
    const linked = ordered.flatMap(id => { const doc = byID.get(id); return doc ? [doc] : []; });
    if (comparison && linked.filter(doc => doc.pageCount > 0).length < 2) continue;
    const primary = excerpt ? await excerptSource(target.id,linked,req,true) :
      comparison ? linked.find(doc => doc.pageCount > 0) : linked[0];
    if (primary) return {kind:"study",studySetId:target.id,initialDocId:primary.id};
  }
  throw new Error(comparison ? "No study set has two distinct attached, nonempty PDFs" :
    excerpt ? "No attached PDF has study-owned excerpt text and page geometry" : "The primary study set has no attached document suitable for this scene");
}

function onSnapshotRoute(expected: AppRoute): boolean {
  const route = useAexusStore.getState().route;
  switch (expected.kind) {
    case "library": return route.kind === "library" && route.section === expected.section;
    case "review": return route.kind === "review" && route.studySetId === expected.studySetId;
    case "document": return route.kind === "document" && route.documentId === expected.documentId;
    case "study": return route.kind === "study" && route.studySetId === expected.studySetId;
    case "workbook": return route.kind === "workbook" && route.path === expected.path;
  }
}

type Run = (request: LiveRequest) => Promise<LiveResult>;
export async function prepareLiveSnapshot(
  req: LiveRequest, changeRoute: (target: AppRoute, request: LiveRequest) => Promise<void>,
  applyTheme: Run, runOwner: Run,
): Promise<LiveResult> {
  const {scene,theme} = req.args;
  let phase = "validate host and arguments";
  const reportPhase = (value: string) => {
    phase = value;
    req.reportPhase?.(`${scene}/${theme} · ${phase}`);
  };
  try {
    reportPhase(phase);
    return await prepareScene({...req,reportPhase},changeRoute,applyTheme,runOwner);
  } catch (cause) {
    const message = cause instanceof Error ? cause.message : String(cause);
    throw new Error(`Snapshot ${scene}/${theme} [${phase}]: ${message}`, {cause});
  }
}

async function prepareScene(
  req: LiveRequest, changeRoute: (target: AppRoute, request: LiveRequest) => Promise<void>,
  applyTheme: Run, runOwner: Run,
): Promise<LiveResult> {
  if (!useAexusStore.getState().headlessHost) throw new Error("Snapshot preparation requires an isolated headless host");
  const {scene} = req.args;
  const theme = requireThemePreset(req.args.theme);
  if (!nativeScenes.has(scene)) throw new Error("Unknown native snapshot scene");
  const width = Number(req.args.width), height = Number(req.args.height), scale = Number(req.args.scale);
  if (![width,height].every(size => Number.isSafeInteger(size) && size > 0) || !Number.isFinite(scale) || scale < 1 || scale > 3) {
    throw new Error("Invalid snapshot dimensions or scale");
  }
  const { route: previousRoute, dbPath, theme: previousTheme } = useAexusStore.getState();
  const checkPreviousWorkspace = () => {
    if (req.signal?.aborted) throw new Error("Snapshot expired");
    const current = useAexusStore.getState();
    if (!current.ready || !current.headlessHost || current.route !== previousRoute ||
        current.dbPath !== dbPath || current.theme !== previousTheme) {
      throw new Error("The previous snapshot workspace changed before applying the theme");
    }
  };
  checkPreviousWorkspace();
  req.reportPhase?.("fixture · select source for " + scene);
  const route = await sceneRoute(scene,req);
  checkPreviousWorkspace();
  // Changing the theme would mutate the very form state used to detect a dirty panel.
  req.reportPhase?.("dismiss previous prepared workspace before appearance change");
  await dismissPreparedWorkspaceSnapshot(req);
  checkPreviousWorkspace();
  req.reportPhase?.("theme · apply " + theme);
  await applyTheme({...req,args:{...req.args,theme}});
  const state = useAexusStore.getState();
  state.setShowOmniSearch(false);
  state.setShowShortcuts(false);
  if (route.kind === "library") state.setActiveFolderId(null);
  req.reportPhase?.(`viewport · wait for ${width} × ${height} logical points`);
  await waitForLiveValue(() => innerWidth === width && innerHeight === height ? true : null, req.signal);
  const navigate = (target: AppRoute) => {
    const destination = target.kind === "study" || target.kind === "review" ? target.studySetId :
      target.kind === "document" ? target.documentId : target.kind === "library" ? target.section : target.path;
    req.reportPhase?.(`navigation · mount ${target.kind} ${destination ?? ""}`);
    return changeRoute(target,req);
  };
  const prepare = (command: string, target = scene) => {
    req.reportPhase?.(command === "snapshot-bounds" ? "bounds · measure committed scene geometry" :
      `owner · ${command} · prepare ${target} mode and content`);
    if (req.signal?.aborted) throw new Error("Snapshot expired");
    const commandRequest = {...req,command,args:{...req.args,scene:target,theme}};
    if (command === "snapshot-prepare-workspace") {
      const targetRequest = route.kind === "study" ? {...commandRequest,studySetID:route.studySetId,documentID:route.initialDocId} :
        route.kind === "document" ? {...commandRequest,documentID:route.documentId} : commandRequest;
      const result = prepareWorkspaceSnapshot(targetRequest);
      if (!result) throw new Error(`This workspace does not support native snapshot scene '${target}'`);
      return result;
    }
    return runOwner(commandRequest);
  };
  const reviewJourney = scene === "library-review-session" || scene === "library-review-returned";
  let sessionEvidence: LiveResult | undefined;
  if (reviewJourney) {
    req.reportPhase?.("fixture · select review journey deck");
    const deck = route.kind === "review" ? route : await sceneRoute("library-review-session",req);
    if (deck.kind !== "review" || !deck.studySetId) throw new Error("A review deck is required");
    await navigate({kind:"library",section:"review"});
    await prepare("snapshot-prepare-library","library-review");
    await navigate(deck);
    const result = await prepare("snapshot-prepare-workspace","review-back");
    if (result.activeReviewDeckID !== deck.studySetId) throw new Error("The selected review deck was not rendered");
    if (scene === "library-review-session") sessionEvidence = {...result,scene};
    if (scene === "library-review-returned") {
      req.reportPhase?.("navigation · return from revealed card to review library");
      recordLibraryReviewReturn(req);
      const back = document.querySelector<HTMLButtonElement>(".rv-tools > div:first-child > button:first-child");
      if (!back?.getClientRects().length || back.disabled || !back.querySelector("svg.lucide-chevron-left")) {
        throw new Error("The review library return control is unavailable");
      }
      back.click();
      await waitForLiveValue(() => onSnapshotRoute(route) && document.querySelector('.al-library[data-library-section="review"]') ? true : null,req.signal);
    }
  } else {
    await navigate(route);
  }
  if (scene === "document-reader-virtual-pdf-editor" && route.kind === "document") {
    req.reportPhase?.("mode · select virtual PDF source page 0");
    const first = await runOwner({...req,command:"reader.page",documentID:route.documentId,args:{value:"0"}});
    const viewport = first.viewport as {documentID?:string;pageIndex?:number} | undefined;
    if (viewport?.documentID !== route.documentId || viewport.pageIndex !== 0) throw new Error("Virtual PDF selection requires the first source page");
  }
  if (commonScenes.has(scene)) {
    const workspace = await prepare("snapshot-prepare-workspace","study-split");
    if (workspace.scene !== "study-split") throw new Error("The split workspace was not confirmed");
  }
  const owner = route.kind === "library" ? "snapshot-prepare-library" :
    commonScenes.has(scene) ? "snapshot-prepare-common" : "snapshot-prepare-workspace";
  const prepared = sessionEvidence ?? await prepare(owner);
  if (prepared.scene !== scene) throw new Error("The mounted owner did not confirm the requested scene");
  if (scene === "omni-search") {
    req.reportPhase?.("selection · submit search query");
    const search = await runOwner({...req,command:"search.apply",args:{query:"主动"}});
    if (search.searchQuery !== "主动" || !search.isPresented) throw new Error("The snapshot search query was not applied");
  }
  req.reportPhase?.("content · wait for fonts");
  await document.fonts.ready;
  const bounds = await prepare("snapshot-bounds");
  req.reportPhase?.("bounds · verify final route, theme, dimensions and elements");
  if (req.signal?.aborted || !onSnapshotRoute(route) || document.documentElement.dataset.theme !== theme ||
      bounds.pointWidth !== width || bounds.pointHeight !== height || !Array.isArray(bounds.elements) || !bounds.elements.length) {
    throw new Error("Snapshot scene, geometry or theme changed before capture");
  }
  // The shared collector measures document/map splits. The comparison owner measures the two document panes.
  const referenceComposition = nativeSurfaceCompositions[scene];
  const reviewTab = route.kind === "review"
    ? document.querySelector<HTMLElement>(".rv-stage[data-review-page], .rv-stage [data-review-page]")?.dataset.reviewPage
    : undefined;
  const report: LiveResult = {
    ...prepared, ...bounds, scene, theme,
    ...(referenceComposition && { referenceComposition }),
    capturePresentation: {
      host: "isolated-headless", presentation: "product-workspace", route: route.kind,
      ...(reviewTab && { reviewTab }),
    },
  };
  for (const field of ["paneArrangement","topDeltaPt","leftDeltaPt","widthDeltaPt"]) {
    if (bounds[field] == null && prepared[field] != null) report[field] = prepared[field];
  }
  return report;
}
