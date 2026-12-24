import type { AexusDocument, PdfRenderedTile, ThemePreset } from "../../types/aexus";

type Geometry = { w: number; h: number; matrix?: readonly number[] };
type Tile = { source: string; theme: ThemePreset; preserve: boolean; paint: string; tile: PdfRenderedTile };

export function pdfSourceKey(db: string, doc: AexusDocument, index: number, source: { sourceId: string; sourcePage: number }) {
  return JSON.stringify([db, doc.id, doc.filePath, doc.fileSize, doc.virtualPDF?.pages[index]?.id, source.sourceId, source.sourcePage]);
}

class Registry<T> {
  private readonly entries = new Map<string, T>();
  clear() { this.entries.clear(); }
  get(key: string) {
    const value = this.entries.get(key);
    if (value !== undefined) this.set(key, value);
    return value;
  }
  set(key: string, value: T) {
    this.entries.delete(key);
    this.entries.set(key, value);
    if (this.entries.size > 4096) this.entries.delete(this.entries.keys().next().value!);
  }
}

export const pdfGeometryCache = new Registry<Geometry>();
export const sheetAspectCache = new Registry<number>();

const MAX_ENTRIES = 36, MAX_BYTES = 64 * 1024 * 1024;
const tiles = new Map<string, { value: Tile; bytes: number; release: () => void }>();
let bytes = 0;

function evict(key: string) {
  const entry = tiles.get(key);
  if (!entry) return;
  tiles.delete(key);
  bytes -= entry.bytes;
  entry.release();
}

export function clearPdfCache() {
  for (const key of tiles.keys()) evict(key);
  pdfGeometryCache.clear();
  sheetAspectCache.clear();
}

export function cachePdfTile(value: Tile, lease: { release: () => void }) {
  const size = value.tile.pngBlob?.size ?? value.tile.pngBase64.length;
  evict(value.paint);
  if (size > MAX_BYTES) { lease.release(); return; }
  tiles.set(value.paint, { value, bytes: size, release: lease.release });
  bytes += size;
  while (tiles.size > MAX_ENTRIES || bytes > MAX_BYTES) evict(tiles.keys().next().value!);
}

export function getCachedPdfTile(paint: string) {
  const entry = tiles.get(paint);
  if (!entry) return;
  tiles.delete(paint);
  tiles.set(paint, entry);
  return entry.value;
}

export function findFallbackCachedTile(source: string, theme: ThemePreset, preserve: boolean) {
  let key: string | undefined;
  for (const { value } of tiles.values()) {
    if (value.source === source && value.theme === theme && value.preserve === preserve) key = value.paint;
  }
  return key === undefined ? undefined : getCachedPdfTile(key);
}
