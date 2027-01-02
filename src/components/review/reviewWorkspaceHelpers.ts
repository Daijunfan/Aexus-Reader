import type { CSSProperties } from "react";
import { HIGHLIGHT_PALETTE, type Flashcard, type ReviewLog } from "../../types/aexus";
import { filterReviewCards, type ReviewOptions } from "./ReviewQueueState";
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
): boolean {
  if (branch && !branch.includes(card)) return false;
  return filterReviewCards([card], opt, mode, now, seed, ratings, documentTitles).length > 0;
}
