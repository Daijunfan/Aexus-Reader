import { flushSync } from "react-dom";
import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { readCodeSelection, restoreCodeSelection } from "../mindmap/LiveCodeDocument";
import { documentText, focusedDocumentText } from "./StandaloneTextSurface";
import { waitForLiveValue } from "../../store/liveWait";
import { isObject, requireReplayHost, type ReplayShell, type ReplayStep } from "./StandaloneReplayTypes";

const tabActions = new Set(["documents.tab","documents.activate","documents.close"]);
const elements = new Set([
  "documents.home","documents.new",...tabActions,"gallery.section.templates","gallery.section.recent",
  "gallery.category.all","gallery.blank","gallery.footer.blank","gallery.create","toolbar.home","pitch.close",
  "zen.close","outline.close","tasks.back","canvas.exit-focus","canvas.focus","canvas.fit",
  "inspector.tab.style","inspector.tab.map","inspector.tab.skeleton",
]);
export function validateDocumentInput(step: ReplayStep) {
  if (step.action === "responder") {
    if ((step.text !== undefined) === (step.key !== undefined) ||
        (step.text !== undefined && typeof step.text !== "string") ||
        (step.key !== undefined && step.key !== "return")) throw new Error("Responder accepts either text or Return");
    return;
  }
  if (step.action !== "ui-click" || typeof step.element !== "string" || (!elements.has(step.element) &&
      !/^gallery\.card\.(?!preview\.)([\w][\w.-]{0,150})$/.test(step.element))) throw new Error("Unknown document control");
  if (tabActions.has(step.element) ? (typeof step.document !== "string" || !step.document.trim()) : step.document !== undefined) {
    throw new Error("Only a document tab control takes a document reference");
  }
  if (step.method !== undefined && step.method !== "accessibility" && step.method !== "mouse") throw new Error("Unsupported input method");
  if (step.releaseOutside !== undefined && (typeof step.releaseOutside !== "boolean" || step.method === "accessibility")) throw new Error("releaseOutside requires mouse delivery");
}

function docIDs(state: LiveResult) {
  return Array.isArray(state.documents) ? state.documents.filter(isObject).map(doc=>doc.id) : [];
}
function visible(element: HTMLElement) {
  const r = element.getBoundingClientRect();
  return element.isConnected && element.getClientRects().length > 0 && r.height > 0 && r.width > 0 &&
    !element.closest("[hidden],[inert],[aria-hidden=true]") && getComputedStyle(element).visibility === "visible";
}

async function responder(step: ReplayStep,shell: ReplayShell,request: LiveRequest) {
  const owner = shell.host().querySelector("[data-standalone-owner]:not([hidden])");
  const editor = focusedDocumentText(owner);
  if (!owner || !editor) throw new Error("The active document has no focused editable text field");
  const before = shell.status();
  if (before.home === true || before.active !== owner.getAttribute("data-standalone-owner")) throw new Error("The focused field belongs to another document");
  if (editor.dataset.composing === "true" || before.hasMarkedText === true) throw new Error("Finish composing text before replaying input");
  const evidence = {editorClass:editor.constructor.name,forcedFocus:false,physicalKeyEvent:false};
  if (typeof step.text === "string") {
    const text = editor instanceof HTMLInputElement ? step.text : step.text.replace(/\r\n?/g,"\n");
    if (editor instanceof HTMLInputElement && /[\r\n]/.test(text)) throw new Error("A single-line document field cannot retain line breaks");
    if (editor instanceof HTMLInputElement || editor instanceof HTMLTextAreaElement) {
      const setter = Object.getOwnPropertyDescriptor(editor instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype,"value")?.set;
      if (!setter) throw new Error("The current editor cannot replace text");
      if (!editor.dispatchEvent(new InputEvent("beforeinput",{inputType:"insertReplacementText",data:text,bubbles:true,cancelable:true}))) throw new Error("The document rejected the replacement text");
      flushSync(()=>{
        setter.call(editor,text);
        editor.dispatchEvent(new InputEvent("input",{inputType:"insertReplacementText",data:text,bubbles:true}));
      });
    } else {
      const doc = editor.ownerDocument, selection = doc.getSelection(), previous = documentText(editor);
      if (!selection || (selection.rangeCount && (!editor.contains(selection.anchorNode) || !editor.contains(selection.focusNode)))) throw new Error("The selection does not belong to the active source editor");
      const priorRange = readCodeSelection(editor);
      const range = doc.createRange(); range.selectNodeContents(editor);
      selection.removeAllRanges(); selection.addRange(range);
      if (text || previous) {
        let changed = false;
        try { changed = flushSync(() => text ? doc.execCommand("insertText",false,text) : doc.execCommand("delete",false)); }
        finally {
          if (!changed && priorRange && focusedDocumentText(owner) === editor && documentText(editor) === previous) restoreCodeSelection(editor,priorRange);
        }
        if (!changed) throw new Error("The WebView declined the source editor's native replacement transaction");
      }
    }
    if (documentText(editor) !== text || focusedDocumentText(owner) !== editor) throw new Error("The active editor did not retain the replacement text");
    requireReplayHost(request,shell);
    return {responderInput:{...evidence,method:"replaceText",text}};
  }
  const enter = new KeyboardEvent("keydown",{key:"Enter",code:"Enter",bubbles:true,cancelable:true});
  flushSync(()=>editor.dispatchEvent(enter));
  if (!enter.defaultPrevented && focusedDocumentText(owner) === editor) throw new Error("The active editor did not handle Return");
  requireReplayHost(request,shell);
  return {responderInput:{...evidence,method:"keydown",key:"Enter",handled:enter.defaultPrevented}};
}

function namedControl(host: HTMLElement,name: string) {
  for (const node of host.querySelectorAll<HTMLElement>("[data-shell-element],[data-scene-element]")) {
    if ((node.dataset.shellElement !== name && node.dataset.sceneElement !== name) || !visible(node)) continue;
    const control = node.matches('button,[role="button"]') ? node : node.querySelector<HTMLElement>('button,[role="button"]');
    if (control && visible(control)) return control;
  }
  throw new Error("The named control is not present: " + name);
}
function hit(control: HTMLElement) {
  const r = control.getBoundingClientRect();
  const x = (Math.max(0,r.left) + Math.min(innerWidth,r.right))/2;
  const y = (Math.max(0,r.top) + Math.min(innerHeight,r.bottom))/2;
  const top = document.elementFromPoint(x,y);
  if (!top || !control.contains(top) || control.matches(":disabled,[aria-disabled=true]") || control.closest("[inert]")) throw new Error("The named control is blocked or disabled");
  return {x,y,top};
}
function sendMouse(node: Element, phase: "down"|"up"|"click", x: number, y: number) {
  const init = {bubbles:true,cancelable:true,view:window,clientX:x,clientY:y,button:0,buttons:phase === "down" ? 1 : 0,detail:1};
  if (phase !== "click") node.dispatchEvent(new PointerEvent("pointer"+phase,{...init,pointerId:1,pointerType:"mouse",isPrimary:true}));
  node.dispatchEvent(new MouseEvent(phase === "click" ? "click" : "mouse"+phase,init));
}

export async function runDocumentInput(step: ReplayStep,shell: ReplayShell,request: LiveRequest): Promise<LiveResult> {
  validateDocumentInput(step);
  requireReplayHost(request,shell);
  if (step.action === "responder") return responder(step,shell,request);
  const host = shell.host(), before = shell.status(), base = String(step.element);
  const targetID = step.document === "active" ? before.active : step.document === "last" ? before.lastActiveID : step.document;
  const name = tabActions.has(base) ? base + "." + String(targetID) : base;
  if (tabActions.has(base)) {
    const doc = Array.isArray(before.documents) && before.documents.find(item=>isObject(item) && item.id === targetID);
    if (!isObject(doc)) throw new Error("The target tab is no longer open");
    if (base === "documents.close" && doc.isDirty) throw new Error("Save the document before clicking its close button");
  }
  const control = namedControl(host,name);
  const {x,y,top} = hit(control);
  const outside = step.releaseOutside === true;
  const priorIDs = docIDs(before);
  if (step.method === "accessibility") {
    if (!(control instanceof HTMLButtonElement)) throw new Error("The control has no HTML button activation behavior");
    flushSync(()=>control.click());
  } else {
    let release = {x,y,top};
    if (outside) {
      const bounds = host.getBoundingClientRect();
      const samples = [[2,2],[bounds.width-3,2],[2,bounds.height-3],[bounds.width-3,bounds.height-3],[bounds.width/2,bounds.height/2]];
      const dest = samples.map(([dx,dy])=>{
        const px=bounds.x+dx,py=bounds.y+dy;return {x:px,y:py,top:document.elementFromPoint(px,py)};
      }).find(p=>p.top && host.contains(p.top) && !control.contains(p.top));
      if (!dest?.top) throw new Error("The document shell has no release point outside the control");
      release={x:dest.x,y:dest.y,top:dest.top};
    }
    flushSync(()=>sendMouse(top,"down",x,y));
    requireReplayHost(request,shell);
    if (!outside) hit(control);
    flushSync(()=>sendMouse(release.top,"up",release.x,release.y));
    if (!outside) flushSync(()=>sendMouse(top,"click",x,y));
  }
  const isCreation = ["documents.new","gallery.blank","gallery.footer.blank","gallery.create"].includes(base) || (base.startsWith("gallery.card.") && before.home === true);
  const isHome = base === "documents.home" || base === "toolbar.home";
  const proof = await waitForLiveValue(()=>{
    requireReplayHost(request,shell);
    const state = shell.status(), ids = docIDs(state);
    if (outside) {
      if (state.active !== before.active || state.home !== before.home || ids.join() !== priorIDs.join()) throw new Error("Releasing outside changed document navigation");
      return {cancellationObserved:true};
    }
    if (isHome) return state.home === true && ids.join() === priorIDs.join() ? {homeNavigationObserved:true,documentsRetained:true} : null;
    if (isCreation) return state.home === false && ids.length === priorIDs.length+1 && !priorIDs.includes(state.active) ? {documentCreationObserved:true} : null;
    if (base === "documents.close") return !ids.includes(targetID) && ids.length === priorIDs.length-1 ? {documentClosed:true} : null;
    if (tabActions.has(base)) return state.active === targetID && state.home === false ? {activated:targetID} : null;
    return {delivered:true};
  },request.signal);
  return {uiClick:{element:name,method:step.method ?? "mouse",delivery:step.method === "accessibility" ? "DOM button activation" : "WebView pointer and mouse events",point:{x,y},physicalKeyEvent:false,...proof}};
}
