import { api } from "../../api/tauri";
import type { Excerpt, Flashcard, Topic, Workbook } from "../../types/aexus";
import { sourcesFor } from "../mindmap/SourceMerge";
import { commentsOf, rawDetail } from "../study/StudyCardModel";
import type { Translate } from "./ReviewContent";

export interface ReviewSourceContext {
  topic?: Topic;
  ancestors: Topic[];
  siblings: Topic[];
  children: Topic[];
  links: {id:string; topic?:Topic}[];
  excerpts: Excerpt[];
  primary?: Excerpt;
  imagePath?: string;
}

// UUID case is not significant. Opaque import identifiers remain case sensitive.
function key(value: unknown) {
  if (typeof value !== "string" || !value.trim()) return "";
  return /^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(value) ? value.toLowerCase() : value;
}
function ordered(nodes: Topic[]) {
  // The workbook array carries the current order after editing. Use an imported order only when complete.
  const order = nodes.map(node => rawDetail(node).sortOrder);
  if (!order.every(value => typeof value === "number" && Number.isFinite(value))) return nodes;
  return nodes.map((node, index) => ({ node, order: order[index] }))
    .sort((a,b) => Number(a.order) - Number(b.order) || a.node.id.localeCompare(b.node.id)).map(row => row.node);
}

type Neighborhood = Omit<ReviewSourceContext, "excerpts" | "imagePath">;

// Build one alias and parent index for a study revision. Flipping or stepping
// through a queue never needs to traverse the entire workbook again.
function indexTopics(book: Workbook) {
  const lookup = new Map<string, Topic | null>();
  const parents = new Map<Topic, Topic | null>();
  const sheets = new Map<Topic, Workbook["sheets"][number]>();
  const bySheet = new Map<Workbook["sheets"][number], Map<string,Topic>>();
  for (const sheet of book.sheets) {
    const byID = new Map<string,Topic>();
    bySheet.set(sheet, byID);
    const todo = [sheet.root, ...sheet.floating].map(topic => ({topic, parent: null as Topic | null}));
    while (todo.length) {
      const {topic,parent} = todo.pop()!;
      if (parents.has(topic)) continue;
      parents.set(topic, parent);
      sheets.set(topic, sheet);
      byID.set(topic.id,topic);
      const archived = topic.extras.aexusMergedTopics;
      for (const row of [topic, ...Array.isArray(archived) ? archived : []] as Partial<Topic>[]) {
        for (const alias of [row?.id,row?.foreignID,row?.extras?.["aexus.margin.legacyNodeID"]]) {
          const id = key(alias);
          if (id) lookup.set(id, !lookup.has(id) || lookup.get(id) === topic ? topic : null);
        }
      }
      for (const child of topic.children) todo.push({topic:child,parent:topic});
    }
  }
  const find = (id:string,t:Translate) => {
    const topic = lookup.get(key(id));
    if (topic === null) throw new Error(t("来源卡片对应多个脑图节点", "Several topics match the source card"));
    return topic;
  };
  const neighborhood = (id:string,t:Translate):Neighborhood => {
    const topic=find(id,t);
    if (!topic) return {ancestors:[],siblings:[],children:[],links:[]};
    const sheet = sheets.get(topic)!, byID = bySheet.get(sheet)!;
    const ancestors: Topic[] = [];
    for (let p = parents.get(topic); p; p = parents.get(p)) ancestors.push(p);
    const siblings = (ancestors[0]?.children ?? [sheet.root,...sheet.floating]).filter(peer => peer !== topic);
    const links = sheet.relationships.flatMap(link => {
      const other = link.source === topic.id ? link.target : link.target === topic.id ? link.source : undefined;
      return other === undefined ? [] : [{id: link.id, topic: byID.get(other)}];
    });
    return {topic, ancestors: ancestors.reverse(), children: ordered(topic.children), siblings: ordered(siblings), links};
  };
  return {find,neighborhood};
}

// One lazy snapshot per mounted study and read revision. Both the image and drawer can
// request the same excerpt. A failed read is discarded so reopening the drawer retries.
export function createReviewResources(studyID: string) {
  let index: Promise<Map<string,Excerpt>> | undefined;
  let indexByTopic: Promise<ReturnType<typeof indexTopics>> | undefined;
  const topics = () => indexByTopic ??= api.getStudyWorkbook(studyID).then(snapshot => indexTopics(snapshot.workbook))
    .catch(error => { indexByTopic = undefined; throw error; });
  const excerpts = () => index ??= api.listExcerpts(studyID).then(rows => {
    const byID = new Map<string,Excerpt>();
    for (const row of rows) {
      if (row.studySetID !== studyID) continue;
      const id = key(row.id);
      if (byID.has(id)) throw new Error("Ambiguous review excerpt ID");
      byID.set(id, row);
    }
    return byID;
  }).catch(error => { index = undefined; throw error; });
  return {
    excerpts,
    image: async (id: string) => (await excerpts()).get(key(id))?.imagePath ?? null,
    neighborhood: async (id:string,t:Translate) => (await topics()).neighborhood(id,t),
    comments: async (id:string,t:Translate) => {
      const topic=(await topics()).find(id,t);
      return topic ? commentsOf(topic).filter(c=>c.content?.trim()) : [];
    },
  };
}
export type ReviewResources = ReturnType<typeof createReviewResources>;

function relatedExcerpts(card: Flashcard, topic: Topic | undefined, byID: ReadonlyMap<string,Excerpt>) {
  const ids = new Set<string>();
  ids.add(key(card.sourceExcerptID));
  if (topic) {
    const detail = rawDetail(topic);
    ids.add(key(detail.excerptID));
    if (Array.isArray(detail.mergedExcerptIDs)) for (const raw of detail.mergedExcerptIDs) ids.add(key(raw));
    for (const source of sourcesFor(topic)) ids.add(key(source.extras.aexusExcerptID));
  }
  ids.delete("");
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
export async function reviewSourceContext(card: Flashcard, includeMap: boolean, t: Translate, resources: ReviewResources): Promise<ReviewSourceContext> {
  const id = includeMap ? key(card.sourceNodeID) : "";
  const [neighborhood, rows] = await Promise.all([
    id ? resources.neighborhood(id,t) : undefined,
    id || card.sourceExcerptID ? resources.excerpts() : new Map<string,Excerpt>(),
  ]);
  const graph: Neighborhood = neighborhood ??
    {ancestors: [], siblings: [], children: [], links: []};
  const excerpts = relatedExcerpts(card, graph.topic, rows);
  const primary = rows.get(key(card.sourceExcerptID));
  return {...graph, excerpts, primary, imagePath: card.imagePath ?? primary?.imagePath ?? undefined};
}
