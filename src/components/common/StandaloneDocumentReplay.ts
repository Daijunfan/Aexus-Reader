import { useAexusStore } from "../../store/useAexusStore";
import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { isObject, requireReplayHost, validateFields, type ReplayShell, type ReplayStep } from "./StandaloneReplayTypes";
import { assertReplayState, checksFrames, observeReplay, validateExpect } from "./StandaloneReplayState";
import { runCanvasReplay, validateCanvasSteps } from "./StandaloneCanvasReplay";
import { runWorkspaceReplay, validateWorkspaceSteps } from "./StandaloneWorkspaceReplay";
import { runDocumentMotion, validateDocumentMotionStep } from "./StandaloneDocumentMotion";
import { runDocumentLifecycle } from "./StandaloneLifecycle";
import { replayDocumentLive } from "./StandaloneDocumentLive";
import { runDocumentInput, validateDocumentInput } from "./StandaloneDocumentInput";

const fields: Record<string, string[]> = {
  assert:[], new:["template"], open:["path"], activate:["document"], home:["section"], resume:[],
  close:["decision","document","path"], save:["document","path"], "save-as":["document","path"],
  "motion-begin":[], "motion-sample":["time","path","scale"], "motion-end":[],
  "lifecycle-soak":["cycles","warmup"], workspace:["route"], native:["steps"], live:["args"], "ui-click":["element","document","method","releaseOutside"], responder:["text","key"], shortcut:["key","modifiers","responderFallback","repeat"], "window-close":["method"],
};
const expectations = ["documentCount","home","active","result","failure","dirty","canUndo","canRedo","editing","minimap","focused",
  "mode","selectedTitle","filePath","sheetIndex","topicCount","zoom","visible","absent","missing","preserved","sameCanvas","homeVisible","homeHittable","routerHandled","windowShouldClose","nativeChrome","windowAlive","liveOK","liveMessage","liveMode"];
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const documents = (status: LiveResult) => Array.isArray(status.documents) ? status.documents.filter(isObject) : [];
const stepText = (value: unknown): value is string => typeof value === "string" && !!value.trim();

export function validateDocumentSteps(steps: ReplayStep[]) {
  if (!steps.length || steps.length > 200) throw new Error("Expected 1–200 document steps");
  const aliases = new Set<string>(), checkpoints = new Set<string>();
  let motionTime: number | null = null;
  for (const [i,step] of steps.entries()) {
    try {
      const action = step.action;
      if (typeof action !== "string" || !Object.hasOwn(fields,action)) throw new Error("Unsupported document action: " + String(action));
      validateFields(step, ["action","label","expect","remember","checkpoint", ...fields[action]]);
      for (const key of ["label","template"]) if (step[key] !== undefined && typeof step[key] !== "string") throw new Error("Expected text for " + key);
      for (const key of ["path","document","section","route","remember","checkpoint","decision"]) {
        if (step[key] !== undefined && !stepText(step[key])) throw new Error("Expected non-empty text for " + key);
      }
      if (["open","save","save-as"].includes(action) && !stepText(step.path)) throw new Error("Expected a file path");
      if (action === "activate" && !stepText(step.document)) throw new Error("Expected a document reference");
      if (action === "close" && !["save","discard","cancel"].includes(String(step.decision))) throw new Error("Unknown close decision");
      if (action === "home" && step.section !== undefined && !["recent","templates","favorites"].includes(String(step.section))) throw new Error("Unknown home section");
      if (action === "ui-click" || action === "responder") validateDocumentInput(step);
      if (action === "live" && (!Array.isArray(step.args) || !step.args.length || step.args.length > 64 || !step.args.every(arg => typeof arg === "string") || !stepText(step.args[0]))) throw new Error("Expected 1–64 live arguments");
      if (action === "window-close" && !["performClose","delegate-decision"].includes(String(step.method))) throw new Error("Unknown native window close method");
      if (action === "shortcut") {
        const mods = step.modifiers ?? [];
        if (!Array.isArray(mods) || !mods.every(m => ["command","shift","option","control"].includes(m)) || new Set(mods).size !== mods.length ||
          !["escape","w"].includes(String(step.key)) || (step.repeat !== undefined && typeof step.repeat !== "boolean") ||
          (step.responderFallback !== undefined && typeof step.responderFallback !== "boolean")) throw new Error("Invalid shortcut");
        if (step.key === "w" && (mods.length !== 1 || mods[0] !== "command" || step.responderFallback)) throw new Error("The close shortcut requires Command-W");
      }
      if (action.startsWith("motion-")) {
        validateDocumentMotionStep(step);
        if (action === "motion-begin") {
          if (motionTime !== null) throw new Error("Document motion is already active");
          motionTime = 0;
        } else {
          if (motionTime === null) throw new Error("Document motion requires a preceding motion-begin");
          if (action === "motion-end") motionTime = null;
          else {
            const time = Number(step.time);
            if (time < motionTime) throw new Error("Document motion samples must use nondecreasing time");
            motionTime = time;
          }
        }
      }
      if (action === "lifecycle-soak") {
        if (!Number.isSafeInteger(step.cycles) || Number(step.cycles)<1 || Number(step.cycles)>1000 ||
            !Number.isSafeInteger(step.warmup ?? 0) || Number(step.warmup ?? 0)<0 || Number(step.warmup ?? 0)>=Number(step.cycles) ||
            aliases.size || checkpoints.size || step.remember !== undefined || step.checkpoint !== undefined || (isObject(step.expect) && step.expect.failure === true)) {
          throw new Error("Lifecycle soak requires 1–1000 cycles, 0 <= warmup < cycles, and no retained aliases/checkpoints or expected failure");
        }
      }
      if (action === "workspace") {
        if (!stepText(step.route)) throw new Error("Missing workspace route");
        if (!["home","show-home"].includes(step.route)) validateWorkspaceSteps([{action:step.route === "dismiss-transient" ? "escape" : step.route}]);
      }
      if (action === "native") {
        if (!Array.isArray(step.steps) || !step.steps.every(isObject)) throw new Error("Expected nested canvas steps");
        validateCanvasSteps(step.steps);
      }
      if (step.remember !== undefined) {
        const name = String(step.remember);
        if (aliases.has(name) || uuid.test(name) || ["none","active","last"].includes(name)) throw new Error("Invalid or repeated document alias: " + name);
        aliases.add(name);
      }
      if (step.checkpoint !== undefined) {
        const name = String(step.checkpoint);
        if (checkpoints.has(name)) throw new Error("Repeated document checkpoint: " + name);
        checkpoints.add(name);
      }
      if (step.expect !== undefined) {
        if (!isObject(step.expect)) throw new Error("Expected document assertions");
        if (Object.keys(step.expect).length) validateExpect(step.expect, expectations);
        if ("result" in step.expect && !["save","save-as","close"].includes(action)) throw new Error("Expected a save/close action for result");
        if ("routerHandled" in step.expect && action !== "shortcut") throw new Error("routerHandled requires a shortcut");
        if ("windowShouldClose" in step.expect && (action !== "window-close" || step.method !== "delegate-decision")) throw new Error("windowShouldClose requires a native delegate decision");
        if (["liveOK","liveMessage","liveMode"].some(key => Object.hasOwn(step.expect as ReplayStep,key)) && action !== "live") throw new Error("Live assertions require a live action");
      }
      if (action === "assert" && !step.remember && !step.checkpoint && (!isObject(step.expect) || !Object.keys(step.expect).length)) throw new Error("An assertion needs expected state, an alias or a checkpoint");
    } catch (cause) { throw new Error("Document step " + (i+1) + ": " + String(cause)); }
  }
  if (motionTime !== null) throw new Error("Document motion requires a matching motion-end");
}

async function modifiedEscape(step: ReplayStep, shell: ReplayShell, request: LiveRequest): Promise<LiveResult> {
  const active = shell.host().querySelector<HTMLElement>("[data-standalone-owner]:not([hidden]) .mm-workspace");
  if (!active?.isConnected || !active.getClientRects().length) throw new Error("Escape requires an active workbook editor");
  const responder = document.activeElement, modifiers = (step.modifiers as string[] | undefined) ?? [];
  const onMac = useAexusStore.getState().platform === "macos";
  const event = () => new KeyboardEvent("keydown",{key:"Escape",code:"Escape",bubbles:true,cancelable:true,
    metaKey:onMac && modifiers.includes("command"),ctrlKey:modifiers.includes("control") || (!onMac && modifiers.includes("command")),
    shiftKey:modifiers.includes("shift"),altKey:modifiers.includes("option"),repeat:step.repeat === true});
  const routed = event();
  let observed = false, routerHandled = false;
  // The editor's permanent capture handler receives this event first. Stop it here so
  // only an explicit responderFallback can deliver a separate event to the text field.
  function finishRoute(e: KeyboardEvent) {
    if (e !== routed) return;
    observed = true; routerHandled = e.defaultPrevented; e.stopImmediatePropagation();
  }
  active.addEventListener("keydown",finishRoute,true);
  try { active.dispatchEvent(routed); } finally { active.removeEventListener("keydown",finishRoute,true); }
  if (!observed) throw new Error("The active editor keyboard router did not receive the event");
  const fallback = step.responderFallback === true && !routerHandled;
  if (fallback) {
    if (!(responder instanceof HTMLElement) || !active.contains(responder)) throw new Error("Escape fallback requires a focused responder in this editor");
    responder.dispatchEvent(event());
  }
  await new Promise<void>(resolve=>setTimeout(resolve,0));
  requireReplayHost(request,shell);
  return {routerHandled,routerName:"Workspace DOM keyboard router",responderFallback:step.responderFallback === true,
    responderDelivered:fallback,firstResponderClass:responder?.constructor.name ?? null,key:"escape",modifiers,repeat:routed.repeat,
    eventType:routed.type,physicalKeyEvent:false};
}

interface Checkpoint { id: string; book: unknown; values: string; canvas: Element | null }
async function snapshot(shell: ReplayShell, id: string): Promise<Checkpoint> {
  if (!shell.documentAction) throw new Error("No mounted document inspector");
  const info = await shell.documentAction("inspect", {document:id});
  const canvas = shell.host().querySelector('[data-standalone-owner="' + CSS.escape(id) + '"] canvas.gs-canvas');
  const values = JSON.stringify(["filePath","fileRevision","revision","isDirty","sheetIndex","activeSheetID","mode","selection","focusID","canUndo","canRedo","zoom","query","editingID","showMinimap"].map(key => info[key]));
  return {id,book:info.book,values,canvas};
}

export async function runDocumentReplay(steps: ReplayStep[], shell: ReplayShell, request: LiveRequest): Promise<LiveResult> {
  validateDocumentSteps(steps);
  requireReplayHost(request,shell);
  if (!shell.documentAction) throw new Error("No active document workspace");
  const aliases = new Map<string,string>(), checkpoints = new Map<string,Checkpoint>();
  const resolve = (ref: string) => aliases.get(ref) ?? ref;
  const rows: LiveResult[] = [];
  let assertionCount = 0, actionCount = 0;
  const initial = shell.status();
  try {
    for (const [index,step] of steps.entries()) {
      requireReplayHost(request,shell);
      const action = String(step.action), expect = {...(isObject(step.expect) ? step.expect : {})};
      const before = await observeReplay(shell, checksFrames(expect));
      let receipt: LiveResult = {}, failure: string | undefined;
      const assertionsBefore = assertionCount;
      try {
        if (action.startsWith("motion-")) {
          receipt = await runDocumentMotion(step,shell,request);
        } else if (action === "lifecycle-soak") {
          const evidence = await runDocumentLifecycle(step,shell,request);
          receipt.lifecycleSoak = evidence.lifecycleSoak; assertionCount += evidence.assertions;
        } else if (action === "workspace") {
          const route = String(step.route);
          if (["home","show-home"].includes(route)) await shell.home();
          else receipt.workspace = await runWorkspaceReplay([{action:route === "dismiss-transient" ? "escape" : route}],shell,request);
        } else if (action === "ui-click" || action === "responder") {
          const input = typeof step.document === "string" ? {...step,document:resolve(step.document)} : step;
          receipt = await runDocumentInput(input,shell,request);
        } else if (action === "live") {
          receipt = await replayDocumentLive(step.args as string[],shell,request);
        } else if (action === "shortcut" && step.key === "escape") {
          if (shell.status().hasMarkedText === true) throw new Error("Finish composing text before delivering Escape");
          const mods = step.modifiers as string[] | undefined;
          const evidence = mods?.length || step.repeat ? await modifiedEscape(step,shell,request) :
            await shell.dispatch("mind.replay-escape",{responderFallback:String(step.responderFallback === true)});
          if (typeof evidence.routerHandled !== "boolean") throw new Error("No measured Escape routing decision");
          receipt = {routerHandled:evidence.routerHandled,shortcutDelivery:evidence};
        } else if (action === "native") {
          receipt.nativeActions = await runCanvasReplay(step.steps as ReplayStep[],shell,request);
        } else if (action !== "assert") {
          const input = typeof step.document === "string" ? {...step,document:resolve(step.document)} : step;
          receipt = await shell.documentAction!(action,input);
        }
        if (action !== "assert") actionCount++;
      } catch (cause) {
        failure = cause instanceof Error ? cause.message : String(cause);
        if (expect.failure !== true) throw new Error("Document step " + (index+1) + " (" + action + "): " + failure);
      }
      requireReplayHost(request,shell);
      const after = await observeReplay(shell, checksFrames(expect));
      if ("windowAlive" in expect || "nativeChrome" in expect) Object.assign(receipt,await shell.documentAction!("window-info",{}));
      if (after.values.home === true && ["dirty","canUndo","canRedo","editing","minimap","focused","mode","selectedTitle","filePath","sheetIndex","topicCount","zoom"].some(key=>Object.hasOwn(expect,key))) {
        throw new Error("This assertion requires an active document");
      }
      const active = after.values.active;
      if (step.remember !== undefined) {
        if (!stepText(active)) throw new Error("Cannot remember a document while Home is active");
        aliases.set(String(step.remember),active);
      }
      if (step.checkpoint !== undefined) {
        if (!stepText(active)) throw new Error("Cannot capture an inactive document");
        checkpoints.set(String(step.checkpoint),await snapshot(shell,active));
      }
      if (typeof expect.active === "string") {
        const expected = expect.active === "none" ? null : resolve(expect.active);
        if (active !== expected) throw new Error("Active document did not match " + expect.active);
        delete expect.active; assertionCount++;
      }
      if (Array.isArray(expect.missing)) {
        for (const name of expect.missing) {
          const id = aliases.get(String(name));
          if (!id || documents(after.values).some(doc=>doc.id===id)) throw new Error("Document is still open or alias is unknown: " + name);
          assertionCount++;
        }
        delete expect.missing;
      }
      const compare = async (name: string, canvasOnly: boolean) => {
        const saved = checkpoints.get(name);
        if (!saved) throw new Error("Unknown checkpoint: " + name);
        const current = await snapshot(shell,saved.id);
        if (canvasOnly ? (active !== saved.id || !current.canvas || current.canvas !== saved.canvas) :
          current.book !== saved.book || current.values !== saved.values) throw new Error("Document did not preserve checkpoint: " + name);
        assertionCount++;
      };
      if (Array.isArray(expect.preserved)) { for (const name of expect.preserved) await compare(String(name),false); delete expect.preserved; }
      if (typeof expect.sameCanvas === "string") { await compare(expect.sameCanvas,true); delete expect.sameCanvas; }
      assertionCount += assertReplayState(expect,before,after,{...receipt,failure:failure !== undefined});
      rows.push({step:index+1, action, label:step.label ?? action, passed:true, failure:failure !== undefined, assertionCount:assertionCount-assertionsBefore, before:before.values, after:after.values,
        ...(receipt.uiClick ? {uiClick:receipt.uiClick}:{}), ...(receipt.responderInput ? {responderInput:receipt.responderInput}:{}),
        ...(receipt.motion ? {motion:receipt.motion}:{}), ...(receipt.motionSample ? {motionSample:receipt.motionSample}:{}),
        ...(receipt.lifecycleSoak ? {lifecycleSoak:receipt.lifecycleSoak}:{}), ...(receipt.liveResponse ? {liveResponse:receipt.liveResponse,liveArgs:receipt.liveArgs}:{}), ...(receipt.nativeClose ? {nativeClose:receipt.nativeClose}:{}), ...(receipt.shortcutDelivery ? {shortcutDelivery:receipt.shortcutDelivery}:{}), ...(failure ? {error:failure,errorAcknowledged:true}:{}),
        ...(typeof receipt.result === "boolean" ? {result:receipt.result}:{}), ...(receipt.workspace ? {workspace:receipt.workspace}:{}), ...(receipt.nativeActions ? {nativeActions:receipt.nativeActions}:{})});
    }
    return {passed:true,stepCount:rows.length,actionCount,assertionCount,initial,final:shell.status(),steps:rows};
  } finally {
    if (steps.some(step=>step.action === "motion-begin")) await shell.documentAction("motion-cleanup",{});
  }
}
