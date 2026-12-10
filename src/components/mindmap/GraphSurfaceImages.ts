import type { LayoutNode, Sheet, Topic } from "../../types/aexus";
import type { Box, Point } from "./GraphSurfaceGeometry";
import { imageResourceName, topicIndex } from "./MapLayoutResources";

export function placedImage(node:LayoutNode,image?:HTMLImageElement):Box|undefined {
  const r=node.imageRect;
  if(!image||!r||!r.width||!r.height||!image.naturalWidth||!image.naturalHeight)return;
  const factor=Math.min(r.width/image.naturalWidth,r.height/image.naturalHeight);
  const width=image.naturalWidth*factor,height=image.naturalHeight*factor;
  return {x:node.x+r.x+(r.width-width)/2,y:node.y+r.y+(r.height-height)/2,width,height};
}
export function imageCorners(r:Box):Point[] {
  return [{x:r.x,y:r.y},{x:r.x+r.width,y:r.y},{x:r.x+r.width,y:r.y+r.height},{x:r.x,y:r.y+r.height}];
}
export function resizedImage(rect:Box,corner:number,dx:number,dy:number):Box {
  const sx=corner===0||corner===3?-1:1,sy=corner<2?-1:1;
  const proposedW=Math.max(1,rect.width+dx*sx),proposedH=Math.max(1,rect.height+dy*sy);
  const length=Math.max(rect.width,rect.height),uw=rect.width/length,uh=rect.height/length,den=uw*uw+uh*uh;
  const next=Math.max(24,Math.min(2048,proposedW*(uw/den)+proposedH*(uh/den))),width=next*uw,height=next*uh;
  return {width,height,x:rect.x+(sx<0?rect.width-width:0),y:rect.y+(sy<0?rect.height-height:0)};
}

type NativeAttachment = { attachmentName?: unknown; attachmentResource?: unknown };
type Resources = Record<string, string>;

function nonempty(value: unknown): string | undefined {
  return typeof value === "string" && value.trim() ? value.trim() : undefined;
}

function resourceKey(reference?: string) {
  return reference?.replace(/^xap:/i, "").replace(/^\/+/, "");
}

function resourceValue(resources: Resources | undefined, key: string | undefined) {
  if (!resources || !key) return undefined;
  if (Object.prototype.hasOwnProperty.call(resources,key)) return nonempty(resources[key]);
  if (!key.includes("%")) return undefined;
  try {
    const decoded=decodeURIComponent(key);
    return Object.prototype.hasOwnProperty.call(resources,decoded) ? nonempty(resources[decoded]) : undefined;
  } catch { return undefined; }
}

export function topicAttachment(topic?: Topic, resources?: Resources) {
  const media = topic as (Topic & NativeAttachment) | undefined;
  const key = resourceKey(nonempty(media?.attachmentResource));
  const name = nonempty(media?.attachmentName) || key?.split("/").pop();
  if (!name && !key) return undefined;
  const base64 = resourceValue(resources, key);
  return { name: name || key!, href: base64 ? "data:application/octet-stream;base64," + base64 : undefined };
}

function imageType(base64: string, reference?: string) {
  let header: string;
  try { header = atob(base64.slice(0, 128).replace(/\s+/g, "")); }
  catch { return undefined; }
  if (header.startsWith("\x89PNG")) return "png";
  if (header.startsWith("\xff\xd8\xff")) return "jpeg";
  if (header.startsWith("GIF8")) return "gif";
  if (header.startsWith("RIFF") && header.slice(8, 12) === "WEBP") return "webp";
  if (header.startsWith("BM")) return "bmp";
  if (header.slice(4, 8) === "ftyp" && /avif|avis/.test(header.slice(8, 32))) return "avif";
  if (/<svg(?:\s|>)/i.test(header)) return "svg+xml";
  const ext = reference?.split(".").pop()?.toLowerCase();
  return ext && ({ jpg:"jpeg", jpeg:"jpeg", png:"png", gif:"gif", webp:"webp", avif:"avif", svg:"svg+xml", bmp:"bmp", ico:"x-icon" } as Record<string,string>)[ext];
}

function source(topic: Topic, resources?: Resources) {
  const reference = imageResourceName(topic,resources);
  const base64 = reference && resources ? nonempty(resources[reference]) : nonempty(topic.image);
  if (!base64) return undefined;
  if (/^data:image\/(?:png|jpe?g|gif|webp|avif|bmp|x-icon|svg\+xml);base64,/i.test(base64)) return base64.replace(/^data:image\/jpg;/i,"data:image/jpeg;");
  const mime = imageType(base64, reference);
  return mime ? "data:image/" + mime + ";base64," + base64 : undefined;
}

/** Resolve the exact image content for each topic before reusing any pixels. */
export function topicImageSources(index: ReadonlyMap<string, Topic>, resources?: Resources): Map<string, string> {
  const sources = new Map<string, string>();
  for (const topic of index.values()) {
    const src = source(topic, resources);
    if (src) sources.set(topic.id, src);
  }
  return sources;
}

interface DecodedImage {
  result: Promise<HTMLImageElement | null>;
  // Undefined is pending; null is a completed decode that could not produce pixels.
  value?: HTMLImageElement | null;
  cost: number;
}

// The cache retains reusable media, independently of the current sheet's images.
// Bound tiny/failed entries as well as encoded text plus decoded RGBA storage.
const IMAGE_CACHE_MAX_ENTRIES = 128;
const IMAGE_CACHE_MAX_BYTES = 64 * 1024 * 1024;
const IMAGE_DECODE_CONCURRENCY = 4;
const decoded = new Map<string, DecodedImage>();
let decodedBytes = 0;

function imageCost(src: string, image: HTMLImageElement | null = null): number {
  const pixels = image ? image.naturalWidth * image.naturalHeight * 4 : 0;
  return Math.min(IMAGE_CACHE_MAX_BYTES + 1, src.length * 2 + pixels);
}

function trimImageCache(): void {
  while (decoded.size > IMAGE_CACHE_MAX_ENTRIES || decodedBytes > IMAGE_CACHE_MAX_BYTES) {
    const oldest = decoded.entries().next();
    if (oldest.done) break;
    const [src, entry] = oldest.value;
    decoded.delete(src);
    decodedBytes -= entry.cost;
  }
}

function loadImage(src: string): Promise<HTMLImageElement | null> {
  return new Promise(resolve => {
    const image = new Image();
    const finish = (value: HTMLImageElement | null) => {
      image.onload = null;
      image.onerror = null;
      resolve(value);
    };
    image.decoding = "async";
    image.onload = () => {
      if (!image.naturalWidth || !image.naturalHeight) { finish(null); return; }
      // Loading alone may leave raster decoding until the first canvas draw.
      if (typeof image.decode === "function") {
        void image.decode().then(() => finish(image), () => finish(null));
      } else finish(image);
    };
    image.onerror = () => finish(null);
    try { image.src = src; } catch { finish(null); }
  });
}

/** Read without changing cache order during React rendering. */
export function cachedTopicImage(src: string): HTMLImageElement | null | undefined {
  return decoded.get(src)?.value;
}

function decode(src: string): Promise<HTMLImageElement | null> {
  const known = decoded.get(src);
  if (known) {
    decoded.delete(src);
    decoded.set(src, known);
    return known.result;
  }
  const entry: DecodedImage = { result: loadImage(src).catch(() => null), cost: imageCost(src) };
  if (entry.cost > IMAGE_CACHE_MAX_BYTES) return entry.result;
  decoded.set(src, entry);
  decodedBytes += entry.cost;
  trimImageCache();
  void entry.result.then(image => {
    entry.value = image;
    // An evicted in-flight image still belongs to its caller, not to the cache.
    if (decoded.get(src) !== entry) return;
    decodedBytes -= entry.cost;
    entry.cost = imageCost(src, image);
    if (entry.cost > IMAGE_CACHE_MAX_BYTES) { decoded.delete(src); return; }
    decodedBytes += entry.cost;
    trimImageCache();
  });
  return entry.result;
}

/** Cancellation stops queued work; an in-flight decode can serve another canvas. */
export async function resolveTopicImageSources(
  sources: ReadonlyMap<string, string>,
  signal?: AbortSignal,
): Promise<Map<string, HTMLImageElement>> {
  const images = new Map<string, HTMLImageElement>();
  const pending = sources.entries();
  const requestDecodes = new Map<string, Promise<HTMLImageElement | null>>();
  async function worker(): Promise<void> {
    while (!signal?.aborted) {
      const next = pending.next();
      if (next.done) return;
      const [id, src] = next.value;
      let result = requestDecodes.get(src);
      if (!result) {
        result = decode(src);
        requestDecodes.set(src, result);
      }
      const image = await result;
      if (signal?.aborted) return;
      if (image) images.set(id, image);
    }
  }
  await Promise.all(Array.from({ length: Math.min(IMAGE_DECODE_CONCURRENCY, sources.size) }, () => worker()));
  return images;
}

export async function resolveTopicImages(
  sheet: Sheet,
  resources?: Resources,
  index: ReadonlyMap<string, Topic> = topicIndex(sheet),
): Promise<Map<string, HTMLImageElement>> {
  return resolveTopicImageSources(topicImageSources(index, resources));
}
