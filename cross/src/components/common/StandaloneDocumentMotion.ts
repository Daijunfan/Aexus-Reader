import { invoke } from "@tauri-apps/api/core";
import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import type { Workbook } from "../../types/aexus";
import { documentText, documentTextRange, focusedDocumentText } from "./StandaloneTextSurface";
import { entries } from "../mindmap/workbookEditing";
import { observeReplay } from "./StandaloneReplayState";
import { isObject, requireReplayHost, type ReplayShell, type ReplayStep } from "./StandaloneReplayTypes";

const finite = (value: unknown): value is number => typeof value === "number" && Number.isFinite(value);
const on = (value: unknown) => value === true || value === 1;
const off = (value: unknown) => value === false || value === 0;

export function validateDocumentMotionStep(step: ReplayStep) {
  if (step.action === "motion-begin" || step.action === "motion-end") return;
  if (step.action !== "motion-sample" || !finite(step.time) || step.time < 0 || step.time > 60) throw new Error("Document motion sample time must be between 0 and 60 seconds");
  if (typeof step.path !== "string" || !step.path.trim() || !/\.png$/i.test(step.path)) throw new Error("Document motion sample requires a PNG path");
  if (step.scale !== undefined && (!Number.isInteger(step.scale) || Number(step.scale) < 1 || Number(step.scale) > 3)) throw new Error("Document sample scale must be 1, 2 or 3");
}

async function digest(book: Workbook): Promise<string> {
  // The receipt identifies this exact workbook, including any embedded resources.
  const json = JSON.stringify(book,(_key,value:unknown)=>{
    if (!isObject(value)) return value;
    return Object.fromEntries(Object.keys(value).sort().map(key=>[key,value[key]]));
  });
  const hash = await crypto.subtle.digest("SHA-256",new TextEncoder().encode(json));
  return Array.from(new Uint8Array(hash),byte=>byte.toString(16).padStart(2,"0")).join("");
}

function surfaceRect(node: Element | null | undefined) {
  if (!node?.isConnected || !node.getClientRects().length) return null;
  const box = node.getBoundingClientRect();
  return box.width > 0 && box.height > 0 ? {x:box.x,y:box.y,width:box.width,height:box.height} : null;
}

async function documentState(shell: ReplayShell, request: LiveRequest) {
  const action = shell.documentAction!;
  const observation = await observeReplay(shell,true);
  const initial = shell.status(), list = initial.documents;
  if (!Array.isArray(list) || !list.every(isObject) || list.length !== initial.documentCount) throw new Error("Missing retained document identities");
  const records: LiveResult[] = [];
  for (const row of list) {
    requireReplayHost(request,shell);
    if (typeof row.id !== "string") throw new Error("Invalid document identity");
    const meta = await action("inspect",{document:row.id});
    const {book:rawBook,...values} = meta;
    if (!isObject(rawBook) || !Array.isArray(rawBook.sheets) || values.sessionID !== row.id) throw new Error("The retained editor no longer owns this workbook");
    const book = rawBook as unknown as Workbook;
    const sheet = book.sheets.find(s=>s.id === values.activeSheetID);
    if (!sheet) throw new Error("The retained editor has no active sheet");
    const topics = entries(sheet);
    const ids = Array.isArray(values.selection) ? values.selection : [];
    records.push({...row,...values,workbookSHA256:await digest(book),dirty:values.isDirty,sheetCount:book.sheets.length,
      topicCount:topics.length,selectedID:ids[0]??null,selectedTitle:topics.find(v=>v.topic.id===ids[0])?.topic.title??""});
  }
  const nativeWindow = await action("window-info",{});
  if (nativeWindow.windowVisible !== false || nativeWindow.windowAlive !== true) throw new Error("The document motion window changed during sampling");
  const current = shell.status();
  if (JSON.stringify(current.documents)!==JSON.stringify(list) || current.activeID !== initial.activeID || current.home !== initial.home) throw new Error("Document navigation changed during motion capture");
  const host = shell.host();
  const owner = host.querySelector("[data-standalone-owner]:not([hidden])");
  const canvas = owner?.querySelector("canvas.gs-canvas"), bounds = surfaceRect(canvas);
  const focused = document.activeElement;
  const editable = focusedDocumentText(owner ?? (current.home === true ? host : null));
  const inputRange = editable && documentTextRange(editable);
  return {...observation.values,...nativeWindow,documents:records,documentCount:records.length,
    namedElements:observation.frames,canvasPresent:!!bounds,canvasBounds:bounds,
    nativeInput:{isEditable:!!editable,firstResponderClass:focused?.constructor.name??null,
      editorClass:editable?.constructor.name??null,draft:editable ? documentText(editable) : null,selectedRange:inputRange,
      hasMarkedText:!!editable && (editable.dataset.composing === "true" || current.hasMarkedText === true)},
    activeID:current.activeID,home:current.home};
}

export async function runDocumentMotion(step: ReplayStep, shell: ReplayShell, request: LiveRequest): Promise<LiveResult> {
  validateDocumentMotionStep(step);
  requireReplayHost(request,shell);
  if (!shell.documentAction) throw new Error("The standalone document presenter is unavailable");
  const action = String(step.action);
  const sample = await shell.documentAction(action, action === "motion-sample" ? {time:step.time} : {});
  const motion = sample.motion;
  if (!isObject(motion)) throw new Error("The document presenter did not report its transition clock");
  requireReplayHost(request,shell);
  if (action !== "motion-sample") {
    if (action === "motion-begin" ? (!on(motion.manualSampling) || !off(motion.displayLinkRunning)) : !off(motion.manualSampling)) throw new Error("The document presenter did not switch clocks");
    return {motion};
  }
  if (!on(motion.manualSampling) || !off(motion.displayLinkRunning) || motion.sampleTime !== step.time ||
      !finite(sample.updateMilliseconds) || sample.updateMilliseconds < 0 ||
      Object.values(motion).some(value=>typeof value === "number" && !Number.isFinite(value))) throw new Error("The document transition clock did not confirm the requested time");
  const width=innerWidth,height=innerHeight,scale=Number(step.scale??2),path=String(step.path);
  if (sample.width !== width || sample.height !== height) throw new Error("Presenter dimensions differ from the capture viewport");
  const state=await documentState(shell,request);
  requireReplayHost(request,shell);
  const report={kind:"Production document/Home content transition using the sampled presenter clock",motionScope:"document-navigation",
    time:step.time,width,height,motion,updateMilliseconds:sample.updateMilliseconds,documentState:state};
  const receipt=await invoke<LiveResult>("create_mind_motion_sample",{path,scale,report,snapshotRequestId:request.id});
  requireReplayHost(request,shell);
  if (receipt.png !== path || receipt.geometry !== path.replace(/\.png$/i,".json") || receipt.scale !== scale ||
      !finite(receipt.width) || Math.abs(receipt.width-width) > .51 || !finite(receipt.height) || Math.abs(receipt.height-height) > .51 ||
      receipt.pixelWidth !== Math.round(width*scale) || receipt.pixelHeight !== Math.round(height*scale) ||
      receipt.time !== step.time || receipt.windowVisible !== false || typeof receipt.captureID !== "string" || !receipt.captureID ||
      !finite(receipt.captureMilliseconds) || receipt.captureMilliseconds < 0 ||
      !isObject(receipt.motion) || receipt.motion.sampleTime !== step.time ||
      !isObject(receipt.documentState) || receipt.documentState.activeID !== state.activeID || receipt.documentState.home !== state.home ||
      receipt.documentState.documentCount !== state.documentCount) throw new Error("Incomplete or mismatched native document motion frame");
  return {motionSample:receipt};
}
