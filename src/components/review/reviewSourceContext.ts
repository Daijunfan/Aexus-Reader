import { api } from "../../api/tauri";
import type { Excerpt, Flashcard, Topic, Workbook } from "../../types/aexus";
import { sourcesFor } from "../mindmap/SourceMerge";
import { rawDetail } from "../study/StudyCardModel";
import type { Translate } from "./ReviewContent";

export interface ReviewSourceContext {
  topic?: Topic;
  ancestors: Topic[];
  siblings: Topic[];
  children: Topic[];
  links: {id:string; topic?:Topic}[];
  excerpts: Excerpt[];
  imagePath?: string;
}

// UUID case is not significant. Opaque import identifiers remain case sensitive.
function key(value: unknown) {
  if (typeof value !== "string" || !value.trim()) return "";
  return /^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(value) ? value.toLowerCase() : value;
}
function matches(topic: Topic, id: string) {
  const owns = (candidate: unknown) => {
    if (!candidate || typeof candidate !== "object") return false;
    const row = candidate as Partial<Topic>;
    return [row.id, row.foreignID, row.extras?.["aexus.margin.legacyNodeID"]].some(alias => key(alias) === id);
  };
  const archived = topic.extras.aexusMergedTopics;
  return owns(topic) || Array.isArray(archived) && archived.some(owns);
}
function ordered(nodes: Topic[]) {
  // The workbook array carries the current order after editing. Use an imported order only when complete.
  const order = nodes.map(node => rawDetail(node).sortOrder);
  if (!order.every(value => typeof value === "number" && Number.isFinite(value))) return nodes;
  return nodes.map((node, index) => ({ node, order: order[index] }))
    .sort((a,b) => Number(a.order) - Number(b.order) || a.node.id.localeCompare(b.node.id)).map(row => row.node);
}

type Neighborhood = Omit<ReviewSourceContext, "excerpts" | "imagePath">;

function neighborhood(book: Workbook, id: string, t: Translate): Neighborhood {
  let result: Neighborhood | undefined;
  for (const sheet of book.sheets) {
    const roots = [sheet.root, ...sheet.floating];
    const parents = new Map<Topic, Topic | null>();
    const byID = new Map<string, Topic>();
    const todo = roots.map(topic => ({topic, parent: null as Topic | null}));
    let selected: Topic | undefined;
    while (todo.length) {
      const row = todo.pop();
      if (!row || parents.has(row.topic)) continue;
      const {topic, parent} = row;
      parents.set(topic, parent);
      byID.set(topic.id, topic);
      if (matches(topic, id)) {
        if (selected || result) throw new Error(t("来源卡片对应多个脑图节点", "Several topics match the source card"));
        selected = topic;
      }
      for (const child of topic.children) todo.push({topic: child, parent: topic});
    }
    if (!selected) continue;
    const topic = selected, parent = parents.get(topic);
    const ancestors: Topic[] = [];
    for (let p = parent; p; p = parents.get(p)) ancestors.push(p);
    const siblings = (parent?.children ?? roots).filter(peer => peer !== topic);
    const links = sheet.relationships.flatMap(link => {
      const other = link.source === topic.id ? link.target : link.target === topic.id ? link.source : undefined;
      return other === undefined ? [] : [{id: link.id, topic: byID.get(other)}];
    });
    result = {topic, ancestors: ancestors.reverse(), children: ordered(topic.children), siblings: ordered(siblings), links};
  }
  return result ?? {ancestors: [], siblings: [], children: [], links: []};
}

function relatedExcerpts(card: Flashcard, topic: Topic | undefined, rows: Excerpt[]) {
  const ids = new Set<string>();
  ids.add(key(card.sourceExcerptID));
  if (topic) {
    const detail = rawDetail(topic);
    ids.add(key(detail.excerptID));
    if (Array.isArray(detail.mergedExcerptIDs)) for (const raw of detail.mergedExcerptIDs) ids.add(key(raw));
    for (const source of sourcesFor(topic)) ids.add(key(source.extras.aexusExcerptID));
  }
  ids.delete("");
  const byID = new Map(rows.filter(row => row.studySetID === card.studySetID).map(row => [key(row.id),row]));
  return Array.from(ids).flatMap(id => byID.get(id) ?? []);
}

export interface ReviewBranch {
  studyID: string;
  title: string;
  includes(card: Flashcard): boolean;
}

/** Follow the actual tree, including folded descendants, never relationships to other branches. */
export function reviewBranch(studyID:string, root:Topic):ReviewBranch {
  const seen = new Set<Topic>(), ids = new Set<string>(), pending = [root];
  while (pending.length) {
    const topic = pending.pop();
    if (!topic || seen.has(topic)) continue;
    seen.add(topic);
    for (const alias of [topic.id,topic.foreignID,topic.extras["aexus.margin.legacyNodeID"]]) {
      const id = key(alias);
      if (id) ids.add(id);
    }
    for (const child of topic.children) pending.push(child);
  }
  return {studyID,title:root.title,includes:card=>card.studySetID===studyID&&ids.has(key(card.sourceNodeID))};
}

/** Resolve the entire study once. An excerpt merged from another book must retain its own address. */
export async function reviewSourceContext(card: Flashcard, includeMap: boolean, t: Translate): Promise<ReviewSourceContext> {
  const id = includeMap ? key(card.sourceNodeID) : "";
  const [snapshot, rows] = await Promise.all([
    id ? api.getStudyWorkbook(card.studySetID) : undefined,
    id || card.sourceExcerptID ? api.listExcerpts(card.studySetID) : [],
  ]);
  const graph: Neighborhood = snapshot ? neighborhood(snapshot.workbook, id, t) :
    {ancestors: [], siblings: [], children: [], links: []};
  const excerpts = relatedExcerpts(card, graph.topic, rows);
  const primary = excerpts.find(row => key(row.id) === key(card.sourceExcerptID));
  return {...graph, excerpts, imagePath: card.imagePath ?? primary?.imagePath ?? undefined};
}
