import type { TocItem } from "../../types/aexus";
import type { ReaderTocRow } from "./readerTocTree";

const collapsedByScope = new Map<string, ReadonlySet<string>>();

export function rememberCollapsed(scope: string, ids: ReadonlySet<string>) {
  collapsedByScope.delete(scope);
  if (ids.size) collapsedByScope.set(scope, ids);
  if (collapsedByScope.size > 32) collapsedByScope.delete(collapsedByScope.keys().next().value!);
}

export function collapsedChapters(scope: string): ReadonlySet<string> {
  const ids = collapsedByScope.get(scope) ?? new Set<string>();
  rememberCollapsed(scope, ids);
  return ids;
}

export function resolveVisibleTocID(rows: ReadonlyMap<string, ReaderTocRow>, visible: ReadonlySet<string>, id: string | undefined) {
  while (id !== undefined && !visible.has(id)) id = rows.get(id)?.parentID ?? undefined;
  return id;
}

export interface TocActiveEntry {
  pageIndex: number;
  id: string | undefined;
  last: string | undefined;
}

/** Tied headings use the first visible heading on the page and the last on following pages. */
export function buildActiveTocIndex(items: TocItem[], visible: ReadonlySet<string>) {
  const pages = new Map<number, TocActiveEntry>();
  const stack: { item: TocItem; ancestor?: string }[] = items.map(item => ({ item })).reverse();
  while (stack.length) {
    const { item, ancestor } = stack.pop()!;
    const id = visible.has(item.id) ? item.id : ancestor;
    const page = pages.get(item.pageIndex);
    if (page) {
      page.id ??= id;
      page.last = id;
    } else pages.set(item.pageIndex, { pageIndex: item.pageIndex, id, last: id });
    for (let i = (item.children?.length ?? 0) - 1; i >= 0; i--) stack.push({ item: item.children[i], ancestor: id });
  }
  return [...pages.values()].sort((a, b) => a.pageIndex - b.pageIndex);
}

export function lookupActiveTocID(index: readonly TocActiveEntry[], page: number) {
  let low = 0, high = index.length;
  while (low < high) {
    const mid = (low + high) >>> 1;
    if (index[mid].pageIndex < page) low = mid + 1;
    else high = mid;
  }
  return index[low]?.pageIndex === page ? index[low].id : index[low - 1]?.last;
}

export interface TocVirtualWindow {
  start: number;
  end: number;
  offsetTop: number;
  totalHeight: number;
  firstVisible: number;
  lastVisible: number;
}

export function tocIndent(depth: number, width: number, editing: boolean) {
  const step = width < 240 ? 10 : 14;
  const cap = width >= 240 ? Math.max(48, width - 140 - (editing ? 27 : 0)) : Math.max(26, width - 96 - 80 - (editing ? 27 : 0));
  return Math.min(6 + Math.min(12, depth) * step, cap);
}

const margins = 2;
export function estimateTocRowHeight(row: ReaderTocRow, width: number, hasCards: boolean, editing: boolean, hasTree = true) {
  const disclosure = hasTree ? 18 : 0;
  const textWidth = width - tocIndent(row.depth, width, editing) - 32 - disclosure - (editing ? 27 : 0)
    - String(row.item.pageIndex + 1).length * 7;
  let pixels = 0;
  for (const glyph of row.item.title) pixels += /[⺀-鿿가-힯豈-﫿！-｠]/u.test(glyph) ? 12 : 6.8;
  const lines = Math.max(1, Math.ceil(pixels / Math.max(32, textWidth)));
  return margins + 12 + 16 * (lines + Number(hasCards));
}

export class TocHeightIndex {
  private readonly heights: Float64Array;
  private readonly offsets: Float64Array;

  constructor(heights: number[]) {
    this.heights = Float64Array.from(heights);
    this.offsets = new Float64Array(heights.length + 1);
    this.rebuild(0);
  }

  private rebuild(start: number) {
    for (let i = start; i < this.heights.length; i++) this.offsets[i + 1] = this.offsets[i] + this.heights[i];
  }

  rowTop(index: number) { return this.offsets[index]; }
  rowHeight(index: number) { return this.heights[index]; }

  indexAtOffset(y: number) {
    let low = 0, high = this.heights.length - 1;
    while (low < high) {
      const mid = (low + high + 1) >>> 1;
      if (this.offsets[mid] <= y) low = mid;
      else high = mid - 1;
    }
    return low;
  }

  measure(rows: ReadonlyMap<number, number>, firstVisible: number) {
    let start = this.heights.length, delta = 0;
    for (const [i, height] of rows) {
      const slot = height + margins;
      if (Math.abs(slot - this.heights[i]) < 0.5) continue;
      if (i < firstVisible) delta += slot - this.heights[i];
      this.heights[i] = slot;
      start = Math.min(start, i);
    }
    this.rebuild(start);
    return { delta, changed: start < this.heights.length };
  }

  window(top: number, height: number): TocVirtualWindow {
    const firstVisible = this.indexAtOffset(top);
    const lastVisible = this.indexAtOffset(top + height);
    const start = Math.max(0, firstVisible - 6);
    return { start, end: Math.min(this.heights.length, lastVisible + 7), firstVisible, lastVisible,
      offsetTop: this.offsets[start], totalHeight: this.offsets[this.heights.length] };
  }
}

export function shouldRevealActiveTocRow(index: TocHeightIndex, row: number, top: number, height: number, suppressed: boolean) {
  const start = index.rowTop(row), end = start + index.rowHeight(row) + 8;
  const targetScrollTop = start < top || end - start > height ? start : Math.max(top, end - height);
  return { shouldScroll: !suppressed && targetScrollTop !== top, targetScrollTop };
}
