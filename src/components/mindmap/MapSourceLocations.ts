import { useLayoutEffect, useRef } from "react";
import { api } from "../../api/tauri";
import { useLiveCommands, type LiveRequest } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";
import type { CodableRect, Excerpt, Topic, Workbook } from "../../types/aexus";
import { sourcesFor } from "./SourceMerge";

interface SourceOwner {
  host: () => HTMLElement | null;
  book: () => Workbook;
  studySetId?: string;
}
interface Location {
  documentID: string;
  pageIndex: number;
  excerptID?: string;
  rects?: CodableRect[];
}
const legacy = "aexus.margin.legacyNodeID";
const details = "aexus.margin.nodeDetails";
const uuid = /^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i;

function key(raw: unknown): string | undefined {
  if (typeof raw !== "string" || !raw.trim()) return;
  const id = raw.trim();
  return uuid.test(id) ? id.toLowerCase() : id;
}
function record(raw: unknown): Record<string,unknown> | undefined {
  return raw !== null && typeof raw === "object" && !Array.isArray(raw) ? raw as Record<string,unknown> : undefined;
}
function pageNumber(raw: unknown): number | undefined {
  const page = typeof raw === "number" ? raw : typeof raw === "string" && /^\d+$/.test(raw.trim()) ? Number(raw) : NaN;
  return Number.isSafeInteger(page) && page >= 0 ? page : undefined;
}
function rectList(raw: unknown): CodableRect[] {
  const items = Array.isArray(raw) ? raw : [raw];
  return items.filter((value): value is CodableRect => {
    const r = record(value);
    return !!r && [r.x,r.y,r.width,r.height].every(n => typeof n === "number" && Number.isFinite(n)) &&
      Number(r.width) > 0 && Number(r.height) > 0;
  });
}

function topicOwners(book: Workbook) {
  // Same-topic aliases may agree; a second live owner makes this spelling ambiguous.
  const owners = new Map<string, Topic | null>();
  function add(raw: unknown, owner: Topic) {
    const id = key(raw);
    if (!id) return;
    if (!owners.has(id)) owners.set(id,owner);
    else if (owners.get(id) !== owner) owners.set(id,null);
  }
  for (const sheet of book.sheets) {
    const pending = [sheet.root,...sheet.floating], visited = new Set<Topic>();
    while (pending.length) {
      const topic = pending.pop()!;
      if (visited.has(topic)) continue;
      visited.add(topic);
      add(topic.id,topic); add(topic.foreignID,topic); add(topic.extras[legacy],topic);
      const archive = topic.extras.aexusMergedTopics;
      if (Array.isArray(archive)) {
        for (const item of archive) {
          const stored = record(item);
          if (stored) {
            add(stored.id,topic); add(stored.foreignID,topic); add(record(stored.extras)?.[legacy],topic);
          }
        }
      }
      for (const child of topic.children) pending.push(child);
    }
  }
  return owners;
}

function allowedDocuments(studyID:string) {
  const state = useAexusStore.getState();
  if (state.route.kind !== "study" || state.route.studySetId !== studyID) throw new Error("The source study is no longer active");
  const study = state.studySets.find(item => item.id === studyID && !item.isTrashed);
  if (!study) throw new Error("The source study no longer exists");
  const linked = new Set(study.documentIDs);
  const docs = new Map<string,string>();
  for (const doc of state.documents) {
    if (!doc.isTrashed && linked.has(doc.id)) docs.set(key(doc.id)!,doc.id);
  }
  return docs;
}

function locations(topic: Topic, owners: Map<string,Topic|null>, excerpts: Excerpt[], studyID: string, docs: Map<string,string>) {
  const byExcerpt = new Map<string,Excerpt | null>();
  for (const ex of excerpts) {
    const id = key(ex.id);
    if (ex.studySetID !== studyID || !id) continue;
    if (byExcerpt.has(id)) byExcerpt.set(id,null);
    else byExcerpt.set(id,ex);
  }
  const captured = new Map<string,Location>(), coordinates = new Map<string,Location>();
  function storeExcerpt(ex: Excerpt, fallback?: Location) {
    const documentID = docs.get(key(ex.documentID) ?? ""), pageIndex = pageNumber(ex.pageIndex), id = key(ex.id);
    if (!documentID || pageIndex === undefined || !id) return;
    const direct = rectList(ex.rects);
    const rects = direct.length ? direct : fallback?.documentID === documentID && fallback.pageIndex === pageIndex ? fallback.rects : undefined;
    if (!captured.has(id) || rects?.length) captured.set(id,{documentID,pageIndex,excerptID:ex.id,...(rects?.length ? {rects} : {})});
  }
  function read(ref: unknown, document: unknown, page: unknown, rects: CodableRect[]) {
    const id = key(ref), doc = docs.get(key(document) ?? ""), n = pageNumber(page);
    const fallback = doc && n !== undefined ? {documentID:doc,pageIndex:n,...(rects.length ? {rects} : {})} : undefined;
    if (id && byExcerpt.has(id)) {
      const ex = byExcerpt.get(id);
      if (!ex) throw new Error("A source excerpt identifier is ambiguous");
      storeExcerpt(ex,fallback);
      return;
    }
    if (fallback) coordinates.set(JSON.stringify([fallback.documentID,fallback.pageIndex,geometry(fallback.rects)]),fallback);
  }
  function geometry(rects?: CodableRect[]) {
    return rects?.map(r=>[r.x,r.y,r.width,r.height,r.isNormalized ?? null]) ?? [];
  }
  const projections = sourcesFor(topic);
  for (const source of projections) {
    const extra = source.extras;
    const storedRects = rectList(extra.rects);
    const rects = storedRects.length ? storedRects : rectList(extra.highlightRect ?? extra.aexusRect);
    read(extra.aexusExcerptID,extra.aexusDocumentID,extra.aexusPageIndex,rects);
  }
  // Pre-migration cards can have a complete address in their native row but no
  // top-level reference. Never attach an old row's page or rectangle to a different excerpt.
  const native = record(topic.extras[details]);
  if (native && (!projections.length || key(native.excerptID))) {
    read(native.excerptID,native.documentID,native.pageIndex,rectList(native.highlightRect));
  }
  for (const ex of excerpts) {
    if (ex.studySetID !== studyID || owners.get(key(ex.linkedNodeID) ?? "") !== topic) continue;
    if (byExcerpt.get(key(ex.id) ?? "") === null) throw new Error("A reverse-linked excerpt identifier is ambiguous");
    storeExcerpt(ex);
  }
  const highlights = [...captured.values()];
  const byPage = new Map<string,Set<string>>();
  for (const location of highlights) {
    const pageKey = JSON.stringify([location.documentID,location.pageIndex]);
    const regions = byPage.get(pageKey) ?? new Set<string>();
    regions.add(JSON.stringify(geometry(location.rects)));
    byPage.set(pageKey,regions);
  }
  // A bare document/page anchor already covered by real excerpts is redundant.
  // Distinct excerpt IDs on the same page remain separate selectable sources.
  for (const source of coordinates.values()) {
    const regions = byPage.get(JSON.stringify([source.documentID,source.pageIndex]));
    if (regions && (!source.rects?.length || regions.has(JSON.stringify(geometry(source.rects))))) continue;
    highlights.push(source);
  }
  return highlights;
}

export function useMapSourceLocations(owner: SourceOwner) {
  const current = useRef(owner);
  useLayoutEffect(() => { current.current = owner; });

  async function resolve(request: LiveRequest, studyID: string) {
    const element = current.current.host(), book = current.current.book();
    function verify() {
      if (request.signal?.aborted) throw new Error("Source location lookup expired");
      if (!element?.isConnected || current.current.host() !== element || current.current.studySetId !== studyID || current.current.book() !== book) {
        throw new Error("The source workbook changed during lookup");
      }
      return allowedDocuments(studyID);
    }
    verify();
    const fromRequest = key(request.nodeID), fromArgs = key(request.args.nodeID);
    if (fromRequest && fromArgs && fromRequest !== fromArgs) throw new Error("Conflicting source node IDs");
    const id = fromRequest ?? fromArgs;
    if (!id) throw new Error("A node ID is required for source lookup");
    const owners = topicOwners(book), topic = owners.get(id);
    if (topic === null) throw new Error("The source node ID is ambiguous in this workbook");
    if (!topic) throw new Error("The source node ID does not exist in this workbook");
    const excerpts = await api.listExcerpts(studyID);
    const docs = verify();
    return {studySetID:studyID,nodeID:topic.id,sources:locations(topic,owners,excerpts,studyID,docs)};
  }

  useLiveCommands(request => {
    if (request.command !== "mind.source-locations") return undefined;
    const studyID = current.current.studySetId;
    if (!studyID) return undefined;
    if (request.studySetID && request.args.studySetID && request.studySetID !== request.args.studySetID) throw new Error("Conflicting source study IDs");
    const requested = request.studySetID ?? request.args.studySetID;
    if (requested && requested !== studyID) return undefined;
    const route = useAexusStore.getState().route;
    if (route.kind !== "study" || route.studySetId !== studyID) return undefined;
    return resolve(request,studyID);
  });
}
