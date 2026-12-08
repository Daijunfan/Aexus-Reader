import type { Sheet, Workbook } from "../../types/aexus";
import type { GraphCameraHandle } from "./GraphSurface";
import { entries } from "./workbookEditing";
import { liveCodeInputSelector, readLiveCodeText } from "./LiveCodeDocument";

const editorScenes = [
  "documents","map","mixed","style","skeleton","theme","insert","marker","outline","code","code-mermaid",
  "pitch","pitch-notes","zen","search","tasks","notes","details","image","media","equation",
  "links","task","task-details","welcome","gallery","filters","boundaries","summaries","relationships"
] as const;

export type MapEditorScene = typeof editorScenes[number];
export type MapSceneMode = "map"|"code"|"outline"|"tasks"|"zen"|"pitch";
type Inspector = "style"|"map"|"structure"|"theme";
type Detail = "insert"|"marker"|"notes"|"details"|"media"|"equation"|"links"|"task"|"welcome"|"gallery";
type Annotation = "boundaries"|"summaries"|"relationships";

export interface MapSceneView {
  scene:MapEditorScene; sheetID:string; selectedIDs:string[]; focusID:string|null;
  mode:MapSceneMode; inspector:Inspector|null; detail:Detail|null; annotation:Annotation|null;
  filter:boolean; query:string|null; language:"markdown"|"mermaid"|null; pitchNotes:boolean;
  minimap:boolean; zoom:number|null; appearance:"light"|"dark";
}

interface Rect { x:number; y:number; width:number; height:number }
type Frames = Record<string,Rect>;
interface CanvasFrames {topics:Frames; images:Frames; annotations:Frames}

export interface MapSceneOwner {
  host():HTMLElement|null;
  book():Workbook;
  active():{sheetId:string;ids:string[];focusID:string|null;mode:MapSceneMode};
  camera():GraphCameraHandle|null;
  applyView(view:MapSceneView,signal?:AbortSignal):void|Promise<void>;
}

export interface MapSceneReceipt extends Record<string,unknown> {
  scene:MapEditorScene; sheetID:string; sheet:string; appearance:"light"|"dark"; topicCount:number;
  selectedNodeIDs:string[]; focusID:string|null; mode:MapSceneMode; pointWidth:number; pointHeight:number; issues:string[];
  geometry: {coordinateSpace:"top-left logical points"; elements:Array<Rect & {id:string}>; namedElements:Frames} & CanvasFrames;
}

const modes:Partial<Record<MapEditorScene,MapSceneMode>> = {
  outline:"outline", tasks:"tasks", code:"code", "code-mermaid":"code", pitch:"pitch", "pitch-notes":"pitch", zen:"zen"
};
const details:Partial<Record<MapEditorScene,Detail>> = {
  insert:"insert",marker:"marker",notes:"notes",details:"details",image:"media",media:"media",
  equation:"equation",links:"links",task:"task","task-details":"task",welcome:"welcome",gallery:"gallery"
};
const allowedKeys = new Set(["scene","appearance","sheet","select","focus","zoom","minimap"]);
const preparing = new WeakSet<HTMLElement>();

function stringArg(args:Record<string,unknown>,name:string):string|undefined {
  const value = args[name];
  if (value === undefined) return;
  if (typeof value !== "string" || !value.trim()) throw new Error("Invalid snapshot argument: " + name);
  return value;
}

function topicID(sheet:Sheet, reference:string):string {
  if (reference === "root") return sheet.root.id;
  const found = entries(sheet).filter(({topic}) => topic.id.toLowerCase() === reference.toLowerCase() ||
    topic.foreignID === reference || topic.title === reference);
  if (found.length !== 1) throw new Error((found.length ? "Ambiguous topic: " : "Topic not found: ") + reference);
  return found[0].topic.id;
}

function plan(owner:MapSceneOwner,args:Record<string,unknown>):{sheet:Sheet;view:MapSceneView} {
  for (const key of Object.keys(args)) {
    if (!allowedKeys.has(key)) throw new Error("Unknown workbook snapshot argument: " + key);
  }
  const name = stringArg(args,"scene") ?? "map";
  if (!editorScenes.some(key => key === name)) throw new Error("Not a workbook-editor snapshot scene: " + name);
  const scene = name as MapEditorScene;
  const appearance = stringArg(args,"appearance") ?? "light";
  if (appearance !== "light" && appearance !== "dark") throw new Error("Appearance must be light or dark");
  const book = owner.book(), index = stringArg(args,"sheet");
  let sheet:Sheet|undefined;
  if (index !== undefined) {
    if (!/^[1-9]\d*$/.test(index)) throw new Error("Expected a one-based sheet index");
    sheet = book.sheets[Number(index)-1];
  } else {
    sheet = book.sheets.find(candidate => candidate.id === owner.active().sheetId);
  }
  if (!sheet) throw new Error("The requested workbook sheet is unavailable");
  const selected = stringArg(args,"select"), focus = stringArg(args,"focus");
  const selectedIDs = selected ? [topicID(sheet,selected)] : ["map","mixed"].includes(scene) ? [] : [sheet.root.id];
  const minimap = stringArg(args,"minimap") ?? "false";
  if (minimap !== "true" && minimap !== "false") throw new Error("Minimap must be true or false");
  const zoomArg = stringArg(args,"zoom"), zoom = zoomArg === undefined ? null : Number(zoomArg);
  if (zoom !== null && (!Number.isFinite(zoom) || zoom < .002 || zoom > 4)) throw new Error("Zoom must be between 0.002 and 4");
  const mode = modes[scene] ?? "map";
  const exclusive = ["code","outline","tasks","pitch","zen"].includes(mode) || scene === "marker" || scene === "welcome" || scene === "gallery" || scene === "documents";
  const inspector:Inspector|null = exclusive ? null : scene === "skeleton" ? "structure" :
    scene === "theme" ? "theme" : scene === "map" || scene === "mixed" ? "map" : "style";
  return {sheet,view:{scene,sheetID:sheet.id,selectedIDs,focusID:focus ? topicID(sheet,focus) : null,mode,inspector,
    detail:details[scene] ?? null, annotation:scene === "boundaries" || scene === "summaries" ||
      scene === "relationships" ? scene : null, filter:scene === "filters", query:scene === "search" ? sheet.root.title : null,
    language:mode === "code" ? (scene === "code-mermaid" ? "mermaid" : "markdown") : null,
    pitchNotes:scene === "pitch-notes", minimap:minimap === "true",zoom,appearance}};
}

function bounds(el:Element|null|undefined):Rect|null {
  if (!el?.isConnected) return null;
  const rect = el.getBoundingClientRect();
  let left = Math.max(0,rect.left), right = Math.min(window.innerWidth,rect.right);
  let top = Math.max(0,rect.top), bottom = Math.min(window.innerHeight,rect.bottom);
  const modal = el.closest("dialog[open]");
  for (let ancestor:Element|null = el; ancestor; ancestor = ancestor.parentElement) {
    const style = getComputedStyle(ancestor);
    if (style.display === "none" || style.visibility !== "visible" || Number(style.opacity) === 0) return null;
    if (ancestor === modal) break;
    if (ancestor === el) continue;
    const parent = ancestor.getBoundingClientRect();
    if (/hidden|clip|auto|scroll/.test(style.overflowX)) { left = Math.max(left,parent.left); right = Math.min(right,parent.right); }
    if (/hidden|clip|auto|scroll/.test(style.overflowY)) { top = Math.max(top,parent.top); bottom = Math.min(bottom,parent.bottom); }
  }
  return right > left && bottom > top ? {x:left,y:top,width:right-left,height:bottom-top} : null;
}

const surfaces:Record<string,string> = {
  toolbar:".mm-bar", footer:".mm-sheetbar", "footer.sheets":".mm-sheetbar > div",
  canvas:"canvas.gs-canvas", "canvas.controls":".gs-hud", "canvas.minimap":".gs-minimap",
  inspector:".mi-panel", "inspector.tabs":".mi-tabs", "inspector.theme.grid":".mi-palettes",
  "inspector.structure.grid":".mi-layouts", "livecode.pane":".lc-pane", "search.panel":".mm-searchbox",
  "outline.list":".mm-outline", "outline.toolbar":".mm-outline-detail .mm-tools", "outline.footer":".mm-outline-detail .mm-foot",
  "tasks.list":".mm-task-detail", "tasks.search":".mm-task-detail input[type=search]",
  "details.header":".td-panel > header", "details.tabs":".td-panel > nav", "details.footer":".td-panel > footer",
  "details.apply":".td-panel .td-apply", "details.notes.editor":".td-panel[data-map-detail=notes] textarea",
  "details.notes.preview":".td-panel[data-map-detail=notes] .td-notes-preview", "details.image.preview":".td-photo > img",
  "details.equation.input":".td-panel[data-map-detail=equation] textarea", "details.equation.preview":".td-equation",
  "marker.selected":".td-selected", "canvas.minimap-toggle":".gs-hud > button[aria-pressed]",
  "canvas.fit":".gs-hud > button:last-of-type", "footer.zoom":".gs-hud .gs-level",
  "footer.add-sheet":".mm-sheetbar > button:last-of-type", "details.overlay":".td-panel",
  filters:"#map-filter-panel", annotations:".ma-dialog[open]", details:".td-panel",
  "insert.popover":"[data-map-detail=insert]", marker:"[data-map-detail=marker]", welcome:"[data-map-detail=welcome]",
  "zen.canvas":".mm-zen .gs-canvas", "pitch.slide":".mp-stage[open] .mp-slide", "pitch.controls":".mp-stage[open] .mp-controls",
  "pitch.notes":".mp-stage[open] .mp-notes", "pitch.navigator":".mp-stage[open] .mp-overview"
};

function templateScene(v:MapSceneView) { return v.scene === "welcome" || v.scene === "gallery"; }

function visible(host:HTMLElement,selector:string):Element|undefined {
  return [...host.querySelectorAll(selector)].find(el => !!bounds(el));
}

function verify(owner:MapSceneOwner,host:HTMLElement,v:MapSceneView) {
  const a = owner.active();
  if (a.sheetId !== v.sheetID || a.mode !== v.mode || a.focusID !== v.focusID ||
    a.ids.length !== v.selectedIDs.length || v.selectedIDs.some(id => !a.ids.includes(id))) return "active sheet, mode, focus or selection";
  const theme = host.closest("[data-theme]")?.getAttribute("data-theme");
  if (theme !== (v.appearance === "dark" ? "darkBlack" : "lightWhite")) return "appearance";
  const proof:Record<MapSceneMode,string> = {map:"canvas.gs-canvas",zen:".gs-canvas",outline:".mm-outline-detail",
    tasks:".mm-task-detail",pitch:".mp-stage[open] .mp-slide",code:liveCodeInputSelector};
  if ((!templateScene(v) && !visible(host,proof[v.mode])) || (v.mode === "zen" && !host.classList.contains("mm-zen"))) return v.mode;
  if (v.inspector && !visible(host,'[data-map-inspector="'+v.inspector+'"]')) return "inspector " + v.inspector;
  if (v.detail && !visible(host,'[data-map-detail="'+v.detail+'"]')) return "topic detail " + v.detail;
  if (templateScene(v)) {
    const gallery = visible(host,'[data-map-detail="'+v.scene+'"][data-gallery-state="ready"]');
    if (!gallery) return "template catalog";
    const pictures = [...gallery.querySelectorAll("[data-template-preview]")].filter(el=>!!bounds(el));
    if (!pictures.length || pictures.some(el=>el.getAttribute("data-template-preview") !== "ready")) return "visible template previews";
  }
  if (v.annotation && !visible(host,'.ma-dialog[open][data-map-annotation="'+v.annotation+'"]')) return "annotation " + v.annotation;
  if (v.filter && !visible(host,surfaces.filters)) return "filters";
  if (v.query !== null && (visible(host,".mm-searchbox input") as HTMLInputElement|undefined)?.value !== v.query) return "search results";
  if (v.language) {
    const panel = visible(host,'.lc-pane[data-map-code-state="ready"][data-map-language="'+v.language+'"]');
    const input = panel?.querySelector<HTMLElement>(liveCodeInputSelector);
    if (!input || input.dataset.composing === "true" || !readLiveCodeText(input).trim()) return "live code " + v.language;
  }
  if (v.pitchNotes && !visible(host,".mp-stage[open] .mp-notes")) return "presenter notes";
  return null;
}

/** Measures visible workspace controls in unscaled viewport CSS pixels. */
export function readMapDomFrames(host:HTMLElement, mode:MapSceneMode):Frames {
  const gallery = visible(host,".mtg-gallery");
  const hostFrame = bounds(host);
  if (!hostFrame) throw new Error("The workbook host is hidden or detached");
  const namedElements:Frames = Object.assign(Object.create(null), {workspace:hostFrame});
  for (const [id,selector] of Object.entries(surfaces)) {
    if (mode === "pitch" && !id.startsWith("pitch.")) continue;
    if (gallery && id !== "welcome") continue;
    const el = visible(host,selector);
    const frame = bounds(el);
    if (frame) namedElements[id] = frame;
  }
  if (gallery) {
    const rect = bounds(gallery), key = gallery.getAttribute("data-map-detail");
    if (key && rect) namedElements[key] = rect;
  }
  const scope = gallery ?? (mode === "pitch" ? visible(host,".mp-stage[open]") : undefined) ?? host;
  for (const element of scope.querySelectorAll<HTMLElement>("[data-scene-element]")) {
    const rect = bounds(element), id = element.dataset.sceneElement;
    if (id && rect) namedElements[id] = rect;
  }
  return namedElements;
}

function capture(owner:Omit<MapSceneOwner,"applyView">,host:HTMLElement,scene:MapEditorScene,appearance:MapSceneView["appearance"],sheet:Sheet):MapSceneReceipt {
  const active = owner.active();
  const gallery = visible(host,".mtg-gallery");
  if (gallery) {
    if (gallery.getAttribute("data-gallery-state") !== "ready") throw new Error("Template catalog is not ready");
    if ([...gallery.querySelectorAll("[data-template-preview]")].some(el=>bounds(el) && el.getAttribute("data-template-preview") !== "ready"))
      throw new Error("Visible template previews have not loaded");
  }
  const namedElements = readMapDomFrames(host,active.mode);
  const drawsCanvas = !gallery && ["map","code","zen"].includes(active.mode);
  const painted = drawsCanvas ? owner.camera()?.sceneGeometry() : {topics:{},images:{},annotations:{}};
  if (!painted) throw new Error("Canvas draw geometry has not been issued");
  const {topics,images,annotations} = painted;
  const geometry = {coordinateSpace:"top-left logical points" as const,
    elements:Object.entries(namedElements).map(([id,frame]) => ({id,...frame})),namedElements,topics,images,annotations};
  return {scene,sheetID:sheet.id,sheet:sheet.title,appearance,topicCount:entries(sheet).length,
    mode:active.mode,selectedNodeIDs:[...active.ids],focusID:active.focusID,
    pointWidth:window.innerWidth,pointHeight:window.innerHeight,issues:[],geometry};
}

function checkOwner(owner:Pick<MapSceneOwner,"host">,host:HTMLElement,signal?:AbortSignal) {
  if (signal?.aborted) throw new Error("Workbook snapshot request expired");
  if (owner.host() !== host || !bounds(host)) throw new Error("Workbook snapshot host was detached or hidden");
}

async function frame() {
  await new Promise<void>(resolve => {
    // Hidden webviews may throttle animation frames. The draw owner still has to return painted geometry.
    const id = requestAnimationFrame(() => {clearTimeout(timer); resolve();});
    const timer = window.setTimeout(() => {cancelAnimationFrame(id); resolve();},32);
  });
}

export async function prepareMapScene(owner:MapSceneOwner,args:Record<string,unknown>,signal?:AbortSignal):Promise<MapSceneReceipt> {
  const host = owner.host();
  if (!host) throw new Error("No standalone workbook editor is mounted");
  checkOwner(owner,host,signal);
  if (preparing.has(host)) throw new Error("Another workbook snapshot is being prepared");
  const {sheet,view} = plan(owner,args);
  preparing.add(host);
  try {
    await owner.applyView(view,signal);
    const drawsCanvas = !templateScene(view) && ["map","zen","code"].includes(view.mode);
    const deadline = performance.now() + 5500;
    let setCamera = false, previous = "", awaiting = "first painted frame";
    do {
      checkOwner(owner,host,signal);
      const pending = verify(owner,host,view);
      if (pending) { awaiting = pending; previous = ""; await frame(); continue; }
      if (document.fonts.status === "loading") {awaiting = "fonts"; previous = ""; await frame(); continue;}
      if (drawsCanvas) {
        const c = owner.camera();
        if (!c?.sceneGeometry || !c.setMinimap) {awaiting = "canvas paint owner"; await frame(); continue;}
        if (!setCamera) {
          if (view.focusID && !c.center(view.focusID)) {awaiting = "focused topic layout"; await frame(); continue;}
          if (view.zoom !== null) c.zoomTo(view.zoom);
          c.setMinimap(view.minimap);
          setCamera = true;
          await frame();
          continue;
        }
        if (!!visible(host,".gs-minimap") !== view.minimap || (view.zoom !== null && Math.abs(c.telemetry().zoom-view.zoom) > .00001)) {
          awaiting = "canvas zoom or minimap"; previous = ""; await frame(); continue;
        }
      }
      let receipt:MapSceneReceipt;
      try { receipt = capture(owner,host,view.scene,view.appearance,sheet); }
      catch (error) { awaiting = error instanceof Error ? error.message : String(error); previous = ""; await frame(); continue; }
      const signature = JSON.stringify(receipt.geometry);
      if (signature === previous) return receipt;
      previous = signature;
      awaiting = "stable painted geometry";
      await frame();
    } while (performance.now() < deadline);
    throw new Error("Workbook scene did not settle: " + awaiting);
  } finally { preparing.delete(host); }
}

/** Samples the visible post-replay state without selecting, fitting, opening or changing anything. */
export async function readCurrentMapGeometry(owner:Omit<MapSceneOwner,"applyView">,scene:string,appearance:string,signal?:AbortSignal):Promise<MapSceneReceipt> {
  const host = owner.host();
  if (!host) throw new Error("No standalone workbook editor is mounted");
  if (!editorScenes.some(key=>key===scene)) throw new Error("Not a workbook-editor scene: " + scene);
  if (appearance !== "light" && appearance !== "dark") throw new Error("Appearance must be light or dark");
  const deadline = performance.now()+5500;
  let previous = "", awaiting = "current workbook draw";
  do {
    checkOwner(owner,host,signal);
    if (preparing.has(host)) {previous="";awaiting="in-progress scene change";await frame();continue;}
    const theme = host.closest("[data-theme]")?.getAttribute("data-theme");
    if (theme !== (appearance === "dark" ? "darkBlack" : "lightWhite")) throw new Error("The requested appearance does not match the current workbook");
    const {sheetId,mode} = owner.active(), sheet = owner.book().sheets.find(s=>s.id===sheetId);
    if (!sheet || document.fonts.status === "loading") {previous="";awaiting="active sheet and fonts";await frame();continue;}
    const showingGallery = visible(host,".mtg-gallery");
    if (!showingGallery) {
      const selector = mode === "pitch" ? ".mp-stage[open] .mp-slide" : mode === "tasks" ? ".mm-task-detail" :
        mode === "outline" ? ".mm-outline-detail" : mode === "code" ? liveCodeInputSelector : "canvas.gs-canvas";
      if (!visible(host,selector)) {previous="";awaiting=mode+" surface";await frame();continue;}
    }
    let receipt:MapSceneReceipt;
    try { receipt = capture(owner,host,scene as MapEditorScene,appearance,sheet); }
    catch (error) {awaiting=error instanceof Error?error.message:String(error);previous="";await frame();continue;}
    const signature = JSON.stringify(receipt);
    if (signature === previous) return receipt;
    previous = signature;
    await frame();
  } while (performance.now()<deadline);
  throw new Error("The current workbook view did not settle: " + awaiting);
}
