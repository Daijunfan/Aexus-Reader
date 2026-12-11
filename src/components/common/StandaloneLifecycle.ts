import type { WorkbookLifecycleSample } from "../../api/tauri";
import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { requireReplayHost, type ReplayShell, type ReplayStep } from "./StandaloneReplayTypes";

const kinds = ["document","store","canvas","host"] as const;
type Kind = typeof kinds[number];
type Probe = { id: string } & Record<Kind,WeakRef<object>>;
const releaseLimit = 10;
const weakIDs = new WeakMap<object,string>();
function identity(object: object) {
  let id = weakIDs.get(object);
  if (!id) { id = crypto.randomUUID(); weakIDs.set(object,id); }
  return id;
}
function identities(probe: Probe) {
  const result: Record<string,string> = {};
  for (const kind of kinds) {
    const value = probe[kind].deref();
    if (!value) throw new Error("A mounted document no longer owns its " + kind);
    result[kind+"Identity"] = identity(value);
  }
  return result;
}
function releaseState(probe: Probe) {
  return Object.fromEntries(kinds.map(kind => [kind,!probe[kind].deref()])) as Record<Kind,boolean>;
}

export async function runDocumentLifecycle(step: ReplayStep, shell: ReplayShell, request: LiveRequest) {
  const cycles = Number(step.cycles), warmup = Number(step.warmup ?? 0);
  const action = shell.documentAction;
  if (!action || typeof WeakRef !== "function") throw new Error("Weak lifecycle observations are unavailable");
  let checks = 0, committedFrames = 0;
  const check = (ok: boolean, message: string) => { if (!ok) throw new Error(message); checks++; };
  const visibleHost = (probe: Probe) => {
    const owner = probe.host.deref(), canvas = probe.canvas.deref();
    return owner instanceof HTMLElement && canvas instanceof HTMLCanvasElement && owner.contains(canvas) &&
      owner.isConnected && !!owner.getClientRects().length && !!canvas.getClientRects().length;
  };
  async function sample(commitFrame: boolean): Promise<WorkbookLifecycleSample> {
    requireReplayHost(request,shell);
    const info = await action!("lifecycle-frame",{commitFrame});
    requireReplayHost(request,shell);
    if (!Number.isSafeInteger(info.residentBytes) || Number(info.residentBytes) <= 0 ||
        !Number.isSafeInteger(info.processID) || Number(info.processID) <= 0 ||
        !Number.isSafeInteger(info.pixelWidth) || !Number.isSafeInteger(info.pixelHeight) ||
        Number(info.pixelWidth) < 1 || Number(info.pixelHeight) < 1 || typeof info.windowLabel !== "string" ||
        !info.windowLabel || typeof info.rssMetric !== "string" || !info.rssMetric || info.committed !== commitFrame) {
      throw new Error("The hidden native lifecycle sample is incomplete");
    }
    if (commitFrame) committedFrames++;
    return info as unknown as WorkbookLifecycleSample;
  }
  const cleanups = new Set<string>();
  async function create(): Promise<Probe> {
    const state = await action!("new",{});
    if (typeof state.active !== "string") throw new Error("No active tab after creating a document");
    cleanups.add(state.active);
    const probe = await action!("lifecycle-objects",{document:state.active});
    if (probe.id !== state.active || !kinds.every(kind => probe[kind] instanceof WeakRef)) throw new Error("No real document/store/host/canvas weak references");
    return probe as Probe;
  }
  async function release(probe: Probe, label: string) {
    for (let pass = 1; pass <= releaseLimit; pass++) {
      // End the JavaScript job before probing the weak targets again.
      await new Promise<void>(resolve => setTimeout(resolve,24));
      await sample(true);
      const state = releaseState(probe);
      const root = shell.host(), key = CSS.escape(probe.id);
      const tab = root.querySelector('[data-shell-element="documents.tab.'+key+'"],[data-shell-element="documents.close.'+key+'"]');
      const host = root.querySelector('[data-standalone-owner="'+key+'"]');
      if (kinds.every(kind => state[kind]) && !tab && !host) {
        for (const kind of kinds) check(state[kind],label + " retained " + kind);
        check(!tab && !host,label + " left closed-document geometry");
        return {releasePasses:pass,released:state};
      }
      if (pass === releaseLimit) {
        throw new Error(label+" still owns "+kinds.filter(kind=>!state[kind]).join(", ")+" after "+pass+
          " native commits (tab="+!!tab+", host="+!!host+")");
      }
    }
    throw new Error("The release check did not complete");
  }

  requireReplayHost(request,shell);
  const startState = shell.status();
  check(startState.home === true && startState.documentCount === 0 && startState.active === null,"Lifecycle soak must begin at empty Home");
  const windowInfo = await action("window-info",{});
  check(windowInfo.nativeChrome === true && windowInfo.windowAlive === true && windowInfo.windowVisible === false,"Lifecycle soak requires a real hidden native close control");
  const started = performance.now();
  const baseline = await sample(true), closed: number[] = [], rows: LiveResult[] = [];
  let peak = baseline.residentBytes;
  try {
    for (let cycle = 1; cycle <= cycles; cycle++) {
      const a = await create(), aIDs = identities(a);
      const b = await create(), bIDs = identities(b);
      const mounted = shell.status();
      check(mounted.documentCount === 2 && mounted.active === b.id,"Mounting B did not retain A");
      check(kinds.every(kind => aIDs[kind+"Identity"] !== bIDs[kind+"Identity"]),"Document sessions share an owned object");
      check(!visibleHost(a) && visibleHost(b),"The active and parked canvases are not isolated");
      const mountedRSS = await sample(false);
      const closedA = await action("close",{document:a.id,decision:"discard"});
      check(closedA.result === true,"Failed to close the inactive tab");
      cleanups.delete(a.id);
      const releasedA = await release(a,"Inactive tab");
      const surviving = shell.status();
      check(surviving.documentCount === 1 && surviving.active === b.id && visibleHost(b) && !!b.store.deref(),"Closing A damaged B's real host");
      const inactiveRSS = await sample(false);
      check(surviving.isDirty === false,"Last native close requires a clean document");
      const native = await action("window-close",{method:"performClose"});
      if (typeof native.nativeClose !== "object" || !native.nativeClose) throw new Error("The native close never arrived");
      if (shell.status().documentCount !== 0) throw new Error("The native window did not close the last document");
      cleanups.delete(b.id);
      const releasedB = await release(b,"Last active tab");
      const after = shell.status();
      check(after.documentCount === 0 && after.home === true && after.active === null,"Last native close did not return to empty Home");
      const resident = await sample(false);
      check(resident.processID === baseline.processID && resident.windowLabel === baseline.windowLabel,"The native shell was replaced");
      peak = Math.max(peak,mountedRSS.residentBytes,inactiveRSS.residentBytes,resident.residentBytes);
      closed.push(resident.residentBytes);
      rows.push({cycle,phase:cycle<=warmup?"warmup":"measured",seconds:(performance.now()-started)/1000,
        mountedResidentBytes:mountedRSS.residentBytes,inactiveClosedResidentBytes:inactiveRSS.residentBytes,closedResidentBytes:resident.residentBytes,
        inactive:{documentID:a.id,...aIDs,...releasedA},activeLast:{documentID:b.id,...bIDs,...releasedB}});
    }
  } finally {
    for (const id of cleanups) {
      if (request.signal?.aborted) break;
      await action("close",{document:id,decision:"discard"}).catch(()=>{});
    }
  }
  const measured = closed.slice(warmup), last = measured[measured.length-1];
  return {assertions:checks,lifecycleSoak:{passed:true,allReleased:true,cycles,warmupCycles:warmup,measuredCycles:measured.length,
    documentsCreated:rows.length*2,nativeMounts:rows.length*2,inactiveCloses:rows.length,activeLastCloses:rows.length,
    weakReleaseCheckCount:rows.length*8,releasePassLimit:releaseLimit,closedTabGeometryCheckCount:rows.length*2,
    releaseRender:{kind:"Native bitmap readback of the live hidden WebView",committedFrames,pixelWidth:baseline.pixelWidth,pixelHeight:baseline.pixelHeight},
    processID:baseline.processID,windowIdentity:baseline.windowLabel,closePath:"Inactive document close and last active Tauri native close request",
    rssMetric:baseline.rssMetric,baselineResidentBytes:baseline.residentBytes,finalResidentBytes:last,sampledPeakResidentBytes:peak,
    postWarmupFirstResidentBytes:measured[0],postWarmupMinResidentBytes:Math.min(...measured),postWarmupMaxResidentBytes:Math.max(...measured),
    postWarmupDeltaResidentBytes:last-measured[0],rows,windowVisible:false,physicalInput:false}};
}
