import { useEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";
import type { CodableRect, Excerpt, Workbook } from "../../types/aexus";
import { useAexusStore } from "../../store/useAexusStore";
import { persistRichCard } from "../study/StudyCardActions";
import { draftKey, locateCard, rawDetail, writeDetails } from "../study/StudyCardModel";
import { entries } from "../mindmap/workbookEditing";
import { pageRect } from "./pageGeometry";
import type { ExcerptDraft } from "./ReaderPage";

type Text = (zh: string, en: string) => string;
export type ExcerptSelection = Excerpt | ExcerptDraft;
export type ExcerptEdit = Partial<Pick<Excerpt, "commentText" | "tags" | "clozeSpans" | "colorIndex" | "text" | "ocrText" | "isEmphasis">>;

export const excerptPage = (selection: ExcerptSelection) => "pageIndex" in selection ? selection.pageIndex : selection.page;

function isImagePlaceholderBody(selection: ExcerptSelection): boolean {
  if (!["rectImage", "lassoImage", "ocrText"].includes(selection.kind)) return false;
  if (!("pageIndex" in selection ? selection.imagePath?.trim() : selection.imagePngBase64)) return false;
  // Native labels contain only a page. Older cross-platform labels also include the document title.
  const label = /^(?:区域摘录|截图摘录|套索摘录|Region excerpt|Lasso excerpt)(?: · [\s\S]*)? · [Pp]\.(\d+)$/u.exec(selection.text);
  return label?.[1] === String(excerptPage(selection) + 1);
}

export function excerptContent(selection: ExcerptSelection | null): string {
  if (!selection) return "";
  if ("ocrText" in selection && selection.ocrText?.trim()) return selection.ocrText.trim();
  return isImagePlaceholderBody(selection) ? "" : selection.text;
}

/** Stored spans are offsets in the saved body, even when an OCR preview differs. */
export function savedClozeBody(excerpt: Excerpt): string {
  return isImagePlaceholderBody(excerpt) && excerpt.text !== excerpt.ocrText?.trim() ? "" : excerpt.text;
}

/** Convert PDF point or imported normalized rectangles through the displayed page transform. */
export function excerptRegion(selection: ExcerptSelection, port: HTMLElement | null): CodableRect | null {
  const paper = port?.querySelector<HTMLElement>('[data-reader-sheet="' + excerptPage(selection) + '"] .ar-reader-page');
  const box = paper?.getBoundingClientRect();
  if (!paper || !box?.width || !box.height || !selection.rects.length) return null;
  const width = Number(paper.dataset.paperWidth) || box.width;
  const height = width * box.height / box.width;
  const matrix = paper.dataset.displayToPage?.split(",").map(Number);
  const rects = selection.rects.map(rect => pageRect(rect, width, height, matrix)).filter(rect =>
    [rect.x, rect.y, rect.width, rect.height].every(Number.isFinite) && rect.width > 0 && rect.height > 0);
  if (!rects.length) return null;
  const x = Math.max(0, Math.min(...rects.map(rect => rect.x)));
  const y = Math.max(0, Math.min(...rects.map(rect => rect.y)));
  const right = Math.min(1, Math.max(...rects.map(rect => rect.x + rect.width)));
  const bottom = Math.min(1, Math.max(...rects.map(rect => rect.y + rect.height)));
  return right > x && bottom > y ? { x, y, width: right - x, height: bottom - y, isNormalized: true } : null;
}

export function excerptClozePatch(excerpt: Excerpt | null, text: string, word: string, hint: string, t: Text): ExcerptEdit {
  const answer = word.trim() || text.trim();
  const location = text.indexOf(answer);
  if (!answer || location < 0) throw new Error(t("填空关键词必须出现在摘录原文中", "The cloze keyword must occur in the excerpt"));
  const spans = excerpt?.clozeSpans ?? [];
  if (spans.some(span => text.slice(span.location, span.location + span.length) !== span.answerText)) {
    throw new Error(t("请先保存与现有填空位置一致的摘录原文", "Preserve the existing cloze text before adding another cloze."));
  }
  const duplicate = spans.some(span => span.location === location && span.length === answer.length);
  if (!duplicate && spans.some(span => location < span.location + span.length && location + answer.length > span.location)) {
    throw new Error(t("这段文字已包含填空，请选择未标记的内容", "This text overlaps an existing cloze. Choose unmarked text."));
  }
  const last = spans.reduce((index, span) => Math.max(index, span.clozeIndex), 0);
  return { ...(excerpt && excerpt.text !== text ? { text } : {}), isEmphasis: true, clozeSpans: duplicate ? spans : [...spans, {
    id: crypto.randomUUID(), clozeIndex: last + 1, location, length: answer.length, answerText: answer, hint: hint.trim() || null,
  }] };
}

/** Native overflow merges into the focused card, then the most recently updated other card. */
export function excerptMergeTarget(book: Workbook, linkedNodeID: string | null | undefined, focused: string | null | undefined, t: Text): string | null {
  const previous = linkedNodeID ? locateCard(book, linkedNodeID)?.topic.id : undefined;
  if (focused) {
    const target = locateCard(book, focused)?.topic.id;
    if (!target) throw new Error(t("目标卡片已不存在，请重新选择", "The target card no longer exists. Select it again."));
    if (target === previous) throw new Error(t("请先选择另一张要合并入的卡片", "Select another target card before merging."));
    return target;
  }
  let target: string | null = null, latest = -Infinity;
  for (const sheet of book.sheets) for (const { topic } of entries(sheet)) {
    if (topic.id === previous) continue;
    const updated = rawDetail(topic).updatedAt;
    const timestamp = typeof updated === "number" && Number.isFinite(updated) ? updated : 0;
    if (timestamp >= latest) { latest = timestamp; target = topic.id; }
  }
  return target;
}

export function excerptCardExists(book: Workbook | null, id: string): boolean {
  return !!book && !!locateCard(book, id);
}

export async function setExcerptCardTitle(study: string, node: string, text: string, flush: () => Promise<boolean>, promoted: boolean, ownsSelection: () => boolean) {
  const title = Array.from(text.trim()).slice(0, 80).join("");
  if (!title) throw new Error("Recognize or enter excerpt text before setting a card title");
  await persistRichCard(study, node, draftKey(useAexusStore.getState().dbPath, study, node), flush, (_book, row) => {
    writeDetails(row, study, { title, ...(promoted ? { body: "" } : {}) });
  }, false, ownsSelection);
}

export async function excerptDefinition(text: string): Promise<{ title: string; body: string }> {
  const term = text.trim();
  if (!term || term.length > 2048) throw new Error("Select a term of at most 2048 characters");
  const result = await invoke<{ available: boolean; definition: string | null }>("research_dictionary", { term });
  const language = useAexusStore.getState().settings.language ?? useAexusStore.getState().settings["ui.language"];
  const english = language?.toLowerCase().startsWith("en");
  return { title: term, body: result.definition || (result.available
    ? english ? "No definition was found. Try a shorter term or open the research view." : "未找到释义。可缩短选中文字，或打开研究视图继续查询。"
    : english ? "The system dictionary is unavailable. Open the research view to look up this text." : "当前系统未提供本地词典，可打开研究视图查询这段文字。") };
}

export function useExcerptSpeech(report: (reason: unknown) => void) {
  const active = useRef<SpeechSynthesisUtterance | null>(null);
  const supported = typeof window.speechSynthesis !== "undefined" && typeof SpeechSynthesisUtterance !== "undefined";
  useEffect(() => () => {
    if (active.current && supported) { active.current = null; window.speechSynthesis.cancel(); }
  }, [supported]);
  return {
    supported,
    toggle(text: string) {
      if (!supported || !text.trim()) return;
      if (active.current) { active.current = null; window.speechSynthesis.cancel(); return; }
      const utterance = new SpeechSynthesisUtterance(text.trim());
      utterance.onend = () => { if (active.current === utterance) active.current = null; };
      utterance.onerror = event => {
        if (active.current !== utterance) return;
        active.current = null;
        if (event.error !== "canceled" && event.error !== "interrupted") report(event.error);
      };
      active.current = utterance;
      window.speechSynthesis.speak(utterance);
    },
  };
}
