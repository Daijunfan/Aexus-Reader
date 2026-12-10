import { api } from "../../api/tauri";
import { save } from "@tauri-apps/plugin-dialog";
import { writeFile, writeTextFile } from "@tauri-apps/plugin-fs";
import type { Sheet } from "../../types/aexus";
import { sceneBounds } from "./GraphSurfaceGeometry";
import { exportLayoutSheet, resolveExportPaint } from "./GraphSurfacePalette";
import { layoutResourcesForSheet, topicIndex } from "./MapLayoutResources";
import { paintScene, type PaintOptions } from "./GraphSurfacePaint";
import { resolveTopicImages } from "./GraphSurfaceImages";
import { entries } from "./workbookEditing";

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

async function renderFullSheet(sheet: Sheet, host: HTMLElement, transparent: boolean, resources?: Record<string,string>) {
  const index = topicIndex(sheet);
  const [layout, images] = await Promise.all([
    api.computeMindmapLayout(exportLayoutSheet(sheet), false, layoutResourcesForSheet(sheet, resources, index)),
    resolveTopicImages(sheet, resources, index)
  ]);
  const bounds = sceneBounds(layout, sheet), padding = 36;
  const width = Math.ceil(bounds.width + 2 * padding), height = Math.ceil(bounds.height + 2 * padding);
  // Cap pixel area and longest edge before allocating the backing store in WebKit or WebView2.
  const scale = Math.min(2, 8192 / Math.max(width,height), Math.sqrt(16_000_000 / (width * height)));
  const canvas = host.ownerDocument.createElement("canvas");
  canvas.width = Math.max(1, Math.ceil(width * scale));
  canvas.height = Math.max(1, Math.ceil(height * scale));
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("Canvas 2D is unavailable.");
  ctx.scale(scale,scale);
  const options: PaintOptions = {
    camera: { x: padding-bounds.x, y: padding-bounds.y, scale: 1 },
    width, height, viewport: {x:bounds.x-padding,y:bounds.y-padding,width,height},
    ...resolveExportPaint(sheet, layout),
    accent: "#2B7DE9",
    images, transparentBackground: transparent, grid:false, selected:new Set(), hover:null, drop:null, editing:null, resize:false,
  };
  const topics = new Map(entries(sheet).map(({topic}) => [topic.id,topic]));
  paintScene(ctx,sheet,layout,topics,options);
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

export async function pngMap(sheet: Sheet, host: HTMLElement, transparent: boolean, resources?: Record<string,string>) {
  const {canvas} = await renderFullSheet(sheet, host, transparent, resources);
  try { return await imageBlob(canvas, "image/png"); }
  finally { canvas.width = 1; canvas.height = 1; }
}

export async function pdfMap(sheet: Sheet, host: HTMLElement, resources?: Record<string,string>) {
  const {canvas,width,height} = await renderFullSheet(sheet, host, false, resources);
  const iw = canvas.width, ih = canvas.height;
  let jpeg: ArrayBuffer;
  try { jpeg = await (await imageBlob(canvas, "image/jpeg")).arrayBuffer(); }
  finally { canvas.width = 1; canvas.height = 1; }
  // PDF points at 96 CSS px/inch, capped at the PDF 1.4 single-page limit.
  const ratio = Math.min(.75, 14400 / Math.max(width,height));
  const w = (width*ratio).toFixed(3), h = (height*ratio).toFixed(3);
  const stream = "q\n" + w + " 0 0 " + h + " 0 0 cm\n/Map Do\nQ\n";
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
  append("%PDF-1.4\n");
  begin(); append("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
  begin(); append("<< /Type /Pages /Count 1 /Kids [3 0 R] >>\nendobj\n");
  begin(); append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 " + w + " " + h + "] /Resources << /XObject << /Map 4 0 R >> >> /Contents 5 0 R >>\nendobj\n");
  begin(); append("<< /Type /XObject /Subtype /Image /Width " + iw + " /Height " + ih + " /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length " + jpeg.byteLength + " >>\nstream\n");
  append(jpeg); append("\nendstream\nendobj\n");
  begin(); append("<< /Length " + stream.length + " >>\nstream\n" + stream + "endstream\nendobj\n");
  const xref = length;
  append("xref\n0 6\n0000000000 65535 f \n");
  for (const offset of offsets.slice(1)) append(String(offset).padStart(10, "0") + " 00000 n \n");
  append("trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n" + xref + "\n%%EOF\n");
  return new Blob(parts,{type:"application/pdf"});
}
