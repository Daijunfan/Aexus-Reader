import type { Sheet, Topic } from "../../types/aexus";

type Resources = Record<string,string>;

export function imageResourceName(topic:Topic, resources?:Resources):string | undefined {
  if (!resources) return;
  const image = (topic as Topic & {image?:unknown}).image;
  // A persisted null is an explicit removal. Retained archive metadata must not revive it.
  if (image === null) return;
  const metadata = image && typeof image === "object" ? image : topic.extras?.image;
  const uri = typeof image === "string" && image.trim() ? image.trim()
    : metadata && typeof metadata === "object" && "src" in metadata && typeof metadata.src === "string" ? metadata.src.trim() : "";
  if (!uri || uri.startsWith("//") || uri.startsWith("iVBOR") || uri.startsWith("/9j/")) return;
  const name = uri.replace(/^xap:/,"").replace(/^\/+/,"");
  const valid = (key:string) => !!key && !/[:\\\0]/.test(key) && key.split("/").every(part=>!!part && part!=="." && part!=="..");
  const exists = (key:string) => valid(key) && Object.prototype.hasOwnProperty.call(resources,key);
  if (exists(name)) return name;
  if (name.includes("%")) {
    try { const decoded=decodeURIComponent(name); if(exists(decoded))return decoded; }
    catch { return; }
  }
}

/** A single published sheet supplies canvas, image decode and layout-resource lookup. */
export function topicIndex(sheet: Sheet): Map<string, Topic> {
  const topics = new Map<string, Topic>(), pending = [sheet.root, ...(sheet.floating ?? [])];
  while (pending.length) {
    const topic = pending.pop()!;
    if (topics.has(topic.id)) continue;
    topics.set(topic.id, topic);
    for (const child of topic.children) pending.push(child);
  }
  return topics;
}

export function layoutResourcesForSheet(sheet:Sheet, resources?:Resources, index?:ReadonlyMap<string,Topic>):Resources | undefined {
  if (!resources) return;
  const used:Resources = Object.create(null);
  for (const topic of (index ?? topicIndex(sheet)).values()) {
    const name=imageResourceName(topic,resources);
    if(name)used[name]=resources[name];
  }
  return Object.keys(used).length ? used : undefined;
}
