import type { CodablePoint, CodableRect, PdfTextSpan } from "../../types/aexus";

export interface PdfCharCell {
  readonly char: string; readonly start: number; readonly end: number;
  readonly rawStart: number; readonly rawEnd: number; readonly spaceBefore: boolean;
}
export interface PdfVisualLine {
  readonly index: number; readonly zone: number; readonly column: number; readonly vertical: boolean;
  readonly reversed: boolean;
  readonly near: number; readonly far: number; readonly center: number; readonly lineHeight: number;
  readonly start: number; readonly end: number; readonly chars: readonly PdfCharCell[]; readonly text: string;
}
export interface PdfColumnBand {
  readonly id: number; readonly zone: number; readonly vertical: boolean; readonly crossReversed: boolean;
  readonly start: number; readonly end: number; readonly near: number; readonly far: number;
  readonly lineIndices: readonly number[];
}
export interface PdfLayoutZone {
  readonly id: number; readonly vertical: boolean; readonly crossReversed: boolean; readonly near: number; readonly far: number;
  readonly lineHeight: number; readonly columns: readonly PdfColumnBand[];
}
export interface PdfPageTextModel {
  readonly lines: readonly PdfVisualLine[]; readonly columns: readonly PdfColumnBand[];
  readonly zones: readonly PdfLayoutZone[]; readonly empty: boolean;
}
export interface PdfTextCursor { readonly line: number; readonly offset: number; }
export interface PdfTextSelectionResult {
  readonly text: string; readonly rects: CodableRect[]; readonly start: PdfTextCursor; readonly end: PdfTextCursor;
}
export interface PdfTapRecord { readonly time: number; readonly x: number; readonly y: number; readonly count: number; }
export type PdfSelectMode = "char" | "word" | "line" | "shift";
export interface PdfTextGestureState {
  anchor: PdfTextCursor; focus: PdfTextCursor; mode: PdfSelectMode;
  anchorVertical: boolean;
  base?: { readonly start: PdfTextCursor; readonly end: PdfTextCursor };
  selection: PdfTextSelectionResult | null;
}

type Box = Pick<CodableRect, "x" | "y" | "width" | "height">;
interface ProjectedSpan {
  readonly text: string; readonly vertical: boolean; readonly reversed: boolean; readonly start: number; readonly end: number;
  readonly inkNear: number; readonly inkFar: number; readonly near: number; readonly far: number;
  readonly center: number; readonly lineHeight: number; readonly hasLineBox: boolean;
}
interface LineSegment {
  readonly vertical: boolean; readonly reversed: boolean; readonly spans: ProjectedSpan[]; readonly start: number; readonly end: number;
  readonly near: number; readonly far: number; readonly center: number; readonly lineHeight: number;
}
interface RawRow {
  readonly spans: ProjectedSpan[]; anchorNear: number; anchorFar: number; anchorHeight: number; anchorHasLineBox: boolean;
}

const clamp01 = (v: number): number => Math.max(0, Math.min(1, v));
const usableBox = (r: Box | null | undefined): r is Box => Boolean(r && [r.x, r.y, r.width, r.height].every(Number.isFinite) && r.width > 0 && r.height > 0);
const isCjkOrFullwidth = (ch: string): boolean => {
  const cp = ch.codePointAt(0) ?? 0;
  return (cp >= 0x2e80 && cp <= 0x9fff) || (cp >= 0xac00 && cp <= 0xd7af) || (cp >= 0xf900 && cp <= 0xfaff) || (cp >= 0xfe10 && cp <= 0xfe6f) || (cp >= 0xff00 && cp <= 0xffef) || (cp >= 0x20000 && cp <= 0x2fa1f) || cp === 0x2014 || cp === 0x2026 || (cp >= 0x2018 && cp <= 0x201f);
};
const median = (values: readonly number[]): number => {
  if (!values.length) return 0.016;
  const s = [...values].sort((a, b) => a - b), m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
};
function isAdvanceReversed(vertical: boolean, rotated: boolean, displayToPage?: readonly number[]): boolean {
  if (!displayToPage || displayToPage.length !== 6) return false;
  return vertical
    ? (rotated ? displayToPage[1] < 0 : displayToPage[3] > 0)
    : (rotated ? displayToPage[1] > 0 : displayToPage[0] < 0);
}
function isCrossReversed(vertical: boolean, rotated: boolean, displayToPage?: readonly number[]): boolean {
  if (vertical) return !isAdvanceReversed(true, rotated, displayToPage);
  if (!displayToPage || displayToPage.length !== 6) return false;
  return rotated ? displayToPage[2] < 0 : displayToPage[3] > 0;
}
function projectSpan(span: PdfTextSpan, rotated: boolean, displayToPage?: readonly number[]): ProjectedSpan | null {
  if (!span.text || !span.text.trim() || !usableBox(span)) return null;
  const vertical = span.writingDirection ? span.writingDirection === "vertical" : rotated;
  const reversed = isAdvanceReversed(vertical, rotated, displayToPage);
  const start = vertical ? span.y : span.x, end = vertical ? span.y + span.height : span.x + span.width;
  const inkNear = vertical ? span.x : span.y, inkFar = vertical ? span.x + span.width : span.y + span.height;
  const lb = usableBox(span.lineBounds) ? span.lineBounds : null;
  const near = lb ? (vertical ? lb.x : lb.y) : inkNear, far = lb ? (vertical ? lb.x + lb.width : lb.y + lb.height) : inkFar;
  return { text: span.text, vertical, reversed, start, end, inkNear, inkFar, near, far, center: (near + far) / 2, lineHeight: Math.max(1e-6, far - near), hasLineBox: Boolean(lb) };
}
function belongsToRow(row: RawRow, span: ProjectedSpan): boolean {
  const rowCenter = (row.anchorNear + row.anchorFar) / 2;
  if (Math.abs(span.center - rowCenter) <= 0.55 * Math.min(row.anchorHeight, span.lineHeight)) return true;
  const overlap = Math.min(row.anchorFar, span.far) - Math.max(row.anchorNear, span.near);
  return overlap > 0 && ((span.lineHeight < row.anchorHeight * 0.75 && overlap >= span.lineHeight * 0.5) || (row.anchorHeight < span.lineHeight * 0.75 && overlap >= row.anchorHeight * 0.5));
}
function makeSegment(vertical: boolean, spans: ProjectedSpan[]): LineSegment {
  const lbs = spans.filter(s => s.hasLineBox);
  let near: number, far: number;
  if (lbs.length) { near = Math.min(...lbs.map(s => s.near)); far = Math.max(...lbs.map(s => s.far)); }
  else {
    const maxH = Math.max(...spans.map(s => s.inkFar - s.inkNear));
    const pool = spans.filter(s => s.inkFar - s.inkNear >= maxH * 0.65), ref = pool.length ? pool : spans;
    near = Math.min(...ref.map(s => s.inkNear), ...spans.map(s => s.inkNear));
    far = Math.max(...ref.map(s => s.inkFar), ...spans.map(s => s.inkFar));
  }
  near = clamp01(near); far = clamp01(Math.max(near + 1e-5, far));
  const start = clamp01(Math.min(...spans.map(s => s.start))), end = clamp01(Math.max(start + 1e-5, ...spans.map(s => s.end)));
  return { vertical, reversed: spans[0].reversed, spans, start, end, near, far, center: (near + far) / 2, lineHeight: far - near };
}

function buildRowSegments(spans: ProjectedSpan[], vertical: boolean): LineSegment[] {
  const rows: RawRow[] = [];
  for (const span of [...spans].sort((a, b) => a.center - b.center || a.start - b.start)) {
    let target: RawRow | undefined;
    for (let i = rows.length - 1; i >= 0; i--) {
      if (belongsToRow(rows[i], span)) { target = rows[i]; break; }
      if (span.near - rows[i].anchorFar > Math.max(span.lineHeight, rows[i].anchorHeight) * 2) break;
    }
    if (!target) { rows.push({ spans: [span], anchorNear: span.near, anchorFar: span.far, anchorHeight: span.lineHeight, anchorHasLineBox: span.hasLineBox }); continue; }
    target.spans.push(span);
    if ((!target.anchorHasLineBox && span.hasLineBox) || (target.anchorHasLineBox === span.hasLineBox && span.lineHeight > target.anchorHeight * 1.15)) {
      target.anchorNear = span.near; target.anchorFar = span.far; target.anchorHeight = span.lineHeight; target.anchorHasLineBox = span.hasLineBox;
    }
  }
  const segments: LineSegment[] = [];
  for (const row of rows) {
    row.spans.sort((a, b) => a.start - b.start || a.end - b.end);
    const deduped: ProjectedSpan[] = [];
    for (const span of row.spans) {
      const prev = deduped.at(-1), tol = prev ? Math.min(0.002, (prev.end - prev.start) * 0.25) : 0;
      if (prev && prev.text === span.text && Math.abs(span.start - prev.start) < tol && Math.abs(span.end - prev.end) < tol) continue;
      deduped.push(span);
    }
    const splitGap = Math.max(0.025, 2.5 * row.anchorHeight);
    let group: ProjectedSpan[] = [], groupEnd = -Infinity;
    for (const span of deduped) {
      if (group.length && span.start - groupEnd > splitGap) { segments.push(makeSegment(vertical, group)); group = [span]; groupEnd = span.end; }
      else { group.push(span); groupEnd = Math.max(groupEnd, span.end); }
    }
    if (group.length) segments.push(makeSegment(vertical, group));
  }
  return segments;
}

function findCandidateGutters(segments: readonly LineSegment[]): number[] {
  const intervals: { left: number; right: number }[] = [];
  for (let i = 0; i < segments.length; i++) {
    for (let j = i + 1; j < segments.length; j++) {
      const a = segments[i], b = segments[j];
      if (Math.abs(a.center - b.center) > Math.max(a.lineHeight, b.lineHeight) * 2.0) continue;
      const [first, second] = a.start <= b.start ? [a, b] : [b, a];
      if (second.start - first.end > Math.max(0.025, 2.5 * Math.min(a.lineHeight, b.lineHeight))) intervals.push({ left: first.end, right: second.start });
    }
  }
  if (!intervals.length) return [];
  intervals.sort((a, b) => a.left - b.left);
  const cuts: number[] = [];
  let curL = intervals[0].left, curR = intervals[0].right;
  for (let i = 1; i < intervals.length; i++) {
    if (intervals[i].left <= curR) { curL = Math.max(curL, intervals[i].left); curR = Math.min(curR, intervals[i].right); }
    else { cuts.push((curL + curR) / 2); curL = intervals[i].left; curR = intervals[i].right; }
  }
  cuts.push((curL + curR) / 2);
  return cuts;
}

function validBlockCuts(block: readonly LineSegment[], candidates: readonly number[]): number[] {
  if (block.length < 2 || !candidates.length) return [];
  const minGap = Math.max(0.025, 2.5 * median(block.map(s => s.lineHeight))), valid: number[] = [];
  for (const cut of candidates) {
    const left = block.filter(s => s.end <= cut), right = block.filter(s => s.start >= cut);
    if (!left.length || !right.length) continue;
    const maxL = Math.max(...left.map(s => s.end)), minR = Math.min(...right.map(s => s.start));
    const overlap = Math.min(Math.max(...left.map(s => s.far)), Math.max(...right.map(s => s.far)))
      - Math.max(Math.min(...left.map(s => s.near)), Math.min(...right.map(s => s.near)));
    if (minR - maxL <= minGap || overlap <= 0) continue;
    if (left.some(l => right.some(r => Math.min(l.far, r.far) > Math.max(l.near, r.near))) || (left.length >= 2 && right.length >= 2)) {
      valid.push((maxL + minR) / 2);
    }
  }
  return valid;
}

function buildCells(seg: LineSegment): { chars: PdfCharCell[]; text: string } {
  const cells: { char: string; start: number; end: number; rawStart: number; rawEnd: number; spaceBefore: boolean }[] = [];
  const orderedSpans = seg.reversed ? [...seg.spans].reverse() : seg.spans;
  let prevChar = "", prevSpanEdge = seg.reversed ? Infinity : -Infinity;
  for (const span of orderedSpans) {
    const glyphs = Array.from(span.text);
    if (!glyphs.length) continue;
    const weights = glyphs.map(ch => (isCjkOrFullwidth(ch) ? 1.0 : 0.55));
    const totalW = weights.reduce((s, w) => s + w, 0) || 1, advance = Math.max(1e-6, span.end - span.start);
    const gap = seg.reversed ? prevSpanEdge - span.end : span.start - prevSpanEdge;
    const space = prevChar !== "" && !isCjkOrFullwidth(prevChar) && !isCjkOrFullwidth(glyphs[0]) &&
      !/\s/.test(prevChar) && !/\s/.test(glyphs[0]) && gap > seg.lineHeight * 0.16;
    let acc = 0;
    for (let i = 0; i < glyphs.length; i++) {
      const a = acc / totalW; acc += weights[i]; const b = acc / totalW;
      const rawStart = seg.reversed ? span.end - b * advance : span.start + a * advance;
      const rawEnd = seg.reversed ? span.end - a * advance : span.start + b * advance;
      cells.push({ char: glyphs[i], start: rawStart, end: rawEnd, rawStart, rawEnd, spaceBefore: i === 0 && space });
    }
    prevChar = glyphs[glyphs.length - 1];
    prevSpanEdge = seg.reversed ? Math.min(prevSpanEdge, span.start) : Math.max(prevSpanEdge, span.end);
  }
  for (let i = 0; i < cells.length - 1; i++) {
    const cur = cells[i], next = cells[i + 1];
    if (seg.reversed) {
      const bridged = Math.min(cur.end, Math.max(next.rawStart, (cur.rawStart + next.rawEnd) / 2));
      cur.start = bridged; next.end = bridged;
    } else {
      const bridged = Math.max(cur.start, Math.min(next.rawEnd, (cur.rawEnd + next.rawStart) / 2));
      cur.end = bridged; next.start = bridged;
    }
  }
  if (cells.length) {
    if (seg.reversed) {
      cells[0].end = Math.max(cells[0].end, seg.end);
      cells[cells.length - 1].start = Math.min(cells[cells.length - 1].start, seg.start);
    } else {
      cells[0].start = Math.min(cells[0].start, seg.start);
      cells[cells.length - 1].end = Math.max(cells[cells.length - 1].end, seg.end);
    }
  }
  let text = "";
  for (let i = 0; i < cells.length; i++) { if (i > 0 && cells[i].spaceBefore) text += " "; text += cells[i].char; }
  return { chars: cells, text };
}

function splitBlockByCrossGaps(segs: LineSegment[], candidates: readonly number[], crossReversed: boolean): LineSegment[][] {
  if (segs.length < 2 || !candidates.length) return [segs];
  const gapThreshold = 2.5 * median(segs.map(s => s.lineHeight));
  const clusters: LineSegment[][] = [[segs[0]]];
  let frontier = crossReversed ? segs[0].near : segs[0].far;
  for (let i = 1; i < segs.length; i++) {
    const seg = segs[i];
    const gap = crossReversed ? frontier - seg.far : seg.near - frontier;
    if (gap > gapThreshold) {
      clusters.push([seg]);
      frontier = crossReversed ? seg.near : seg.far;
    } else {
      clusters[clusters.length - 1].push(seg);
      frontier = crossReversed ? Math.min(frontier, seg.near) : Math.max(frontier, seg.far);
    }
  }
  if (clusters.length === 1) return clusters;
  const merged: { segs: LineSegment[]; multi: boolean }[] = [];
  for (const cluster of clusters) {
    const multi = validBlockCuts(cluster, candidates).length > 0;
    const prev = merged.at(-1);
    if (prev && prev.multi && multi) prev.segs.push(...cluster);
    else merged.push({ segs: [...cluster], multi });
  }
  return merged.map(entry => entry.segs);
}

function buildOrientationZones(
  segments: LineSegment[],
  vertical: boolean,
  advanceReversed: boolean,
  crossReversed: boolean,
  linesOut: PdfVisualLine[],
  columnsOut: PdfColumnBand[],
  zonesOut: PdfLayoutZone[],
): void {
  if (!segments.length) return;
  const compareSeg = (a: LineSegment, b: LineSegment) =>
    (crossReversed ? b.near - a.near : a.near - b.near) || (advanceReversed ? b.start - a.start : a.start - b.start);
  segments.sort(compareSeg);
  const candidates = findCandidateGutters(segments), rawBlocks: { fullWidth: boolean; segs: LineSegment[] }[] = [];
  for (const seg of segments) {
    const fullWidth = candidates.some(cut => seg.start < cut && seg.end > cut), last = rawBlocks.at(-1);
    if (last && last.fullWidth === fullWidth) last.segs.push(seg); else rawBlocks.push({ fullWidth, segs: [seg] });
  }
  for (const block of rawBlocks) {
    const subBlocks = block.fullWidth ? [block.segs] : splitBlockByCrossGaps(block.segs, candidates, crossReversed);
    for (const subSegs of subBlocks) {
      const cuts = block.fullWidth ? [] : validBlockCuts(subSegs, candidates), zoneId = zonesOut.length;
      const buckets: LineSegment[][] = Array.from({ length: cuts.length + 1 }, () => []);
      for (const seg of subSegs) { let col = 0; while (col < cuts.length && seg.start >= cuts[col]) col++; buckets[col].push(seg); }
      if (advanceReversed && buckets.length > 1) buckets.reverse();
      const zoneCols: PdfColumnBand[] = [];
      for (const bucket of buckets) {
        if (!bucket.length) continue;
        bucket.sort(compareSeg);
        const colId = columnsOut.length, lineIndices: number[] = [];
        for (const seg of bucket) {
          const { chars, text } = buildCells(seg);
          if (!chars.length) continue;
          const idx = linesOut.length; lineIndices.push(idx);
          const lineStart = Math.min(chars[0].start, chars[chars.length - 1].start);
          const lineEnd = Math.max(chars[0].end, chars[chars.length - 1].end);
          linesOut.push({ index: idx, zone: zoneId, column: colId, vertical, reversed: seg.reversed, near: seg.near, far: seg.far, center: seg.center, lineHeight: seg.lineHeight, start: lineStart, end: lineEnd, chars, text });
        }
        if (!lineIndices.length) continue;
        const band: PdfColumnBand = { id: colId, zone: zoneId, vertical, crossReversed, lineIndices, start: Math.min(...lineIndices.map(i => linesOut[i].start)), end: Math.max(...lineIndices.map(i => linesOut[i].end)), near: Math.min(...lineIndices.map(i => linesOut[i].near)), far: Math.max(...lineIndices.map(i => linesOut[i].far)) };
        columnsOut.push(band); zoneCols.push(band);
      }
      if (zoneCols.length) zonesOut.push({ id: zoneId, vertical, crossReversed, near: Math.min(...zoneCols.map(c => c.near)), far: Math.max(...zoneCols.map(c => c.far)), lineHeight: median(zoneCols.flatMap(c => c.lineIndices.map(i => linesOut[i].lineHeight))), columns: zoneCols });
    }
  }
}
export function buildPdfPageTextModel(spans: readonly PdfTextSpan[], displayToPage?: readonly number[]): PdfPageTextModel {
  if (!spans.length) return { lines: [], columns: [], zones: [], empty: true };
  const rotated = Boolean(displayToPage && displayToPage.length === 6 && Math.abs(displayToPage[1]) > Math.abs(displayToPage[0]));
  const hSpans: ProjectedSpan[] = [], vSpans: ProjectedSpan[] = [];
  for (const span of spans) { const p = projectSpan(span, rotated, displayToPage); if (p) (p.vertical ? vSpans : hSpans).push(p); }
  const lines: PdfVisualLine[] = [], columns: PdfColumnBand[] = [], zones: PdfLayoutZone[] = [];
  buildOrientationZones(buildRowSegments(hSpans, false), false, isAdvanceReversed(false, rotated, displayToPage), isCrossReversed(false, rotated, displayToPage), lines, columns, zones);
  buildOrientationZones(buildRowSegments(vSpans, true), true, isAdvanceReversed(true, rotated, displayToPage), isCrossReversed(true, rotated, displayToPage), lines, columns, zones);
  return { lines, columns, zones, empty: lines.length === 0 };
}
export const comparePdfCursor = (a: PdfTextCursor, b: PdfTextCursor): number => a.line - b.line || a.offset - b.offset;
export const samePdfCursor = (a: PdfTextCursor | null | undefined, b: PdfTextCursor | null | undefined): boolean => Boolean(a && b && a.line === b.line && a.offset === b.offset);

function hitTestLineAdvance(line: PdfVisualLine, adv: number): PdfTextCursor {
  if (line.reversed) {
    if (adv >= line.end) return { line: line.index, offset: 0 };
    if (adv <= line.start) return { line: line.index, offset: line.chars.length };
    let lo = 0, hi = line.chars.length;
    while (lo < hi) { const mid = (lo + hi) >>> 1; if (adv > (line.chars[mid].start + line.chars[mid].end) / 2) hi = mid; else lo = mid + 1; }
    return { line: line.index, offset: lo };
  }
  if (adv <= line.start) return { line: line.index, offset: 0 };
  if (adv >= line.end) return { line: line.index, offset: line.chars.length };
  let lo = 0, hi = line.chars.length;
  while (lo < hi) { const mid = (lo + hi) >>> 1; if (adv < (line.chars[mid].start + line.chars[mid].end) / 2) hi = mid; else lo = mid + 1; }
  return { line: line.index, offset: lo };
}

function locateBand<T extends { readonly near: number; readonly far: number; readonly lineHeight: number }>(items: readonly T[], cross: number, descending: boolean) {
  const first = items[0], last = items[items.length - 1];
  if (descending) {
    if (cross > first.far) return { kind: "before" as const };
    if (cross < last.near) return { kind: "after" as const };
    for (let i = 0; i < items.length; i++) {
      const cur = items[i];
      if (cross >= cur.near) return { kind: "item" as const, index: i };
      if (i < items.length - 1 && cross > items[i + 1].far) {
        const next = items[i + 1];
        if (cur.near - next.far > Math.min(cur.lineHeight, next.lineHeight) * 0.5) return { kind: "gap" as const, afterIndex: i };
        return { kind: "item" as const, index: cross >= (cur.near + next.far) / 2 ? i : i + 1 };
      }
    }
    return { kind: "item" as const, index: items.length - 1 };
  }
  if (cross < first.near) return { kind: "before" as const };
  if (cross > last.far) return { kind: "after" as const };
  for (let i = 0; i < items.length; i++) {
    const cur = items[i];
    if (cross <= cur.far) return { kind: "item" as const, index: i };
    if (i < items.length - 1 && cross < items[i + 1].near) {
      const next = items[i + 1];
      if (next.near - cur.far > Math.min(cur.lineHeight, next.lineHeight) * 0.5) return { kind: "gap" as const, afterIndex: i };
      return { kind: "item" as const, index: cross <= (cur.far + next.near) / 2 ? i : i + 1 };
    }
  }
  return { kind: "item" as const, index: items.length - 1 };
}

function hitTestColumn(model: PdfPageTextModel, column: PdfColumnBand, point: CodablePoint): PdfTextCursor {
  const cross = column.vertical ? point.x : point.y, adv = column.vertical ? point.y : point.x;
  const colLines = column.lineIndices.map(i => model.lines[i]), hit = locateBand(colLines, cross, column.crossReversed);
  if (hit.kind === "before") return { line: colLines[0].index, offset: 0 };
  if (hit.kind === "after") { const last = colLines[colLines.length - 1]; return { line: last.index, offset: last.chars.length }; }
  if (hit.kind === "gap") { const prev = colLines[hit.afterIndex]; return { line: prev.index, offset: prev.chars.length }; }
  return hitTestLineAdvance(colLines[hit.index], adv);
}

function hitTestZoneList(model: PdfPageTextModel, zones: readonly PdfLayoutZone[], point: CodablePoint): PdfTextCursor {
  const vertical = zones[0].vertical, cross = vertical ? point.x : point.y, adv = vertical ? point.y : point.x;
  const endOf = (z: PdfLayoutZone): PdfTextCursor => {
    const lc = z.columns[z.columns.length - 1], ll = model.lines[lc.lineIndices[lc.lineIndices.length - 1]];
    return { line: ll.index, offset: ll.chars.length };
  };
  const hit = locateBand(zones, cross, zones[0].crossReversed);
  if (hit.kind === "before") return { line: zones[0].columns[0].lineIndices[0], offset: 0 };
  if (hit.kind === "after") return endOf(zones[zones.length - 1]);
  if (hit.kind === "gap") return endOf(zones[hit.afterIndex]);
  const chosen = zones[hit.index];
  if (chosen.columns.length === 1) return hitTestColumn(model, chosen.columns[0], point);
  let best = chosen.columns[0], bestDist = Infinity;
  for (const col of chosen.columns) {
    const d = adv < col.start ? col.start - adv : adv > col.end ? adv - col.end : 0;
    if (d < bestDist) { bestDist = d; best = col; }
  }
  return hitTestColumn(model, best, point);
}

export function hitTestPdfText(model: PdfPageTextModel, point: CodablePoint, preferredVertical?: boolean): PdfTextCursor | null {
  if (model.empty) return null;
  const hZones = model.zones.filter(z => !z.vertical), vZones = model.zones.filter(z => z.vertical);
  if (preferredVertical !== undefined) {
    const preferred = preferredVertical ? vZones : hZones;
    if (preferred.length) return hitTestZoneList(model, preferred, point);
  }
  if (hZones.length && !vZones.length) return hitTestZoneList(model, hZones, point);
  if (vZones.length && !hZones.length) return hitTestZoneList(model, vZones, point);
  for (const line of model.lines) {
    const cross = line.vertical ? point.x : point.y, adv = line.vertical ? point.y : point.x;
    if (cross >= line.near && cross <= line.far && adv >= line.start && adv <= line.end) return hitTestLineAdvance(line, adv);
  }
  const hCount = hZones.reduce((n, z) => n + z.columns.reduce((c, b) => c + b.lineIndices.length, 0), 0);
  return hitTestZoneList(model, hCount >= model.lines.length - hCount ? hZones : vZones, point);
}

export function computePdfTextSelection(model: PdfPageTextModel, anchor: PdfTextCursor, focus: PdfTextCursor): PdfTextSelectionResult | null {
  const cmp = model.empty ? 0 : comparePdfCursor(anchor, focus);
  if (cmp === 0) return null;
  const start = cmp < 0 ? anchor : focus, end = cmp < 0 ? focus : anchor, rects: CodableRect[] = [], lineTexts: string[] = [];
  for (let lineIdx = start.line; lineIdx <= end.line; lineIdx++) {
    const line = model.lines[lineIdx];
    if (!line || !line.chars.length) continue;
    const from = Math.max(0, Math.min(line.chars.length, lineIdx === start.line ? start.offset : 0));
    const to = Math.max(0, Math.min(line.chars.length, lineIdx === end.line ? end.offset : line.chars.length));
    if (to <= from) continue;
    let piece = "";
    for (let k = from; k < to; k++) { if (k > from && line.chars[k].spaceBefore) piece += " "; piece += line.chars[k].char; }
    lineTexts.push(piece);
    const rs = Math.min(line.chars[from].start, line.chars[to - 1].start);
    const re = Math.max(line.chars[from].end, line.chars[to - 1].end);
    if (re > rs && line.far > line.near) {
      rects.push(line.vertical
        ? { x: line.near, y: rs, width: line.far - line.near, height: re - rs, isNormalized: true }
        : { x: rs, y: line.near, width: re - rs, height: line.far - line.near, isNormalized: true });
    }
  }
  const text = lineTexts.join("\n").trim();
  return text && rects.length ? { text, rects, start, end } : null;
}

function isPointNearLine(line: PdfVisualLine, point: CodablePoint): boolean {
  const cross = line.vertical ? point.x : point.y, adv = line.vertical ? point.y : point.x;
  const tol = line.lineHeight * 1.5;
  const crossDist = cross < line.near ? line.near - cross : cross > line.far ? cross - line.far : 0;
  const advDist = adv < line.start ? line.start - adv : adv > line.end ? adv - line.end : 0;
  return crossDist <= tol && advDist <= tol;
}

let cachedWordSegmenter: Intl.Segmenter | null | undefined;
export function selectPdfWordAt(model: PdfPageTextModel, point: CodablePoint, preferredVertical?: boolean): PdfTextSelectionResult | null {
  const cursor = hitTestPdfText(model, point, preferredVertical), line = cursor ? model.lines[cursor.line] : undefined;
  if (!cursor || !line || !line.chars.length || !isPointNearLine(line, point)) return null;
  const adv = line.vertical ? point.y : point.x;
  let charIdx = Math.min(line.chars.length - 1, cursor.offset);
  for (let i = 0; i < line.chars.length; i++) if (adv >= line.chars[i].start && adv <= line.chars[i].end) { charIdx = i; break; }
  if (cachedWordSegmenter === undefined) cachedWordSegmenter = typeof Intl !== "undefined" && typeof Intl.Segmenter === "function" ? new Intl.Segmenter("zh", { granularity: "word" }) : null;
  if (cachedWordSegmenter) {
    let text = "", targetUtf16 = 0; const map: number[] = [];
    for (let i = 0; i < line.chars.length; i++) {
      const cell = line.chars[i];
      if (i > 0 && cell.spaceBefore) { text += " "; map.push(-1); }
      if (i === charIdx) targetUtf16 = text.length;
      text += cell.char;
      for (let u = 0; u < cell.char.length; u++) map.push(i);
    }
    for (const seg of cachedWordSegmenter.segment(text)) {
      if (targetUtf16 >= seg.index && targetUtf16 < seg.index + seg.segment.length) {
        let from = charIdx, to = charIdx + 1;
        for (let u = seg.index; u < seg.index + seg.segment.length; u++) if (map[u] >= 0) { from = Math.min(from, map[u]); to = Math.max(to, map[u] + 1); }
        return computePdfTextSelection(model, { line: line.index, offset: from }, { line: line.index, offset: to });
      }
    }
  }
  const isWord = (ch: string) => /[A-Za-z0-9_'\u00C0-\u024F]/.test(ch);
  let from = charIdx, to = charIdx + 1;
  if (isWord(line.chars[charIdx].char)) {
    while (from > 0 && !line.chars[from].spaceBefore && isWord(line.chars[from - 1].char)) from--;
    while (to < line.chars.length && !line.chars[to].spaceBefore && isWord(line.chars[to].char)) to++;
  }
  return computePdfTextSelection(model, { line: line.index, offset: from }, { line: line.index, offset: to });
}

export function selectPdfLineAt(model: PdfPageTextModel, point: CodablePoint, preferredVertical?: boolean): PdfTextSelectionResult | null {
  const cursor = hitTestPdfText(model, point, preferredVertical), line = cursor ? model.lines[cursor.line] : undefined;
  return line && line.chars.length && isPointNearLine(line, point)
    ? computePdfTextSelection(model, { line: line.index, offset: 0 }, { line: line.index, offset: line.chars.length })
    : null;
}
export function nextPdfClickCount(prev: PdfTapRecord | null, time: number, x: number, y: number, detail: number): PdfTapRecord {
  const repeated = Boolean(prev && time - prev.time <= 420 && Math.hypot(x - prev.x, y - prev.y) <= 8);
  const computed = repeated ? Math.min(3, prev!.count + 1) : 1;
  return { time, x, y, count: detail >= 2 ? Math.max(computed, Math.min(3, detail)) : computed };
}
export function startPdfTextGesture(model: PdfPageTextModel, point: CodablePoint, clickCount: number, shiftAnchor: PdfTextCursor | null): PdfTextGestureState | null {
  if (shiftAnchor) {
    const anchorVertical = model.lines[shiftAnchor.line]?.vertical ?? false;
    const hit = hitTestPdfText(model, point, anchorVertical);
    if (!hit) return null;
    return { anchor: shiftAnchor, focus: hit, mode: "shift", anchorVertical, selection: computePdfTextSelection(model, shiftAnchor, hit) };
  }
  const hit = hitTestPdfText(model, point);
  if (!hit) return null;
  if (clickCount >= 2) {
    const mode = clickCount === 2 ? "word" : "line", sel = mode === "word" ? selectPdfWordAt(model, point) : selectPdfLineAt(model, point);
    if (sel) {
      const anchorVertical = model.lines[sel.start.line]?.vertical ?? false;
      return { anchor: sel.start, focus: sel.end, mode, anchorVertical, base: { start: sel.start, end: sel.end }, selection: sel };
    }
  }
  const anchorVertical = model.lines[hit.line]?.vertical ?? false;
  return { anchor: hit, focus: hit, mode: "char", anchorVertical, selection: null };
}
export function movePdfTextGesture(model: PdfPageTextModel, state: PdfTextGestureState, point: CodablePoint): PdfTextSelectionResult | null | undefined {
  const focus = hitTestPdfText(model, point, state.anchorVertical);
  if (!focus || samePdfCursor(focus, state.focus)) return undefined;
  state.focus = focus;
  const ext = state.base && (state.mode === "word" || state.mode === "line")
    ? (state.mode === "word" ? selectPdfWordAt(model, point, state.anchorVertical) : selectPdfLineAt(model, point, state.anchorVertical))
    : null;
  const sel = state.base
    ? ext
      ? computePdfTextSelection(model, comparePdfCursor(state.base.start, ext.start) <= 0 ? state.base.start : ext.start, comparePdfCursor(state.base.end, ext.end) >= 0 ? state.base.end : ext.end)
      : comparePdfCursor(focus, state.base.start) < 0
        ? computePdfTextSelection(model, focus, state.base.end)
        : computePdfTextSelection(model, state.base.start, focus)
    : computePdfTextSelection(model, state.anchor, focus);
  state.selection = sel;
  return sel;
}
