import type { TocItem } from "../../types/aexus";

export interface ReaderTocChapter {
  item: TocItem;
  firstPage: number;
  lastPage: number;
}

/** Native DocumentTOCEngine.chapterPageRanges: next later page at the same or a shallower depth. */
export function readerTocChapters(items: readonly TocItem[], pageCount: number): Map<string, ReaderTocChapter> {
  const result = new Map<string, ReaderTocChapter>();
  if (!Number.isInteger(pageCount) || pageCount <= 0) return result;
  const pending = items.map(item => ({ item, depth: 0 })).reverse();
  const rows: { item: TocItem; depth: number }[] = [];
  while (pending.length) {
    const row = pending.pop()!;
    rows.push(row);
    for (let index = row.item.children.length - 1; index >= 0; index--)
      pending.push({ item: row.item.children[index], depth: row.depth + 1 });
  }
  // Same-page and manually reordered headings must not terminate a chapter early.
  for (const level of new Set(rows.map(row => row.depth))) {
    const laterPages: number[] = [];
    for (let index = rows.length - 1; index >= 0; index--) {
      const { item, depth } = rows[index];
      if (depth > level) continue;
      while (laterPages.length && laterPages[laterPages.length - 1] <= item.pageIndex) laterPages.pop();
      if (depth === level && Number.isInteger(item.pageIndex) && item.pageIndex >= 0 && item.pageIndex < pageCount)
        result.set(item.id, { item, firstPage: item.pageIndex, lastPage: Math.min(pageCount, laterPages.at(-1) ?? pageCount) - 1 });
      laterPages.push(item.pageIndex);
    }
  }
  return result;
}
