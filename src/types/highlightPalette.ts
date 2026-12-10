import { HIGHLIGHT_PALETTE } from "../../contracts/ui.generated";

export { HIGHLIGHT_PALETTE };

export type HighlightSwatch = typeof HIGHLIGHT_PALETTE[number];
export type HighlightColorIndex = HighlightSwatch["index"];

export function isHighlightColorIndex(value: unknown): value is HighlightColorIndex {
  return typeof value === "number" && Number.isInteger(value) && value >= 0 && value < HIGHLIGHT_PALETTE.length;
}

export function highlightSwatch(index: number): HighlightSwatch {
  if (!isHighlightColorIndex(index)) throw new Error("Unknown highlight color index: " + String(index));
  return HIGHLIGHT_PALETTE[index];
}
