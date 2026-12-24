import type { AexusDocument } from "../../types/aexus";
import type { ReaderDisplay } from "./readerDisplay";

type Marker = Range | Element;
type Spread = { stride: number; views: number; starts: Marker[]; anchor?: { scrollLeft: number; marker: Marker } };
export type ReflowAnchor =
  | { kind: "spread"; page: number; marker: Marker }
  | { kind: "line"; page: number; marker: Marker; targetY: number; pointer?: boolean };

const spreads = new WeakMap<HTMLElement, Spread>();
const lines = new WeakMap<HTMLElement, {width: number; anchor?: ReflowAnchor}>();
const blocks = "p,h1,h2,h3,h4,h5,h6,li,blockquote,pre,table,figure,img,hr,.katex-display";
const connected = (root: HTMLElement, marker: Marker) => root.contains(marker instanceof Range ? marker.startContainer : marker);

function glyph(text: Text, index: number) {
  const range = document.createRange();
  range.setStart(text, index);
  range.setEnd(text, index + 1);
  return range;
}

const atomic = "img,hr,.katex-display";

function firstVisibleRect(marker: Marker): DOMRect | null {
  let first: DOMRect | null = null;
  for (const rect of marker.getClientRects()) {
    if (!rect.width || !rect.height) continue;
    if (marker instanceof Range) return rect;
    if (first) return null;
    first = rect;
  }
  return first;
}

function firstGlyphInBand(text: Text, left: number, right: number) {
  let lo = 0, hi = text.length, first: Range | undefined;
  search: while (lo < hi) {
    const mid = (lo + hi) >> 1;
    for (let i = mid; i < hi; i++) {
      if (!text.data[i].trim()) continue;
      const mark = glyph(text, i), rect = firstVisibleRect(mark);
      if (!rect) continue;
      if (rect.left < left) { lo = i + 1; continue search; }
      if (rect.left < right) first = mark;
      break;
    }
    hi = mid;
  }
  return first;
}

export function measureSpread(article: HTMLElement, stride: number) {
  const origin = article.getBoundingClientRect().left, starts: Marker[] = [];
  let right = origin;
  const walk = document.createTreeWalker(article, NodeFilter.SHOW_TEXT), range = document.createRange();
  while (walk.nextNode()) {
    const node = walk.currentNode;
    if (!(node instanceof Text) || !node.data.trim() || node.parentElement?.closest(atomic)) continue;
    range.selectNodeContents(node);
    for (const rect of range.getClientRects()) {
      if (!rect.width || !rect.height) continue;
      right = Math.max(right, rect.right);
      const step = Math.floor((rect.left - origin + .5) / stride);
      if (step < 0 || starts[step]) continue;
      const left = origin + step * stride - .5;
      const marker = firstGlyphInBand(node, left, left + stride);
      if (marker) starts[step] = marker;
    }
  }
  for (const block of article.querySelectorAll(atomic)) {
    const rect = firstVisibleRect(block);
    if (!rect) continue;
    right = Math.max(right, rect.right);
    const step = Math.floor((rect.left - origin + .5) / stride);
    if (step >= 0 && rect.width <= stride / 2) starts[step] ??= block;
  }
  const leaves = Math.max(1, Math.ceil((right - origin - .25) / (stride / 2)));
  const anchor = spreads.get(article)?.anchor;
  spreads.set(article, { stride, starts, views: Math.ceil(leaves / 2), anchor });
  return leaves;
}

function articleAt(port: HTMLElement, page: number) {
  return port.querySelector<HTMLElement>('[data-reader-sheet="' + page + '"] .ar-reader-article');
}

function nearestMarker(article: HTMLElement, view: DOMRect, x: number, y: number, pointer: boolean): Marker | null {
  const distance = (r: DOMRect) => !r.width || !r.height || r.bottom <= view.top || r.top >= view.bottom ||
    r.right <= view.left || r.left >= view.right ? Infinity :
    Math.max(0, x - r.right, r.left - x) ** 2 + Math.max(0, y - r.bottom, r.top - y) ** 2;
  const caret = document.caretPositionFromPoint?.(x, y);
  const range = caret ? null : document.caretRangeFromPoint?.(x, y);
  const text = caret?.offsetNode ?? range?.startContainer;
  if (text instanceof Text && article.contains(text) && text.length) {
    const hit = glyph(text, Math.min(text.length - 1, caret?.offset ?? range!.startOffset));
    const rect = hit.getBoundingClientRect();
    if (distance(rect) < 16 || !pointer && rect.height && rect.bottom > view.top && rect.top < view.bottom) return hit;
  }
  let best = Infinity, winner: Text | null = null;
  const walk = document.createTreeWalker(article, NodeFilter.SHOW_TEXT), probe = document.createRange();
  function score(node: Text, start: number, end: number) {
    probe.setStart(node, start);
    probe.setEnd(node, end);
    let d = Infinity;
    for (const rect of probe.getClientRects()) d = Math.min(d, distance(rect));
    return d;
  }
  while (walk.nextNode()) {
    const node = walk.currentNode;
    if (!(node instanceof Text) || !node.data.trim()) continue;
    const d = score(node, 0, node.length);
    if (d < best) { winner = node; best = d; }
  }
  if (winner) {
    let lo = 0, hi = winner.length;
    while (hi - lo > 1) {
      const mid = (lo + hi) >> 1;
      if (score(winner, lo, mid) <= score(winner, mid, hi)) hi = mid;
      else lo = mid;
    }
    return glyph(winner, lo);
  }
  let fallback: Element | null = null;
  for (const block of article.querySelectorAll(blocks)) {
    const d = distance(block.getBoundingClientRect());
    if (d < best) { best = d; fallback = block; }
  }
  return fallback;
}

export function captureReflowAnchor(port: HTMLElement, page: number,
  { clientX, clientY, spread, resized }: { clientX?: number; clientY?: number; spread?: boolean; resized?: boolean } = {}): ReflowAnchor | null {
  if (resized && !spread) return lines.get(port)?.anchor ?? null;
  if (spread) {
    const article = articleAt(port, page), columns = article && spreads.get(article);
    if (!article || !columns) return null;
    const view = port.getBoundingClientRect(), step = Math.round(port.scrollLeft / columns.stride);
    if (columns.anchor?.scrollLeft !== port.scrollLeft) columns.anchor = undefined;
    const visible = (marker?: Marker) => {
      const rect = marker && connected(article, marker) && firstVisibleRect(marker);
      return rect && rect.left >= view.left && rect.left < view.right ? marker : undefined;
    };
    let marker = visible(columns.anchor?.marker);
    if (Math.abs(port.scrollLeft - step * columns.stride) <= .5) marker ??= visible(columns.starts[step]);
    if (!marker) {
      const walk = document.createTreeWalker(article, NodeFilter.SHOW_TEXT);
      while (!marker && walk.nextNode()) {
        const node = walk.currentNode;
        if (node instanceof Text && node.data.trim() && !node.parentElement?.closest(atomic))
          marker = firstGlyphInBand(node, view.left, view.right);
      }
      marker ??= Array.from(article.querySelectorAll(atomic)).find(visible);
    }
    return marker ? { kind: "spread", page, marker } : null;
  }
  const view = port.getBoundingClientRect();
  const pointer = clientX !== undefined && clientY !== undefined && clientX >= view.left && clientX < view.right &&
    clientY >= view.top && clientY < view.bottom;
  const last = lines.get(port)?.anchor;
  if (!pointer && last?.kind === "line" && !last.pointer && connected(port, last.marker) &&
    Math.abs(last.marker.getBoundingClientRect().top - view.top - last.targetY) < 1) return last;
  const y = pointer ? clientY : view.top + 8;
  let best = Infinity, anchor: ReflowAnchor | null = null;
  for (const article of port.querySelectorAll<HTMLElement>("[data-reader-sheet] .ar-reader-article")) {
    const bounds = article.getBoundingClientRect();
    if (bounds.bottom <= view.top || bounds.top >= view.bottom) continue;
    const x = pointer ? clientX : bounds.left + parseFloat(getComputedStyle(article).paddingLeft) + 2;
    const marker = nearestMarker(article, view, x, y, pointer);
    if (!marker) continue;
    const rect = marker.getBoundingClientRect(), d = Math.max(0, y - rect.bottom, rect.top - y);
    if (d >= best) continue;
    best = d;
    anchor = { kind: "line", marker, pointer, page: Number(article.closest<HTMLElement>("[data-reader-sheet]")?.dataset.readerSheet),
      targetY: rect.top - view.top };
  }
  return anchor;
}

export function restoreReflowAnchor(port: HTMLElement, anchor: ReflowAnchor) {
  const article = articleAt(port, anchor.page);
  if (!article || !connected(article, anchor.marker)) return;
  if (article.closest(".ar-epub-flow")) {
    const rect = firstVisibleRect(anchor.marker);
    if (!rect) return;
    const columns = spreads.get(article);
    if (!columns) return;
    const step = Math.max(0, Math.min(columns.views - 1,
      Math.floor((rect.left - article.getBoundingClientRect().left + .5) / columns.stride)));
    port.scrollLeft = step * columns.stride;
    columns.anchor = { scrollLeft: port.scrollLeft, marker: anchor.marker };
  } else {
    port.scrollLeft = 0;
    const targetY = anchor.kind === "line" ? anchor.targetY : 0;
    port.scrollBy({ top: anchor.marker.getBoundingClientRect().top - port.getBoundingClientRect().top - targetY, behavior: "instant" });
    lines.set(port, { width: port.clientWidth, anchor: anchor.kind === "line" ? anchor : { kind: "line", page: anchor.page, marker: anchor.marker, targetY } });
  }
}

export function settleReflowLine(port: HTMLElement) {
  const saved = lines.get(port);
  if (!saved || saved.width !== port.clientWidth || port.dataset.readerWheelZoom === "preview") return;
  saved.anchor = captureReflowAnchor(port, 0) ?? undefined;
}

export function observeReaderWidth(port: HTMLElement, format: AexusDocument["format"], mode: ReaderDisplay, setWidth: (width: number) => void) {
  const reflow = format === "markdown" || format === "epub" && mode !== "spread";
  let width = 0;
  const settle = () => settleReflowLine(port);
  function measure() {
    const next = format === "pdf" ? port.getBoundingClientRect().width : port.clientWidth;
    if (!next || width === next) return;
    const saved = lines.get(port);
    if (reflow && saved?.width === width && saved.anchor) restoreReflowAnchor(port, saved.anchor);
    width = next;
    if (reflow) {
      lines.set(port, { width, anchor: saved?.anchor });
      settle();
    }
    setWidth(next);
  }
  measure();
  const observer = new ResizeObserver(measure);
  observer.observe(port);
  if (reflow) port.addEventListener("scroll", settle, { passive: true });
  return () => {
    observer.disconnect();
    port.removeEventListener("scroll", settle);
    lines.delete(port);
  };
}
