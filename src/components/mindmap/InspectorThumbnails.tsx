import { useEffect, useRef } from "react";
import type { SkeletonPreview } from "../../api/tauri";
import type { NativeTheme } from "./InspectorMap";

/** Swift MindMapTheme.ThemeThumbnail visual metadata for each of the 15 official palettes. */
interface PaletteVisualStyle {
  defaultTapered?: boolean;
  defaultShadow?: boolean;
  usesSolidMainTopics?: boolean;
  rootShape?: "rounded" | "pill" | "rect";
  mainShape?: "rounded" | "pill" | "rect";
  subtopicShape?: "rounded" | "underline";
  isDark?: boolean;
}

const PALETTE_STYLES: Record<string, PaletteVisualStyle> = {
  aurora:     { defaultTapered: true,  defaultShadow: true,  rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline" },
  classic:    { defaultTapered: true,  defaultShadow: true,  usesSolidMainTopics: true, rootShape: "rounded", mainShape: "rounded", subtopicShape: "rounded" },
  midnight:   { defaultTapered: true,  defaultShadow: true,  isDark: true, rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline" },
  paper:      { defaultTapered: false, defaultShadow: false, rootShape: "rect",    mainShape: "rect",    subtopicShape: "underline" },
  ocean:      { defaultTapered: true,  defaultShadow: true,  rootShape: "pill",    mainShape: "rounded", subtopicShape: "rounded" },
  forest:     { defaultTapered: false, defaultShadow: false, rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline" },
  lavender:   { defaultTapered: true,  defaultShadow: true,  rootShape: "pill",    mainShape: "pill",    subtopicShape: "rounded" },
  monochrome: { defaultTapered: false, defaultShadow: false, rootShape: "rect",    mainShape: "rect",    subtopicShape: "underline" },
  sunset:     { defaultTapered: true,  defaultShadow: true,  rootShape: "rounded", mainShape: "rounded", subtopicShape: "rounded" },
  morandi:    { defaultTapered: false, defaultShadow: false, rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline" },
  academic:   { defaultTapered: false, defaultShadow: false, rootShape: "rect",    mainShape: "rect",    subtopicShape: "underline" },
  candy:      { defaultTapered: true,  defaultShadow: true,  rootShape: "pill",    mainShape: "pill",    subtopicShape: "rounded" },
  frost:      { defaultTapered: true,  defaultShadow: true,  rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline" },
  neon:       { defaultTapered: true,  defaultShadow: true,  isDark: true, rootShape: "pill", mainShape: "rounded", subtopicShape: "underline" },
  graphite:   { defaultTapered: false, defaultShadow: true,  isDark: true, rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline" },
};

function parseHexRgb(hex: string | undefined, fallback: [number, number, number]): [number, number, number] {
  const clean = (hex ?? "").trim().replace(/^#/, "");
  if (clean.length === 3) {
    return [
      parseInt(clean[0] + clean[0], 16),
      parseInt(clean[1] + clean[1], 16),
      parseInt(clean[2] + clean[2], 16),
    ];
  }
  if (clean.length >= 6 && /^[0-9a-f]{6}/i.test(clean)) {
    return [
      parseInt(clean.slice(0, 2), 16),
      parseInt(clean.slice(2, 4), 16),
      parseInt(clean.slice(4, 6), 16),
    ];
  }
  return fallback;
}

function rgba(rgb: [number, number, number], alpha = 1): string {
  return `rgba(${rgb[0]}, ${rgb[1]}, ${rgb[2]}, ${alpha})`;
}

function parseCssColorRgb(value: string, fallback: [number, number, number]): [number, number, number] {
  const trimmed = value.trim();
  if (trimmed.startsWith("#")) return parseHexRgb(trimmed, fallback);
  const m = trimmed.match(/rgba?\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)/);
  if (m) return [Math.round(Number(m[1])), Math.round(Number(m[2])), Math.round(Number(m[3]))];
  return fallback;
}

function contrastingTextRgb(rgb: [number, number, number]): [number, number, number] {
  const lum = (0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]) / 255;
  return lum > 0.62 ? [23, 23, 28] : [255, 255, 255];
}

function roundedRectPath(
  ctx: CanvasRenderingContext2D,
  x: number,
  y: number,
  w: number,
  h: number,
  r: number,
) {
  const cr = Math.max(0, Math.min(r, w / 2, h / 2));
  ctx.beginPath();
  ctx.moveTo(x + cr, y);
  ctx.arcTo(x + w, y, x + w, y + h, cr);
  ctx.arcTo(x + w, y + h, x, y + h, cr);
  ctx.arcTo(x, y + h, x, y, cr);
  ctx.arcTo(x, y, x + w, y, cr);
  ctx.closePath();
}

function cornerRadiusFor(shape: string | undefined, height: number, defaultRadius: number): number {
  switch ((shape ?? "").toLowerCase()) {
    case "pill":
    case "capsule":
      return height * 0.5;
    case "rect":
    case "rectangle":
      return 1.5;
    default:
      return defaultRadius;
  }
}

function drawTaperedCurve(
  ctx: CanvasRenderingContext2D,
  p0: [number, number],
  c1: [number, number],
  c2: [number, number],
  p3: [number, number],
  startWidth: number,
  endWidth: number,
  color: string,
) {
  const steps = 14;
  const upper: [number, number][] = [];
  const lower: [number, number][] = [];
  for (let i = 0; i <= steps; i++) {
    const t = i / steps;
    const mt = 1 - t;
    const x = mt * mt * mt * p0[0] + 3 * mt * mt * t * c1[0] + 3 * mt * t * t * c2[0] + t * t * t * p3[0];
    const y = mt * mt * mt * p0[1] + 3 * mt * mt * t * c1[1] + 3 * mt * t * t * c2[1] + t * t * t * p3[1];
    const tx = 3 * mt * mt * (c1[0] - p0[0]) + 6 * mt * t * (c2[0] - c1[0]) + 3 * t * t * (p3[0] - c2[0]);
    const ty = 3 * mt * mt * (c1[1] - p0[1]) + 6 * mt * t * (c2[1] - c1[1]) + 3 * t * t * (p3[1] - c2[1]);
    const len = Math.max(0.001, Math.hypot(tx, ty));
    const nx = -ty / len;
    const ny = tx / len;
    const halfW = (startWidth + (endWidth - startWidth) * t) * 0.5;
    upper.push([x + nx * halfW, y + ny * halfW]);
    lower.push([x - nx * halfW, y - ny * halfW]);
  }
  ctx.save();
  ctx.fillStyle = color;
  ctx.beginPath();
  ctx.moveTo(upper[0][0], upper[0][1]);
  for (let i = 1; i < upper.length; i++) ctx.lineTo(upper[i][0], upper[i][1]);
  for (let i = lower.length - 1; i >= 0; i--) ctx.lineTo(lower[i][0], lower[i][1]);
  ctx.closePath();
  ctx.fill();
  ctx.restore();
}

/**
 * Exact 1:1 Canvas 2D port of Swift's `InspectorStructureThumbnail` (Theme.swift:571-733).
 * Renders real deterministic layout geometry from `aexus-mind` with accent root node + white micro-bar,
 * accent-tinted depth-1 nodes, neutral depth-2 nodes, and authentic connector curves/spines/axes/grids.
 */
export function StructureThumbnail({
  preview,
  dark,
}: {
  preview: SkeletonPreview | undefined;
  dark: boolean;
}) {
  const canvasRef = useRef<HTMLCanvasElement>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const dpr = Math.max(1, Math.min(3, window.devicePixelRatio || 2));
    const w = 114;
    const h = 60;
    if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
      canvas.width = Math.round(w * dpr);
      canvas.height = Math.round(h * dpr);
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const styles = getComputedStyle(canvas);
    const accentRgb = parseCssColorRgb(styles.getPropertyValue("--accent"), [0, 122, 255]);
    const inkRgb = parseCssColorRgb(styles.getPropertyValue("--primary-text"), dark ? [242, 244, 248] : [29, 29, 31]);
    const panelRgb = dark
      ? ([26, 28, 33] as [number, number, number])
      : parseCssColorRgb(styles.getPropertyValue("--card-bg"), [255, 255, 255]);

    ctx.save();
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);

    // 1. Paper card background
    const outerR = 6;
    roundedRectPath(ctx, 0, 0, w, h, outerR);
    ctx.fillStyle = rgba(panelRgb, 1);
    ctx.fill();
    ctx.clip();

    if (preview && preview.width > 0 && preview.height > 0) {
      const pad = 7;
      const scale = Math.min((w - 2 * pad) / preview.width, (h - 2 * pad) / preview.height);
      const dx = (w - preview.width * scale) * 0.5 - preview.minX * scale;
      const dy = (h - preview.height * scale) * 0.5 - preview.minY * scale;
      const px = (x: number) => x * scale + dx;
      const py = (y: number) => y * scale + dy;

      // 2. Matrix / table subtle backdrop when matrix/treeTable
      const isTable = preview.key.startsWith("matrix") || preview.key.startsWith("treeTable");
      if (isTable) {
        const bx = px(preview.minX) - 1;
        const by = py(preview.minY) - 1;
        const bw = preview.width * scale + 2;
        const bh = preview.height * scale + 2;
        roundedRectPath(ctx, bx, by, bw, bh, 2.5);
        ctx.fillStyle = rgba(inkRgb, dark ? 0.06 : 0.035);
        ctx.fill();
        ctx.strokeStyle = rgba(inkRgb, dark ? 0.24 : 0.16);
        ctx.lineWidth = 1 / dpr;
        ctx.stroke();
      }

      // 3. Connections & structural spines/axes/braces
      ctx.lineCap = "round";
      ctx.lineJoin = "round";
      for (const edge of preview.edges) {
        if (edge.points.length < 2) continue;
        const isSpine = edge.kind === "fishbone" || edge.kind === "timeline";
        const isPrimary = edge.depth <= 1;
        ctx.beginPath();
        ctx.moveTo(px(edge.points[0][0]), py(edge.points[0][1]));
        if ((edge.kind === "bezier" || edge.kind === "brace") && edge.points.length === 4) {
          ctx.bezierCurveTo(
            px(edge.points[1][0]), py(edge.points[1][1]),
            px(edge.points[2][0]), py(edge.points[2][1]),
            px(edge.points[3][0]), py(edge.points[3][1]),
          );
        } else {
          for (let i = 1; i < edge.points.length; i++) {
            ctx.lineTo(px(edge.points[i][0]), py(edge.points[i][1]));
          }
        }
        if (isSpine && isPrimary) {
          ctx.strokeStyle = rgba(accentRgb, 0.82);
          ctx.lineWidth = 1.4;
        } else if (isPrimary) {
          ctx.strokeStyle = rgba(accentRgb, dark ? 0.72 : 0.62);
          ctx.lineWidth = 1.3;
        } else {
          ctx.strokeStyle = rgba(inkRgb, dark ? 0.48 : 0.38);
          ctx.lineWidth = 0.9;
        }
        ctx.stroke();
      }

      // 4. Nodes (level 0 solid accent + white micro-bar; level 1 accent tint; level 2+ neutral tint)
      for (const node of preview.nodes) {
        const nx = px(node.x);
        const ny = py(node.y);
        const nw = Math.max(4, node.width * scale);
        const nh = Math.max(2.6, node.height * scale);
        const cr = Math.min(3.5, nh * 0.28);
        roundedRectPath(ctx, nx, ny, nw, nh, cr);

        if (node.depth === 0) {
          ctx.fillStyle = rgba(accentRgb, 1);
          ctx.fill();
          const barW = Math.max(4, nw * 0.55);
          const barH = Math.min(2.0, Math.max(1.2, nh * 0.22));
          roundedRectPath(ctx, nx + (nw - barW) * 0.5, ny + (nh - barH) * 0.5, barW, barH, barH * 0.5);
          ctx.fillStyle = "rgba(255, 255, 255, 0.90)";
          ctx.fill();
        } else if (node.depth === 1) {
          ctx.fillStyle = rgba(panelRgb, 1);
          ctx.fill();
          ctx.fillStyle = rgba(accentRgb, dark ? 0.22 : 0.14);
          ctx.fill();
          ctx.strokeStyle = rgba(accentRgb, dark ? 0.65 : 0.52);
          ctx.lineWidth = 0.9;
          ctx.stroke();
        } else {
          ctx.fillStyle = rgba(panelRgb, 1);
          ctx.fill();
          ctx.fillStyle = rgba(inkRgb, dark ? 0.20 : 0.12);
          ctx.fill();
          ctx.strokeStyle = rgba(inkRgb, dark ? 0.45 : 0.34);
          ctx.lineWidth = 0.75;
          ctx.stroke();
        }
      }
    }

    // 5. Crisp inner hairline border
    const hairline = 1 / dpr;
    roundedRectPath(ctx, hairline * 0.5, hairline * 0.5, w - hairline, h - hairline, Math.max(0, outerR - hairline * 0.5));
    ctx.strokeStyle = dark ? "rgba(255,255,255,0.14)" : "rgba(0,0,0,0.10)";
    ctx.lineWidth = hairline;
    ctx.stroke();
    ctx.restore();
  }, [preview, dark]);

  return <canvas ref={canvasRef} className="mi-thumb-canvas" aria-hidden="true" />;
}

/**
 * Exact 1:1 Canvas 2D port of Swift's `InspectorPaletteThumbnail` (Theme.swift:784-1063).
 * Renders a 6-branch organic miniature mind-map illustration on each theme's authentic canvas paper.
 */
export function PaletteThumbnail({ theme }: { theme: NativeTheme }) {
  const canvasRef = useRef<HTMLCanvasElement>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const dpr = Math.max(1, Math.min(3, window.devicePixelRatio || 2));
    const w = 120;
    const h = 68;
    if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
      canvas.width = Math.round(w * dpr);
      canvas.height = Math.round(h * dpr);
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const meta = PALETTE_STYLES[theme.id] ?? {};
    const canvasRgb = parseHexRgb(theme.lightCanvasBg, [255, 255, 255]);
    const lum = (0.2126 * canvasRgb[0] + 0.7152 * canvasRgb[1] + 0.0722 * canvasRgb[2]) / 255;
    const isDark = meta.isDark ?? lum < 0.4;
    const rootRgb = parseHexRgb(theme.rootFill, [37, 51, 77]);
    const rootTextRgb = parseHexRgb(theme.rootText, [255, 255, 255]);
    const topicTextRgb = parseHexRgb(theme.mainText, isDark ? [232, 236, 246] : [38, 41, 48]);
    const branchHexes = theme.rainbow?.length ? theme.rainbow : ["#5B8DEF"];

    ctx.save();
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);

    const outerR = 6;
    roundedRectPath(ctx, 0, 0, w, h, outerR);
    ctx.fillStyle = rgba(canvasRgb, 1);
    ctx.fill();
    ctx.clip();

    const rootRect = { x: 44.0, y: 26.5, w: 32.0, h: 15.0 };
    const specs = [
      // Right side (branches 0, 1, 2)
      { side: 1,  startY: 31.5, endY: 14.0, mainX: 88.5, mainW: 16.5, mainH: 8.5, hasSub: true },
      { side: 1,  startY: 34.0, endY: 33.5, mainX: 91.0, mainW: 18.0, mainH: 8.5, hasSub: false },
      { side: 1,  startY: 36.5, endY: 51.5, mainX: 86.5, mainW: 16.5, mainH: 8.5, hasSub: false },
      // Left side (branches 3, 4, 5)
      { side: -1, startY: 31.5, endY: 15.0, mainX: 15.0, mainW: 16.5, mainH: 8.5, hasSub: true },
      { side: -1, startY: 34.0, endY: 34.5, mainX: 11.0, mainW: 17.5, mainH: 8.5, hasSub: false },
      { side: -1, startY: 36.5, endY: 53.5, mainX: 15.5, mainW: 16.5, mainH: 8.5, hasSub: true },
    ];

    // Branches + subtopic stubs
    specs.forEach((spec, idx) => {
      const hex = branchHexes[idx % branchHexes.length];
      const bRgb = parseHexRgb(hex, rootRgb);
      const bColor = rgba(bRgb, 1);
      const p0: [number, number] = [spec.side > 0 ? rootRect.x + rootRect.w - 1.5 : rootRect.x + 1.5, spec.startY];
      const p3: [number, number] = [spec.side > 0 ? spec.mainX + 0.5 : spec.mainX + spec.mainW - 0.5, spec.endY];
      const dx = p3[0] - p0[0];
      const c1: [number, number] = [p0[0] + dx * 0.48, p0[1]];
      const c2: [number, number] = [p0[0] + dx * 0.52, p3[1]];

      if (meta.defaultTapered) {
        drawTaperedCurve(ctx, p0, c1, c2, p3, 2.7, 1.05, bColor);
      } else {
        ctx.save();
        ctx.strokeStyle = bColor;
        ctx.lineWidth = 1.45;
        ctx.lineCap = "round";
        ctx.beginPath();
        ctx.moveTo(p0[0], p0[1]);
        ctx.bezierCurveTo(c1[0], c1[1], c2[0], c2[1], p3[0], p3[1]);
        ctx.stroke();
        ctx.restore();
      }

      if (spec.hasSub) {
        const subStartX = spec.side > 0 ? spec.mainX + spec.mainW : spec.mainX;
        const subGap = 3.2;
        const stubW = 6.8;
        const subX = spec.side > 0 ? subStartX + subGap : subStartX - subGap - stubW;
        const subEndX = spec.side > 0 ? subX : subX + stubW;

        ctx.save();
        ctx.strokeStyle = bColor;
        ctx.lineWidth = 0.95;
        ctx.lineCap = "round";
        ctx.beginPath();
        ctx.moveTo(subStartX, spec.endY);
        ctx.lineTo(subEndX, spec.endY);
        ctx.stroke();

        if ((meta.subtopicShape ?? "underline") === "underline") {
          ctx.beginPath();
          ctx.moveTo(subX, spec.endY + 1.5);
          ctx.lineTo(subX + stubW, spec.endY + 1.5);
          ctx.lineWidth = 1.0;
          ctx.stroke();
          roundedRectPath(ctx, subX + 0.8, spec.endY - 1.4, stubW - 1.6, 1.4, 0.7);
          ctx.fillStyle = rgba(topicTextRgb, 0.62);
          ctx.fill();
        } else {
          const subH = 4.8;
          roundedRectPath(ctx, subX, spec.endY - subH * 0.5, stubW, subH, 1.6);
          ctx.fillStyle = rgba(bRgb, isDark ? 0.22 : 0.14);
          ctx.fill();
          ctx.strokeStyle = rgba(bRgb, 0.75);
          ctx.lineWidth = 0.7;
          ctx.stroke();
        }
        ctx.restore();
      }
    });

    // Main topics
    specs.forEach((spec, idx) => {
      const hex = branchHexes[idx % branchHexes.length];
      const bRgb = parseHexRgb(hex, rootRgb);
      const rx = spec.mainX;
      const ry = spec.endY - spec.mainH * 0.5;
      const r = cornerRadiusFor(meta.mainShape, spec.mainH, 2.6);

      ctx.save();
      if (meta.defaultShadow) {
        ctx.shadowColor = `rgba(0,0,0,${isDark ? 0.34 : 0.12})`;
        ctx.shadowBlur = 1.6;
        ctx.shadowOffsetY = 0.8;
      }
      roundedRectPath(ctx, rx, ry, spec.mainW, spec.mainH, r);
      if (meta.usesSolidMainTopics) {
        ctx.fillStyle = rgba(bRgb, 1);
        ctx.fill();
      } else {
        ctx.fillStyle = rgba(canvasRgb, 1);
        ctx.fill();
        ctx.shadowColor = "transparent";
        ctx.fillStyle = rgba(bRgb, isDark ? 0.24 : 0.16);
        ctx.fill();
        ctx.strokeStyle = rgba(bRgb, 1);
        ctx.lineWidth = 0.95;
        ctx.stroke();
      }
      ctx.restore();

      const barW = spec.mainW * 0.58;
      const barH = 1.9;
      roundedRectPath(ctx, rx + (spec.mainW - barW) * 0.5, ry + (spec.mainH - barH) * 0.5, barW, barH, barH * 0.5);
      ctx.fillStyle = meta.usesSolidMainTopics
        ? rgba(contrastingTextRgb(bRgb), 0.92)
        : rgba(topicTextRgb, 0.80);
      ctx.fill();
    });

    // Central root node
    const rootR = cornerRadiusFor(meta.rootShape, rootRect.h, 4.0);
    ctx.save();
    if (meta.defaultShadow) {
      ctx.shadowColor = `rgba(0,0,0,${isDark ? 0.42 : 0.20})`;
      ctx.shadowBlur = 3.0;
      ctx.shadowOffsetY = 1.4;
    }
    roundedRectPath(ctx, rootRect.x, rootRect.y, rootRect.w, rootRect.h, rootR);
    ctx.fillStyle = rgba(rootRgb, 1);
    ctx.fill();
    ctx.restore();

    const rootBarW = 19.0;
    const rootBarH = 2.6;
    roundedRectPath(
      ctx,
      rootRect.x + (rootRect.w - rootBarW) * 0.5,
      rootRect.y + (rootRect.h - rootBarH) * 0.5,
      rootBarW,
      rootBarH,
      rootBarH * 0.5,
    );
    ctx.fillStyle = rgba(rootTextRgb, 0.94);
    ctx.fill();

    // Inner hairline border
    const hairline = 1 / dpr;
    roundedRectPath(ctx, hairline * 0.5, hairline * 0.5, w - hairline, h - hairline, Math.max(0, outerR - hairline * 0.5));
    ctx.strokeStyle = isDark ? "rgba(255,255,255,0.12)" : "rgba(0,0,0,0.10)";
    ctx.lineWidth = hairline;
    ctx.stroke();
    ctx.restore();
  }, [theme]);

  return <canvas ref={canvasRef} className="mi-thumb-canvas mi-palette-canvas" aria-hidden="true" />;
}

export function SelectedCheckBadge() {
  return (
    <span className="mi-card-check" aria-hidden="true">
      <svg width="10" height="10" viewBox="0 0 12 12" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
        <path d="M2.2 6.2L4.8 8.8L9.8 3.2" />
      </svg>
    </span>
  );
}
