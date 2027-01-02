import { memo, useEffect, useLayoutEffect, useRef, useState, type CSSProperties } from "react";
import type { LayoutNode } from "../../types/aexus";
import type { Box, Camera, Point } from "./GraphSurfaceGeometry";

interface GraphSurfaceMinimapProps {
  nodes: readonly LayoutNode[];
  bounds: Box;
  view: Camera;
  usable: number;
  height: number;
  paper: string;
  accent: string;
  style?: CSSProperties;
  ariaLabel: string;
  onNavigate: (worldPoint: Point) => void;
}

const PAD = 6;

function computeTransform(cssW: number, cssH: number, bounds: Box) {
  const innerW = Math.max(1, cssW - PAD * 2);
  const innerH = Math.max(1, cssH - PAD * 2);
  const scale = Math.min(innerW / bounds.width, innerH / bounds.height);
  const ox = PAD + (innerW - bounds.width * scale) / 2 - bounds.x * scale;
  const oy = PAD + (innerH - bounds.height * scale) / 2 - bounds.y * scale;
  return { scale, ox, oy };
}

export const GraphSurfaceMinimap = memo(function GraphSurfaceMinimap({
  nodes, bounds, view, usable, height, paper, accent, style, ariaLabel, onNavigate,
}: GraphSurfaceMinimapProps) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const staticLayerRef = useRef<HTMLCanvasElement | null>(null);
  const [metrics, setMetrics] = useState({ cssW: 0, cssH: 0, dpr: 1 });

  useLayoutEffect(() => {
    const el = canvasRef.current;
    if (!el) return;
    let dprQuery: MediaQueryList | null = null;
    const measure = () => {
      const rect = el.getBoundingClientRect();
      const next = {
        cssW: Math.max(1, Math.round(rect.width)),
        cssH: Math.max(1, Math.round(rect.height)),
        dpr: window.devicePixelRatio || 1,
      };
      setMetrics(prev => (prev.cssW === next.cssW && prev.cssH === next.cssH && prev.dpr === next.dpr ? prev : next));
    };
    const watchDpr = () => {
      dprQuery?.removeEventListener("change", onDprChange);
      dprQuery = window.matchMedia(`(resolution: ${window.devicePixelRatio || 1}dppx)`);
      dprQuery.addEventListener("change", onDprChange);
    };
    const onDprChange = () => {
      measure();
      watchDpr();
    };
    measure();
    watchDpr();
    const ro = typeof ResizeObserver === "function" ? new ResizeObserver(measure) : null;
    ro?.observe(el);
    window.addEventListener("resize", measure);
    return () => {
      dprQuery?.removeEventListener("change", onDprChange);
      ro?.disconnect();
      window.removeEventListener("resize", measure);
    };
  }, []);

  useEffect(() => () => {
    if (staticLayerRef.current) {
      staticLayerRef.current.width = 0;
      staticLayerRef.current.height = 0;
      staticLayerRef.current = null;
    }
  }, []);

  // Cache the static node layer offscreen; pan/zoom only blits + draws 1 viewport rect.
  useLayoutEffect(() => {
    if (metrics.cssW <= 0 || metrics.cssH <= 0 || bounds.width <= 0 || bounds.height <= 0) return;
    const { cssW, cssH, dpr } = metrics;
    const pxW = Math.max(1, Math.round(cssW * dpr));
    const pxH = Math.max(1, Math.round(cssH * dpr));
    let offscreen = staticLayerRef.current;
    if (!offscreen) {
      offscreen = document.createElement("canvas");
      staticLayerRef.current = offscreen;
    }
    if (offscreen.width !== pxW) offscreen.width = pxW;
    if (offscreen.height !== pxH) offscreen.height = pxH;
    const ctx = offscreen.getContext("2d");
    if (!ctx) return;

    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.fillStyle = paper;
    ctx.fillRect(0, 0, cssW, cssH);

    const { scale, ox, oy } = computeTransform(cssW, cssH, bounds);
    ctx.save();
    ctx.translate(ox, oy);
    ctx.scale(scale, scale);
    const lw = Math.max(1 / scale, 1);
    for (const node of nodes) {
      ctx.fillStyle = node.effectiveFill;
      ctx.strokeStyle = node.effectiveBorder;
      ctx.lineWidth = lw;
      ctx.beginPath();
      ctx.roundRect(node.x, node.y, node.width, node.height, Math.min(5, node.width / 3, node.height / 3));
      ctx.fill();
      ctx.stroke();
    }
    ctx.restore();
  }, [nodes, bounds, paper, metrics]);

  useLayoutEffect(() => {
    const el = canvasRef.current;
    const offscreen = staticLayerRef.current;
    if (!el || !offscreen || metrics.cssW <= 0 || metrics.cssH <= 0 || bounds.width <= 0 || bounds.height <= 0) return;
    const { cssW, cssH, dpr } = metrics;
    const pxW = Math.max(1, Math.round(cssW * dpr));
    const pxH = Math.max(1, Math.round(cssH * dpr));
    if (el.width !== pxW) el.width = pxW;
    if (el.height !== pxH) el.height = pxH;
    const ctx = el.getContext("2d");
    if (!ctx) return;

    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.drawImage(offscreen, 0, 0);

    const { scale, ox, oy } = computeTransform(cssW, cssH, bounds);
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.save();
    ctx.translate(ox, oy);
    ctx.scale(scale, scale);
    const vx = -view.x / view.scale;
    const vy = -view.y / view.scale;
    const vw = usable / view.scale;
    const vh = height / view.scale;
    ctx.fillStyle = accent;
    ctx.globalAlpha = 0.16;
    ctx.fillRect(vx, vy, vw, vh);
    ctx.globalAlpha = 0.92;
    ctx.strokeStyle = accent;
    ctx.lineWidth = 1.4 / scale;
    ctx.strokeRect(vx, vy, vw, vh);
    ctx.restore();
  }, [nodes, bounds, paper, metrics, view, usable, height, accent]);

  return (
    <canvas
      ref={canvasRef}
      className="gs-minimap"
      style={{ ...style, background: paper }}
      role="img"
      aria-label={ariaLabel}
      onPointerDown={e => {
        const el = e.currentTarget;
        const rect = el.getBoundingClientRect();
        if (rect.width <= 0 || rect.height <= 0 || bounds.width <= 0 || bounds.height <= 0) return;
        const { scale, ox, oy } = computeTransform(rect.width, rect.height, bounds);
        const lx = e.clientX - rect.left;
        const ly = e.clientY - rect.top;
        onNavigate({ x: (lx - ox) / scale, y: (ly - oy) / scale });
      }}
    />
  );
});
