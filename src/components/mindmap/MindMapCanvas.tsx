import React, { useEffect, useRef, useState } from "react";
import { ChevronDown, Crosshair, Map as MapIcon, Maximize2, Minus, Plus } from "lucide-react";
import type { LayoutNode, Sheet, SheetLayout } from "../../types/aexus";

interface Props {
  sheet: Sheet;
  layout: SheetLayout | null;
  selectedTopicId: string | null;
  isDark: boolean;
  showGrid?: boolean;
  onSelectTopic: (id: string | null) => void;
  onRenameTopic: (id: string, newTitle: string) => void;
  onToggleCollapse: (id: string) => void;
  onJumpSource?: (topicId: string) => void;
  onReparentTopic?: (topicId: string, newParentId: string) => void;
  onAddChild?: () => void;
  onAddSibling?: () => void;
  onDeleteTopic?: () => void;
  onAddBoundary?: () => void;
  onAddSummary?: () => void;
  onAddRelationship?: () => void;
  canvasRefOut?: React.MutableRefObject<HTMLCanvasElement | null>;
}

export const MindMapCanvas: React.FC<Props> = ({
  sheet,
  layout,
  selectedTopicId,
  isDark,
  showGrid = false,
  onSelectTopic,
  onRenameTopic,
  onToggleCollapse,
  onJumpSource,
  onReparentTopic,
  onAddChild,
  onAddSibling,
  onDeleteTopic,
  onAddBoundary,
  onAddSummary,
  onAddRelationship,
  canvasRefOut,
}) => {
  const containerRef = useRef<HTMLDivElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const [zoom, setZoom] = useState(1.0);
  const [pan, setPan] = useState({ x: 0, y: 0 });
  const [editingId, setEditingId] = useState<string | null>(null);
  const [editText, setEditText] = useState("");
  const [showMinimap, setShowMinimap] = useState(false);
  const [showZoomMenu, setShowZoomMenu] = useState(false);
  const [ctxMenu, setCtxMenu] = useState<{ x: number; y: number; nodeId: string | null } | null>(null);
  const [dragState, setDragState] = useState<{
    kind: "pan" | "node";
    startX: number;
    startY: number;
    origPanX: number;
    origPanY: number;
    nodeId?: string;
    curWorldX?: number;
    curWorldY?: number;
    moved?: boolean;
  } | null>(null);
  const [hoveredId, setHoveredId] = useState<string | null>(null);
  const pendingFitRef = useRef<boolean>(true);
  const lastWidthRef = useRef<number>(0);

  useEffect(() => {
    if (canvasRefOut) canvasRefOut.current = canvasRef.current;
  });

  // Fit canvas to viewport on first load, sheet/skeleton switch, or major pane resize (e.g. Live Code toggle)
  const fitToView = () => {
    if (!layout || !containerRef.current) return;
    const rect = containerRef.current.getBoundingClientRect();
    const w = rect.width || 600;
    const h = rect.height || 500;
    const bw = Math.max(240, layout.boundsMaxX - layout.boundsMinX);
    const bh = Math.max(180, layout.boundsMaxY - layout.boundsMinY);
    const nextZoom = Math.max(0.35, Math.min(1.25, Math.min((w - 64) / bw, (h - 90) / bh)));
    const cx = (layout.boundsMinX + layout.boundsMaxX) / 2;
    const cy = (layout.boundsMinY + layout.boundsMaxY) / 2;
    setZoom(nextZoom);
    setPan({ x: w / 2 - cx * nextZoom, y: h / 2 - cy * nextZoom });
    lastWidthRef.current = w;
  };

  useEffect(() => {
    pendingFitRef.current = true;
  }, [sheet.id, sheet.skeleton]);

  useEffect(() => {
    if (!layout || !containerRef.current) return;
    const curW = containerRef.current.getBoundingClientRect().width || 0;
    const majorResize = lastWidthRef.current > 0 && Math.abs(curW - lastWidthRef.current) > 100;
    if (pendingFitRef.current || majorResize) {
      pendingFitRef.current = false;
      fitToView();
    }
  }, [layout]);

  const screenToWorld = (clientX: number, clientY: number) => {
    const rect = canvasRef.current?.getBoundingClientRect();
    if (!rect) return { x: 0, y: 0 };
    const sx = clientX - rect.left;
    const sy = clientY - rect.top;
    return { x: (sx - pan.x) / zoom, y: (sy - pan.y) / zoom };
  };

  const hitTestNode = (wx: number, wy: number): LayoutNode | null => {
    if (!layout) return null;
    for (let i = layout.nodes.length - 1; i >= 0; i--) {
      const n = layout.nodes[i];
      if (wx >= n.x && wx <= n.x + n.width && wy >= n.y && wy <= n.y + n.height) {
        return n;
      }
    }
    return null;
  };

  const hitTestCollapseBtn = (wx: number, wy: number): LayoutNode | null => {
    if (!layout) return null;
    for (const n of layout.nodes) {
      if (n.childCount === 0) continue;
      const bx = n.depth === 0 ? n.x + n.width / 2 : n.side < 0 ? n.x - 10 : n.x + n.width + 10;
      const by = n.depth === 0 ? n.y + n.height + 10 : n.y + n.height / 2;
      if (Math.hypot(wx - bx, wy - by) <= 10) return n;
    }
    return null;
  };

  // Pure Canvas 2D High-FPS Render Pipeline
  useEffect(() => {
    const canvas = canvasRef.current;
    const container = containerRef.current;
    if (!canvas || !container) return;

    let rafId = 0;
    const draw = () => {
      const rect = container.getBoundingClientRect();
      const dpr = window.devicePixelRatio || 1;
      const cw = Math.max(1, Math.floor(rect.width));
      const ch = Math.max(1, Math.floor(rect.height));
      if (canvas.width !== Math.floor(cw * dpr) || canvas.height !== Math.floor(ch * dpr)) {
        canvas.width = Math.floor(cw * dpr);
        canvas.height = Math.floor(ch * dpr);
        canvas.style.width = `${cw}px`;
        canvas.style.height = `${ch}px`;
      }
      const ctx = canvas.getContext("2d");
      if (!ctx) return;

      ctx.save();
      ctx.scale(dpr, dpr);

      // Background
      const bgStyle = getComputedStyle(document.documentElement)
        .getPropertyValue("--mindmap-bg")
        .trim();
      ctx.fillStyle = bgStyle || (isDark ? "#212121" : "#F2F2F2");
      ctx.fillRect(0, 0, cw, ch);

      // Optional subtle dot grid
      if (showGrid) {
        const step = 24 * zoom;
        if (step >= 10) {
          ctx.fillStyle = isDark ? "rgba(255,255,255,0.09)" : "rgba(0,0,0,0.08)";
          const ox = ((pan.x % step) + step) % step;
          const oy = ((pan.y % step) + step) % step;
          for (let gx = ox; gx < cw; gx += step) {
            for (let gy = oy; gy < ch; gy += step) {
              ctx.fillRect(gx, gy, 1.5, 1.5);
            }
          }
        }
      }

      if (!layout) {
        ctx.restore();
        return;
      }

      ctx.translate(pan.x, pan.y);
      ctx.scale(zoom, zoom);

      // 1. Boundaries (dashed rounded group frames + pill header, matching hero-study-split.png)
      for (const b of layout.boundaries) {
        ctx.save();
        ctx.fillStyle = b.fillColor || "rgba(96,156,235,0.08)";
        ctx.strokeStyle = b.borderColor || "#609CEB";
        ctx.lineWidth = b.borderWidth || 1.4;
        if (b.lineStyle === "dashed") ctx.setLineDash([6, 4]);
        roundRectPath(ctx, b.x, b.y, b.width, b.height, 12);
        ctx.fill();
        ctx.stroke();
        ctx.setLineDash([]);

        // Title pill above top-left border (exact match with AnnotationLayout.swift & hero-study-split.png!)
        if (b.title) {
          ctx.font = '600 12px -apple-system, "PingFang SC", "Segoe UI", sans-serif';
          const tw = ctx.measureText(b.title).width + 14;
          const pillX = b.x + 12;
          const pillY = b.y - 24;
          ctx.shadowColor = isDark ? "rgba(0,0,0,0.25)" : "rgba(0,0,0,0.10)";
          ctx.shadowBlur = 3;
          ctx.shadowOffsetY = 1;
          ctx.fillStyle = b.borderColor || "#6FADE0";
          roundRectPath(ctx, pillX, pillY, tw, 18, 6);
          ctx.fill();
          ctx.shadowColor = "transparent";
          ctx.fillStyle = "#FFFFFF";
          ctx.textBaseline = "middle";
          ctx.fillText(b.title, pillX + 7, pillY + 9.5);
        }
        ctx.restore();
      }

      // 2. Edges (bezier / ortho / tree / brace / fishbone / timeline / matrix)
      for (const e of layout.edges) {
        if (e.points.length < 2) continue;
        ctx.save();
        ctx.strokeStyle = e.color;
        ctx.lineWidth = e.width || 1.8;
        ctx.lineCap = "round";
        ctx.lineJoin = "round";
        if (e.dash === "dashed") ctx.setLineDash([6, 4]);
        else if (e.dash === "dotted") ctx.setLineDash([2, 3]);

        ctx.beginPath();
        if (e.kind === "bezier" && e.points.length === 4) {
          if (e.tapered) {
            const [p0, c1, c2, p3] = e.points;
            const steps = 16;
            const leftPts: { x: number; y: number }[] = [];
            const rightPts: { x: number; y: number }[] = [];
            const wStart = Math.max(4.2, (e.width || 2.0) * 2.4);
            const wEnd = Math.max(1.2, (e.width || 1.8) * 0.75);
            for (let i = 0; i <= steps; i++) {
              const t = i / steps;
              const u = 1 - t;
              const x = u * u * u * p0.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * p3.x;
              const y = u * u * u * p0.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * p3.y;
              const dx = 3 * u * u * (c1.x - p0.x) + 6 * u * t * (c2.x - c1.x) + 3 * t * t * (p3.x - c2.x);
              const dy = 3 * u * u * (c1.y - p0.y) + 6 * u * t * (c2.y - c1.y) + 3 * t * t * (p3.y - c2.y);
              const len = Math.hypot(dx, dy) || 1;
              const nx = -dy / len;
              const ny = dx / len;
              const half = (wStart * (1 - t) + wEnd * t) / 2;
              leftPts.push({ x: x + nx * half, y: y + ny * half });
              rightPts.push({ x: x - nx * half, y: y - ny * half });
            }
            ctx.beginPath();
            ctx.moveTo(leftPts[0].x, leftPts[0].y);
            for (let i = 1; i < leftPts.length; i++) ctx.lineTo(leftPts[i].x, leftPts[i].y);
            for (let i = rightPts.length - 1; i >= 0; i--) ctx.lineTo(rightPts[i].x, rightPts[i].y);
            ctx.closePath();
            ctx.fillStyle = e.color;
            ctx.fill();
            ctx.restore();
            continue;
          }
          ctx.moveTo(e.points[0].x, e.points[0].y);
          ctx.bezierCurveTo(
            e.points[1].x,
            e.points[1].y,
            e.points[2].x,
            e.points[2].y,
            e.points[3].x,
            e.points[3].y
          );
        } else if (e.kind === "brace" && e.points.length >= 2) {
          const p0 = e.points[0];
          const pN = e.points[e.points.length - 1];
          const midX = (p0.x + pN.x) / 2;
          ctx.moveTo(p0.x, p0.y);
          ctx.bezierCurveTo(midX, p0.y, midX, pN.y, pN.x, pN.y);
        } else if (e.kind === "tree" && e.points.length === 3) {
          const [p0, pc, p2] = e.points;
          const r = 8;
          ctx.moveTo(p0.x, p0.y);
          const dirX = p2.x >= pc.x ? 1 : -1;
          ctx.lineTo(pc.x, pc.y - r);
          ctx.quadraticCurveTo(pc.x, pc.y, pc.x + dirX * r, pc.y);
          ctx.lineTo(p2.x, p2.y);
        } else {
          ctx.moveTo(e.points[0].x, e.points[0].y);
          for (let i = 1; i < e.points.length; i++) {
            ctx.lineTo(e.points[i].x, e.points[i].y);
          }
        }
        ctx.stroke();
        ctx.restore();
      }

      // 3. Summaries (curly / square braces)
      for (const s of layout.summaries) {
        ctx.save();
        ctx.strokeStyle = s.lineColor;
        ctx.lineWidth = 1.8;
        const midY = (s.braceY1 + s.braceY2) / 2;
        ctx.beginPath();
        ctx.moveTo(s.braceX, s.braceY1);
        ctx.quadraticCurveTo(s.braceX + 12, s.braceY1, s.braceX + 10, midY - 6);
        ctx.lineTo(s.braceX + 16, midY);
        ctx.lineTo(s.braceX + 10, midY + 6);
        ctx.quadraticCurveTo(s.braceX + 12, s.braceY2, s.braceX, s.braceY2);
        ctx.stroke();

        ctx.fillStyle = isDark ? "#E2E2E2" : "#1C1C1E";
        ctx.font = '600 12px -apple-system, "PingFang SC", "Segoe UI", sans-serif';
        ctx.textBaseline = "middle";
        ctx.fillText(s.title, s.labelX, s.labelY);
        ctx.restore();
      }

      // 4. Cross-node Relationships (curved dashed arrow + pill label)
      for (const r of layout.relationships) {
        ctx.save();
        ctx.strokeStyle = r.lineColor || "#E06C75";
        ctx.lineWidth = r.lineWidth || 1.6;
        if (r.lineStyle !== "solid") ctx.setLineDash([5, 4]);
        ctx.beginPath();
        ctx.moveTo(r.p0.x, r.p0.y);
        ctx.bezierCurveTo(r.c1.x, r.c1.y, r.c2.x, r.c2.y, r.p3.x, r.p3.y);
        ctx.stroke();
        ctx.setLineDash([]);

        // Arrowhead at p3
        const angle = Math.atan2(r.p3.y - r.c2.y, r.p3.x - r.c2.x);
        const arrowLen = 8;
        ctx.fillStyle = r.lineColor || "#E06C75";
        ctx.beginPath();
        ctx.moveTo(r.p3.x, r.p3.y);
        ctx.lineTo(
          r.p3.x - arrowLen * Math.cos(angle - Math.PI / 6),
          r.p3.y - arrowLen * Math.sin(angle - Math.PI / 6)
        );
        ctx.lineTo(
          r.p3.x - arrowLen * Math.cos(angle + Math.PI / 6),
          r.p3.y - arrowLen * Math.sin(angle + Math.PI / 6)
        );
        ctx.closePath();
        ctx.fill();

        if (r.title) {
          // Bezier midpoint at t=0.5
          const mx = 0.125 * r.p0.x + 0.375 * r.c1.x + 0.375 * r.c2.x + 0.125 * r.p3.x;
          const my = 0.125 * r.p0.y + 0.375 * r.c1.y + 0.375 * r.c2.y + 0.125 * r.p3.y;
          ctx.font = '500 11px -apple-system, "PingFang SC", "Segoe UI", sans-serif';
          const tw = ctx.measureText(r.title).width + 16;
          ctx.fillStyle = isDark ? "#2A2A2E" : "#FFFFFF";
          ctx.strokeStyle = r.lineColor || "#E06C75";
          ctx.lineWidth = 1.1;
          roundRectPath(ctx, mx - tw / 2, my - 11, tw, 22, 6);
          ctx.fill();
          ctx.stroke();
          ctx.fillStyle = isDark ? "#ECEEF2" : "#2D3138";
          ctx.textAlign = "center";
          ctx.textBaseline = "middle";
          ctx.fillText(r.title, mx, my);
        }
        ctx.restore();
      }

      // 5. Nodes (12 geometric shapes + labels + source badge + selection halo + collapse dot)
      for (const n of layout.nodes) {
        const isSelected = n.id === selectedTopicId;
        const isHovered = n.id === hoveredId;

        ctx.save();
        ctx.globalAlpha = n.fillOpacity ?? 1.0;

        // Soft elevation shadow (exact MapCanvasTopics.swift:67-78)
        if (n.depth === 0) {
          ctx.shadowColor = isDark ? "rgba(0,0,0,0.34)" : "rgba(0,0,0,0.12)";
          ctx.shadowBlur = 10;
          ctx.shadowOffsetY = 3;
        } else if (n.depth === 1 || isSelected) {
          ctx.shadowColor = isDark ? "rgba(0,0,0,0.24)" : "rgba(0,0,0,0.07)";
          ctx.shadowBlur = 5;
          ctx.shadowOffsetY = 1.5;
        }

        drawNodeShape(ctx, n.shape, n.x, n.y, n.width, n.height);
        ctx.fillStyle = n.effectiveFill;
        if (n.shape !== "underline" && n.shape !== "none") {
          ctx.fill();
        }
        ctx.shadowColor = "transparent";

        ctx.strokeStyle = n.effectiveBorder;
        ctx.lineWidth = n.borderWidth || 1.3;
        if (n.borderDash === "dashed") ctx.setLineDash([5, 3]);
        else if (n.borderDash === "dotted") ctx.setLineDash([2, 2]);
        if (n.shape !== "none") ctx.stroke();
        ctx.setLineDash([]);

        // Selection ring (2pt core + 5.5pt soft outer halo matching CanvasTokens.Selection)
        if (isSelected) {
          ctx.strokeStyle = "rgba(69,143,244,0.18)";
          ctx.lineWidth = 5.5;
          roundRectPath(ctx, n.x - 3, n.y - 3, n.width + 6, n.height + 6, 11);
          ctx.stroke();
          ctx.strokeStyle = "#458FF4";
          ctx.lineWidth = 2.0;
          roundRectPath(ctx, n.x - 2.5, n.y - 2.5, n.width + 5, n.height + 5, 10.5);
          ctx.stroke();
        } else if (isHovered) {
          ctx.strokeStyle = "rgba(69,143,244,0.42)";
          ctx.lineWidth = 1.4;
          roundRectPath(ctx, n.x - 2.5, n.y - 2.5, n.width + 5, n.height + 5, 10.5);
          ctx.stroke();
        }

        // Title text (multi-line wrap)
        const weight = n.bold ? "600" : "400";
        const slant = n.italic ? "italic " : "";
        ctx.font = `${slant}${weight} ${n.fontSize}px -apple-system, "PingFang SC", "Segoe UI", sans-serif`;
        ctx.fillStyle = n.effectiveText;
        ctx.textBaseline = "top";
        const padX = n.depth === 0 ? 18 : 14;
        const maxTextW = n.width - padX * 2 - (n.hasSource ? 20 : 0);
        const lines = wrapCanvasText(ctx, n.title, maxTextW);
        const lineH = n.fontSize * 1.36;
        const hasLabels = n.labels.length > 0;
        const contentH = lines.length * lineH + (hasLabels ? 20 : 0);
        let ty = n.y + (n.height - contentH) / 2;

        ctx.textAlign =
          n.textAlignment === "center" ? "center" : n.textAlignment === "right" ? "right" : "left";
        const tx =
          n.textAlignment === "center"
            ? n.x + n.width / 2
            : n.textAlignment === "right"
            ? n.x + n.width - padX - (n.hasSource ? 20 : 0)
            : n.x + padX;
        for (const line of lines) {
          ctx.fillText(line, tx, ty);
          if (n.strikethrough || n.underline) {
            const lw = ctx.measureText(line).width;
            const lx =
              n.textAlignment === "center"
                ? tx - lw / 2
                : n.textAlignment === "right"
                ? tx - lw
                : tx;
            ctx.strokeStyle = n.effectiveText;
            ctx.lineWidth = 1.2;
            if (n.strikethrough) {
              ctx.beginPath();
              ctx.moveTo(lx, ty + n.fontSize * 0.55);
              ctx.lineTo(lx + lw, ty + n.fontSize * 0.55);
              ctx.stroke();
            }
            if (n.underline) {
              ctx.beginPath();
              ctx.moveTo(lx, ty + n.fontSize * 1.12);
              ctx.lineTo(lx + lw, ty + n.fontSize * 1.12);
              ctx.stroke();
            }
          }
          ty += lineH;
        }

        // Labels pills inside card (exact MapCanvasAnnotations.swift:156-186)
        if (hasLabels) {
          ctx.textAlign = "left";
          ctx.font = '500 10px -apple-system, "PingFang SC", "Segoe UI", sans-serif';
          let lx = n.x + padX;
          const ly = ty + 3;
          for (const lbl of n.labels.slice(0, 4)) {
            const lw = ctx.measureText(lbl).width + 12;
            if (lx + lw > n.x + n.width - 8) break;
            ctx.fillStyle = isDark ? "rgba(255,255,255,0.12)" : "rgba(0,0,0,0.06)";
            roundRectPath(ctx, lx, ly, lw, 16, 4.5);
            ctx.fill();
            ctx.strokeStyle = isDark ? "rgba(255,255,255,0.22)" : "rgba(0,0,0,0.18)";
            ctx.lineWidth = 0.7;
            ctx.stroke();
            ctx.fillStyle = n.effectiveText;
            ctx.fillText(lbl, lx + 6, ly + 3);
            lx += lw + 4;
          }
        }

        // Source PDF jump icon on right side of card
        if (n.hasSource) {
          const ix = n.x + n.width - 18;
          const iy = n.y + 12;
          ctx.strokeStyle = n.effectiveText;
          ctx.globalAlpha = 0.65;
          ctx.lineWidth = 1.1;
          roundRectPath(ctx, ix, iy, 10, 12, 2);
          ctx.stroke();
          ctx.beginPath();
          ctx.moveTo(ix + 2.5, iy + 4);
          ctx.lineTo(ix + 7.5, iy + 4);
          ctx.moveTo(ix + 2.5, iy + 7);
          ctx.lineTo(ix + 7.5, iy + 7);
          ctx.stroke();
          ctx.globalAlpha = 1.0;
        }

        // Collapse / Expand circular indicator (exact MapCanvasTopics.swift:442: hidden at rest when expanded; shown ONLY when collapsed, selected, or hovered!)
        if (n.childCount > 0 && (n.collapsed || isSelected || isHovered)) {
          const bx = n.depth === 0 ? n.x + n.width / 2 : n.side < 0 ? n.x - 10 : n.x + n.width + 10;
          const by = n.depth === 0 ? n.y + n.height + 10 : n.y + n.height / 2;
          ctx.fillStyle = isDark ? "#2A2A2E" : "#FFFFFF";
          ctx.strokeStyle = "#458FF4";
          ctx.lineWidth = 1.3;
          ctx.beginPath();
          ctx.arc(bx, by, 7, 0, Math.PI * 2);
          ctx.fill();
          ctx.stroke();
          ctx.fillStyle = "#458FF4";
          ctx.font = "700 10px sans-serif";
          ctx.textAlign = "center";
          ctx.textBaseline = "middle";
          ctx.fillText(n.collapsed ? `${n.childCount}` : "−", bx, by + 0.5);
        }

        ctx.restore();
      }

      // 6. Drag-to-reparent target highlight
      if (dragState?.kind === "node" && dragState.curWorldX !== undefined && dragState.curWorldY !== undefined) {
        const target = hitTestNode(dragState.curWorldX, dragState.curWorldY);
        if (target && target.id !== dragState.nodeId) {
          ctx.save();
          ctx.strokeStyle = "#299657";
          ctx.lineWidth = 2.5;
          ctx.setLineDash([4, 3]);
          roundRectPath(ctx, target.x - 5, target.y - 5, target.width + 10, target.height + 10, 12);
          ctx.stroke();
          ctx.restore();
        }
      }

      ctx.restore();
    };

    rafId = requestAnimationFrame(draw);
    const observer = new ResizeObserver(() => {
      const curW = container.getBoundingClientRect().width || 0;
      if (lastWidthRef.current > 0 && Math.abs(curW - lastWidthRef.current) > 100) {
        fitToView();
        return;
      }
      cancelAnimationFrame(rafId);
      rafId = requestAnimationFrame(draw);
    });
    observer.observe(container);
    return () => {
      cancelAnimationFrame(rafId);
      observer.disconnect();
    };
  }, [layout, selectedTopicId, hoveredId, zoom, pan, isDark, showGrid, dragState]);

  useEffect(() => {
    const el = containerRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      e.preventDefault();
      if (e.ctrlKey || e.metaKey) {
        const rect = el.getBoundingClientRect();
        const sx = e.clientX - rect.left;
        const sy = e.clientY - rect.top;
        const factor = e.deltaY < 0 ? 1.09 : 0.92;
        setZoom((prevZoom) => {
          const nextZoom = Math.max(0.25, Math.min(3.0, prevZoom * factor));
          const scale = nextZoom / prevZoom;
          setPan((p) => ({ x: sx - (sx - p.x) * scale, y: sy - (sy - p.y) * scale }));
          return nextZoom;
        });
      } else {
        setPan((p) => ({ x: p.x - e.deltaX, y: p.y - e.deltaY }));
      }
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
  }, []);

  const handleMouseDown = (e: React.MouseEvent) => {
    if (editingId) return;
    const w = screenToWorld(e.clientX, e.clientY);
    const collapseHit = hitTestCollapseBtn(w.x, w.y);
    if (collapseHit) {
      onToggleCollapse(collapseHit.id);
      return;
    }
    const node = hitTestNode(w.x, w.y);
    if (node) {
      // Check if clicked source jump icon on right edge of card
      if (node.hasSource && w.x >= node.x + node.width - 24 && w.y <= node.y + 30 && onJumpSource) {
        onJumpSource(node.id);
        return;
      }
      onSelectTopic(node.id);
      if (node.depth > 0) {
        setDragState({
          kind: "node",
          startX: e.clientX,
          startY: e.clientY,
          origPanX: pan.x,
          origPanY: pan.y,
          nodeId: node.id,
        });
      }
    } else {
      onSelectTopic(null);
      setDragState({
        kind: "pan",
        startX: e.clientX,
        startY: e.clientY,
        origPanX: pan.x,
        origPanY: pan.y,
      });
    }
  };

  const handleMouseMove = (e: React.MouseEvent) => {
    const w = screenToWorld(e.clientX, e.clientY);
    if (dragState) {
      if (dragState.kind === "pan") {
        setPan({
          x: dragState.origPanX + (e.clientX - dragState.startX),
          y: dragState.origPanY + (e.clientY - dragState.startY),
        });
      } else if (dragState.kind === "node") {
        const moved = dragState.moved || Math.hypot(e.clientX - dragState.startX, e.clientY - dragState.startY) >= 6;
        setDragState((prev) => (prev ? { ...prev, curWorldX: w.x, curWorldY: w.y, moved } : null));
      }
    } else {
      const hit = hitTestNode(w.x, w.y);
      setHoveredId(hit?.id ?? null);
    }
  };

  const handleMouseUp = () => {
    if (
      dragState?.kind === "node" &&
      dragState.moved &&
      dragState.nodeId &&
      dragState.curWorldX !== undefined &&
      dragState.curWorldY !== undefined &&
      onReparentTopic
    ) {
      const target = hitTestNode(dragState.curWorldX, dragState.curWorldY);
      if (target && target.id !== dragState.nodeId) {
        onReparentTopic(dragState.nodeId, target.id);
      }
    }
    setDragState(null);
  };

  const handleDoubleClick = (e: React.MouseEvent) => {
    const w = screenToWorld(e.clientX, e.clientY);
    const hit = hitTestNode(w.x, w.y);
    if (hit) {
      onSelectTopic(hit.id);
      setEditingId(hit.id);
      setEditText(hit.title);
    }
  };

  const editingNode = editingId ? layout?.nodes.find((n) => n.id === editingId) : null;

  return (
    <div
      ref={containerRef}
      style={{
        position: "relative",
        width: "100%",
        height: "100%",
        overflow: "hidden",
        cursor: dragState?.kind === "pan" ? "grabbing" : hoveredId ? "pointer" : "grab",
      }}
      onMouseDown={(e) => {
        if (ctxMenu) setCtxMenu(null);
        if (showZoomMenu) setShowZoomMenu(false);
        handleMouseDown(e);
      }}
      onContextMenu={(e) => {
        e.preventDefault();
        const w = screenToWorld(e.clientX, e.clientY);
        const hit = hitTestNode(w.x, w.y);
        if (hit) onSelectTopic(hit.id);
        const rect = containerRef.current?.getBoundingClientRect();
        if (rect) {
          setCtxMenu({
            x: Math.min(rect.width - 196, Math.max(8, e.clientX - rect.left)),
            y: Math.min(rect.height - 290, Math.max(8, e.clientY - rect.top)),
            nodeId: hit?.id ?? null,
          });
        }
      }}
      onMouseMove={handleMouseMove}
      onMouseUp={handleMouseUp}
      onMouseLeave={handleMouseUp}
      onDoubleClick={handleDoubleClick}
    >
      <canvas ref={canvasRef} style={{ display: "block" }} />

      {/* Right-Click Context Menu on MindMap Nodes & Canvas */}
      {ctxMenu && (
        <div
          onMouseDown={(e) => e.stopPropagation()}
          style={{
            position: "absolute",
            left: ctxMenu.x,
            top: ctxMenu.y,
            width: 186,
            background: "var(--card-elevated)",
            border: "0.5px solid var(--card-border)",
            borderRadius: 9,
            boxShadow: "var(--shadow-popover)",
            padding: 5,
            zIndex: 80,
          }}
        >
          {ctxMenu.nodeId ? (
            <>
              {onAddChild && (
                <button
                  onClick={() => {
                    setCtxMenu(null);
                    onAddChild();
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12, display: "flex", justifyContent: "space-between" }}
                >
                  <span>新建子主题</span>
                  <span style={{ color: "var(--muted-text)", fontSize: 11 }}>Tab</span>
                </button>
              )}
              {onAddSibling && (
                <button
                  onClick={() => {
                    setCtxMenu(null);
                    onAddSibling();
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12, display: "flex", justifyContent: "space-between" }}
                >
                  <span>新建同级主题</span>
                  <span style={{ color: "var(--muted-text)", fontSize: 11 }}>↵</span>
                </button>
              )}
              <button
                onClick={() => {
                  const node = layout?.nodes.find((n) => n.id === ctxMenu.nodeId);
                  setCtxMenu(null);
                  if (node) {
                    setEditingId(node.id);
                    setEditText(node.title);
                  }
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
              >
                重命名主题…
              </button>
              <button
                onClick={() => {
                  const id = ctxMenu.nodeId!;
                  setCtxMenu(null);
                  onToggleCollapse(id);
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
              >
                折叠 / 展开分支
              </button>
              <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
              {onAddBoundary && (
                <button
                  onClick={() => {
                    setCtxMenu(null);
                    onAddBoundary();
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
                >
                  添加分组外框
                </button>
              )}
              {onAddSummary && (
                <button
                  onClick={() => {
                    setCtxMenu(null);
                    onAddSummary();
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
                >
                  添加分支概要
                </button>
              )}
              {onAddRelationship && (
                <button
                  onClick={() => {
                    setCtxMenu(null);
                    onAddRelationship();
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
                >
                  添加跨节点联系
                </button>
              )}
              {onJumpSource && layout?.nodes.find((n) => n.id === ctxMenu.nodeId)?.hasSource && (
                <button
                  onClick={() => {
                    const id = ctxMenu.nodeId!;
                    setCtxMenu(null);
                    onJumpSource(id);
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12, color: "var(--accent)" }}
                >
                  回源定位原书
                </button>
              )}
              {onDeleteTopic && ctxMenu.nodeId !== sheet.root.id && (
                <>
                  <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
                  <button
                    onClick={() => {
                      setCtxMenu(null);
                      onDeleteTopic();
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12, color: "var(--status-danger)" }}
                  >
                    删除主题
                  </button>
                </>
              )}
            </>
          ) : (
            <>
              <button
                onClick={() => {
                  setCtxMenu(null);
                  fitToView();
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
              >
                适应画布 (⌘0)
              </button>
              <button
                onClick={() => {
                  setCtxMenu(null);
                  setZoom(1.0);
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
              >
                实际大小 (100%)
              </button>
              <button
                onClick={() => {
                  setCtxMenu(null);
                  setShowMinimap((v) => !v);
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
              >
                {showMinimap ? "隐藏导航小地图" : "显示导航小地图"}
              </button>
            </>
          )}
        </div>
      )}

      {/* Interactive 168x114 Minimap Overlay (matches MapCanvasTopics.swift:1391-1474) */}
      {showMinimap && layout && (
        <div
          onMouseDown={(e) => e.stopPropagation()}
          style={{
            position: "absolute",
            bottom: 54,
            right: 16,
            width: 168,
            height: 114,
            borderRadius: 8,
            background: "var(--floating-bar-bg)",
            border: "0.5px solid var(--card-border)",
            boxShadow: "var(--shadow-popover)",
            padding: 8,
            zIndex: 12,
          }}
        >
          <svg
            width="152"
            height="98"
            viewBox={`${layout.boundsMinX - 20} ${layout.boundsMinY - 20} ${Math.max(100, layout.boundsMaxX - layout.boundsMinX + 40)} ${Math.max(100, layout.boundsMaxY - layout.boundsMinY + 40)}`}
            style={{ width: "100%", height: "100%", cursor: "pointer" }}
            onClick={fitToView}
          >
            {layout.nodes.map((n) => (
              <rect
                key={n.id}
                x={n.x}
                y={n.y}
                width={n.width}
                height={n.height}
                rx={6}
                fill={n.id === selectedTopicId ? "#458FF4" : n.effectiveFill}
                stroke={n.effectiveBorder}
                strokeWidth={2}
              />
            ))}
          </svg>
        </div>
      )}

      {/* Inline Floating Editor on Double-Click */}
      {editingNode && (
        <input
          autoFocus
          value={editText}
          onChange={(e) => setEditText(e.target.value)}
          onBlur={() => {
            if (editText.trim()) onRenameTopic(editingNode.id, editText.trim());
            setEditingId(null);
          }}
          onKeyDown={(e) => {
            if (e.key === "Enter") {
              if (editText.trim()) onRenameTopic(editingNode.id, editText.trim());
              setEditingId(null);
            } else if (e.key === "Escape") {
              setEditingId(null);
            }
          }}
          style={{
            position: "absolute",
            left: pan.x + editingNode.x * zoom,
            top: pan.y + editingNode.y * zoom,
            width: Math.max(160, editingNode.width * zoom),
            height: Math.max(36, editingNode.height * zoom),
            padding: "4px 10px",
            borderRadius: 8,
            border: "2px solid var(--accent)",
            background: "var(--card-elevated)",
            color: "var(--primary-text)",
            fontSize: Math.max(12, editingNode.fontSize * zoom),
            fontWeight: editingNode.bold ? 600 : 400,
            zIndex: 20,
          }}
        />
      )}

      {/* Bottom Floating Zoom Capsule (exact 1:1 with Workspace.swift & hero-study-split.png) */}
      <div
        style={{
          position: "absolute",
          bottom: 14,
          right: 16,
          display: "flex",
          alignItems: "center",
          gap: 3,
          height: 34,
          padding: "0 7px",
          borderRadius: 17,
          background: "var(--floating-bar-bg)",
          border: "0.5px solid var(--card-border)",
          boxShadow: "var(--shadow-hud)",
          zIndex: 10,
        }}
        onMouseDown={(e) => e.stopPropagation()}
      >
        <button className="icon-btn" style={{ width: 26, height: 26 }} title="定位中心主题" onClick={fitToView}>
          <Crosshair size={14} />
        </button>
        <button
          className="icon-btn"
          style={{
            width: 26,
            height: 26,
            background: showMinimap ? "var(--selection-fill)" : "transparent",
            color: showMinimap ? "var(--accent)" : undefined,
          }}
          title="导航小地图"
          onClick={() => setShowMinimap((v) => !v)}
        >
          <MapIcon size={13.5} />
        </button>
        <div style={{ width: 0.5, height: 14, background: "var(--divider)", margin: "0 2px" }} />
        <button
          className="icon-btn"
          style={{ width: 24, height: 26 }}
          title="缩小"
          onClick={() => setZoom((z) => Math.max(0.25, +(z - 0.12).toFixed(2)))}
        >
          <Minus size={13} />
        </button>
        <div style={{ position: "relative" }}>
          <button
            onClick={() => setShowZoomMenu((v) => !v)}
            style={{
              height: 26,
              minWidth: 54,
              padding: "0 5px",
              borderRadius: 6,
              fontSize: 11.5,
              fontWeight: 500,
              fontVariantNumeric: "tabular-nums",
              display: "inline-flex",
              alignItems: "center",
              justifyContent: "center",
              gap: 2,
              color: "var(--primary-text)",
            }}
            title="缩放预设"
          >
            <span>{Math.round(zoom * 100)}%</span>
            <ChevronDown size={10} color="var(--secondary-text)" />
          </button>
          {showZoomMenu && (
            <div
              style={{
                position: "absolute",
                bottom: 34,
                left: "50%",
                transform: "translateX(-50%)",
                width: 118,
                background: "var(--card-elevated)",
                border: "0.5px solid var(--card-border)",
                borderRadius: 8,
                boxShadow: "var(--shadow-popover)",
                padding: 4,
                zIndex: 60,
              }}
            >
              {[0.5, 0.75, 1.0, 1.25, 1.5, 2.0].map((preset) => (
                <button
                  key={preset}
                  onClick={() => {
                    setZoom(preset);
                    setShowZoomMenu(false);
                  }}
                  style={{
                    width: "100%",
                    textAlign: "left",
                    padding: "5px 8px",
                    borderRadius: 5,
                    fontSize: 11.5,
                    color: Math.abs(zoom - preset) < 0.03 ? "var(--accent)" : "var(--primary-text)",
                  }}
                >
                  {Math.round(preset * 100)}%
                </button>
              ))}
              <div style={{ height: 0.5, background: "var(--divider)", margin: "3px 2px" }} />
              <button
                onClick={() => {
                  fitToView();
                  setShowZoomMenu(false);
                }}
                style={{ width: "100%", textAlign: "left", padding: "5px 8px", borderRadius: 5, fontSize: 11.5, color: "var(--accent)" }}
              >
                适应画布 ⌘0
              </button>
            </div>
          )}
        </div>
        <button
          className="icon-btn"
          style={{ width: 24, height: 26 }}
          title="放大"
          onClick={() => setZoom((z) => Math.min(3.0, +(z + 0.12).toFixed(2)))}
        >
          <Plus size={13} />
        </button>
        <button className="icon-btn" style={{ width: 26, height: 26 }} title="适应画布" onClick={fitToView}>
          <Maximize2 size={13} />
        </button>
      </div>
    </div>
  );
};

function roundRectPath(
  ctx: CanvasRenderingContext2D,
  x: number,
  y: number,
  w: number,
  h: number,
  r: number
) {
  const rr = Math.min(r, w / 2, h / 2);
  ctx.beginPath();
  ctx.moveTo(x + rr, y);
  ctx.arcTo(x + w, y, x + w, y + h, rr);
  ctx.arcTo(x + w, y + h, x, y + h, rr);
  ctx.arcTo(x, y + h, x, y, rr);
  ctx.arcTo(x, y, x + w, y, rr);
  ctx.closePath();
}

function drawNodeShape(
  ctx: CanvasRenderingContext2D,
  shape: string,
  x: number,
  y: number,
  w: number,
  h: number
) {
  switch (shape) {
    case "rectangle":
      roundRectPath(ctx, x, y, w, h, 2);
      break;
    case "pill":
      roundRectPath(ctx, x, y, w, h, h / 2);
      break;
    case "ellipse":
      ctx.beginPath();
      ctx.ellipse(x + w / 2, y + h / 2, w / 2, h / 2, 0, 0, Math.PI * 2);
      ctx.closePath();
      break;
    case "diamond":
      ctx.beginPath();
      ctx.moveTo(x + w / 2, y);
      ctx.lineTo(x + w, y + h / 2);
      ctx.lineTo(x + w / 2, y + h);
      ctx.lineTo(x, y + h / 2);
      ctx.closePath();
      break;
    case "parallelogram":
      ctx.beginPath();
      ctx.moveTo(x + 12, y);
      ctx.lineTo(x + w, y);
      ctx.lineTo(x + w - 12, y + h);
      ctx.lineTo(x, y + h);
      ctx.closePath();
      break;
    case "hexagon":
      ctx.beginPath();
      ctx.moveTo(x + 14, y);
      ctx.lineTo(x + w - 14, y);
      ctx.lineTo(x + w, y + h / 2);
      ctx.lineTo(x + w - 14, y + h);
      ctx.lineTo(x + 14, y + h);
      ctx.lineTo(x, y + h / 2);
      ctx.closePath();
      break;
    case "cloud": {
      ctx.beginPath();
      const rx = w / 2;
      const ry = h / 2;
      const cx = x + rx;
      const cy = y + ry;
      const bumps = 10;
      for (let i = 0; i < bumps; i++) {
        const a0 = (i / bumps) * Math.PI * 2;
        const a1 = ((i + 1) / bumps) * Math.PI * 2;
        const am = (a0 + a1) / 2;
        const px1 = cx + Math.cos(a1) * rx * 0.94;
        const py1 = cy + Math.sin(a1) * ry * 0.92;
        const cpx = cx + Math.cos(am) * rx * 1.12;
        const cpy = cy + Math.sin(am) * ry * 1.16;
        if (i === 0) ctx.moveTo(cx + Math.cos(a0) * rx * 0.94, cy + Math.sin(a0) * ry * 0.92);
        ctx.quadraticCurveTo(cpx, cpy, px1, py1);
      }
      ctx.closePath();
      break;
    }
    case "bracket": {
      const arm = Math.min(12, w * 0.14);
      ctx.beginPath();
      ctx.moveTo(x + arm, y);
      ctx.lineTo(x + 2, y);
      ctx.lineTo(x + 2, y + h);
      ctx.lineTo(x + arm, y + h);
      ctx.moveTo(x + w - arm, y);
      ctx.lineTo(x + w - 2, y);
      ctx.lineTo(x + w - 2, y + h);
      ctx.lineTo(x + w - arm, y + h);
      break;
    }
    case "callout": {
      const rr = 9;
      const tail = 8;
      ctx.beginPath();
      ctx.moveTo(x + rr, y);
      ctx.arcTo(x + w, y, x + w, y + h - tail, rr);
      ctx.arcTo(x + w, y + h - tail, x + w * 0.35, y + h - tail, rr);
      ctx.lineTo(x + 24, y + h - tail);
      ctx.lineTo(x + 14, y + h + 2);
      ctx.lineTo(x + 14, y + h - tail);
      ctx.arcTo(x, y + h - tail, x, y, rr);
      ctx.arcTo(x, y, x + w, y, rr);
      ctx.closePath();
      break;
    }
    case "underline":
      ctx.beginPath();
      ctx.moveTo(x + 4, y + h - 2);
      ctx.lineTo(x + w - 4, y + h - 2);
      break;
    case "none":
      ctx.beginPath();
      break;
    default:
      roundRectPath(ctx, x, y, w, h, 9);
      break;
  }
}

function wrapCanvasText(ctx: CanvasRenderingContext2D, text: string, maxWidth: number): string[] {
  const safeMax = Math.max(40, maxWidth);
  const lines: string[] = [];
  let cur = "";
  for (const ch of text) {
    if (ch === "\n") {
      lines.push(cur);
      cur = "";
      continue;
    }
    const next = cur + ch;
    if (ctx.measureText(next).width > safeMax && cur.length > 0) {
      lines.push(cur);
      cur = ch;
    } else {
      cur = next;
    }
  }
  if (cur.length > 0 || lines.length === 0) lines.push(cur);
  return lines.slice(0, 6);
}
