import { api } from "../../api/tauri";
import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";
import type { LibSection } from "./LibrarySidebar";
import type { Entry, SheetRequest } from "./LibrarySheet";

export type LibraryKind = "document" | "study" | "review";
type View = "grid" | "rows";
const sections: Record<LibraryKind, LibSection> = {document:"documents", study:"studySets", review:"review"};

export function librarySelectionKind(raw: string | undefined): LibraryKind | undefined {
  switch (raw?.toLowerCase()) {
    case "doc": case "document": case "documents": return "document";
    case "study": case "studyset": case "studysets": return "study";
    case "review": case "reviewdeck": return "review";
  }
}

export function librarySelectionSection(kind: LibraryKind): LibSection {
  return sections[kind];
}

const scenes: Record<string, LibSection> = {
  "library-docs":"documents", "library-docs-list":"documents", "library-folder":"documents",
  "library-studysets":"studySets", "library-studysets-list":"studySets",
  "library-review":"review", "library-review-list":"review", "library-review-selected":"review",
  "library-review-list-selected":"review", "library-empty":"documents", "library-trash":"trash",
  "library-review-returned":"review", "library-review-options-panel":"review", "library-create-actions-panel":"documents",
  "library-create-category":"documents", "library-create-subcategory":"documents",
  "library-edit-document-tags-batch":"documents", "library-edit-study-set-tags-batch":"studySets", "library-settings":"documents", "library-filter-study-sets":"studySets", "library-backup":"backup", "library-versions":"versions", "library-filter":"documents",
  "library-notebook-creation":"documents", "library-create-folder":"documents", "library-new-subfolder":"documents",
  "library-new-study-set":"documents", "library-document-info":"documents", "library-study-set-info":"studySets",
  "library-rename-folder":"documents", "library-rename-document":"documents", "library-rename-study-set":"studySets",
  "library-edit-tags":"documents", "library-edit-study-set-tags":"studySets", "library-attach-documents":"documents",
  "library-move-folder":"documents", "library-move-documents":"documents", "library-move-study-sets":"studySets",
};
export const LIBRARY_SNAPSHOT_SCENES = Object.keys(scenes);
export function librarySnapshotSection(scene: string): LibSection | undefined {
  return Object.prototype.hasOwnProperty.call(scenes, scene) ? scenes[scene] : undefined;
}

function uniqueIDs(values: {id:string}[], count: number, label: string): string[] {
  const ids = Array.from(new Set(values.map(v => v.id))).slice(0, count);
  if (ids.length !== count) throw new Error("The scene requires " + count + " " + label + " record(s)");
  return ids;
}

function sceneSheet(scene: string, docs: {id:string}[], sets: {id:string}[], folders: {id:string}[]): SheetRequest | null {
  const entries = (kind:Entry["kind"], count = 1) => uniqueIDs(kind === "document" ? docs : kind === "study" ? sets : folders, count, kind).map(id => ({kind,id}));
  switch (scene) {
    case "library-create-category": return {type:"newTag",parentName:null};
    case "library-edit-document-tags-batch": return {type:"batchTags",entries:entries("document",2)};
    case "library-edit-study-set-tags-batch": return {type:"batchTags",entries:entries("study",2)};
    case "library-notebook-creation": return {type:"notebook",parent:null};
    case "library-create-folder": return {type:"folder",parent:null};
    case "library-new-subfolder": return {type:"folder",parent:entries("folder")[0].id};
    case "library-new-study-set": return {type:"study",documents:[],parent:null};
    case "library-document-info": return {type:"info",entry:entries("document")[0]};
    case "library-study-set-info": return {type:"info",entry:entries("study")[0]};
    case "library-rename-folder": return {type:"rename",entry:entries("folder")[0]};
    case "library-rename-document": return {type:"rename",entry:entries("document")[0]};
    case "library-rename-study-set": return {type:"rename",entry:entries("study")[0]};
    case "library-edit-tags": return {type:"tags",entry:entries("document")[0]};
    case "library-edit-study-set-tags": return {type:"tags",entry:entries("study")[0]};
    case "library-attach-documents": return {type:"attach",entry:entries("study")[0]};
    case "library-move-folder": return {type:"move",entries:entries("folder")};
    case "library-move-documents": return {type:"move",entries:entries("document",2)};
    case "library-move-study-sets": return {type:"move",entries:entries("study",2)};
    default: return null;
  }
}

function intersection(el: HTMLElement, scope: Element) {
  const rect = el.getBoundingClientRect();
  const clip = scope.getBoundingClientRect();
  const left = Math.max(0, rect.left, clip.left);
  const top = Math.max(0, rect.top, clip.top);
  const right = Math.min(window.innerWidth, rect.right, clip.right);
  const bottom = Math.min(window.innerHeight, rect.bottom, clip.bottom);
  if (right <= left || bottom <= top || getComputedStyle(el).visibility !== "visible") return null;
  return {x:(left + right) / 2, y:(top + bottom) / 2};
}

function selectionButton(root: HTMLElement, kind: LibraryKind, id: string) {
  const pane = root.querySelector(".al-scroll");
  if (!pane || root.dataset.librarySection !== sections[kind] || root.querySelector("[role=menu],dialog[open]")) throw new Error("Requested library section is unavailable or covered");
  const matches = Array.from(pane.querySelectorAll<HTMLButtonElement>(".al-card-open[data-library-kind]"))
    .filter(button => button.dataset.libraryKind === kind && button.dataset.libraryId === id);
  if (matches.length !== 1) throw new Error(matches.length ? "Ambiguous library item ID" : "Library item is not in this section or filter");
  const button = matches[0];
  const point = intersection(button, pane);
  if (button.disabled || !point || !button.contains(document.elementFromPoint(point.x, point.y))) throw new Error("Library item is not visible for selection");
  return button;
}

async function waitFor(req: LiveRequest, root: HTMLElement, read: () => boolean, reason: string) {
  const deadline = Date.now() + 5500;
  do {
    if (req.signal?.aborted || !root.isConnected) throw new Error("Library operation was cancelled");
    if (read()) return;
    await new Promise<void>(resolve => window.setTimeout(resolve, 24));
  } while (Date.now() < deadline);
  throw new Error(reason);
}

export async function selectLibraryCard(req: LiveRequest, root: HTMLElement, kind: LibraryKind, id: string, select: (ids:string[]) => void): Promise<LiveResult> {
  if (!id.trim()) throw new Error("A library item ID is required");
  await waitFor(req, root, () => !root.querySelector(".al-scroll[aria-busy=true]"), "Library rows are still loading");
  const button = selectionButton(root, kind, id);
  select([id]);
  button.focus({preventScroll:true});
  const observedIDs = () => Array.from(root.querySelectorAll<HTMLButtonElement>('.al-card-open[data-library-kind][aria-pressed="true"]')).map(item=>item.dataset.libraryId);
  await waitFor(req, root, () => {
    const current = observedIDs();
    return current.length === 1 && current[0] === id && selectionButton(root,kind,id).getAttribute("aria-pressed") === "true";
  }, "Library selection did not commit");
  return {kind, id, selected:true, section:root.dataset.librarySection, selectedIDs:observedIDs(), title:button.getAttribute("aria-label")};
}

interface SnapshotUI {
  navigate: (section:LibSection, folder:string|null) => void;
  configure: (view:View, sheet:SheetRequest|null) => void;
  select: (ids:string[]) => void;
}
const returnedReview = new Map<string,{deckID:string; expires:number}>();

/** Capture proof while the originating review surface is still mounted. */
export function recordLibraryReviewReturn(req: LiveRequest): string {
  const state = useAexusStore.getState();
  const route = state.route;
  const workspace = document.querySelector<HTMLElement>(".rv-workspace");
  const answers = workspace?.querySelector(".rv-answer, button[aria-pressed=true] svg.lucide-flip-horizontal-2");
  if (!state.headlessHost || req.signal?.aborted || route.kind !== "review" || !route.studySetId ||
      !workspace?.querySelector(".rv-chrome")?.getClientRects().length || !workspace.querySelector(".rv-paper") || !answers) {
    throw new Error("The independent review workspace must be mounted with its card answer revealed");
  }
  const now=Date.now();
  for (const [key,entry] of returnedReview) if(entry.expires<=now) returnedReview.delete(key);
  returnedReview.set(req.id,{deckID:route.studySetId,expires:now+15000});
  return route.studySetId;
}

export async function prepareLibrarySnapshot(req: LiveRequest, root: HTMLElement, ui: SnapshotUI): Promise<LiveResult> {
  const state = useAexusStore.getState();
  if (!state.headlessHost) throw new Error("Library snapshots require an isolated headless window");
  const scene = req.args.scene;
  const section = librarySnapshotSection(scene);
  if (!section) throw new Error("Unsupported library snapshot scene: " + scene);
  let returnedDeck: string | undefined;
  if (scene === "library-review-returned") {
    const proof = returnedReview.get(req.id);
    returnedReview.delete(req.id);
    if (!proof || proof.expires < Date.now() || state.route.kind !== "library" || state.route.section !== "review" ||
        root.dataset.librarySection !== "review" || document.querySelector(".rv-workspace")) throw new Error("Missing a verified transition from review to the review library");
    returnedDeck = proof.deckID;
  }
  const docs = state.documents.filter(d => !d.isTrashed);
  const sets = state.studySets.filter(s => !s.isTrashed);
  if (scene === "library-empty" && (state.documents.length || state.studySets.length || state.folders.length)) throw new Error("This scene requires a genuinely empty temporary library");
  const folder = scene === "library-folder" ? uniqueIDs(state.folders, 1, "folder")[0] : null;
  const selected = scene.endsWith("-selected") ? uniqueIDs(sets, 1, "review deck")[0] : null;
  let sheet = sceneSheet(scene, docs, sets, state.folders);
  if (scene === "library-create-subcategory") {
    const categories = await api.listLibraryCategories();
    if (!categories[0]) throw new Error("A real parent category is required for this scene");
    sheet = {type:"newTag",parentName:categories[0].name};
  }
  if(req.signal?.aborted || !root.isConnected) throw new Error("Library snapshot was cancelled");
  const view = scene.includes("-list") ? "rows" : "grid";
  ui.navigate(section, folder);
  ui.configure(view, sheet);
  const ready = () => {
    const pane = root.querySelector<HTMLElement>(".al-scroll");
    if (!pane || root.dataset.snapshotRequest !== req.id || root.dataset.librarySection !== section || pane.dataset.libraryView !== view || (pane.dataset.libraryFolder || null) !== folder) return false;
    if (!root.getClientRects().length || !pane.getClientRects().length || pane.getBoundingClientRect().height <= 0) return false;
    if (pane.getAttribute("aria-busy") === "true" || root.querySelector("[role=alert]")) return false;
    if (section === "documents" || section === "studySets" || section === "review") {
      const shelves = [...pane.querySelectorAll(".al-shelf")];
      if (shelves.length) {
        const layout = view === "grid" ? ".al-grid" : ".al-rows";
        if (shelves.some(shelf => !shelf.querySelector(layout + " .al-card-open"))) return false;
      } else if (!pane.querySelector(".al-empty")) return false;
      if ((scene === "library-docs" || scene === "library-docs-list") && !pane.querySelector('[data-library-kind="document"]')) return false;
      if ((scene === "library-studysets" || scene === "library-studysets-list") && !pane.querySelector('[data-library-kind="study"]')) return false;
      if (scene.startsWith("library-review") && !pane.querySelector('[data-library-kind="review"]')) return false;
    } else if (section === "trash" && !pane.querySelector(".al-utility .al-detail-row,.al-empty")) return false;
    if (section === "versions" || section === "backup") {
      if (!pane.querySelector('.al-utility[data-ready="true"]')) return false;
    }
    if (returnedDeck && !Array.from(pane.querySelectorAll<HTMLElement>('[data-library-kind="review"]')).some(el => el.dataset.libraryId === returnedDeck)) return false;
    if (scene === "library-empty" && !pane.querySelector(".al-empty")) return false;
    const form = root.querySelector<HTMLElement>("dialog[open] form[data-library-sheet]");
    if (sheet && (form?.dataset.librarySheet !== JSON.stringify(sheet) || form?.dataset.librarySheetReady === "false")) return false;
    if (scene === "library-settings") {
      if (!root.querySelector("dialog.ax-theme-left[open] .ax-theme-list button[aria-pressed=true]")) return false;
    } else if (!sheet && root.querySelector("dialog[open]")) return false;
    const visibleCovers = Array.from(root.querySelectorAll<HTMLElement>("[data-cover-ready]")).filter(cover =>
      intersection(cover, cover.closest("dialog[open]") ?? pane));
    if (visibleCovers.some(cover => cover.dataset.coverReady === "failed")) throw new Error("A visible library cover failed to load");
    return visibleCovers.every(cover => {
      const image = cover.querySelector("img");
      if (image?.complete && !image.naturalWidth) throw new Error("A visible library cover image could not be decoded");
      return cover.dataset.coverReady === "ready" && (!image || image.complete);
    });
  };
  await waitFor(req, root, ready, "Library content or requested form has not finished rendering");
  if (selected) await selectLibraryCard(req, root, "review", selected, ui.select);
  const menu = scene === "library-filter" || scene === "library-filter-study-sets" ? "library-filter"
    : scene === "library-review-options-panel" ? "library-review-options" : scene === "library-create-actions-panel" ? "library-creation" : undefined;
  if (menu) {
    const trigger = root.querySelector<HTMLButtonElement>(menu === "library-filter" ? '[data-control-id="reader.library.filterButton"]' : '[data-control-id="reader.library.newButton"]');
    if (!trigger || !trigger.getClientRects().length) throw new Error("The library menu button is unavailable");
    trigger.click();
    await waitFor(req, root, () => {
      const panel = root.querySelector('[role="menu"][data-library-menu="' + menu + '"]');
      return !!panel?.querySelector('[role="menuitem"]') && (menu !== "library-creation" || !!panel.querySelector('button[data-library-action="quickstart"]:not(:disabled)'));
    }, "The requested library menu did not open");
  }
  if (!ready()) throw new Error("Library changed before snapshot confirmation");
  return {scene, section, view, selectedIDs:selected ? [selected] : [], folderID:folder, ...(returnedDeck ? {returnedFromDeckID:returnedDeck} : {})};
}
