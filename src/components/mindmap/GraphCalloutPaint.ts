import type { CanvasPalette, LayoutCallout, LayoutNode, Topic } from "../../types/aexus";
import { intersects, type Box } from "./GraphSurfaceGeometry";
import { systemFont } from "./GraphSurfaceLabels";
import { canvasHex } from "./GraphSurfacePalette";

type Context = CanvasRenderingContext2D;
export type CalloutPalette = Pick<CanvasPalette, "calloutFill" | "calloutText">;
export interface ResolvedCalloutPaint {
  fill: string;
  ink: string;
  border: string;
  borderAlpha: number;
}
export interface GraphCalloutPaintOptions {
  palette: CalloutPalette;
  zoom: number;
  viewport: Box;
  accent: string;
  dark: boolean;
  selected: boolean;
  editing: boolean;
  showDetails: boolean;
  opacity?: number;
}

/** Only the native canvasHex domain can override the resolved callout palette. */
export function resolveCalloutPaint(topic: Topic | undefined, owner: LayoutNode, palette: CalloutPalette, dark?: boolean): ResolvedCalloutPaint {
  const style = topic?.calloutStyle, border = canvasHex(style?.border ?? "");
  const branch = canvasHex(owner.branchColor) ?? owner.branchColor;
  const explicitFill = canvasHex(style?.fill ?? "");
  const explicitText = canvasHex(style?.textColor ?? "");
  const darkDefaultFill = dark && !explicitFill && palette.calloutFill.toUpperCase() === "#2E3340" ? "#3B4254" : palette.calloutFill;
  const darkDefaultInk = dark && !explicitText && palette.calloutFill.toUpperCase() === "#2E3340" ? "#F8FAFC" : palette.calloutText;
  return {
    fill: explicitFill ?? darkDefaultFill,
    ink: explicitText ?? darkDefaultInk,
    // NSColor.withAlphaComponent replaces the branch alpha instead of multiplying it.
    border: border ?? branch.slice(0, 7),
    borderAlpha: border ? 1 : (dark ? .92 : .75),
  };
}

interface CalloutTextLines { lines: string[]; ascent: number; lineHeight: number; cost: number }
const TEXT_CACHE_ENTRIES = 128;
const TEXT_CACHE_CHARACTERS = 262_144;
const textCache = new Map<string, CalloutTextLines>();
let cachedCharacters = 0;
/** The canvas owner calls this when document fonts start or finish loading. */
export function invalidateCalloutTextCache(): void {
  textCache.clear(); cachedCharacters = 0;
}
const wordSegments = typeof Intl.Segmenter === "function" ? new Intl.Segmenter(undefined, { granularity: "word" }) : null;
const graphemeSegments = typeof Intl.Segmenter === "function" ? new Intl.Segmenter(undefined, { granularity: "grapheme" }) : null;

function discardOldestText(): void {
  const key = textCache.keys().next().value;
  if (key === undefined) return;
  cachedCharacters -= textCache.get(key)?.cost ?? 0;
  textCache.delete(key);
}

function wrapCalloutText(ctx: Context, value: string, width: number): string[] {
  const lines: string[] = [];
  for (const paragraph of value.replace(/\r\n?/g, "\n").split("\n")) {
    if (ctx.measureText(paragraph).width <= width) { lines.push(paragraph); continue; }
    const pieces = wordSegments ? Array.from(wordSegments.segment(paragraph), part => part.segment)
      : paragraph.match(/\s+|\S+/gu) ?? [];
    const start = lines.length;
    let line = "";
    for (const piece of pieces) {
      if (ctx.measureText(line + piece).width <= width) { line += piece; continue; }
      if (line) {
        lines.push(line); line = "";
        // A wrapping separator belongs to the completed line, not the next one.
        if (/^\s+$/u.test(piece)) continue;
      }
      if (ctx.measureText(piece).width <= width) { line = piece; continue; }
      const graphemes = graphemeSegments ? Array.from(graphemeSegments.segment(piece), part => part.segment) : [...piece];
      for (const grapheme of graphemes) {
        if (line && ctx.measureText(line + grapheme).width > width) { lines.push(line); line = ""; }
        line += grapheme;
      }
    }
    if (line || lines.length === start) lines.push(line);
  }
  return lines;
}

function calloutTextLines(ctx: Context, item: LayoutCallout): CalloutTextLines {
  const width = Math.max(1, item.textRect.width);
  const key = ctx.font + "\0" + width + "\0" + item.text;
  const cached = textCache.get(key);
  if (cached) {
    textCache.delete(key); textCache.set(key, cached);
    return cached;
  }
  const metrics = ctx.measureText("Mg");
  const ascent = Number.isFinite(metrics.fontBoundingBoxAscent) && metrics.fontBoundingBoxAscent > 0
    ? metrics.fontBoundingBoxAscent : item.fontSize * .8;
  const descent = Number.isFinite(metrics.fontBoundingBoxDescent) && metrics.fontBoundingBoxDescent >= 0
    ? metrics.fontBoundingBoxDescent : item.fontSize * .2;
  const lines = wrapCalloutText(ctx, item.text, width);
  const result = { lines, ascent, lineHeight: Math.max(item.fontSize, ascent + descent),
    cost: key.length + lines.reduce((total, line) => total + line.length + 1, 0) };
  if (result.cost <= TEXT_CACHE_CHARACTERS) {
    while (textCache.size >= TEXT_CACHE_ENTRIES || cachedCharacters + result.cost > TEXT_CACHE_CHARACTERS) discardOldestText();
    textCache.set(key, result); cachedCharacters += result.cost;
  }
  return result;
}

function bodyPath(ctx: Context, body: Box, radius: number): void {
  ctx.beginPath();
  ctx.roundRect(body.x, body.y, body.width, body.height, Math.max(0, Math.min(radius, body.width / 2, body.height / 2)));
}

function tailPath(ctx: Context, item: LayoutCallout): boolean {
  if (item.tail.length !== 3) return false;
  ctx.beginPath(); ctx.moveTo(item.tail[0].x, item.tail[0].y);
  ctx.lineTo(item.tail[1].x, item.tail[1].y); ctx.lineTo(item.tail[2].x, item.tail[2].y); ctx.closePath();
  return true;
}

function paintText(ctx: Context, item: LayoutCallout, ink: string, viewport: Box): void {
  const rect = item.textRect;
  if (rect.width <= 0 || rect.height <= 0 || !item.text) return;
  ctx.save();
  ctx.beginPath(); ctx.rect(rect.x, rect.y, rect.width, rect.height); ctx.clip();
  ctx.font = "400 " + item.fontSize + "px " + systemFont;
  ctx.textAlign = "left"; ctx.textBaseline = "alphabetic"; ctx.fillStyle = ink;
  const text = calloutTextLines(ctx, item);
  const start = Math.max(0, Math.floor((viewport.y - rect.y) / text.lineHeight) - 1);
  const end = Math.min(text.lines.length, Math.ceil((viewport.y + viewport.height - rect.y) / text.lineHeight) + 1);
  for (let index = start; index < end; index++) ctx.fillText(text.lines[index], rect.x, rect.y + text.ascent + index * text.lineHeight);
  ctx.restore();
}

/** Paint in world coordinates, within the owner's layer but with independent culling. */
export function paintCallout(
  ctx: Context, item: LayoutCallout, owner: LayoutNode, topic: Topic | undefined, options: GraphCalloutPaintOptions,
): void {
  const zoom = options.zoom, opacity = options.opacity ?? 1;
  if (!options.showDetails || !Number.isFinite(zoom) || zoom <= 0 || !Number.isFinite(opacity) || opacity <= 0
    || item.body.width <= 0 || item.body.height <= 0) return;
  // The DTO bounds include the tail; screen-sized halo and shadow can extend beyond them.
  const padding = 6 / zoom, bounds = item.bounds;
  if (!intersects({ x: bounds.x - padding, y: bounds.y - padding,
    width: bounds.width + 2 * padding, height: bounds.height + 2 * padding }, options.viewport)) return;
  const paint = resolveCalloutPaint(topic, owner, options.palette, options.dark);
  ctx.save();
  ctx.globalAlpha *= Math.min(1, opacity);
  const alpha = ctx.globalAlpha;
  ctx.setLineDash([]); ctx.lineJoin = "miter"; ctx.lineCap = "butt";
  ctx.shadowOffsetX = 0; ctx.shadowOffsetY = 1.5; ctx.shadowBlur = 4;
  ctx.shadowColor = options.dark ? "rgba(0,0,0,.28)" : "rgba(0,0,0,.08)";
  ctx.fillStyle = paint.fill;
  if (tailPath(ctx, item)) ctx.fill();
  bodyPath(ctx, item.body, item.cornerRadius); ctx.fill();
  ctx.shadowColor = "transparent"; ctx.shadowBlur = 0; ctx.shadowOffsetY = 0;

  ctx.strokeStyle = options.selected ? options.accent : paint.border;
  ctx.lineWidth = Math.max(.75 / zoom, options.selected ? 2 : 1.15);
  ctx.globalAlpha = alpha * (options.selected ? 1 : paint.borderAlpha);
  if (tailPath(ctx, item)) ctx.stroke();
  // Cover the tail's interior seam before the body's final outline.
  ctx.globalAlpha = alpha;
  bodyPath(ctx, item.body, item.cornerRadius); ctx.fill();
  ctx.globalAlpha = alpha * (options.selected ? 1 : paint.borderAlpha); ctx.stroke();
  if (options.selected) {
    const pad = 2.5 / zoom, body = item.body;
    bodyPath(ctx, { x: body.x - pad, y: body.y - pad, width: body.width + 2 * pad, height: body.height + 2 * pad }, 9);
    const accent = canvasHex(options.accent);
    ctx.strokeStyle = accent ? accent.slice(0, 7) : options.accent;
    ctx.globalAlpha = alpha * .22; ctx.lineWidth = 4.5 / zoom; ctx.stroke();
  }
  ctx.globalAlpha = alpha;
  if (!options.editing) paintText(ctx, item, paint.ink, options.viewport);
  ctx.restore();
}
