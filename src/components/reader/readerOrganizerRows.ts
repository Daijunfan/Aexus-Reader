import type { TextPair } from "../../store/i18n";
import type { AexusDocument, Excerpt, PageAnnotation, ReaderInkLayerState, TocItem } from "../../types/aexus";
import { splitClozes } from "../common/clozeText";
import { readerTocChapters } from "./readerTocChapters";
import { flattenReaderToc } from "./readerTocTree";

const navigatorTabs = { toc: 0, thumbnails: 5, bookmarks: 1, annotations: 3, excerpts: 2 } as const;
export type ReaderOrganizerTab = keyof typeof navigatorTabs;
export const readerOrganizerTabs = Object.keys(navigatorTabs) as ReaderOrganizerTab[];
export function readerOrganizerTab(navTab: number): ReaderOrganizerTab {
  return readerOrganizerTabs.find(tab => navigatorTabs[tab] === navTab) ?? "toc";
}
export function readerNavigatorTab(tab: ReaderOrganizerTab): number { return navigatorTabs[tab]; }

/** A row records a UI intent, not a wire selection. Region coordinates stay in their original space. */
export type ReaderOrganizerIntent =
  | { kind: "pages"; documentID: string; firstPage: number; lastPage: number }
  | { kind: "contents"; documentID: string; chapterID: string; firstPage: number; lastPage: number }
  | { kind: "annotation"; expected: Readonly<PageAnnotation> }
  | { kind: "excerpt"; expected: Readonly<Excerpt> };
export interface ReaderOrganizerRow {
  key: string;
  title: string;
  pageIndex: number;
  depth: number;
  intent: ReaderOrganizerIntent;
}
export interface ReaderOrganizerRowsInput {
  document: AexusDocument;
  ownerStudySetID: string;
  tab: ReaderOrganizerTab;
  tocItems: TocItem[];
  bookmarkNotes: ReadonlyMap<number, string | null>;
  annotations: readonly PageAnnotation[];
  excerpts: readonly Excerpt[];
  inkLayers?: Pick<ReaderInkLayerState, "activeID" | "referenceID"> | null;
  recalling: boolean;
  text: TextPair;
}

const markTitles: Record<PageAnnotation["kind"], [string, string]> = {
  inkPen: ["手写笔", "Pen"], highlighterStroke: ["荧光笔", "Highlighter"], textbox: ["文本框", "Text box"],
  rect: ["矩形", "Rectangle"], ellipse: ["椭圆", "Ellipse"], arrow: ["箭头", "Arrow"], line: ["直线", "Line"],
};

export function readerOrganizerRows(input: ReaderOrganizerRowsInput): ReaderOrganizerRow[] {
  const { document: doc, tab, text, tocItems, inkLayers, recalling, ownerStudySetID } = input;
  const count = doc.virtualPDF?.pages.length ?? doc.pageCount;
  if (doc.isTrashed || doc.format !== "pdf" || !Number.isSafeInteger(count) || count <= 0) return [];
  const valid = (page: number) => Number.isSafeInteger(page) && page >= 0 && page < count;
  const owned = (row: PageAnnotation | Excerpt) =>
    row.studySetID === ownerStudySetID && row.documentID === doc.id && valid(row.pageIndex);
  function pageRow(pageIndex: number): ReaderOrganizerRow {
    const title = tab === "bookmarks" ? input.bookmarkNotes.get(pageIndex) || text("书签", "Bookmark")
      : text("第 " + (pageIndex + 1) + " 页", "Page " + (pageIndex + 1));
    return { key: tab + ":" + pageIndex, title, pageIndex, depth: 0,
      intent: { kind: "pages", documentID: doc.id, firstPage: pageIndex, lastPage: pageIndex } };
  }
  switch (tab) {
    case "thumbnails": return Array.from({ length: count }, (_, page) => pageRow(page));
    case "bookmarks": return [...new Set(doc.bookmarks)].filter(valid).sort((a, b) => a - b).map(pageRow);
    case "toc": {
      const ranges = readerTocChapters(tocItems, count);
      const rows: ReaderOrganizerRow[] = [];
      for (const { item, depth } of flattenReaderToc(tocItems)) {
        if (!valid(item.pageIndex)) continue;
        const range = ranges.get(item.id);
        rows.push({ key: "toc:" + item.id, title: item.title, pageIndex: item.pageIndex, depth,
          intent: { kind: "contents", documentID: doc.id, chapterID: item.id,
            firstPage: range?.firstPage ?? item.pageIndex, lastPage: range?.lastPage ?? item.pageIndex } });
      }
      return rows;
    }
    case "annotations": return input.annotations.filter(owned).filter(mark => {
      // Unbound text boxes are shared. Recalling hides the reference layer, not the active one.
      const layer = mark.inkLayerID ?? (mark.kind === "textbox" ? null : "default");
      return layer === null || layer === (inkLayers?.activeID ?? "default") || !recalling && layer === inkLayers?.referenceID;
    }).sort((a, b) => a.pageIndex - b.pageIndex || a.createdAt - b.createdAt || a.id.localeCompare(b.id))
      .map(mark => ({ key: "annotation:" + mark.id, title: mark.textContent?.trim() || text(...markTitles[mark.kind]),
        pageIndex: mark.pageIndex, depth: 0, intent: { kind: "annotation", expected: mark } }));
    case "excerpts": return input.excerpts.filter(owned).map(excerpt => {
      const title = excerpt.text || excerpt.ocrText || text("区域摘录", "Region excerpt");
      return { key: "excerpt:" + excerpt.id, title: splitClozes(title).map(part => part.text).join(""),
        pageIndex: excerpt.pageIndex, depth: 0, intent: { kind: "excerpt", expected: excerpt } };
    });
  }
}

export interface ReaderOrganizerSelection {
  captured: ReadonlyMap<string, ReaderOrganizerRow>;
  anchorKey: string | null;
  focusKey: string | null;
}
export type ReaderOrganizerSelect = "replace" | "toggle" | "extend" | "extend-add" | "all" | "focus";

/** Capture the original selected record once; reloading a row must not rebase a pending intent. */
export function selectReaderOrganizerRows(rows: readonly ReaderOrganizerRow[], previous: ReaderOrganizerSelection,
  key: string, how: ReaderOrganizerSelect): ReaderOrganizerSelection {
  const index = rows.findIndex(row => row.key === key);
  if (index < 0) return previous;
  if (how === "focus") return { ...previous, focusKey: key };
  const extending = how === "extend" || how === "extend-add";
  const anchor = extending ? rows.findIndex(row => row.key === (previous.anchorKey ?? previous.focusKey)) : -1;
  const captured = new Map<string, ReaderOrganizerRow>(how === "toggle" || how === "extend-add" ? previous.captured : []);
  const from = how === "all" ? 0 : anchor < 0 ? index : Math.min(anchor, index);
  const to = how === "all" ? rows.length - 1 : Math.max(anchor, index);
  if (how === "toggle" && captured.has(key)) captured.delete(key);
  else for (let cursor = from; cursor <= to; cursor++) {
    const row = rows[cursor];
    const snapshot = previous.captured.get(row.key);
    if (snapshot) captured.set(row.key, snapshot);
    else captured.set(row.key, row.intent.kind === "annotation" || row.intent.kind === "excerpt"
      ? structuredClone(row) : { ...row, intent: { ...row.intent } });
  }
  return { captured, anchorKey: anchor < 0 ? key : rows[anchor].key, focusKey: key };
}

/** Row order governs both the menu and drag; distinct overlapping chapters must not collapse. */
export function orderedReaderOrganizerSelection(rows: readonly ReaderOrganizerRow[],
  selection: ReaderOrganizerSelection): ReaderOrganizerRow[] {
  const ordered: ReaderOrganizerRow[] = [];
  for (const row of rows) {
    const captured = selection.captured.get(row.key);
    if (captured) ordered.push(captured);
  }
  return ordered;
}
