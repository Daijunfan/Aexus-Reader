import type { AexusDocument, CategoryFolder, DocumentFormat, StudySet } from "../../types/aexus";
import type { LibraryStudyPreview } from "../../api/tauri";
import { replaceLibrarySelection, type LibrarySelection } from "./librarySelection";

export const naturalOrder = new Intl.Collator(undefined, { numeric: true });

export type LibraryFormatFilter = "all" | DocumentFormat | "txt";
export type LibraryScopeFilter = "all" | "pinned" | "recent" | "uncategorized";
export type LibraryReadStatusFilter = "all" | "unread" | "reading" | "completed" | "linked" | "bookmarked";
export type LibrarySort = "recent" | "created" | "name" | "updated" | "progress" | "size" | "pages";
export const LIBRARY_SORTS: readonly LibrarySort[] = ["recent", "created", "name", "updated", "progress", "size", "pages"];

export function compareLibraryFolders(a: CategoryFolder, b: CategoryFolder): number {
  return a.sortOrder - b.sortOrder || naturalOrder.compare(a.name, b.name) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
}

/** Matches backend `normalize_sidebar_tag`: trim whitespace, trim outer `#`, replace ASCII spaces with `_`. */
export function normalizeLibraryTag(raw: string): string {
  return raw.trim().replace(/^#+|#+$/g, "").replace(/ /g, "_");
}

export function isTxtDocument(doc: Pick<AexusDocument, "format" | "originalFilePath" | "filePath">): boolean {
  return doc.format === "markdown" && /\.txt$/i.test(doc.originalFilePath || doc.filePath);
}

export function matchesDocumentFormatFilter(doc: AexusDocument, format: LibraryFormatFilter): boolean {
  if (format === "all") return true;
  if (format === "txt") return isTxtDocument(doc);
  if (format === "markdown") return doc.format === "markdown" && !isTxtDocument(doc);
  return doc.format === format;
}

export function pruneInvisibleSelection(selection: LibrarySelection, visibleIds: readonly string[]): LibrarySelection {
  if (!selection.ids.length) return selection;
  const visible = new Set(visibleIds);
  const kept = selection.ids.filter(id => visible.has(id));
  if (kept.length === selection.ids.length) return selection;
  if (!kept.length) return replaceLibrarySelection([]);
  const anchorID = selection.anchorID && visible.has(selection.anchorID) ? selection.anchorID : kept[0];
  return { ids: kept, anchorID };
}

export function isFolderDescendant(
  foldersById: ReadonlyMap<string, CategoryFolder>,
  candidateFolderId: string | null,
  ancestorFolderId: string,
): boolean {
  let cursor = candidateFolderId;
  const visited = new Set<string>();
  while (cursor) {
    if (cursor === ancestorFolderId) return true;
    if (visited.has(cursor)) return false;
    visited.add(cursor);
    cursor = foldersById.get(cursor)?.parentID ?? null;
  }
  return false;
}

export interface DocumentFilterOptions {
  trash: boolean;
  folderScope: ReadonlySet<string> | null;
  activeCategoryScope: ReadonlySet<string> | null;
  format: LibraryFormatFilter;
  match: (value: string) => boolean;
  scope: LibraryScopeFilter;
  readStatus: LibraryReadStatusFilter;
  linkedDocs: ReadonlySet<string>;
  sort: LibrarySort;
  ascending: boolean;
}

export function filterAndSortDocuments(source: readonly AexusDocument[], opts: DocumentFilterOptions): AexusDocument[] {
  const { trash, folderScope, activeCategoryScope, format, match, scope, readStatus, linkedDocs, sort, ascending } = opts;
  return source.filter(doc => {
    if (trash) return doc.isTrashed && (match(doc.title) || match(doc.filePath) || doc.tags.some(match));
    if (folderScope && (!doc.folderID || !folderScope.has(doc.folderID))) return false;
    if (activeCategoryScope && !doc.tags.some(tag => activeCategoryScope.has(tag))) return false;
    if (!matchesDocumentFormatFilter(doc, format)) return false;
    if (!match(doc.title) && !match(doc.filePath) && !doc.tags.some(match)) return false;
    if (scope === "pinned" && !doc.isPinned) return false;
    if (scope === "recent" && (doc.lastOpenedAt ?? doc.updatedAt) < Date.now() - 7 * 86400000) return false;
    if (scope === "uncategorized" && doc.tags.length > 0) return false;
    switch (readStatus) {
      case "unread": return doc.readingProgress <= 0.01;
      case "reading": return doc.readingProgress > 0.01 && doc.readingProgress < 0.98;
      case "completed": return doc.readingProgress >= 0.98;
      case "bookmarked": return doc.bookmarks.length > 0;
      case "linked": return linkedDocs.has(doc.id);
      default: return true;
    }
  }).sort((a, b) => {
    if (!trash && a.isPinned !== b.isPinned) return Number(b.isPinned) - Number(a.isPinned);
    let cmp: number;
    switch (sort) {
      case "name": cmp = naturalOrder.compare(b.title, a.title); break;
      case "created": cmp = b.createdAt - a.createdAt; break;
      case "updated": cmp = b.updatedAt - a.updatedAt; break;
      case "pages": cmp = b.pageCount - a.pageCount; break;
      case "size": cmp = b.fileSize - a.fileSize; break;
      case "progress": cmp = b.readingProgress - a.readingProgress; break;
      case "recent": cmp = (b.lastOpenedAt ?? b.updatedAt) - (a.lastOpenedAt ?? a.updatedAt); break;
    }
    return (ascending ? -cmp : cmp) || a.id.localeCompare(b.id);
  });
}

export interface StudyFilterOptions {
  trash: boolean;
  folderScope: ReadonlySet<string> | null;
  activeCategoryScope: ReadonlySet<string> | null;
  match: (value: string) => boolean;
  scope: LibraryScopeFilter;
  docsById: ReadonlyMap<string, AexusDocument>;
}

export function filterStudies(source: readonly StudySet[], opts: StudyFilterOptions): StudySet[] {
  const { trash, folderScope, activeCategoryScope, match, scope, docsById } = opts;
  return source.filter(study => {
    if (trash) return study.isTrashed && (match(study.title) || study.tags.some(match));
    if (folderScope && (!study.folderID || !folderScope.has(study.folderID))) return false;
    if (activeCategoryScope && !study.tags.some(tag => activeCategoryScope.has(tag))) return false;
    if (!match(study.title) && !study.tags.some(match) && !study.documentIDs.some(id => {
      const doc = docsById.get(id);
      return doc && !doc.isTrashed && match(doc.title);
    })) return false;
    if (scope === "pinned") return study.isPinned;
    if (scope === "uncategorized") return !study.tags.length;
    if (scope === "recent") return study.updatedAt >= Date.now() - 7 * 86400000;
    return true;
  });
}

export function sortStudies(
  studies: readonly StudySet[],
  opts: {
    trash: boolean;
    linkedByStudy: ReadonlyMap<string, AexusDocument[]>;
    sort: LibrarySort;
    ascending: boolean;
    rankItems?: Record<string, LibraryStudyPreview>;
  },
): StudySet[] {
  const { trash, linkedByStudy, sort, ascending, rankItems } = opts;
  const sizes = new Map<string, number>();
  if (sort === "size") {
    for (const [id, docs] of linkedByStudy) {
      sizes.set(id, docs.reduce((sum, doc) => sum + doc.fileSize, 0));
    }
  }
  const valueOf = (study: StudySet) => {
    if (sort === "size") return sizes.get(study.id) ?? 0;
    if (sort === "pages") return rankItems?.[study.id]?.nodeCount;
    if (sort === "progress") return rankItems?.[study.id]?.dueCount;
    return sort === "created" ? study.createdAt : study.updatedAt;
  };
  return studies.slice().sort((a, b) => {
    if (!trash && a.isPinned !== b.isPinned) return Number(b.isPinned) - Number(a.isPinned);
    const av = valueOf(a);
    const bv = valueOf(b);
    const cmp = sort === "name"
      ? naturalOrder.compare(b.title, a.title)
      : av === undefined || bv === undefined ? b.updatedAt - a.updatedAt : bv - av;
    return (ascending ? -cmp : cmp) || a.id.localeCompare(b.id);
  });
}

export function resolveSelectedLibraryItems(
  selected: string[],
  section: string,
  trash: boolean,
  docsById: ReadonlyMap<string, AexusDocument>,
  studySets: readonly StudySet[],
): Array<{ id: string; kind: "document" | "study"; title: string }> {
  return selected.flatMap(key => {
    if (trash) {
      const sep = key.indexOf(":");
      if (sep < 0) return [];
      const kind = key.slice(0, sep) === "study" ? "study" as const : "document" as const;
      const id = key.slice(sep + 1);
      const title = kind === "study" ? studySets.find(s => s.id === id)?.title : docsById.get(id)?.title;
      return title ? [{ id, kind, title }] : [];
    }
    const kind = section === "documents" ? "document" as const : "study" as const;
    const title = kind === "document" ? docsById.get(key)?.title : studySets.find(s => s.id === key)?.title;
    return title ? [{ id: key, kind, title }] : [];
  });
}
