import type { Excerpt, TocItem } from "../../types/aexus";

export type ReaderTocEdit =
  | { kind: "rename"; id: string; title: string }
  | { kind: "delete" | "indent" | "outdent"; ids: string[] };

export interface ReaderTocRow {
  item: TocItem;
  depth: number;
  parentID: string | null;
  siblingIndex: number;
}

export function flattenReaderToc(items: TocItem[]): ReaderTocRow[] {
  const rows: ReaderTocRow[] = [];
  const pending: ReaderTocRow[] = items.map((item, siblingIndex) => ({ item, depth: 0, parentID: null, siblingIndex })).reverse();
  while (pending.length) {
    const row = pending.pop();
    if (!row) break;
    rows.push(row);
    const children = row.item.children ?? [];
    for (let index = children.length - 1; index >= 0; index--) {
      pending.push({ item: children[index], depth: row.depth + 1, parentID: row.item.id, siblingIndex: index });
    }
  }
  return rows;
}

/** Descendants of a selected root already move or disappear with that root. */
export function selectedReaderTocRoots(items: TocItem[], selected: ReadonlySet<string>): ReaderTocRow[] {
  const roots: ReaderTocRow[] = [];
  let ancestorDepth: number | null = null;
  for (const row of flattenReaderToc(items)) {
    if (ancestorDepth !== null && row.depth > ancestorDepth) continue;
    ancestorDepth = null;
    if (selected.has(row.item.id)) {
      roots.push(row);
      ancestorDepth = row.depth;
    }
  }
  return roots;
}

/** Match native subtree selection, including removing ancestors when a child is excluded. */
export function toggleReaderTocSelection(items: TocItem[], selected: ReadonlySet<string>, id: string): Set<string> {
  const rows = new Map(flattenReaderToc(items).map(row => [row.item.id, row]));
  const row = rows.get(id), next = new Set(selected);
  if (!row) return next;
  const descendants = flattenReaderToc([row.item]).map(entry => entry.item.id);
  if (!next.has(id)) {
    descendants.forEach(child => next.add(child));
  } else {
    descendants.forEach(child => next.delete(child));
    let parent = row.parentID;
    while (parent !== null) {
      next.delete(parent);
      parent = rows.get(parent)?.parentID ?? null;
    }
  }
  return next;
}

interface Location { siblings: TocItem[]; index: number; parent: Location | null }
function locate(items: TocItem[], id: string, parent: Location | null = null): Location | null {
  for (let index = 0; index < items.length; index++) {
    const location = { siblings: items, index, parent };
    if (items[index].id === id) return location;
    const child = locate(items[index].children, id, location);
    if (child) return child;
  }
  return null;
}

/** Apply to a private tree; a failed step never changes the supplied snapshot. */
export function applyReaderTocEdit(items: TocItem[], edit: ReaderTocEdit): TocItem[] {
  const seen = new Set<string>();
  const copy = (nodes: TocItem[]): TocItem[] => nodes.map(item => {
    if (!item.id || seen.has(item.id)) throw new Error("The table of contents has invalid item identities.");
    seen.add(item.id);
    return { ...item, children: copy(item.children ?? []) };
  });
  const next = copy(items);
  const required = (id: string) => {
    const location = locate(next, id);
    if (!location) throw new Error("The selected chapter no longer exists.");
    return location;
  };
  if (edit.kind === "rename") {
    const title = edit.title.trim();
    if (!title) throw new Error("Enter a chapter title.");
    const location = required(edit.id);
    location.siblings[location.index].title = title;
  } else {
    const selected = new Set(edit.ids);
    if (!selected.size || [...selected].some(id => !seen.has(id))) throw new Error("The selected chapters are no longer available.");
    const roots = selectedReaderTocRoots(next, selected);
    if (edit.kind === "indent" && roots.some(row => row.siblingIndex === 0)) throw new Error("A first sibling cannot be indented.");
    if (edit.kind === "outdent" && roots.some(row => row.depth === 0)) throw new Error("A root chapter cannot be outdented.");
    // Each outdent inserts immediately after its parent; reverse order keeps siblings ordered.
    const ordered = edit.kind === "outdent" ? roots.slice().reverse() : roots;
    for (const row of ordered) {
      const location = required(row.item.id), { siblings, index, parent } = location;
      if (edit.kind === "delete") {
        siblings.splice(index, 1);
      } else if (edit.kind === "indent") {
        if (index === 0) throw new Error("A first sibling cannot be indented.");
        const [moving] = siblings.splice(index, 1);
        siblings[index - 1].children.push(moving);
      } else {
        if (!parent) throw new Error("A root chapter cannot be outdented.");
        const [moving] = siblings.splice(index, 1);
        parent.siblings.splice(parent.index + 1, 0, moving);
      }
    }
  }
  const levels = (nodes: TocItem[], depth: number) => {
    for (const node of nodes) { node.level = depth; levels(node.children, depth + 1); }
  };
  levels(next, 0);
  return next;
}

/** Native chapter ranges include descendants and share the cards on a tied start page. */
export function readerTocExcerptCounts(rows: ReaderTocRow[], excerpts: Excerpt[], documentID: string, pageCount: number): Map<string, number> {
  const counts = new Map<string, number>();
  if (pageCount <= 0) return counts;
  const pageCounts = new Map<number, number>();
  for (const excerpt of excerpts) {
    if (excerpt.documentID === documentID && excerpt.pageIndex >= 0 && excerpt.pageIndex < pageCount) {
      pageCounts.set(excerpt.pageIndex, (pageCounts.get(excerpt.pageIndex) ?? 0) + 1);
    }
  }
  const pages = [...pageCounts.keys()].sort((a, b) => a - b), totals = [0];
  for (const page of pages) totals.push(totals[totals.length - 1] + (pageCounts.get(page) ?? 0));
  const before = (page: number) => {
    let low = 0, high = pages.length;
    while (low < high) { const middle = Math.floor((low + high) / 2); if (pages[middle] < page) low = middle + 1; else high = middle; }
    return totals[low];
  };
  const ends = rows.map(() => pageCount), pending: number[] = [];
  rows.forEach((row, index) => {
    while (pending.length && rows[pending[pending.length - 1]].depth >= row.depth) {
      const previous = pending.pop();
      if (previous !== undefined) ends[previous] = Math.min(pageCount, Math.max(0, row.item.pageIndex));
    }
    pending.push(index);
  });
  rows.forEach((row, index) => {
    const start = Math.min(pageCount - 1, Math.max(0, row.item.pageIndex));
    const end = Math.min(pageCount, Math.max(start + 1, ends[index]));
    counts.set(row.item.id, before(end) - before(start));
  });
  return counts;
}

/** On a chapter's first page, keep its first visible heading; collapsed descendants select their visible ancestor. */
export function activeReaderTocID(items: TocItem[], currentPage: number, visibleIDs: ReadonlySet<string>): string | undefined {
  let bestID: string | undefined, bestPage = -Infinity;
  const pending: { item: TocItem; visibleAncestorID?: string }[] = items.map(item => ({ item })).reverse();
  while (pending.length) {
    const entry = pending.pop();
    if (!entry) break;
    const { item } = entry, visibleID = visibleIDs.has(item.id) ? item.id : entry.visibleAncestorID;
    if (item.pageIndex <= currentPage) {
      const closer = item.pageIndex > bestPage;
      const samePrecedingPage = item.pageIndex === bestPage && bestPage < currentPage;
      const firstVisibleOnSamePage = item.pageIndex === bestPage && bestID === undefined && visibleID !== undefined;
      if (closer || samePrecedingPage || firstVisibleOnSamePage) { bestPage = item.pageIndex; bestID = visibleID; }
    }
    const children = item.children ?? [];
    for (let index = children.length - 1; index >= 0; index--) pending.push({ item: children[index], visibleAncestorID: visibleID });
  }
  return bestID;
}
