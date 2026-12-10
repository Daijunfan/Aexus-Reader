import { isTauri, invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { listen, type UnlistenFn } from "@tauri-apps/api/event";
import { dispatchLiveCommand, type LiveRequest, type LiveResult } from "./liveCommands";

const controlEvent = "aexus://control";
const acknowledgeCommand = "acknowledge_control";

function normalize(payload: Record<string, unknown>): LiveRequest {
  if (typeof payload.id !== "string" || !payload.id || typeof payload.command !== "string")
    throw new Error("A live request requires a command and request ID");
  const args: Record<string,string> = Object.create(null);
  const values = payload.args ?? {};
  if (typeof values !== "object" || Array.isArray(values)) throw new Error("Invalid live command arguments");
  for (const [key,value] of Object.entries(values)) {
    if (value == null) continue;
    if (!["string","boolean","number"].includes(typeof value)) throw new Error("Invalid argument: " + key);
    args[key] = String(value);
  }
  const context = (key:string) => typeof payload[key] === "string" ? payload[key] as string : args[key];
  return {id:payload.id,command:payload.command,args,
    documentID:context("documentID"), studySetID:context("studySetID"),
    nodeID:context("nodeID"),folderID:context("folderID")};
}

async function acknowledge(requestId: string, result?: LiveResult, error?: string) {
  try {
    await invoke(acknowledgeCommand, {requestId, applied:error === undefined, result, error});
  } catch (cause) {
    console.warn("Native live-control connection ended", cause);
  }
}


function describeFault(cause: unknown, location?: string | null): string {
  const error = cause instanceof Error ? cause : undefined;
  const message = error ? error.name + ": " + error.message :
    typeof cause === "string" ? cause : String(cause);
  const stack = error?.stack?.split("\n").filter(line => line.trim() && line.trim() !== message).slice(0,4).join("\n");
  return [message.slice(0,700), location?.trim().slice(0,350), stack?.slice(0,700)].filter(Boolean).join("\n");
}

type StopCause = "deadline" | "unmounted" | "pagehide";
type OpenRequest = { stop(reason: StopCause): void; observe(fault: string): void };

function createDesktopBridge() {
  const pending = new Map<string, OpenRequest>();
  let mounted = false, everMounted = false;
  let rootFault: string | undefined, recentFault: string | undefined;
  let tail: Promise<void> = Promise.resolve();

  function observe(fault: string) {
    recentFault = fault;
    for (const request of pending.values()) request.observe(fault);
  }
  function onError(event: ErrorEvent) {
    if (event instanceof ErrorEvent && (event.error != null || event.message)) {
      const source = event.filename ? event.filename + ":" + event.lineno + ":" + event.colno : undefined;
      observe(describeFault(event.error ?? event.message, source));
    }
  }
  function onRejection(event: PromiseRejectionEvent) {
    observe("Unhandled promise rejection: " + describeFault(event.reason));
  }
  function stopAll(reason: StopCause) {
    mounted = false;
    for (const request of pending.values()) request.stop(reason);
  }
  const onPageHide = (event: PageTransitionEvent) => {
    if (event.persisted) {
      for (const request of pending.values()) request.stop("pagehide");
    } else stopAll("pagehide");
    registration?.release();
  };
  window.addEventListener("error", onError);
  window.addEventListener("unhandledrejection", onRejection);
  window.addEventListener("pagehide", onPageHide);

  // The native endpoint belongs to the WebView document. It can still answer after React unmounts.
  const subscribe = () => listen<Record<string,unknown>>(controlEvent, event => {
    const payload = event.payload;
    if (!payload || typeof payload !== "object" || typeof payload.id !== "string") return;
    const id = payload.id;
    if (pending.has(id)) return;
    if (!mounted) {
      const state = everMounted || rootFault ? "The desktop workspace is unmounted" : "The desktop workspace has not mounted";
      const issue = rootFault ?? recentFault;
      void acknowledge(id, undefined, issue ? state + ". Frontend error: " + issue : state);
      return;
    }
    const controller = new AbortController();
    const command = String(payload.command);
    const snapshot = command === "app.snapshot-prepare" || command === "mind.snapshot-scene";
    let timeout = snapshot ? 25_000 : 4_800;
    if (command === "mind.snapshot-scene" && typeof payload.timeoutMs === "number" &&
        Number.isSafeInteger(payload.timeoutMs) && payload.timeoutMs > 4_000 && payload.timeoutMs <= 2_147_483_647) {
      timeout = payload.timeoutMs - 4_000;
    }
    let phase = "waiting for previous window request";
    const started = performance.now();
    let stopped: StopCause | undefined, elapsed = 0, firstFault: string | undefined;
    const cancelled = new Promise<never>((_, reject) => {
      controller.signal.addEventListener("abort", () => reject(new Error("Desktop request interrupted")), {once:true});
    });
    const record: OpenRequest = {
      stop(reason) {
        if (stopped) return;
        stopped = reason;
        elapsed = Math.round(performance.now() - started);
        controller.abort();
      },
      observe(fault) { firstFault ??= fault; },
    };
    pending.set(id, record);
    const deadline = window.setTimeout(() => record.stop("deadline"), timeout);
    const run = async () => {
      if (stopped) return await cancelled;
      const req = normalize(payload);
      req.signal = controller.signal;
      phase = "dispatch to active workspace";
      req.reportPhase = next => { if (!stopped && next.trim()) phase = next.slice(0,320); };
      return await Promise.race([dispatchLiveCommand(req), cancelled]);
    };
    // A queued cancellation may acknowledge immediately, but cannot release the preceding dispatch.
    const preceding = tail;
    const turn = preceding.then(run);
    const receipt = (async () => {
      try {
        const result = await Promise.race([turn, cancelled]);
        if (stopped) throw new Error("Desktop request interrupted");
        await acknowledge(id, result);
      } catch (cause) {
        // A React commit can run effect cleanup immediately before it reports the component error.
        if (stopped === "unmounted") await Promise.resolve();
        const interruption = stopped === "deadline" ? "expired" : stopped === "unmounted" ? "was cancelled when the React workspace unmounted" :
          stopped === "pagehide" ? "was cancelled when the WebView page closed or navigated" : undefined;
        const message = interruption ? command + " " + interruption + " after " + elapsed + " ms during " + phase :
          cause instanceof Error ? cause.message : String(cause);
        const fault = firstFault ?? (stopped === "unmounted" ? rootFault : undefined);
        const rootDetail = stopped === "unmounted" && rootFault && firstFault && rootFault !== firstFault ?
          "\nReact root error: " + rootFault.split("\n")[0] : "";
        await acknowledge(id, undefined, fault ? message + ". Frontend error: " + fault + rootDetail : message);
      } finally {
        clearTimeout(deadline);
        pending.delete(id);
      }
    })();
    tail = preceding.then(() => receipt).catch(error => console.warn("Desktop control receipt failed", error));
  }, {target:{kind:"WebviewWindow",label:"main"}});
  let registration: {id: string; promise: ReturnType<typeof subscribe>; release: () => void} | undefined;
  function startListening() {
    if (registration) return registration.promise;
    const listenerId = crypto.randomUUID();
    let retired = false, unlisten: UnlistenFn | undefined;
    function release() {
      retired = true;
      if (unlisten) {
        const remove = unlisten;
        unlisten = undefined;
        void Promise.resolve(remove()).catch(error => console.warn("Could not remove live controls", error));
      }
      if (registration?.id === listenerId) registration = undefined;
      void invoke("set_control_listener_ready", {listenerId, ready: false})
        .catch(error => console.warn("Could not clear live-control readiness", error));
    }
    const promise = subscribe().then(async remove => {
      unlisten = remove;
      if (retired) throw new Error("The desktop control listener was disposed before registration completed");
      const accepted = await invoke<boolean>("set_control_listener_ready", {listenerId, ready: true});
      if (retired || !accepted) throw new Error("The desktop control listener did not retain its registration");
      return remove;
    }).catch(error => {
      release();
      throw error;
    });
    registration = {id: listenerId, promise, release};
    void promise.catch(error => console.warn("Could not register live controls", error));
    return promise;
  }
  return {
    mount() {
      const ready = startListening();
      mounted = true;
      everMounted = true;
      rootFault = recentFault = undefined;
      return {ready, unmount: () => stopAll("unmounted")};
    },
    reportRootError(error: unknown, componentStack?: string | null) {
      startListening();
      rootFault ??= describeFault(error, componentStack);
      observe(rootFault);
      stopAll("unmounted");
    },
    dispose() {
      stopAll("pagehide");
      window.removeEventListener("error", onError);
      window.removeEventListener("unhandledrejection", onRejection);
      window.removeEventListener("pagehide", onPageHide);
      registration?.release();
    },
  };
}

const bridge = typeof window !== "undefined" && isTauri() && getCurrentWindow().label === "main" ? createDesktopBridge() : undefined;
const hot = (import.meta as ImportMeta & {hot?: {dispose(callback: () => void): void}}).hot;
if (bridge) hot?.dispose(bridge.dispose);

export function reportDesktopRootFailure(error: unknown, componentStack?: string | null) {
  bridge?.reportRootError(error, componentStack);
}

export function mountLiveControlBridge() {
  return bridge?.mount() ?? {ready: Promise.resolve(), unmount() {}};
}
