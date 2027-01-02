import { finishPresentation } from "../../store/presentationAck";
import type { AexusDocument, CodableRect, Excerpt, ReaderToolMode } from "../../types/aexus";
import { pageRect } from "./pageGeometry";
import type { ReaderDisplay } from "./readerDisplay";
import { isSpreadPairMode, type useReadingProgress } from "./readerPaging";

export function supportedReaderTools(format: AexusDocument["format"]): ReaderToolMode[] {
  if (format === "media") return [];
  const tools: ReaderToolMode[] = ["hand", "selectText", "rectExcerpt", "lassoExcerpt", "pen", "highlighter", "eraser", "shapeRect", "shapeArrow", "textbox"];
  if (format === "pdf") tools.push("extendNote");
  return format === "pdf" || format === "image" ? [...tools, "ocrBox"] : tools;
}

export function currentExcerpt(row: Excerpt, committed?: ReadonlyMap<string, Excerpt>): Excerpt {
  const saved = committed?.get(row.id);
  return saved && saved.studySetID === row.studySetID && saved.documentID === row.documentID && saved.updatedAt > row.updatedAt ? saved : row;
}

export function groupByPage<T extends { pageIndex: number }>(rows: readonly T[]): Map<number, T[]> {
  const pages = new Map<number, T[]>();
  for (const item of rows) {
    const page = pages.get(item.pageIndex);
    if (page) page.push(item); else pages.set(item.pageIndex, [item]);
  }
  return pages;
}

export const boundedPage = (page: number, count: number) => Math.max(0, Math.min(Math.max(0, count - 1), Math.trunc(page) || 0));

export function decodeReaderFragment(raw?: string): string | undefined {
  if (!raw) return undefined;
  let decoded = raw;
  try { decoded = decodeURIComponent(raw); } catch { decoded = raw; }
  decoded = decoded.replace(/^#/, "");
  return decoded || undefined;
}

export function formatReaderTime(ms: number): string {
  const s = Math.floor(Math.max(0, ms) / 1000);
  return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0") + "." + String(Math.floor(ms % 1000)).padStart(3, "0");
}

export function reportPenBox(id: string, applied: boolean, error?: string) {
  finishPresentation({ id }, applied, error);
}

export function computeMultiLineNoteAnchor(
  paper: HTMLElement | null | undefined,
  rects: readonly CodableRect[],
): { y: number; x: number } {
  if (!rects.length) return { y: 0.5, x: 0 };
  const box = paper?.getBoundingClientRect();
  const width = Number(paper?.dataset.paperWidth) || 612;
  const height = box && box.width ? (width * box.height) / box.width : 792;
  const matrix = paper?.dataset.displayToPage?.split(",").map(Number);
  const mapped = rects.map((r) => pageRect(r, width, height, matrix));
  const maxBottom = Math.max(...mapped.map((r) => r.y + r.height));
  const firstLeft = mapped[0]?.x ?? 0;
  return {
    y: Math.max(0, Math.min(0.99, Number.isFinite(maxBottom) ? maxBottom : 0.5)),
    x: Number.isFinite(firstLeft) ? Math.max(0, Math.min(0.99, firstLeft)) : 0,
  };
}

export function computeReaderProgressFraction(
  page: number,
  count: number,
  pairedPdf: boolean,
): number {
  if (count <= 1) return 1;
  if (pairedPdf) {
    const spreadCount = Math.ceil(count / 2);
    if (spreadCount <= 1) return 1;
    return Math.max(0, Math.min(1, Math.floor(page / 2) / (spreadCount - 1)));
  }
  return Math.max(0, Math.min(1, page / (count - 1)));
}

export function formatImmersivePageIndicator(
  doc: AexusDocument,
  page: number,
  count: number,
  mode: ReaderDisplay,
  continuousSpread: boolean,
  progress: ReturnType<typeof useReadingProgress>,
): string {
  if (doc.format === "media" || count <= 0) return "";
  if (doc.format === "markdown") {
    return `${progress.index + 1} / ${progress.pages} · ${Math.round(progress.local * 100)}%`;
  }
  if (doc.format === "epub") {
    if (mode === "spread") {
      const right = progress.index + 1 < progress.pages ? `-${progress.index + 2}` : "";
      return `${progress.index + 1}${right} / ${progress.pages}`;
    }
    return progress.pages > 1
      ? `${page + 1}/${count} · P.${progress.index + 1}/${progress.pages}`
      : `${page + 1} / ${count}`;
  }
  if (isSpreadPairMode({ format: doc.format, mode, continuousSpread })) {
    const start = Math.floor(page / 2) * 2;
    return start + 1 < count ? `${start + 1}-${start + 2} / ${count}` : `${start + 1} / ${count}`;
  }
  return `${page + 1} / ${count}`;
}
