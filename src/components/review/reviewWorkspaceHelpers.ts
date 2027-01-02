import type { CSSProperties } from "react";
import { HIGHLIGHT_PALETTE, type AexusDocument, type Flashcard, type ReviewLog } from "../../types/aexus";
import type { AiActiveReviewCard } from "../../types/aiAgent";
import { filterReviewCards, studyQueue, type ReviewOptions, type ReviewTab } from "./ReviewQueueState";
import { reviewSourcePage } from "./reviewSourceNavigation";
import type { ReviewBranch } from "./reviewSourceContext";

export function clozeColors(index: number, dark: boolean): CSSProperties & Record<`--rv-cloze-${string}`, string> {
  const count = HIGHLIGHT_PALETTE.length;
  const swatch = Number.isSafeInteger(index) ? HIGHLIGHT_PALETTE[((index % count) + count) % count] : undefined;
  const neutral = !swatch || swatch.index === 12 || swatch.index === 13;
  const tint = (color: string, percent: number) => `color-mix(in srgb, ${color} ${percent}%, transparent)`;
  const stroke = neutral ? "var(--accent)" : dark ? swatch.base : swatch.cardHeader;
  return {
    "--rv-cloze-stroke": stroke,
    "--rv-cloze-mask": neutral ? "var(--selection-fill)" : dark ? tint(swatch.cardHeader, 24) : tint(swatch.base, 32),
    "--rv-cloze-revealed": neutral ? "var(--selection-fill)" : dark ? tint(swatch.headerBandDark, 65) : tint(swatch.headerBandLight, 72),
    "--rv-cloze-underline": tint(stroke, dark ? 88 : 82),
  };
}

export function nextLocalMidnightMs(now: number): number {
  const d = new Date(now);
  d.setHours(24, 0, 0, 50);
  return d.getTime();
}

export function isCardVisibleInQueue(
  card: Flashcard,
  opt: ReviewOptions,
  branch: ReviewBranch | null,
  mode: string,
  now: number,
  seed: number,
  ratings: ReadonlyMap<string, ReviewLog>,
  documentTitles: ReadonlyMap<string, string>,
  done: ReadonlySet<string> = new Set(),
  incorrect: Set<string> = new Set(),
): boolean {
  if (branch && !branch.includes(card)) return false;
  const filtered = filterReviewCards([card], opt, mode, now, seed, ratings, documentTitles);
  if (!filtered.length) return false;
  return studyQueue(filtered, opt.tab, done, incorrect, now).length > 0;
}

export function buildAiReviewCardPayload(
  card: Flashcard | undefined,
  tab: ReviewTab,
  flipped: boolean,
  documents: readonly AexusDocument[],
): AiActiveReviewCard | null {
  if (!card || (tab !== "dueStage" && tab !== "cramAllStage" && tab !== "incorrect" && tab !== "cardBrowser")) return null;
  const sourceDoc = card.documentID ? documents.find(d => d.id === card.documentID && !d.isTrashed) : undefined;
  const pageCount = sourceDoc ? (sourceDoc.virtualPDF?.pages.length ?? sourceDoc.pageCount) : 0;
  return {
    cardId: card.id,
    deckName: card.deckName || null,
    frontTitle: card.frontTitle,
    frontPrompt: card.frontPrompt,
    backContent: card.backContent,
    clozeMarkup: card.clozeMarkup,
    flipped: tab === "cardBrowser" || flipped,
    sourceNodeId: card.sourceNodeID ?? null,
    documentId: card.documentID ?? null,
    pageIndex: card.pageIndex != null ? reviewSourcePage(card.pageIndex, pageCount) : null,
  };
}
