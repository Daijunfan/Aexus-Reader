import type { Sheet, Topic } from "../../types/aexus";

type Resources = Record<string,string>;

export function imageResourceName(topic:Topic, resources?:Resources):string | undefined {
  if (!resources) return;
  const image = (topic as Topic & {image?:unknown}).image;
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

export function layoutResourcesForSheet(sheet:Sheet, resources?:Resources):Resources | undefined {
  if (!resources) return;
  const used:Resources = Object.create(null);
  const topics=[sheet.root,...(sheet.floating??[])], seen=new Set<string>();
  while(topics.length){
    const topic=topics.pop()!;
    if(seen.has(topic.id))continue;
    seen.add(topic.id);
    const name=imageResourceName(topic,resources);
    if(name)used[name]=resources[name];
    for(const child of topic.children)topics.push(child);
  }
  return Object.keys(used).length ? used : undefined;
}
