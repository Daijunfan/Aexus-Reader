import type { CSSProperties } from "react";
import { HIGHLIGHT_PALETTE, type AexusDocument, type Flashcard, type ReviewLog } from "../../types/aexus";
import type { AiActiveReviewCard } from "../../types/aiAgent";
import { splitClozes, type ClozePart } from "../common/clozeText";
import { filterReviewCards, studyQueue, type ReviewOptions, type ReviewTab } from "./ReviewQueueState";
import { reviewSourcePage } from "./reviewSourceNavigation";
import type { ReviewBranch } from "./reviewSourceContext";

function maskClozeParts(parts: readonly ClozePart[]): string {
  return parts
    .map(part => (part.group === undefined ? part.text : part.hint ? `[${part.hint}]` : "[…]"))
    .join("")
    .trim();
}

function normalizeHeadingKey(text: string): string {
  return text
    .trim()
    .replace(/\s*\(\d+\/\d+\)\s*$/u, "")
    .replace(/(?:(?:\.\.\.|…)\s*)+$/u, "")
    .replace(/\s+/gu, " ")
    .toLocaleLowerCase();
}

function isAsciiWordChar(ch: string | undefined): boolean {
  if (!ch) return false;
  const code = ch.charCodeAt(0);
  return (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

function countAnswerMatches(haystack: string, needle: string): number {
  if (!needle) return 0;
  const boundStart = isAsciiWordChar(needle[0]);
  const boundEnd = isAsciiWordChar(needle[needle.length - 1]);
  let count = 0;
  let pos = 0;
  while (pos <= haystack.length - needle.length) {
    const idx = haystack.indexOf(needle, pos);
    if (idx < 0) break;
    const okStart = !boundStart || !isAsciiWordChar(haystack[idx - 1]);
    const okEnd = !boundEnd || !isAsciiWordChar(haystack[idx + needle.length]);
    if (okStart && okEnd) count += 1;
    pos = idx + needle.length;
  }
  return count;
}

export function stripMarkdownFormatting(text: string): string {
  return text
    .replace(/!\[([^\]]*)\]\([^)]*\)/gu, "$1")
    .replace(/\[([^\]]+)\]\([^)]*\)/gu, "$1")
    .replace(/<[^>]+>/gu, "")
    .replace(/\\[()[\]]/gu, "")
    .replace(/\$\$?/gu, "")
    .replace(/(\*\*|__|~~|==|`)/gu, "")
    .replace(/(^|[\s\p{P}])([*_])(?=\S)/gu, "$1")
    .replace(/(?<=\S)([*_])(?=$|[\s\p{P}])/gu, "");
}

function isPlaceholderOnly(text: string): boolean {
  return !text.replace(/\[\.\.\.\]|\[…\]|\s+/g, "");
}

function maskedSummaryFrom(parts: readonly ClozePart[]): string {
  const masked = maskClozeParts(parts);
  const firstLine = masked.split(/\r?\n/).map(line => line.trim()).find(Boolean) ?? "";
  if (!firstLine || isPlaceholderOnly(firstLine)) return "";
  return firstLine.length > 60 ? `${firstLine.slice(0, 60).trimEnd()}…` : firstLine;
}

export function sanitizeUnflippedCardTitle(
  frontTitle: string,
  frontPrompt: string,
  clozeMarkup: string,
  backContent = "",
): string {
  const titleParts = splitClozes(frontTitle);
  const titleHasMarkup = titleParts.some(part => part.group !== undefined);
  const candidate = titleHasMarkup ? maskClozeParts(titleParts) : frontTitle.trim();

  const clozeSources = [clozeMarkup, frontPrompt, backContent]
    .filter(Boolean)
    .map(source => splitClozes(source))
    .filter(parts => parts.some(part => part.group !== undefined));

  if (clozeSources.length === 0) {
    return titleHasMarkup && isPlaceholderOnly(candidate) ? "" : candidate;
  }

  const primarySummary = maskedSummaryFrom(clozeSources[0]);
  if (!candidate || (titleHasMarkup && isPlaceholderOnly(candidate))) return primarySummary;

  const candidateLower = candidate.toLocaleLowerCase();
  const candidatePlainLower = stripMarkdownFormatting(candidate).toLocaleLowerCase();
  const normCandidate = normalizeHeadingKey(candidate);
  const normCandidatePlain = normalizeHeadingKey(stripMarkdownFormatting(candidate));

  for (const parts of clozeSources) {
    const revealed = parts.map(part => part.text).join("").trim();
    const masked = maskClozeParts(parts);
    const maskedLower = masked.toLocaleLowerCase();
    const maskedPlainLower = stripMarkdownFormatting(masked).toLocaleLowerCase();
    const normRevealed = normalizeHeadingKey(revealed);
    const normRevealedPlain = normalizeHeadingKey(stripMarkdownFormatting(revealed));
    const normMasked = normalizeHeadingKey(masked);
    const normMaskedPlain = normalizeHeadingKey(stripMarkdownFormatting(masked));

    if (
      (normCandidate
        && normRevealed
        && (normCandidate === normRevealed || (normRevealed.startsWith(normCandidate) && !normMasked.startsWith(normCandidate))))
      || (normCandidatePlain
        && normRevealedPlain
        && (normCandidatePlain === normRevealedPlain || (normRevealedPlain.startsWith(normCandidatePlain) && !normMaskedPlain.startsWith(normCandidatePlain))))
    ) {
      return primarySummary;
    }

    const leaksAnswer = parts.some(part => {
      if (part.group === undefined) return false;
      const ansLower = part.text.trim().toLocaleLowerCase();
      if (ansLower && countAnswerMatches(candidateLower, ansLower) > countAnswerMatches(maskedLower, ansLower)) {
        return true;
      }
      const ansPlainLower = stripMarkdownFormatting(part.text).trim().toLocaleLowerCase();
      if (ansPlainLower && countAnswerMatches(candidatePlainLower, ansPlainLower) > countAnswerMatches(maskedPlainLower, ansPlainLower)) {
        return true;
      }
      return false;
    });
    if (leaksAnswer) return primarySummary;
  }

  return candidate;
}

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
  const isFlipped = tab === "cardBrowser" || flipped;
  return {
    cardId: card.id,
    deckName: card.deckName || null,
    frontTitle: isFlipped
      ? card.frontTitle
      : sanitizeUnflippedCardTitle(card.frontTitle, card.frontPrompt, card.clozeMarkup, card.backContent),
    frontPrompt: card.frontPrompt,
    backContent: card.backContent,
    clozeMarkup: card.clozeMarkup,
    flipped: isFlipped,
    sourceNodeId: card.sourceNodeID ?? null,
    documentId: card.documentID ?? null,
    pageIndex: card.pageIndex != null ? reviewSourcePage(card.pageIndex, pageCount) : null,
  };
}
