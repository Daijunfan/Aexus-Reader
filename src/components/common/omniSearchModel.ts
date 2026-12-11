import type { AexusDocument, SearchHit, StudySet } from "../../types/aexus";
import type { OmniCandidate, OmniDisplaySource, OmniQueryMode, OmniSearchResult } from "../../types/omniSearch";
import type { AppRoute } from "../../store/useAexusStore";
import type { TextPair } from "../../store/i18n";

export const omniKinds = {
  documentName: ["文档名称", "Document name", "document"],
  documentPage: ["文档原文", "Page text", "document"],
  ocrText: ["离线 OCR", "OCR", "document"],
  excerpt: ["摘录", "Excerpt", "document"],
  mindMapNode: ["脑图卡片", "Mind map topic", "card"],
  comment: ["卡片评论", "Comment", "card"],
  flashcard: ["复习闪卡", "Flashcard", "card"],
  outlineAndTag: ["大纲与标签", "Outline & tags", "outline"],
  quickCommand: ["快捷指令", "Command", "all"],
} as const;
export type OmniKind = keyof typeof omniKinds;
const primaryKinds = ["documentPage", "ocrText", "excerpt", "mindMapNode", "comment", "flashcard"] as const;
export type OmniPrimaryKind = typeof primaryKinds[number];
export type OmniCommandId = "cmd.cycleTheme" | "cmd.splitDocMap" | "cmd.biDocCompare" | "cmd.splitDocOutline"
  | "cmd.startReview" | "cmd.toggleRecall" | "cmd.openResearch" | "cmd.openShortcuts";

export interface OmniCommand {
  id: OmniCommandId;
  title: string;
  description: string;
  keywords: readonly string[];
}
export interface OmniContext {
  dbPath: string;
  route: AppRoute;
  documents: AexusDocument[];
  studySets: StudySet[];
  activeStudySetId: string | null;
  activeDocumentId: string | null;
  referenceDocumentId: string | null;
  studyOwner: HTMLElement | null;
  scopedStudySetId: string | null;
  platform: string;
}
type NodeTarget = { type: "outline" | "nodeTag"; nodeID: string; studySetID: string; documentID: string | null; pageIndex: number | null };
export type OmniTarget = { type: "primary"; hit: SearchHit; kind: OmniPrimaryKind }
  | NodeTarget | { type: "documentName" | "documentTag"; documentID: string }
  | { type: "quickCommand"; commandID: OmniCommandId };
export interface OmniItem {
  id: string;
  kind: OmniKind;
  title: string;
  snippet: string;
  tags: string[];
  studySetID: string | null;
  documentID: string | null;
  pageIndex: number | null;
  breadcrumb: string;
  colorIndex: number | null;
  target: OmniTarget;
}
export const documentNameOrder = new Intl.Collator(undefined, { numeric: true, sensitivity: "base" });
const identifier = (value: string | null | undefined) => value && value.trim() ? value : null;
function requireIdentifier(value: string | null | undefined, label: string): string {
  const id = identifier(value);
  if (!id) throw new Error("Search result has no " + label);
  return id;
}
function pageIndex(value: number | null | undefined): number | null {
  if (value == null) return null;
  if (!Number.isSafeInteger(value) || value < 0) throw new Error("Search result has an invalid source page");
  return value;
}
function candidateItem(candidate: OmniCandidate, source: "outline" | "nodeTag" | "documentTag"): OmniItem {
  if (candidate.kind !== source) throw new Error("Search candidate does not match its result source");
  const id = requireIdentifier(candidate.id, "candidate ID"), documentID = identifier(candidate.documentId);
  const page = pageIndex(candidate.pageIndex);
  let target: OmniTarget;
  if (source === "documentTag") {
    if (candidate.nodeId !== null || candidate.studySetId !== null || candidate.pageIndex !== null)
      throw new Error("A document tag must not claim a node or reading position");
    target = { type: source, documentID: requireIdentifier(documentID, "document") };
  } else {
    target = { type: source, nodeID: requireIdentifier(candidate.nodeId, "canonical node"),
      studySetID: requireIdentifier(candidate.studySetId, "study set"), documentID, pageIndex: page };
  }
  return { id, kind: "outlineAndTag", title: candidate.title, snippet: candidate.snippet, tags: candidate.tags,
    studySetID: identifier(candidate.studySetId), documentID, pageIndex: page,
    breadcrumb: candidate.breadcrumb, colorIndex: candidate.colorIndex, target };
}

/** Only presentation adaptation: query planning, scope, budgets and total order belong to Rust. */
export function omniResultItems(result: OmniSearchResult, commands: readonly OmniCommand[], context: OmniContext, t: TextPair): OmniItem[] {
  const modes: readonly OmniQueryMode[] = ["idle", "literal", "structured", "tags"];
  if (!modes.includes(result.queryMode)) throw new Error("Search returned an unknown query mode");
  const documents = new Map(context.documents.map(item => [item.id, item]));
  const studies = new Map(context.studySets.map(item => [item.id, item]));
  const primary = result.primaryHits.map((hit): OmniItem => {
    const kind = primaryKinds.find(value => value === hit.kind);
    if (!kind) throw new Error("Search returned an unsupported indexed result kind");
    requireIdentifier(hit.id, "result ID"); requireIdentifier(hit.entityID, "entity ID");
    const studySetID = identifier(hit.studySetID), documentID = identifier(hit.documentID);
    const presentation = Object.hasOwn(result.primaryPresentations, hit.id) ? result.primaryPresentations[hit.id] : undefined;
    return { id: hit.id, kind, title: hit.title || t(omniKinds[kind][0], omniKinds[kind][1]), snippet: hit.snippet,
      tags: hit.tags, studySetID, documentID, pageIndex: pageIndex(hit.pageIndex),
      breadcrumb: presentation?.breadcrumb ?? [studySetID && studies.get(studySetID)?.title, documentID && documents.get(documentID)?.title].filter(Boolean).join(" › "),
      colorIndex: presentation?.colorIndex ?? null, target: { type: "primary", kind, hit } };
  });
  const primaryIDs = new Set(primary.map(item => item.id));
  if (Object.keys(result.primaryPresentations).some(id => !primaryIDs.has(id)))
    throw new Error("Search presentation metadata refers to an absent result");
  const commandById = new Map(commands.map(command => [command.id as string, command]));
  const commandItems = result.quickCommandIds.map((id): OmniItem => {
    const command = commandById.get(id);
    if (!command) throw new Error("Search returned a command unavailable in this workspace");
    return { id, kind: "quickCommand", title: command.title, snippet: command.description,
      tags: [], studySetID: null, documentID: null, pageIndex: null,
      breadcrumb: t("工作区快捷指令", "Workspace command"), colorIndex: null,
      target: { type: "quickCommand", commandID: command.id } };
  });
  const pools: Record<OmniDisplaySource, OmniItem[]> = {
    primary, outline: result.outlines.map(item => candidateItem(item, "outline")),
    nodeTag: result.nodeTags.map(item => candidateItem(item, "nodeTag")),
    documentTag: result.documentTags.map(item => candidateItem(item, "documentTag")), quickCommand: commandItems,
  };
  const expected = Object.values(pools).reduce((count, rows) => count + rows.length, 0);
  if (result.displayOrder.length !== expected) throw new Error("Search result order is incomplete");
  const seen = new Set<string>(), ids = new Set<string>();
  let lastPrimary = -1;
  return result.displayOrder.map(entry => {
    if (!Object.hasOwn(pools, entry.source) || !Number.isSafeInteger(entry.index) || entry.index < 0)
      throw new Error("Search returned an invalid display reference");
    const item = pools[entry.source][entry.index], key = entry.source + ":" + entry.index;
    if (!item || seen.has(key) || ids.has(item.id)) throw new Error("Search returned a missing or repeated result");
    if (entry.source === "primary") {
      if (entry.index <= lastPrimary) throw new Error("Search changed the indexed result ranking");
      lastPrimary = entry.index;
    }
    seen.add(key); ids.add(item.id);
    return item;
  });
}

const nameText = (value: string) => value.normalize("NFD").replace(/\p{M}/gu, "").toLocaleLowerCase();
const DOCUMENT_NAME_LIMIT = 120;
const sourceFilename = (document: AexusDocument, platform: string) =>
  (document.originalFilePath ?? document.filePath).split(platform === "windows" ? /[\\/]/ : "/").at(-1) ?? "";
function sourceFormat(document: AexusDocument, filename: string): string {
  const dot = filename.lastIndexOf(".");
  return (dot > 0 && dot < filename.length - 1 ? filename.slice(dot + 1) : document.format).toUpperCase();
}

/** Names are a separate document-only lookup; '#' and query operators stay ordinary filename text. */
export function documentNameItems(documents: readonly AexusDocument[], query: string, platform: string, t: TextPair): { items: OmniItem[]; truncated: boolean } {
  const needle = nameText(query), items: OmniItem[] = [];
  const candidates = documents.filter(document => !document.isTrashed).slice().sort((a, b) =>
    (b.lastOpenedAt ?? b.updatedAt) - (a.lastOpenedAt ?? a.updatedAt)
    || documentNameOrder.compare(a.title, b.title) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  for (const document of candidates) {
    const filename = sourceFilename(document, platform);
    if (needle && !nameText(document.title).includes(needle) && !nameText(filename).includes(needle)) continue;
    if (items.length === DOCUMENT_NAME_LIMIT) return { items, truncated: true };
    const name = filename || document.title;
    items.push({ id: "document-name-" + document.id, kind: "documentName", title: document.title || name,
      snippet: name, tags: document.tags, studySetID: null, documentID: document.id, pageIndex: null,
      breadcrumb: sourceFormat(document, filename) + " · " + Math.max(1, document.pageCount)
        + (document.format === "epub" ? t(" 章", " chapters") : t(" 页", " pages")),
      colorIndex: null, target: { type: "documentName", documentID: document.id } });
  }
  return { items, truncated: false };
}
