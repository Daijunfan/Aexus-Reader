import { useLayoutEffect, useRef } from "react";
import type { Point } from "./GraphSurfaceGeometry";

export interface GraphDragMotionOptions {
  sheetId: string;
  active: boolean;
  point: Point | null;
  viewport: { width: number; height: number };
  canAct(): boolean;
  /** Positive values increase the camera's screen-space translation. */
  pan(dx: number, dy: number): void;
  /** A collapsed child-drop target already validated by the canvas. */
  collapsedTarget: string | null;
  expand(id: string): void;
}

// Native CanvasTokens.Interaction and CanvasTokens.Motion.
const AUTO_PAN_EDGE_MARGIN = 36;
const AUTO_PAN_MAX_SPEED = 840;
const AUTO_PAN_MAX_ELAPSED_SECONDS = 0.05;
const HOVER_DWELL_MS = 450;

interface Dwell {
  timer: number;
  sheetId: string;
  target: string;
}

interface DragMotionState {
  mounted: boolean;
  sheetId: string;
  frame: number | null;
  lastTimestamp: number | null;
  dwell: Dwell | null;
  expanded: Set<string>;
}

function stopPan(state: DragMotionState): void {
  if (state.frame !== null) cancelAnimationFrame(state.frame);
  state.frame = null;
  state.lastTimestamp = null;
}

function stopDwell(state: DragMotionState): void {
  const pending = state.dwell;
  state.dwell = null;
  if (pending) clearTimeout(pending.timer);
}

function hasPosition(options: GraphDragMotionOptions): boolean {
  const { point, viewport } = options;
  return !!point && Number.isFinite(point.x) && Number.isFinite(point.y)
    && Number.isFinite(viewport.width) && Number.isFinite(viewport.height)
    && viewport.width > 0 && viewport.height > 0;
}

function edgeSpeed(position: number, extent: number): number {
  if (position < AUTO_PAN_EDGE_MARGIN) {
    return AUTO_PAN_MAX_SPEED * (1 - Math.max(0, position) / AUTO_PAN_EDGE_MARGIN);
  }
  if (position > extent - AUTO_PAN_EDGE_MARGIN) {
    return -AUTO_PAN_MAX_SPEED * (1 - Math.max(0, extent - position) / AUTO_PAN_EDGE_MARGIN);
  }
  return 0;
}

function panVelocity(options: GraphDragMotionOptions): Point | null {
  const point = options.point;
  if (!point || !hasPosition(options)) return null;
  const x = edgeSpeed(point.x, options.viewport.width), y = edgeSpeed(point.y, options.viewport.height);
  return x || y ? { x, y } : null;
}

/** Drag-only scheduling; canvas painting remains owned by GraphSurfaceRenderer. */
export function useGraphDragMotion(options: GraphDragMotionOptions): void {
  const latest = useRef(options);
  const runtime = useRef<DragMotionState | null>(null);
  if (!runtime.current) {
    runtime.current = {
      mounted: false, sheetId: options.sheetId, frame: null, lastTimestamp: null,
      dwell: null, expanded: new Set(),
    };
  }
  const state = runtime.current;

  function canContinue(): boolean {
    const current = latest.current;
    return state.mounted && current.active && current.sheetId === state.sheetId
      && hasPosition(current) && current.canAct();
  }

  function requestPanFrame(): void {
    if (!canContinue()) { stopPan(state); stopDwell(state); return; }
    if (!panVelocity(latest.current)) { stopPan(state); return; }
    if (state.frame !== null) return;
    if (state.lastTimestamp === null) state.lastTimestamp = performance.now();
    const requested = requestAnimationFrame(timestamp => {
      if (state.frame !== requested) return;
      state.frame = null;
      if (!canContinue()) { stopPan(state); stopDwell(state); return; }
      const current = latest.current, velocity = panVelocity(current);
      if (!velocity) { stopPan(state); return; }
      const elapsed = Math.min(AUTO_PAN_MAX_ELAPSED_SECONDS,
        Math.max(0, (timestamp - (state.lastTimestamp ?? timestamp)) / 1000));
      state.lastTimestamp = timestamp;
      if (elapsed > 0) current.pan(velocity.x * elapsed, velocity.y * elapsed);
      // A synchronous pan callback may have ended the gesture or changed sheets.
      requestPanFrame();
    });
    state.frame = requested;
  }

  function updateDwell(): void {
    const current = latest.current, target = current.collapsedTarget;
    if (!target || state.expanded.has(target)) { stopDwell(state); return; }
    const existing = state.dwell;
    if (existing?.target === target && existing.sheetId === current.sheetId) return;
    stopDwell(state);
    const pending: Dwell = { timer: 0, sheetId: current.sheetId, target };
    state.dwell = pending;
    pending.timer = window.setTimeout(() => {
      if (state.dwell !== pending) return;
      state.dwell = null;
      const next = latest.current;
      if (!canContinue() || next.sheetId !== pending.sheetId
        || next.collapsedTarget !== target || state.expanded.has(target)) return;
      // Mark before invoking the callback: a synchronous commit must not retoggle it.
      state.expanded.add(target);
      next.expand(target);
    }, HOVER_DWELL_MS);
  }

  useLayoutEffect(() => {
    latest.current = options;
    state.mounted = true;
    if (state.sheetId !== options.sheetId || !options.active) {
      stopPan(state);
      stopDwell(state);
      state.expanded.clear();
      state.sheetId = options.sheetId;
    }
    if (!canContinue()) { stopPan(state); stopDwell(state); return; }
    requestPanFrame();
    updateDwell();
  });

  useLayoutEffect(() => () => {
    state.mounted = false;
    stopPan(state);
    stopDwell(state);
    state.expanded.clear();
  }, []);
}
