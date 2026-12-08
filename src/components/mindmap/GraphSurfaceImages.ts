import type { LayoutNode, Sheet, Topic } from "../../types/aexus";
import type { Box, Point } from "./GraphSurfaceGeometry";
import { imageResourceName } from "./MapLayoutResources";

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

const decoded = new WeakMap<Topic, { src:string; result:Promise<HTMLImageElement | null> }>();

function decode(topic: Topic, src: string) {
  const known = decoded.get(topic);
  if (known?.src === src) return known.result;
  const result = new Promise<HTMLImageElement | null>((resolve) => {
    const image = new Image();
    image.onload = () => resolve(image.naturalWidth && image.naturalHeight ? image : null);
    image.onerror = () => resolve(null);
    image.src = src;
  });
  decoded.set(topic, { src, result });
  return result;
}

export async function resolveTopicImages(sheet: Sheet, resources?: Resources): Promise<Map<string,HTMLImageElement>> {
  const pending: Promise<void>[] = [], result = new Map<string,HTMLImageElement>();
  const stack = [sheet.root, ...(sheet.floating ?? [])], seen = new Set<string>();
  while (stack.length) {
    const topic = stack.pop()!;
    if (seen.has(topic.id)) continue;
    seen.add(topic.id);
    for (const child of topic.children) stack.push(child);
    const src = source(topic, resources);
    if (src) pending.push(decode(topic, src).then(image => { if (image) result.set(topic.id, image); }));
  }
  await Promise.all(pending);
  return result;
}
