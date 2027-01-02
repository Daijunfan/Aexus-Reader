import { memo, useLayoutEffect, useRef, type CSSProperties } from "react";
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

export const GraphSurfaceMinimap = memo(function GraphSurfaceMinimap({
  nodes, bounds, view, usable, height, paper, accent, style, ariaLabel, onNavigate,
}: GraphSurfaceMinimapProps) {
  const canvasRef = useRef<HTMLCanvasElement>(null);

  useLayoutEffect(() => {
    const el = canvasRef.current;
    if (!el || bounds.width <= 0 || bounds.height <= 0) return;
    const rect = el.getBoundingClientRect();
    const cssW = Math.max(1, Math.round(rect.width));
    const cssH = Math.max(1, Math.round(rect.height));
    const dpr = window.devicePixelRatio || 1;
    const pxW = Math.max(1, Math.round(cssW * dpr));
    const pxH = Math.max(1, Math.round(cssH * dpr));
    if (el.width !== pxW) el.width = pxW;
    if (el.height !== pxH) el.height = pxH;
    const ctx = el.getContext("2d");
    if (!ctx) return;

    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.fillStyle = paper;
    ctx.fillRect(0, 0, cssW, cssH);

    const pad = 6;
    const innerW = Math.max(1, cssW - pad * 2);
    const innerH = Math.max(1, cssH - pad * 2);
    const scale = Math.min(innerW / bounds.width, innerH / bounds.height);
    const ox = pad + (innerW - bounds.width * scale) / 2 - bounds.x * scale;
    const oy = pad + (innerH - bounds.height * scale) / 2 - bounds.y * scale;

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
  }, [nodes, bounds, view, usable, height, paper, accent]);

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
        const pad = 6;
        const innerW = Math.max(1, rect.width - pad * 2);
        const innerH = Math.max(1, rect.height - pad * 2);
        const scale = Math.min(innerW / bounds.width, innerH / bounds.height);
        const ox = pad + (innerW - bounds.width * scale) / 2 - bounds.x * scale;
        const oy = pad + (innerH - bounds.height * scale) / 2 - bounds.y * scale;
        const lx = e.clientX - rect.left;
        const ly = e.clientY - rect.top;
        onNavigate({ x: (lx - ox) / scale, y: (ly - oy) / scale });
      }}
    />
  );
});
