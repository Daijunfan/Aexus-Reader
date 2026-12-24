import { invoke } from "@tauri-apps/api/core";
import { useLayoutEffect, useState } from "react";
import type { PdfRenderedTile, ThemePreset } from "../types/aexus";

// Mirrors raster_payload in commands/reader.rs. The PNG is never JSON-serialized.
const headerBytes = 84;

function encodeLegacy(bytes: Uint8Array): string {
  // Multiple of three so only the final chunk can have padding.
  const parts: string[] = [];
  for (let i = 0; i < bytes.length; i += 12288) {
    parts.push(btoa(String.fromCharCode(...bytes.subarray(i, i + 12288))));
  }
  return parts.join("");
}

export async function renderPdfPage(
  documentId: string, pageIndex: number, scale: number, theme: ThemePreset, background = false,
): Promise<PdfRenderedTile> {
  const response = await invoke<ArrayBuffer | number[]>("render_pdf_page_bytes", {
    documentId, pageIndex, scale, theme, background,
  });
  const buffer = response instanceof ArrayBuffer ? response : Uint8Array.from(response).buffer;
  const view = new DataView(buffer);
  if (view.byteLength < headerBytes + 24 || view.getUint32(0) !== 0x41525031 ||
      view.getUint32(4, true) > 1 || view.getInt32(8, true) !== pageIndex ||
      view.getUint32(headerBytes) !== 0x89504e47 || view.getUint32(headerBytes + 4) !== 0x0d0a1a0a) {
    throw new Error("Invalid PDF raster response");
  }
  const widthPx = view.getUint32(12, true), heightPx = view.getUint32(16, true);
  const f64 = (offset: number) => view.getFloat64(offset, true);
  const pageWidthPt = f64(20), pageHeightPt = f64(28);
  const displayToPage = view.getUint32(4, true)
    ? [f64(36), f64(44), f64(52), f64(60), f64(68), f64(76)] as const : undefined;
  if (!widthPx || !heightPx || view.getUint32(headerBytes + 16) !== widthPx ||
      view.getUint32(headerBytes + 20) !== heightPx ||
      !Number.isFinite(pageWidthPt) || !Number.isFinite(pageHeightPt) ||
      pageWidthPt <= 0 || pageHeightPt <= 0 || (displayToPage && !displayToPage.every(Number.isFinite))) {
    throw new Error("Invalid PDF raster geometry");
  }
  // Geometry probes don't need a Blob. Old data-URL clients alone pay for encoding.
  const png = new Uint8Array(buffer, headerBytes);
  let blob: Blob | undefined, encoded: string | undefined;
  return {
    pageIndex, widthPx, heightPx, pageWidthPt, pageHeightPt, displayToPage,
    get pngBlob() { return blob ??= new Blob([png], { type: "image/png" }); },
    get pngBase64() { return encoded ??= encodeLegacy(png); },
  };
}

type Lease = { url: string; release: () => void };
type Entry = { url: string; users: number; timer?: number };
const urls = new WeakMap<Blob, Entry>();

/** Hold a URL through asynchronous decode or paint. Each consumer releases its own lease. */
export function acquirePdfTileUrl(tile: PdfRenderedTile): Lease {
  const blob = tile.pngBlob;
  if (!blob) return { url: "data:image/png;base64," + tile.pngBase64, release() {} };
  const entry: Entry = urls.get(blob) ?? { url: URL.createObjectURL(blob), users: 0 };
  urls.set(blob, entry);
  window.clearTimeout(entry.timer);
  entry.users++;
  let held = true;
  return {
    url: entry.url,
    release() {
      if (!held) return;
      held = false;
      if (--entry.users) return;
      // Let a decoded image pass from the preload effect to the mounted page.
      entry.timer = window.setTimeout(() => {
        if (!entry.users && urls.get(blob) === entry) {
          urls.delete(blob);
          URL.revokeObjectURL(entry.url);
        }
      }, 100);
    },
  };
}

/** Create URLs only on commit. An abandoned render must not retain a native Blob URL. */
export function usePdfTileUrl(tile: PdfRenderedTile | null | undefined): string | undefined {
  const [source, setSource] = useState<{ tile: PdfRenderedTile; url: string }>();
  useLayoutEffect(() => {
    if (!tile) { setSource(undefined); return; }
    const lease = acquirePdfTileUrl(tile);
    setSource({ tile, url: lease.url });
    return lease.release;
  }, [tile]);
  if (!tile) return undefined;
  if (source?.tile === tile) return source.url;
  return (tile.pngBlob && urls.get(tile.pngBlob)?.url) ?? source?.url;
}
