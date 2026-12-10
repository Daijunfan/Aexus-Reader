import type { PdfReadingFold, PdfReadingFoldBand } from "../../types/aexus";

export const READER_FOLD_MIN_LENGTH = 0.005;
export const READER_FOLD_MOVE_EPSILON = 0.000001;

export interface ReaderFoldRange {
  readonly lower: number;
  readonly upper: number;
}
export interface ReaderFoldSpan {
  readonly fold: PdfReadingFold;
  readonly range: ReaderFoldRange;
  readonly limits: ReaderFoldRange;
}

const orderBands = (left: PdfReadingFoldBand, right: PdfReadingFoldBand) =>
  left.pageIndex - right.pageIndex || left.from - right.from;

/** Source page positions use the page index plus a fraction from its displayed top. */
export function readerFoldSpans(fold: PdfReadingFold, pageCount: number): ReaderFoldSpan[] {
  if (!Number.isSafeInteger(pageCount) || pageCount <= 0) return [];
  const ranges: { lower: number; upper: number }[] = [];
  for (const band of [...fold.bands].sort(orderBands)) {
    if (!Number.isSafeInteger(band.pageIndex) || band.pageIndex < 0 || band.pageIndex >= pageCount
      || !Number.isFinite(band.from) || !Number.isFinite(band.to)
      || band.from < 0 || band.to > 1 || band.from >= band.to) continue;
    const lower = band.pageIndex + band.from, upper = band.pageIndex + band.to;
    const previous = ranges.at(-1);
    if (previous && lower <= previous.upper) previous.upper = Math.max(previous.upper, upper);
    else ranges.push({ lower, upper });
  }
  return ranges.map((range, index) => ({
    fold,
    range,
    limits: { lower: ranges[index - 1]?.upper ?? 0, upper: ranges[index + 1]?.lower ?? pageCount },
  }));
}

/** Match Swift Double.nextUp/nextDown, including zero and infinity. */
function adjacentFloat(value: number, up: boolean): number {
  if (Number.isNaN(value) || value === (up ? Infinity : -Infinity)) return value;
  if (value === 0) return up ? Number.MIN_VALUE : -Number.MIN_VALUE;
  const bits = new DataView(new ArrayBuffer(8));
  bits.setFloat64(0, value, false);
  const step = (value > 0) === up ? 1n : -1n;
  bits.setBigUint64(0, bits.getBigUint64(0, false) + step, false);
  return bits.getFloat64(0, false);
}

export function boundReaderFoldPosition(span: ReaderFoldSpan, position: number, start: boolean): number {
  const { range, limits } = span;
  if (Number.isNaN(position)) return start ? range.lower : range.upper;
  let value = Math.min(limits.upper, Math.max(limits.lower, position));
  // Snapping away from a page break avoids creating a band shorter than the stored minimum.
  if (start && Math.ceil(value) - value < READER_FOLD_MIN_LENGTH) value = Math.ceil(value);
  if (!start && value - Math.floor(value) < READER_FOLD_MIN_LENGTH) value = Math.floor(value);
  return start
    ? Math.max(limits.lower, Math.min(value, adjacentFloat(range.upper - READER_FOLD_MIN_LENGTH, false)))
    : Math.min(limits.upper, Math.max(value, adjacentFloat(range.lower + READER_FOLD_MIN_LENGTH, true)));
}

/** Position is the result of boundReaderFoldPosition. Untouched band objects retain every field. */
export function readerFoldBands(span: ReaderFoldSpan, start: boolean, position: number): PdfReadingFoldBand[] {
  const lower = start ? position : span.range.lower, upper = start ? span.range.upper : position;
  if (!Number.isFinite(lower) || !Number.isFinite(upper) || lower >= upper) return [...span.fold.bands];
  const remaining = span.fold.bands.filter(band =>
    band.pageIndex + band.from < span.range.lower || band.pageIndex + band.to > span.range.upper);
  const replacement: PdfReadingFoldBand[] = [];
  for (let pageIndex = Math.floor(lower); pageIndex < Math.ceil(upper); pageIndex++) {
    replacement.push({ pageIndex, from: Math.max(0, lower - pageIndex), to: Math.min(1, upper - pageIndex) });
  }
  return [...remaining, ...replacement].sort(orderBands);
}
