import { dispatchLiveCommand, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import { waitForLiveValue } from "../../store/liveWait";
import type { Workbook } from "../../types/aexus";
import { runStandaloneReplay } from "./StandaloneReplay";
import { readReplaySteps, type ReplayShell } from "./StandaloneReplayTypes";
import { performOutlineReplay } from "./StandaloneOutlineReplay";

interface ShellOwner {
  host(): HTMLElement | null;
  commit(): Promise<void>;
  status(): LiveResult;
  save(): Promise<boolean>;
  workbook(): Workbook | undefined;
  prepareOutlineJSON(): Promise<string>;
  documentAction(action: string, step: Record<string, unknown>): Promise<LiveResult>;
  show(page: "home" | "documents", scene: string, appearance: "light" | "dark"): Promise<void>;
}

interface Frame { x: number; y: number; width: number; height: number }
type Frames = Record<string, Frame>;
const preparing = new WeakSet<HTMLElement>();
const replayOwners = new WeakMap<HTMLElement, { id: string; signal?: AbortSignal; shell: ReplayShell }>();

export function dispatchStandaloneOutline(host: HTMLElement | null, request: LiveRequest) {
  const active = host && replayOwners.get(host);
  if (!active || active.id !== request.id || active.signal !== request.signal || request.signal?.aborted) {
    throw new Error("The outline replay is outside its active isolated scene");
  }
  return performOutlineReplay(request, active.shell);
}

function frame(element: HTMLElement): Frame | null {
  if (!element.isConnected || !element.getClientRects().length) return null;
  const bounds = element.getBoundingClientRect();
  let x = Math.max(0, bounds.left), y = Math.max(0, bounds.top);
  let right = Math.min(innerWidth, bounds.right), bottom = Math.min(innerHeight, bounds.bottom);
  for (let parent = element.parentElement; parent; parent = parent.parentElement) {
    const style = getComputedStyle(parent), rect = parent.getBoundingClientRect();
    if (style.visibility !== "visible" || style.display === "none" || Number(style.opacity) === 0) return null;
    if (/hidden|clip|auto|scroll/.test(style.overflowX)) { x = Math.max(x, rect.left); right = Math.min(right, rect.right); }
    if (/hidden|clip|auto|scroll/.test(style.overflowY)) { y = Math.max(y, rect.top); bottom = Math.min(bottom, rect.bottom); }
  }
  return right > x && bottom > y ? { x, y, width: right - x, height: bottom - y } : null;
}

function positiveInteger(value: string, name: string, max: number) {
  if (!/^[1-9]\d*$/.test(value) || Number(value) > max) throw new Error("Invalid " + name);
  return Number(value);
}

const viewKeys = new Set(["scene", "appearance", "sheet", "select", "focus", "zoom", "minimap"]);
const replayKeys = ["actions", "workspaceActions", "documentActions"] as const;

export async function prepareStandaloneScene(owner: ShellOwner, request: LiveRequest): Promise<LiveResult> {
  const host = owner.host();
  if (!host || preparing.has(host)) throw new Error("The standalone document workspace is busy");
  const scene = request.args.scene ?? "map", appearance = request.args.appearance ?? "light";
  if (appearance !== "light" && appearance !== "dark") throw new Error("Appearance must be light or dark");
  const viewArgs: Record<string, string> = {};
  for (const [key, value] of Object.entries(request.args)) {
    if (viewKeys.has(key)) viewArgs[key] = value;
    else if (!["width", "height", "scale", "benchmarkRender", "benchmarkLayout", "actionsJSON", "workspaceActionsJSON", "documentActionsJSON"].includes(key)) {
      throw new Error("Unknown standalone snapshot argument: " + key);
    }
  }
  const { width, height, scale, benchmarkRender, benchmarkLayout, documentActionsJSON } = request.args;
  const w = width === undefined ? undefined : positiveInteger(width, "width", 4096);
  const h = height === undefined ? undefined : positiveInteger(height, "height", 2160);
  const s = scale === undefined ? 1 : positiveInteger(scale, "scale", 3);
  if ((w !== undefined && w < 1010) || (h !== undefined && h < (scene === "gallery" ? 560 : 604)) ||
      (w ?? innerWidth) * (h ?? innerHeight) * s * s > 60_000_000) throw new Error("Invalid snapshot viewport or pixel budget");
  if (documentActionsJSON !== undefined && (scene === "gallery" || request.args.actionsJSON !== undefined || request.args.workspaceActionsJSON !== undefined)) {
    throw new Error("Document actions require a document shell and cannot be combined with other action scripts");
  }
  const renderCount = benchmarkRender === undefined ? 0 : positiveInteger(benchmarkRender, "benchmarkRender", 240);
  const layoutCount = benchmarkLayout === undefined ? 0 : positiveInteger(benchmarkLayout, "benchmarkLayout", 240);
  const check = () => {
    if (!host.isConnected || owner.host() !== host || request.signal?.aborted) throw new Error("The standalone scene changed or expired");
  };
  async function dispatch(command: string, args: Record<string, string> = {}) {
    check();
    const response = await dispatchLiveCommand({ ...request, command, args });
    check();
    return response;
  }
  async function show(page: "home" | "documents") {
    check();
    await owner.commit();
    check();
    await owner.show(page, scene, appearance as "light" | "dark");
    await waitForLiveValue(() => host!.dataset.shellPage === page &&
      host!.querySelector(page === "home" ? ".workbook-home-page" : ".workbook-editor:not([hidden]) .mm-workspace")?.getClientRects().length || null, request.signal);
    check();
  }
  preparing.add(host);
  try {
    await waitForLiveValue(() => (w === undefined || innerWidth === w) && (h === undefined || innerHeight === h) || null, request.signal);
    await show("documents");
    let child = await dispatch("mind.editor-snapshot-scene", { ...viewArgs, scene: scene === "home" || scene === "documents" ? "documents" : scene });
    if (scene === "home") await show("home");
    const replay: LiveResult = {};
    const requestedScripts = replayKeys.filter((key) => request.args[key + "JSON"] !== undefined);
    if (requestedScripts.length) {
      const shell: ReplayShell = { dispatch, home: () => show("home"), resume: () => show("documents"),
        commit: owner.commit, save: owner.save, status: owner.status, workbook: owner.workbook, prepareOutlineJSON: owner.prepareOutlineJSON,
        host: () => host, documentAction: owner.documentAction };
      replayOwners.set(host, { id: request.id, signal: request.signal, shell });
      Object.assign(replay, await runStandaloneReplay(request, shell));
      check();
      for (const key of requestedScripts) {
        const report = replay[key] as { steps?: unknown[]; stepCount?: number } | undefined;
        const expected = readReplaySteps(request.args[key + "JSON"], Number.MAX_SAFE_INTEGER).length;
        if (!Array.isArray(report?.steps) || report.stepCount !== report.steps.length || report.steps.length !== expected) {
          throw new Error("Missing or incomplete replay receipt: " + key);
        }
      }
    }
    const isHome = host.dataset.shellPage === "home";
    if (requestedScripts.length && !isHome) child = await dispatch("mind.editor-scene-geometry", { scene: scene === "home" ? "documents" : scene, appearance });
    const measured: LiveResult = {};
    for (const [kind, count] of [["render", renderCount], ["layout", layoutCount]] as const) {
      if (!count) continue;
      const args: Record<string, string> = { samples: String(count) };
      if (kind === "render") {
        const canvas = host.querySelector<HTMLCanvasElement>(".workbook-editor:not([hidden]) canvas.gs-canvas")?.getBoundingClientRect();
        if (!canvas?.width || !canvas.height) throw new Error("An active painted map canvas is required for the render benchmark");
        const observed = owner.status(), zoom = observed.zoom;
        if (typeof zoom !== "number" || !Number.isFinite(zoom) || zoom <= 0) throw new Error("No measured editor zoom is available");
        Object.assign(args, { width: String(canvas.width), height: String(canvas.height), zoom: String(zoom), motion: "false" });
      }
      const report = await dispatch("mind.bench-" + kind, args);
      const values = report.milliseconds;
      if (!Array.isArray(values) || values.length !== count || values.some(ms => typeof ms !== "number" || !Number.isFinite(ms) || ms < 0)) {
        throw new Error("Missing or invalid " + kind + " benchmark samples");
      }
      measured[kind + "SamplesMs"] = values;
    }
    const geometry = child.geometry as { namedElements: Frames; topics: Frames; images: Frames; annotations: Frames } | undefined;
    if (!geometry) throw new Error("The editor has not produced scene geometry");
    const namedElements = isHome ? {} as Frames : { ...geometry.namedElements };
    for (const el of host.querySelectorAll<HTMLElement>("[data-shell-element],.workbook-home-page [data-scene-element]")) {
      const bounds = frame(el), key = el.dataset.shellElement ?? el.dataset.sceneElement;
      if (bounds && key) namedElements[key] = bounds;
    }
    if (isHome) {
      if (!namedElements["gallery.grid"] || !namedElements["documents.tabs"]) throw new Error("The document home page has not mounted");
    } else if (scene === "documents" && !namedElements["documents.content"]) {
      throw new Error("The active document has not mounted");
    }
    check();
    if ((w !== undefined && innerWidth !== w) || (h !== undefined && innerHeight !== h)) throw new Error("The viewport changed during capture");
    const issues = Array.isArray(child.issues) ? [...child.issues] : [];
    for (const [id, rect] of Object.entries(namedElements)) {
      if (![rect.x, rect.y, rect.width, rect.height].every(Number.isFinite) || rect.width <= 0 || rect.height <= 0) {
        throw new Error("Invalid measured geometry for " + id);
      }
    }
    const observed = owner.status();
    return {
      ...child, ...observed, ...(isHome && !observed.documentCount && {sheetID:null,sheet:null,activeSheetID:null,topicCount:0,selection:[],selectedNodeIDs:[],focusID:null}), ...measured, ...replay, scene, appearance, home: isHome, pointWidth: innerWidth, pointHeight: innerHeight, issues,
      geometry: {
        coordinateSpace: "top-left logical points", namedElements,
        elements: Object.entries(namedElements).map(([id, rect]) => ({ id, ...rect })),
        topics: isHome ? {} : geometry.topics, images: isHome ? {} : geometry.images,
        annotations: isHome ? {} : geometry.annotations,
      },
    };
  } finally { replayOwners.delete(host); preparing.delete(host); }
}
