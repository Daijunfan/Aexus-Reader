import type { CommentBlock, Sheet, Topic } from "../../types/aexus";
import { detailKey, rawDetail } from "../study/StudyCardModel";
import { entries, reconcileTaskRollups, type Entry } from "./workbookEditing";

const NATIVE_CAPTURES = "aexus.margin.excerptIDs";
const LEGACY_NODE = "aexus.margin.legacyNodeID";

interface SourceRecord extends Record<string, unknown> {
  excerptID?: string;
  documentID?: string;
  pageIndex?: number;
  colorIndex?: number;
  topicID?: string;
}

export interface MergeTopicsResult {
  sheet: Sheet;
  primaryId: string;
  mergedCount: number;
}

const isRecord = (v: unknown): v is Record<string, unknown> => v !== null && typeof v === "object" && !Array.isArray(v);
const nonEmpty = (v: unknown): string | undefined => (typeof v === "string" && v.trim() ? v : undefined);
const stringList = (v: unknown): string[] =>
  Array.isArray(v) ? v.filter((item): item is string => typeof item === "string" && item.length > 0) : [];

function nonNegInt(v: unknown): number | undefined {
  if (v == null || (typeof v === "string" && !v.trim())) return undefined;
  const n = typeof v === "number" ? v : typeof v === "string" ? Number(v) : NaN;
  return Number.isInteger(n) && n >= 0 ? n : undefined;
}

function parseSource(input: Record<string, unknown>, retain: boolean): SourceRecord | undefined {
  const excerptID = nonEmpty(input.excerptID) ?? nonEmpty(input.aexusExcerptID);
  const documentID = nonEmpty(input.documentID) ?? nonEmpty(input.aexusDocumentID);
  const pageIndex = nonNegInt(input.pageIndex) ?? nonNegInt(input.aexusPageIndex);
  const colorIndex = nonNegInt(input.colorIndex) ?? nonNegInt(input.aexusColorIndex);
  if (!excerptID && !(documentID && pageIndex !== undefined)) return undefined;
  const out: SourceRecord = retain ? { ...input } : {};
  if (excerptID) out.excerptID = excerptID;
  if (documentID) out.documentID = documentID;
  if (pageIndex !== undefined) out.pageIndex = pageIndex;
  if (colorIndex !== undefined) out.colorIndex = colorIndex;
  return out;
}

function dedupeSources(sources: readonly SourceRecord[]): SourceRecord[] {
  const map = new Map<string, SourceRecord>();
  for (const src of sources) {
    const key = src.excerptID ? `ex:${src.excerptID}` : JSON.stringify([src.documentID ?? null, src.pageIndex ?? null, src.mediaRange ?? src.aexusMediaRange ?? null]);
    const prev = map.get(key);
    map.set(key, prev ? { ...src, ...prev } : src);
  }
  return [...map.values()];
}

function readTopicSources(topic: Topic): SourceRecord[] {
  const extras = topic.extras ?? {}, detail = rawDetail(topic);
  const ids = [...stringList(extras[NATIVE_CAPTURES]), ...stringList(extras.aexusMergedExcerptIDs), ...stringList(extras.mergedExcerptIDs), ...stringList(detail.mergedExcerptIDs)];
  const detailExcerpt = nonEmpty(detail.excerptID);
  if (detailExcerpt) ids.unshift(detailExcerpt);
  const explicit = Array.isArray(extras.aexusSources)
    ? extras.aexusSources.filter(isRecord).map(r => parseSource(r, true)).filter((s): s is SourceRecord => Boolean(s))
    : [];
  const primary = parseSource(extras, false) ?? parseSource(detail, false);
  const ordered: SourceRecord[] = [];
  if (primary) {
    primary.topicID = topic.id;
    if (!primary.excerptID && ids.length) primary.excerptID = ids[0];
    ordered.push(primary);
  }
  for (const id of ids) ordered.push({ excerptID: id, topicID: topic.id });
  ordered.push(...explicit);
  return dedupeSources(ordered);
}

function readArchivedTopics(topic: Topic): Topic[] {
  const raw = topic.extras?.aexusMergedTopics;
  return Array.isArray(raw)
    ? raw.filter((item): item is Topic => isRecord(item) && typeof item.id === "string" && typeof item.title === "string"
        && Array.isArray(item.children) && Array.isArray(item.labels) && Array.isArray(item.markers) && isRecord(item.style) && isRecord(item.extras))
    : [];
}

function readCommentBlocks(topic: Topic): CommentBlock[] {
  const raw = rawDetail(topic).comments;
  return Array.isArray(raw) ? raw.filter((b): b is CommentBlock => isRecord(b) && typeof b.id === "string" && typeof b.kind === "string") : [];
}

function resolveSelectionPlan(sheet: Sheet, selectedIds: readonly string[]) {
  const byId = new Map<string, Entry>(entries(sheet).map(row => [row.topic.id, row]));
  const orderedRows: Entry[] = [], seen = new Set<string>();
  for (const id of selectedIds) {
    const row = byId.get(id);
    if (row && !seen.has(row.topic.id)) { seen.add(row.topic.id); orderedRows.push(row); }
  }
  if (orderedRows.length < 2) return null;
  const primary = orderedRows.find(row => row.topic.id === sheet.root.id) ?? orderedRows[0];
  const absorbed = orderedRows.filter(row => row.topic.id !== primary.topic.id && row.topic.id !== sheet.root.id);
  return absorbed.length > 0 ? { byId, primary, absorbed } : null;
}

export function canMergeTopics(sheet: Sheet, selectedIds: readonly string[]): boolean {
  return resolveSelectionPlan(sheet, selectedIds) !== null;
}

export function mergeSelectedTopicsInSheet(sheet: Sheet, selectedIds: readonly string[]): MergeTopicsResult | null {
  const cloned = structuredClone(sheet);
  const plan = resolveSelectionPlan(cloned, selectedIds);
  if (!plan) return null;
  const { byId, primary, absorbed } = plan;
  const target = primary.topic;
  const absorbedIds = new Set(absorbed.map(row => row.topic.id));

  let topmostAbsorbed: Entry | null = null;
  for (let cur = primary.parent; cur; cur = byId.get(cur.id)?.parent ?? null) {
    if (absorbedIds.has(cur.id)) topmostAbsorbed = byId.get(cur.id) ?? null;
  }
  if (topmostAbsorbed) {
    const oldSibs = primary.parent?.children ?? cloned.floating;
    const oldIdx = oldSibs.indexOf(target);
    if (oldIdx >= 0) oldSibs.splice(oldIdx, 1);
    const hostSibs = topmostAbsorbed.parent?.children ?? cloned.floating;
    const hostIdx = hostSibs.indexOf(topmostAbsorbed.topic);
    if (hostIdx >= 0) hostSibs.splice(hostIdx, 1, target); else hostSibs.push(target);
  }

  const seenParas = new Set<string>(), paragraphs: string[] = [];
  const pushText = (text: string) => {
    for (const p of text.split(/\n{2,}/).map(s => s.trim()).filter(Boolean)) {
      if (!seenParas.has(p)) { seenParas.add(p); paragraphs.push(p); }
    }
  };
  const primaryDetail = rawDetail(target);
  const hasAnyDetail = isRecord(target.extras[detailKey]) || absorbed.some(r => isRecord(r.topic.extras[detailKey]));
  pushText(typeof primaryDetail.bodyText === "string" ? primaryDetail.bodyText : target.notes);

  const labels = new Set(target.labels), markers = new Set(target.markers);
  const commentsById = new Map<string, CommentBlock>(readCommentBlocks(target).map(c => [c.id, c]));
  const sources: SourceRecord[] = [...readTopicSources(target)];
  const archive = new Map<string, Topic>(readArchivedTopics(target).map(item => [item.id, item]));
  let imagePath = nonEmpty(primaryDetail.imagePath);

  for (const { topic: src } of absorbed) {
    const srcDetail = rawDetail(src);
    const srcBody = typeof srcDetail.bodyText === "string" && srcDetail.bodyText.trim() ? srcDetail.bodyText : src.notes;
    if (srcBody.trim()) pushText(srcBody);
    else if (src.title.trim() && src.title.trim() !== target.title.trim()) pushText(src.title);
    for (const label of src.labels) labels.add(label);
    for (const marker of src.markers) markers.add(marker);
    for (const block of readCommentBlocks(src)) if (!commentsById.has(block.id)) commentsById.set(block.id, block);
    for (const capture of readTopicSources(src)) sources.push({ ...capture, topicID: capture.topicID ?? src.id });
    if (!imagePath) imagePath = nonEmpty(srcDetail.imagePath);
    for (const item of readArchivedTopics(src)) if (!archive.has(item.id)) archive.set(item.id, item);
    const extraCopy = { ...src.extras };
    delete extraCopy.aexusMergedTopics;
    archive.set(src.id, { ...src, extras: extraCopy, children: [] });
  }

  for (const row of absorbed) {
    const siblings = row.parent?.children ?? cloned.floating;
    const idx = siblings.indexOf(row.topic);
    if (idx >= 0) siblings.splice(idx, 1);
  }
  for (const { topic: src } of absorbed) {
    for (const child of src.children) if (child.id !== target.id && !absorbedIds.has(child.id)) target.children.push(child);
  }
  if (target.children.length > 0) target.collapsed = false;

  const mergedBody = paragraphs.join("\n\n");
  const orderedSources = dedupeSources(sources);
  const excerptIds = orderedSources.flatMap(s => (s.excerptID ? [s.excerptID] : []));
  target.labels = [...labels];
  target.markers = [...markers];
  target.notes = mergedBody;

  const nextExtras: Record<string, unknown> = { ...target.extras, aexusMergedTopics: [...archive.values()] };
  if (orderedSources.length > 0) Object.assign(nextExtras, { aexusSources: orderedSources, [NATIVE_CAPTURES]: excerptIds, aexusMergedExcerptIDs: excerptIds.slice(1), mergedExcerptIDs: excerptIds.slice(1) });
  if (hasAnyDetail) nextExtras[detailKey] = { ...primaryDetail, bodyText: mergedBody, comments: [...commentsById.values()], tags: target.labels, mergedExcerptIDs: excerptIds.slice(1), ...(imagePath ? { imagePath } : {}), updatedAt: Date.now() };
  target.extras = nextExtras;

  const aliasToId = new Map<string, string>();
  for (const row of [primary, ...absorbed]) {
    aliasToId.set(row.topic.id, row.topic.id);
    const legacy = nonEmpty(row.topic.extras[LEGACY_NODE]);
    if (legacy) aliasToId.set(legacy, row.topic.id);
    if (row.topic.foreignID) aliasToId.set(row.topic.foreignID, row.topic.id);
  }
  const remap = (id: string) => (absorbedIds.has(aliasToId.get(id) ?? "") ? target.id : id);
  for (const group of [...cloned.boundaries, ...cloned.summaries]) group.topics = [...new Set(group.topics.map(remap))];
  const internalLinks = Array.isArray(nextExtras.aexusMergedRelationships) ? [...nextExtras.aexusMergedRelationships] : [];
  cloned.relationships = cloned.relationships.filter(link => {
    const source = remap(link.source), dest = remap(link.target);
    if (source === dest) { internalLinks.push({ ...link }); return false; }
    link.source = source; link.target = dest; return true;
  });
  if (internalLinks.length > 0) nextExtras.aexusMergedRelationships = internalLinks;
  reconcileTaskRollups(cloned);
  return { sheet: cloned, primaryId: target.id, mergedCount: absorbed.length };
}
