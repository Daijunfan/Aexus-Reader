import { api } from "../../api/tauri";
import { save } from "@tauri-apps/plugin-dialog";
import { writeFile, writeTextFile } from "@tauri-apps/plugin-fs";
import type { Sheet } from "../../types/aexus";
import { sceneBounds } from "./GraphSurfaceGeometry";
import { exportLayoutSheet, resolveExportPaint } from "./GraphSurfacePalette";
import { layoutResourcesForSheet, topicIndex } from "./MapLayoutResources";
import { paintScene, type PaintOptions } from "./GraphSurfacePaint";
import { drawMapMarker } from "./GraphSurfaceMarkers";
import { resolveTopicImages } from "./GraphSurfaceImages";
import { entries } from "./workbookEditing";

function collectLegendMarkers(sheet: Sheet): string[] {
  if (!sheet.showLegend) return [];
  const seen = new Set<string>();
  const markers: string[] = [];
  for (const { topic } of entries(sheet)) {
    for (const marker of topic.markers) {
      if (!seen.has(marker)) {
        seen.add(marker);
        markers.push(marker);
        if (markers.length >= 12) return markers;
      }
    }
  }
  return markers;
}

function exportMarkerDisplayName(id: string): string {
  const lower = id.toLowerCase();
  const priority = /^priority-(\d+)$/.exec(lower);
  if (priority) return `Priority ${priority[1]}`;
  switch (lower) {
    case "task-start":
    case "task-0":
      return "Task 0%";
    case "task-quarter":
    case "task-1":
      return "Task 25%";
    case "task-half":
    case "task-2":
      return "Task 50%";
    case "task-3quar":
    case "task-3":
      return "Task 75%";
    case "task-done":
    case "task-4":
      return "Task Done";
    case "symbol-check":
      return "Check";
    case "symbol-cross":
      return "Cross";
    case "symbol-question":
    case "question":
      return "Question";
    case "symbol-info":
      return "Info";
    case "symbol-warning":
    case "warning":
      return "Warning";
    default:
      return lower.replace(/-/g, " ").replace(/\b\w/g, ch => ch.toUpperCase());
  }
}

function paintExportLegend(
  ctx: CanvasRenderingContext2D,
  legendMarkers: readonly string[],
  padding: number,
  height: number,
  paper: string,
  ink: string,
  transparent: boolean,
) {
  if (!legendMarkers.length) return;
  const rowHeight = 20;
  const headerHeight = 22;
  const padX = 12;
  const padY = 10;
  const cardW = 168;
  const cardH = padY * 2 + headerHeight + legendMarkers.length * rowHeight;
  const cardX = padding;
  const cardY = Math.max(padding, height - cardH - 16);
  const r = 10;

  ctx.save();
  ctx.beginPath();
  ctx.moveTo(cardX + r, cardY);
  ctx.arcTo(cardX + cardW, cardY, cardX + cardW, cardY + cardH, r);
  ctx.arcTo(cardX + cardW, cardY + cardH, cardX, cardY + cardH, r);
  ctx.arcTo(cardX, cardY + cardH, cardX, cardY, r);
  ctx.arcTo(cardX, cardY, cardX + cardW, cardY, r);
  ctx.closePath();

  ctx.save();
  ctx.globalAlpha = 0.95;
  ctx.fillStyle = transparent ? "#FFFFFF" : paper;
  ctx.fill();
  ctx.restore();

  ctx.save();
  ctx.globalAlpha = 0.14;
  ctx.strokeStyle = ink;
  ctx.lineWidth = 1;
  ctx.stroke();
  ctx.restore();

  ctx.save();
  ctx.globalAlpha = 0.85;
  ctx.fillStyle = ink;
  ctx.font = '600 11px -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", sans-serif';
  ctx.textAlign = "left";
  ctx.textBaseline = "middle";
  ctx.fillText("Legend", cardX + padX, cardY + padY + 8);
  ctx.restore();

  let ly = cardY + padY + headerHeight;
  for (const markerId of legendMarkers) {
    drawMapMarker(ctx, markerId, cardX + padX, ly + 2.5, 15);
    ctx.save();
    ctx.globalAlpha = 0.82;
    ctx.fillStyle = ink;
    ctx.font = '400 11px -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", sans-serif';
    ctx.textAlign = "left";
    ctx.textBaseline = "middle";
    ctx.fillText(exportMarkerDisplayName(markerId), cardX + padX + 22, ly + 10, cardW - padX * 2 - 22);
    ctx.restore();
    ly += rowHeight;
  }
  ctx.restore();
}

export async function saveOutput(title: string, extension: string, produce: () => Promise<string | Blob>) {
  const safe = title.trim().replace(/[<>:"/\\|?*\u0000-\u001f]/g, "_").replace(/[. ]+$/, "") || "Mind map";
  const filename = (/^(con|aux|prn|nul|com[1-9]|lpt[1-9])(?:\.|$)/i.test(safe) ? "_" : "") + safe + "." + extension;
  if ("__TAURI_INTERNALS__" in window) {
    const path = await save({ defaultPath: filename, filters: [{ name: extension.toUpperCase(), extensions: [extension] }] });
    if (!path) return;
    const data = await produce();
    if (typeof data === "string") await writeTextFile(path, data);
    else await writeFile(path, new Uint8Array(await data.arrayBuffer()));
    return;
  }
  const data = await produce();
  const blob = typeof data === "string" ? new Blob([data], {type: extension === "svg" ? "image/svg+xml" : "text/plain;charset=utf-8"}) : data;
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  link.click();
  window.setTimeout(() => URL.revokeObjectURL(url), 1500);
}

async function renderFullSheet(sheet: Sheet, host: HTMLElement, transparent: boolean, resources?: Record<string,string>, scaleFactor = 2) {
  const index = topicIndex(sheet);
  const [layout, images] = await Promise.all([
    api.computeMindmapLayout(exportLayoutSheet(sheet), false, layoutResourcesForSheet(sheet, resources, index)),
    resolveTopicImages(sheet, resources, index)
  ]);
  const bounds = sceneBounds(layout, sheet), padding = 36;
  const legendMarkers = collectLegendMarkers(sheet);
  // Match Swift Export.swift:1589 & 2177: reserve bottom space and paint Marker Legend when sheet.showLegend is enabled.
  const legendExtraHeight = legendMarkers.length > 0 ? 20 + 22 + legendMarkers.length * 20 + 20 : 0;
  const width = Math.max(legendMarkers.length > 0 ? 168 + 2 * padding : 1, Math.ceil(bounds.width + 2 * padding));
  const height = Math.ceil(bounds.height + 2 * padding + legendExtraHeight);
  // Cap pixel area and longest edge before allocating the backing store in WebKit or WebView2.
  const scale = Math.min(Math.max(1, scaleFactor), 8192 / Math.max(width,height), Math.sqrt(16_000_000 / (width * height)));
  const canvas = host.ownerDocument.createElement("canvas");
  canvas.width = Math.max(1, Math.ceil(width * scale));
  canvas.height = Math.max(1, Math.ceil(height * scale));
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("Canvas 2D is unavailable.");
  ctx.scale(scale,scale);
  const paint = resolveExportPaint(sheet, layout);
  const options: PaintOptions = {
    camera: { x: padding-bounds.x, y: padding-bounds.y, scale: 1 },
    width, height, viewport: {x:bounds.x-padding,y:bounds.y-padding,width,height},
    ...paint,
    accent: "#2B7DE9",
    images, transparentBackground: transparent, grid:false, selected:new Set(), hover:null, drop:null, editing:null, resize:false,
  };
  const topics = new Map(entries(sheet).map(({topic}) => [topic.id,topic]));
  paintScene(ctx,sheet,layout,topics,options);
  if (legendMarkers.length > 0) {
    paintExportLegend(ctx, legendMarkers, padding, height, paint.paper, paint.ink, transparent);
  }
  if (!transparent) {
    // The native raster export composites translucent sheet paper onto white.
    // Fill the full backing store, including any fractional edge left by pixel rounding.
    ctx.save();
    ctx.setTransform(1,0,0,1,0,0);
    ctx.globalCompositeOperation = "destination-over";
    ctx.fillStyle = "#FFFFFF";
    ctx.fillRect(0,0,canvas.width,canvas.height);
    ctx.restore();
  }
  return {canvas,width,height};
}

function imageBlob(canvas: HTMLCanvasElement, mime: string): Promise<Blob> {
  return new Promise((resolve,reject) => canvas.toBlob(data => {
    if (data) resolve(data);
    else reject(new Error("Image encoding failed."));
  }, mime, .95));
}

export async function pngMap(sheet: Sheet, host: HTMLElement, transparent: boolean, resources?: Record<string,string>, scaleFactor = 2) {
  const {canvas} = await renderFullSheet(sheet, host, transparent, resources, scaleFactor);
  try { return await imageBlob(canvas, "image/png"); }
  finally { canvas.width = 1; canvas.height = 1; }
}

function renderHeadingBanner(host: HTMLElement, title: string, widthPx: number, scaleFactor: number, transparent: boolean) {
  const heightPx = Math.round(28 * scaleFactor);
  const banner = host.ownerDocument.createElement("canvas");
  banner.width = Math.max(1, widthPx);
  banner.height = Math.max(1, heightPx);
  const ctx = banner.getContext("2d");
  if (ctx) {
    if (!transparent) {
      ctx.fillStyle = "#FFFFFF";
      ctx.fillRect(0, 0, banner.width, banner.height);
    }
    ctx.fillStyle = "#334155";
    ctx.font = `600 ${Math.round(15 * scaleFactor)}px -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", sans-serif`;
    ctx.textBaseline = "middle";
    ctx.fillText(title, Math.round(12 * scaleFactor), Math.round(heightPx / 2));
  }
  return banner;
}

export async function pngWorkbook(sheets: readonly Sheet[], host: HTMLElement, transparent: boolean, resources?: Record<string,string>, scaleFactor = 2) {
  if (sheets.length <= 1) return pngMap(sheets[0], host, transparent, resources, scaleFactor);
  const rendered: { title: string; canvas: HTMLCanvasElement; width: number; height: number }[] = [];
  try {
    for (const s of sheets) {
      const r = await renderFullSheet(s, host, transparent, resources, scaleFactor);
      rendered.push({ title: s.title, ...r });
    }
    const gap = Math.round(24 * Math.max(1, scaleFactor));
    const headingH = Math.round(28 * Math.max(1, scaleFactor));
    const totalW = Math.max(...rendered.map(r => r.canvas.width));
    const totalH = rendered.reduce((sum, r, i) => sum + headingH + r.canvas.height + (i > 0 ? gap : 0), 0);
    const out = host.ownerDocument.createElement("canvas");
    out.width = Math.max(1, totalW);
    out.height = Math.max(1, totalH);
    const ctx = out.getContext("2d");
    if (!ctx) throw new Error("Canvas 2D is unavailable.");
    if (!transparent) {
      ctx.fillStyle = "#FFFFFF";
      ctx.fillRect(0, 0, out.width, out.height);
    }
    let y = 0;
    for (const r of rendered) {
      const x = Math.floor((out.width - r.canvas.width) / 2);
      const banner = renderHeadingBanner(host, r.title, r.canvas.width, Math.max(1, scaleFactor), transparent);
      ctx.drawImage(banner, x, y);
      banner.width = 1; banner.height = 1;
      ctx.drawImage(r.canvas, x, y + headingH);
      y += headingH + r.canvas.height + gap;
    }
    try { return await imageBlob(out, "image/png"); }
    finally { out.width = 1; out.height = 1; }
  } finally {
    for (const r of rendered) { r.canvas.width = 1; r.canvas.height = 1; }
  }
}

export function stripSvgBackground(raw: string): string {
  // Remove full-canvas background <rect ... fill="..."/> emitted immediately after <title>...</title> in svg_export.rs.
  return raw.replace(/(<title>[\s\S]*?<\/title>\s*)(?:<rect\s+x="[^"]+"\s+y="[^"]+"\s+width="[^"]+"\s+height="[^"]+"\s+fill="[^"]+"\s*\/>\s*)+/i, "$1");
}

export function svgWorkbook(svgs: readonly string[], transparent: boolean): string {
  const cleaned = transparent ? svgs.map(stripSvgBackground) : svgs;
  if (cleaned.length <= 1) return cleaned[0] ?? "";
  const parsed = cleaned.map((raw, idx) => {
    const wMatch = raw.match(/\bwidth="([\d.]+)"/);
    const hMatch = raw.match(/\bheight="([\d.]+)"/);
    const vbMatch = raw.match(/\bviewBox="([^"]+)"/);
    const titleMatch = raw.match(/<title>([\s\S]*?)<\/title>/i);
    const titleText = titleMatch?.[1]?.trim() || `Sheet ${idx + 1}`;
    let width = wMatch ? Number(wMatch[1]) : 800;
    let height = hMatch ? Number(hMatch[1]) : 600;
    if ((!wMatch || !hMatch) && vbMatch) {
      const parts = vbMatch[1].trim().split(/[\s,]+/).map(Number);
      if (parts.length === 4 && Number.isFinite(parts[2]) && Number.isFinite(parts[3])) {
        width = parts[2];
        height = parts[3];
      }
    }
    const prefix = `s${idx}-`;
    const inner = raw
      .replace(/^[\s\S]*?<svg[^>]*>/i, "")
      .replace(/<\/svg>\s*$/i, "")
      .replace(/\bid="([^"]+)"/g, (_, id: string) => `id="${prefix}${id}"`)
      .replace(/\b(xlink:href|href)="#([^"]+)"/g, (_, attr: string, id: string) => `${attr}="#${prefix}${id}"`)
      .replace(/url\(#([^)]+)\)/g, (_, id: string) => `url(#${prefix}${id})`);
    return { width, height, viewBox: vbMatch?.[1] ?? `0 0 ${width} ${height}`, titleText, inner };
  });
  const gap = 24;
  const headingH = 28;
  const totalW = Math.max(...parsed.map(p => p.width));
  const totalH = parsed.reduce((sum, p, i) => sum + headingH + p.height + (i > 0 ? gap : 0), 0);
  let y = 0;
  const groups = parsed.map(p => {
    const x = Math.floor((totalW - p.width) / 2);
    // Match Swift Export.swift:1647: render a visible sheet heading above each sheet in multi-sheet workbook exports.
    const heading = `<text x="${x + 12}" y="${y + 19}" font-family="-apple-system,Segoe UI,PingFang SC,Microsoft YaHei,sans-serif" font-size="15" font-weight="600" fill="#334155">${p.titleText}</text>`;
    const chunk = `${heading}<svg x="${x}" y="${y + headingH}" width="${p.width}" height="${p.height}" viewBox="${p.viewBox}">${p.inner}</svg>`;
    y += headingH + p.height + gap;
    return chunk;
  });
  const bg = transparent ? "" : `<rect width="${totalW}" height="${totalH}" fill="#FFFFFF"/>`;
  return `<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="${totalW}" height="${totalH}" viewBox="0 0 ${totalW} ${totalH}">${bg}${groups.join("")}</svg>`;
}

export async function pdfWorkbook(sheets: readonly Sheet[], host: HTMLElement, resources?: Record<string,string>) {
  const pages: { jpeg: ArrayBuffer; iw: number; ih: number; w: string; h: string }[] = [];
  const includeHeading = sheets.length > 1;
  for (const sheet of sheets) {
    const {canvas,width,height} = await renderFullSheet(sheet, host, false, resources);
    let pageCanvas = canvas, pageWidth = width, pageHeight = height;
    if (includeHeading) {
      const scale = canvas.width / Math.max(1, width);
      const headingCssH = 28;
      const headingPx = Math.round(headingCssH * scale);
      const merged = host.ownerDocument.createElement("canvas");
      merged.width = canvas.width;
      merged.height = canvas.height + headingPx;
      const mctx = merged.getContext("2d");
      if (mctx) {
        mctx.fillStyle = "#FFFFFF";
        mctx.fillRect(0, 0, merged.width, merged.height);
        const banner = renderHeadingBanner(host, sheet.title, canvas.width, scale, false);
        mctx.drawImage(banner, 0, 0);
        banner.width = 1; banner.height = 1;
        mctx.drawImage(canvas, 0, headingPx);
        canvas.width = 1; canvas.height = 1;
        pageCanvas = merged;
        pageHeight = height + headingCssH;
      }
    }
    const iw = pageCanvas.width, ih = pageCanvas.height;
    let jpeg: ArrayBuffer;
    try { jpeg = await (await imageBlob(pageCanvas, "image/jpeg")).arrayBuffer(); }
    finally { pageCanvas.width = 1; pageCanvas.height = 1; }
    const ratio = Math.min(.75, 14400 / Math.max(pageWidth,pageHeight));
    pages.push({ jpeg, iw, ih, w: (pageWidth*ratio).toFixed(3), h: (pageHeight*ratio).toFixed(3) });
  }
  const encoder = new TextEncoder(), parts: BlobPart[] = [], offsets = [0];
  let length = 0;
  function append(value: string | ArrayBuffer) {
    const bytes = typeof value === "string" ? encoder.encode(value) : value;
    parts.push(bytes);
    length += bytes.byteLength;
  }
  function begin() {
    offsets.push(length);
    append(String(offsets.length - 1) + " 0 obj\n");
  }
  const kids = pages.map((_, i) => `${3 + i * 3} 0 R`).join(" ");
  append("%PDF-1.4\n");
  begin(); append("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
  begin(); append(`<< /Type /Pages /Count ${pages.length} /Kids [${kids}] >>\nendobj\n`);
  for (let i = 0; i < pages.length; i++) {
    const p = pages[i];
    const imgObj = 4 + i * 3;
    const contentObj = 5 + i * 3;
    const stream = `q\n${p.w} 0 0 ${p.h} 0 0 cm\n/Map Do\nQ\n`;
    begin(); append(`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${p.w} ${p.h}] /Resources << /XObject << /Map ${imgObj} 0 R >> >> /Contents ${contentObj} 0 R >>\nendobj\n`);
    begin(); append(`<< /Type /XObject /Subtype /Image /Width ${p.iw} /Height ${p.ih} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${p.jpeg.byteLength} >>\nstream\n`);
    append(p.jpeg); append("\nendstream\nendobj\n");
    begin(); append(`<< /Length ${stream.length} >>\nstream\n${stream}endstream\nendobj\n`);
  }
  const xref = length;
  const totalObjs = offsets.length;
  append(`xref\n0 ${totalObjs}\n0000000000 65535 f \n`);
  for (const offset of offsets.slice(1)) append(String(offset).padStart(10, "0") + " 00000 n \n");
  append(`trailer\n<< /Size ${totalObjs} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`);
  return new Blob(parts,{type:"application/pdf"});
}

export async function pdfMap(sheet: Sheet, host: HTMLElement, resources?: Record<string,string>) {
  return pdfWorkbook([sheet], host, resources);
}
