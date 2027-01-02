import type { PdfRenderedTile } from "../../types/aexus";

export interface CoverPreview {
  failed?: boolean;
  url?: string;
  tile?: PdfRenderedTile;
  text?: string;
  heading?: string;
}

type CoverConsumer = (value: CoverPreview) => void;

interface CoverRequest {
  read: () => Promise<CoverPreview>;
  consumers: Set<CoverConsumer>;
  started: boolean;
}

const cached = new Map<string, CoverPreview>();
const loading = new Map<string, CoverRequest>();
let activeReads = 0;
let cachedBytes = 0;

function previewBytes({ url, tile, text, heading }: CoverPreview): number {
  const tileBytes = tile ? 2 * (tile.pngBlob?.size ?? tile.pngBase64.length) : 0;
  return tileBytes + 2 * ((url?.length ?? 0) + (text?.length ?? 0) + (heading?.length ?? 0));
}

function evict(key: string): void {
  const item = cached.get(key);
  if (item) {
    cachedBytes -= previewBytes(item);
    cached.delete(key);
  }
}

function remember(key: string, preview: CoverPreview): void {
  const bytes = previewBytes(preview);
  const limit = 24 * 1024 * 1024;
  if (bytes > limit) return;
  while (cached.size && (cached.size >= 100 || cachedBytes + bytes > limit)) {
    evict(cached.keys().next().value!);
  }
  cached.set(key, preview);
  cachedBytes += bytes;
}

function finishCover(key: string, request: CoverRequest, value: CoverPreview): void {
  activeReads--;
  if (loading.get(key) === request) {
    loading.delete(key);
    if (!value.failed) remember(key, value);
    for (const publish of request.consumers) publish(value);
  }
  drainCovers();
}

function drainCovers(): void {
  for (const [key, request] of loading) {
    if (activeReads >= 4) break;
    if (request.started) continue;
    request.started = true;
    activeReads++;
    void Promise.resolve().then(request.read).then(
      value => finishCover(key, request, value),
      () => finishCover(key, request, { failed: true }),
    );
  }
}

export function watchDocumentCover(
  key: string,
  read: () => Promise<CoverPreview>,
  publish: CoverConsumer,
): (() => void) | undefined {
  const hit = cached.get(key);
  if (hit) {
    cached.delete(key);
    cached.set(key, hit);
    publish(hit);
    return;
  }
  const request: CoverRequest = loading.get(key) ?? { read, consumers: new Set(), started: false };
  request.consumers.add(publish);
  loading.set(key, request);
  drainCovers();
  return () => {
    request.consumers.delete(publish);
    if (!request.started && !request.consumers.size && loading.get(key) === request) {
      loading.delete(key);
    }
  };
}

export function invalidateDocumentCovers(documentIds: ReadonlySet<string>): void {
  if (!documentIds.size) return;
  for (const key of [...cached.keys(), ...loading.keys()]) {
    const [id] = JSON.parse(key) as [string];
    if (documentIds.has(id)) {
      evict(key);
      loading.delete(key);
    }
  }
}
