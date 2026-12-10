import { useLayoutEffect, useRef } from "react";
import { api } from "../../api/tauri";
import { useLiveCommands, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";
import type { SheetLayout, Workbook } from "../../types/aexus";
import type { GraphCameraHandle } from "./GraphSurface";
import { layoutResourcesForSheet } from "./MapLayoutResources";
import { readLayoutHostColors } from "./GraphSurfacePalette";

interface BenchOwner {
  host: () => HTMLElement | null;
  book: () => Workbook;
  active: () => {sheetId:string};
  camera: () => GraphCameraHandle | null;
  dark: boolean;
  appearanceKey: string;
  studySetId?: string;
}

function integer(raw: string | undefined, name: string, min: number, max: number, fallback?: number) {
  if (raw === undefined && fallback !== undefined) return fallback;
  if (typeof raw !== "string" || !/^\d+$/.test(raw.trim())) throw new Error(name + " must be an integer");
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < min || value > max) throw new Error(name + " is outside the allowed range " + min + "…" + max);
  return value;
}

function positive(raw: string | undefined, name: string, fallback: number) {
  if (raw === undefined) return fallback;
  if (!/^[+]?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?$/i.test(raw.trim())) throw new Error(name + " must be a finite positive number");
  const value = Number(raw);
  if (!Number.isFinite(value) || value <= 0) throw new Error(name + " must be a finite positive number");
  return value;
}

function renderOptions(req: LiveRequest, samples: number) {
  function flag(name:string) {
    const raw=req.args[name]?.trim().toLowerCase()??"false";
    if (!["true","false","1","0"].includes(raw)) throw new Error(name+" must be true or false");
    return raw==="true"||raw==="1";
  }
  return {
    width: positive(req.args.width,"width",1320),
    height: positive(req.args.height,"height",840),
    zoom: positive(req.args.zoom,"zoom",0.75),
    motion:flag("motion"),preferDenseViewport:flag("preferDenseViewport"),
    offset: integer(req.args.offset,"offset",0,Number.MAX_SAFE_INTEGER - (samples - 1),0),
  };
}

function statistics(milliseconds: readonly number[], samples: number) {
  if (milliseconds.length !== samples || milliseconds.some(value => !Number.isFinite(value) || value < 0)) {
    throw new Error("The benchmark returned incomplete or invalid timings");
  }
  const sorted = [...milliseconds].sort((a,b) => a-b);
  // Same nearest-rank percentile used by MindMapOffscreenBenchmark.swift.
  const percentile = (fraction:number) => sorted[Math.ceil(sorted.length * fraction) - 1];
  return {
    meanMs:milliseconds.reduce((sum,ms) => sum+ms,0) / samples,
    p50Ms:percentile(.50), p95Ms:percentile(.95), p99Ms:percentile(.99), maxMs:sorted[sorted.length-1],
  };
}

function visibleCanvas(host: HTMLElement | null) {
  const canvas = host?.querySelector<HTMLCanvasElement>("canvas.gs-canvas");
  if (!host?.isConnected || !canvas?.isConnected) throw new Error("No mounted map canvas is available");
  const rect = canvas.getBoundingClientRect();
  if (rect.width <= 0 || rect.height <= 0 || getComputedStyle(canvas).visibility !== "visible") throw new Error("The map canvas is not visible");
  return canvas;
}

function observedLayout(layout: SheetLayout) {
  return {
    skeleton:layout.skeleton, topicCount:layout.topicCount, visibleNodeCount:layout.nodes.length,
    edgeCount:layout.edges.length, relationshipCount:layout.relationships.length,
    boundaryCount:layout.boundaries.length, summaryCount:layout.summaries.length,
    bounds:{minX:layout.boundsMinX, minY:layout.boundsMinY, maxX:layout.boundsMaxX, maxY:layout.boundsMaxY},
  };
}

export function useMapBenchCommands(owner: BenchOwner) {
  const current = useRef(owner);
  const running = useRef<{controller:AbortController; verify:()=>void} | null>(null);
  useLayoutEffect(() => {
    current.current = owner;
    const active = running.current;
    if (active) {
      try { active.verify(); } catch { active.controller.abort(); }
    }
  });
  useLayoutEffect(() => () => { running.current?.controller.abort(); },[]);

  async function run(request: LiveRequest, render: boolean): Promise<LiveResult> {
    if (running.current) throw new Error("Another map benchmark is in progress");
    if (!useAexusStore.getState().headlessHost) throw new Error("Map benchmarks require an isolated headless host");
    if (request.signal?.aborted) throw new Error("Map benchmark expired");
    const allowed = render ? ["samples","width","height","zoom","motion","offset","preferDenseViewport","studySetID"] : ["samples","studySetID"];
    for (const key of Object.keys(request.args)) if (!allowed.includes(key)) throw new Error("Unexpected map benchmark argument: " + key);
    const samples = integer(request.args.samples,"samples",1,240);
    const options = render ? renderOptions(request,samples) : null;
    const initial = current.current, element = initial.host(), canvas = visibleCanvas(element);
    const book = initial.book(), sheet = book.sheets.find(candidate => candidate.id === initial.active().sheetId);
    if (!sheet) throw new Error("The active workbook has no matching sheet");
    const camera = initial.camera();
    if (!camera) throw new Error("The map canvas has not finished its first layout");
    for (const id of [request.studySetID,request.args.studySetID]) {
      if (id != null && id !== initial.studySetId) throw new Error("Benchmark study does not match the active isolated workspace");
    }
    const controller = new AbortController();
    function verify() {
      if (controller.signal.aborted || request.signal?.aborted) throw new Error("Map benchmark cancelled or its workspace changed");
      const model = current.current;
      if (!useAexusStore.getState().headlessHost || model.host() !== element || model.studySetId !== initial.studySetId ||
          model.book() !== book || model.active().sheetId !== sheet!.id || model.dark !== initial.dark || model.appearanceKey !== initial.appearanceKey ||
          !model.camera() || visibleCanvas(element) !== canvas) {
        throw new Error("Map workspace, active sheet or canvas changed during measurement");
      }
    }
    const cancel = () => controller.abort();
    request.signal?.addEventListener("abort",cancel,{once:true});
    running.current = {controller,verify};
    try {
      verify();
      const identity = {activeSheetID:sheet.id,studySetID:initial.studySetId ?? null};
      if (options) {
        const report = await camera.benchmarkRender(samples,controller.signal,options);
        verify();
        return {...report,...statistics(report.milliseconds,samples),...identity,kind:"render"};
      }
      const milliseconds:number[] = [];
      const resources = layoutResourcesForSheet(sheet,book.resources);
      const {hostPaper,hostInk} = readLayoutHostColors(element);
      let last:SheetLayout | undefined;
      for (let i=0;i<samples;i++) {
        verify();
        const start = performance.now();
        const layout = await api.computeMindmapLayout(sheet,initial.dark,resources,hostPaper,hostInk);
        milliseconds.push(performance.now() - start);
        verify();
        if (layout.sheetId !== sheet.id || !layout.nodes.some(node => node.id === sheet.root.id)) {
          throw new Error("The layout service did not return geometry for the requested sheet and root");
        }
        last = layout;
      }
      if (!last) throw new Error("No layout was measured");
      return {...identity,kind:"layout",samples,milliseconds,...statistics(milliseconds,samples),...observedLayout(last)};
    } finally {
      request.signal?.removeEventListener("abort",cancel);
      running.current = null;
    }
  }
  useLiveCommands(request => {
    if (request.command !== "mind.bench-render" && request.command !== "mind.bench-layout") return undefined;
    return run(request,request.command === "mind.bench-render");
  });
}
