import { entries } from "../mindmap/workbookEditing";
import type { Entry } from "../mindmap/workbookEditing";
import type { Workbook } from "../../types/aexus";
import type { LiveResult } from "../../store/liveCommands";
import { isObject, type ReplayShell, type ReplayStep } from "./StandaloneReplayTypes";

export interface ReplayObservation {
  values: LiveResult;
  topics: Entry[];
  book?: Workbook;
  frames: Record<string,Record<string,number>>;
}

function frame(node: HTMLElement) {
  const b = node.getBoundingClientRect();
  if (!node.getClientRects().length || !b.width || !b.height || b.bottom <= 0 || b.right <= 0 || b.top >= innerHeight || b.left >= innerWidth) return;
  for (let p: HTMLElement | null = node; p; p = p.parentElement) {
    const css = getComputedStyle(p);
    if (css.display === "none" || css.visibility !== "visible" || css.opacity === "0" || p.hidden) return;
  }
  return {x:b.x,y:b.y,width:b.width,height:b.height};
}

export async function observeReplay(shell: ReplayShell, needFrames = false): Promise<ReplayObservation> {
  const root = shell.host(), base = shell.status();
  const isHome = base.home === true;
  const map = isHome ? {} : await shell.dispatch("mind.status");
  const values: LiveResult = {...base,...map};
  const book = shell.workbook?.();
  const sheet = book?.sheets.find(s => s.id === map.activeSheetID);
  const topics = sheet ? entries(sheet) : [];
  const selection = Array.isArray(map.selection) ? map.selection.filter((id):id is string=>typeof id === "string") : [];
  const selected = topics.find(row => row.topic.id === selection[0]);
  const activeOwner = root.querySelector<HTMLElement>("[data-standalone-owner]:not([hidden])");
  const liveInput = activeOwner?.querySelector(".gs-editor, .mm-tree-text input, .mm-sheetbar input, .mm-outline-notes");
  Object.assign(values, {
    home:isHome, dirty:values.isDirty, topicCount:map.nodeCount, editing:!isHome && (!!map.editingID || !!liveInput?.getClientRects().length),
    minimap:map.showMinimap, focused:!!map.focusID, selection,
    selectedTitle:selected?.topic.title, selectedParent:selected?.parent?.id, rootID:sheet?.root.id,
  });
  const frames: ReplayObservation["frames"] = {};
  if (needFrames) {
    for (const el of root.querySelectorAll<HTMLElement>("[data-shell-element],[data-scene-element]")) {
      const rect = frame(el), key = el.dataset.shellElement || el.dataset.sceneElement;
      if (key && rect) frames[key] = rect;
    }
    if (!isHome) {
      const app = activeOwner?.querySelector(".mm-workspace");
      const appearance = app?.closest("[data-theme]")?.getAttribute("data-theme") === "darkBlack" ? "dark" : "light";
      const current = await shell.dispatch("mind.editor-scene-geometry",{scene:"documents",appearance});
      if (!isObject(current.geometry) || !isObject(current.geometry.namedElements)) throw new Error("The current editor has no measured geometry");
      for (const [key,value] of Object.entries(current.geometry.namedElements)) {
        if (isObject(value) && ["x","y","width","height"].every(dim=>typeof value[dim] === "number" && Number.isFinite(value[dim]))) {
          frames[key] = value as Record<string,number>;
        }
      }
    }
  }
  return {values,topics,book,frames};
}

function resolveTopic(ref: string, state: ReplayObservation): string {
  if (ref === "root" && typeof state.values.rootID === "string") return state.values.rootID;
  if (ref === "selected" && Array.isArray(state.values.selection) && state.values.selection.length === 1) return state.values.selection[0];
  const byID = state.topics.filter(({topic})=>topic.id.toLowerCase() === ref.toLowerCase() || topic.foreignID === ref);
  const rows = byID.length ? byID : state.topics.filter(row=>row.topic.title === ref);
  if (rows.length !== 1) throw new Error("Topic reference is missing or ambiguous: " + ref);
  return rows[0].topic.id;
}

export function checksFrames(expect: ReplayStep | undefined) {
  return !!expect && ["visible","absent","geometry","homeVisible","homeHittable"].some(key=>Object.hasOwn(expect,key));
}

const booleanFields = new Set(["home","result","failure","routerHandled","windowShouldClose","liveOK","dirty","canUndo","canRedo","editing","minimap","focused","unchangedDocument","unchangedSelection","nativeChrome","homeVisible","homeHittable","windowAlive"]);
const stringFields = new Set(["mode","selectedTitle","selectedParent","focus","filePath","active","liveMode","liveMessage","query","sameCanvas"]);
export function validateExpect(expect: unknown, allowed: readonly string[]) {
  if (!isObject(expect) || !Object.keys(expect).length) throw new Error("Expected a non-empty set of assertions");
  for (const [key,value] of Object.entries(expect)) {
    if (!allowed.includes(key)) throw new Error("Unknown assertion: " + key);
    if (booleanFields.has(key) && typeof value !== "boolean") throw new Error("Expected a Boolean for " + key);
    if (stringFields.has(key) && typeof value !== "string") throw new Error("Expected a string for " + key);
    if (["topicCount","revisionDelta","documentCount","sheetIndex"].includes(key) && !Number.isSafeInteger(value)) throw new Error("Expected an integer for " + key);
    if (key === "zoom" && (typeof value !== "number" || !Number.isFinite(value))) throw new Error("Expected a finite zoom value");
    if (["selection","visible","absent","preserved","missing"].includes(key) && (!Array.isArray(value) || value.some(x=>typeof x !== "string" || !x))) throw new Error("Expected a list of names for " + key);
    if (key === "geometry") {
      if (!isObject(value) || !Object.keys(value).length) throw new Error("Expected named geometry");
      for (const dims of Object.values(value)) {
        if (!isObject(dims) || !Object.keys(dims).length || !Object.entries(dims).every(([dim,n])=>["x","y","width","height"].includes(dim) && typeof n === "number" && Number.isFinite(n))) throw new Error("Expected measured geometry dimensions");
      }
    }
  }
}

export function assertReplayState(expect: ReplayStep, before: ReplayObservation, after: ReplayObservation, extra: LiveResult = {}) {
  let count = 0;
  const verify = (okay: boolean, key: string) => { if (!okay) throw new Error("Replay assertion failed: " + key); count++; };
  const selectionEqual = (a: unknown, b: unknown) => Array.isArray(a) && Array.isArray(b) && a.length === b.length && a.every(x=>b.includes(x));
  for (const [key,wanted] of Object.entries(expect)) {
    if (key === "geometry" && isObject(wanted)) {
      for (const [id,dims] of Object.entries(wanted)) if (isObject(dims)) {
        for (const [dim,x] of Object.entries(dims)) verify(typeof x === "number" && Math.abs((after.frames[id]?.[dim] ?? NaN)-x) <= .6, id + "." + dim);
      }
    } else if ((key === "visible" || key === "absent") && Array.isArray(wanted)) {
      for (const id of wanted) verify(Object.hasOwn(after.frames,String(id)) === (key === "visible"),key + " " + id);
    } else if (key === "selection" && Array.isArray(wanted)) {
      verify(selectionEqual(after.values.selection,wanted.map(ref=>resolveTopic(ref,after))),key);
    } else if ((key === "selectedParent" || key === "focus") && typeof wanted === "string") {
      verify(after.values[key === "focus" ? "focusID" : key] === resolveTopic(wanted,after),key);
    } else if (key === "revisionDelta") {
      verify(typeof before.values.revision === "number" && typeof after.values.revision === "number" && after.values.revision - before.values.revision === wanted,key);
    } else if (key === "unchangedDocument") {
      verify(!!before.book && !!after.book && (before.book === after.book || JSON.stringify(before.book) === JSON.stringify(after.book)) === wanted,key);
    } else if (key === "unchangedSelection") {
      verify(selectionEqual(before.values.selection,after.values.selection) === wanted,key);
    } else if (key === "zoom") {
      verify(typeof wanted === "number" && typeof after.values.zoom === "number" && Math.abs(wanted-after.values.zoom) <= .0001,key);
    } else {
      const actual = Object.hasOwn(extra,key) ? extra[key] : after.values[key];
      verify(actual !== undefined && actual === wanted,key);
    }
  }
  return count;
}
