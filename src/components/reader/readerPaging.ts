import { useEffect, useEffectEvent, useLayoutEffect, useRef, useState, type KeyboardEvent, type RefObject } from "react";
import type { AexusDocument, TocItem } from "../../types/aexus";
import type { ReaderDisplay } from "./readerDisplay";
import { flattenReaderToc } from "./readerTocTree";
import { markdownHeadings } from "./readerToc";
import { epubViewport, textPageAt } from "./epubPagination";

export interface PagingStepInput {
  format: AexusDocument["format"];
  mode: ReaderDisplay;
  continuousSpread: boolean;
  page: number;
  count: number;
}

export function isSpreadPairMode({format, mode, continuousSpread}: Pick<PagingStepInput, "format" | "mode" | "continuousSpread">) {
  return format === "pdf" && (mode === "spread" || continuousSpread);
}

export function stepReaderPage(input: PagingStepInput, forward: boolean) {
  const size = isSpreadPairMode(input) ? 2 : 1;
  const page = Math.max(0, Math.min(input.count - 1, input.page));
  const target = (Math.floor(page / size) + (forward ? 1 : -1)) * size;
  return target >= 0 && target < input.count ? target : null;
}

export function canStepReaderPage(input: PagingStepInput, forward: boolean) {
  return stepReaderPage(input, forward) !== null;
}

export interface WheelEdgeDecision {
  axis: "x" | "y";
  delta: number;
  overflows: boolean;
  atBoundary: boolean;
}

export function inspectViewportWheelEdge(port: HTMLElement, deltaX: number, deltaY: number, eps = 1.5): WheelEdgeDecision | null {
  const horizontal = Math.abs(deltaX) > Math.abs(deltaY);
  const delta = horizontal ? deltaX : deltaY;
  if (!Number.isFinite(delta) || Math.abs(delta) < .01) return null;
  const limit = horizontal ? port.scrollWidth - port.clientWidth : port.scrollHeight - port.clientHeight;
  const offset = horizontal ? port.scrollLeft : port.scrollTop;
  return { axis: horizontal ? "x" : "y", delta, overflows: limit > eps,
    atBoundary: delta > 0 ? offset >= limit - eps : offset <= eps };
}

interface WheelSample extends Pick<WheelEdgeDecision, "delta" | "overflows" | "atBoundary"> {
  now: number;
  discreteNotch: boolean;
}

export function createWheelTurnController({gestureGapMs = 250, turnThresholdPx = 24, notchCooldownMs = 60} = {}) {
  let previous = -Infinity, lastTurn = -Infinity, boundary = -Infinity, travel = 0, direction = 0;
  let phase: "tracking" | "panning" | "turned" = "tracking";
  function reset() {
    previous = lastTurn = boundary = -Infinity;
    travel = direction = 0;
    phase = "tracking";
  }
  function feed({delta, now, discreteNotch, overflows, atBoundary}: WheelSample) {
    const gap = now - previous, reverse = direction * delta < 0;
    const tail = !reverse && Math.abs(delta) < 12 && now - Math.max(lastTurn, boundary) < 400;
    const panningHold = phase === "panning" && now - boundary < gestureGapMs;
    const notch = discreteNotch && gap >= notchCooldownMs && !panningHold;
    if (notch || (gap > gestureGapMs && !tail) || (reverse && now - lastTurn >= 180)) {
      travel = 0;
      phase = "tracking";
    }
    previous = now;
    if (overflows && !atBoundary) {
      phase = "panning";
      direction = delta;
      boundary = now;
      return "pan";
    }
    if (phase === "panning") boundary = now;
    if (phase !== "tracking" || discreteNotch && !notch) return "ignore";
    if (direction * delta < 0) travel = 0;
    direction = delta;
    travel += delta;
    if (!notch && Math.abs(travel) < turnThresholdPx) return "ignore";
    phase = "turned";
    lastTurn = now;
    return travel > 0 ? "turn-forward" : "turn-backward";
  }
  return { feed, reset };
}

type Port = RefObject<HTMLDivElement | null>;
type Turn = (forward: boolean) => void;

export function usePagedWheel(port: Port, enabled: boolean, {respectOverflow, turn}: {respectOverflow: boolean; turn: Turn}) {
  const turnPage = useEffectEvent(turn);
  useEffect(() => {
    const host = port.current;
    if (!enabled || !host) return;
    const controller = createWheelTurnController();
    let previous = -Infinity;
    function wheel(event: WheelEvent) {
      if (!host || event.ctrlKey || event.metaKey || event.altKey || event.defaultPrevented) return;
      const edge = inspectViewportWheelEdge(host, event.deltaX, event.deltaY);
      if (!edge) return;
      const block = event.target instanceof Element && event.target.closest(".ar-reader-article :is(table,pre,figure,.katex-display)");
      if (block && (edge.axis === "x" || event.shiftKey ? block.scrollWidth > block.clientWidth : block.scrollHeight > block.clientHeight)) return;
      const now = event.timeStamp;
      const discreteNotch = event.deltaMode !== WheelEvent.DOM_DELTA_PIXEL ||
        (event.deltaX === 0 && Math.abs(edge.delta) >= 48 && now - previous >= 60);
      previous = now;
      const action = controller.feed({ ...edge, now, discreteNotch, overflows: respectOverflow && edge.overflows });
      if (action === "pan") return;
      event.preventDefault();
      if (action !== "ignore") turnPage(action === "turn-forward");
    }
    host.addEventListener("wheel", wheel, { passive: false });
    return () => host.removeEventListener("wheel", wheel);
  }, [port, enabled, respectOverflow]);
}

const editors = 'input,textarea,select,[contenteditable]:not([contenteditable="false"]),[role="textbox"],[role="dialog"],[role="menu"],.ar-reader-pop,.ar-pen-box,.ar-find-bar,.ar-note-editor,.gs-surface,[data-graph-surface],.mm-workspace';
export function canRestoreReaderViewportFocus(active: Element | null, readerRoot: HTMLElement | null) {
  if (document.querySelector('dialog[open],[aria-modal="true"],.study-popup,[role="menu"]:not([hidden])') || active?.closest(editors + ',[role="tablist"]')) return false;
  return !active || active === document.body || !active.getClientRects().length || Boolean(readerRoot?.contains(active));
}

function restoreViewport(host: HTMLElement | null) {
  if (host && canRestoreReaderViewportFocus(document.activeElement, host.closest(".ar-reader")))
    host.focus({ preventScroll: true });
}

export function focusReaderViewport(scope: ParentNode | null) {
  restoreViewport(scope?.querySelector<HTMLElement>(".ar-reader:not(.ar-reader-reference) .ar-reader-scroll") ?? null);
}

export function usePagingFocus(port: Port, primary: boolean, documentID: string, mode: ReaderDisplay, continuousSpread: boolean, immersive: boolean) {
  useEffect(() => {
    if (primary) restoreViewport(port.current);
  }, [port, primary, documentID, mode, continuousSpread, immersive]);
}

export function useSpacePanTurn(input: PagingStepInput, turn: Turn, go: (page:number) => void) {
  const [spacePan, setPan] = useState(false);
  const tap = useRef(false);
  function cancel() {
    tap.current = false;
    setPan(false);
  }
  useEffect(() => {
    if (!spacePan) return;
    const drag = () => { tap.current = false; };
    window.addEventListener("pointerdown", drag, true);
    window.addEventListener("blur", cancel);
    return () => {
      window.removeEventListener("pointerdown", drag, true);
      window.removeEventListener("blur", cancel);
    };
  }, [spacePan]);
  function spaceStep(e: KeyboardEvent, forward: boolean) {
    if (input.format !== "pdf" || input.mode !== "continuous") return turn(forward);
    const host = e.currentTarget.querySelector<HTMLElement>(".ar-reader-scroll");
    if (host) host.scrollBy({top: (forward ? 1 : -1) * Math.max(120, Math.round(host.clientHeight * .88)), behavior:"instant"});
  }
  function keyUp(e: KeyboardEvent) {
    if (e.key !== " ") return;
    if (tap.current && !e.shiftKey && !e.repeat &&
        !(e.target as Element).closest("button," + editors)) spaceStep(e,true);
    cancel();
  }
  function pageKey(e: KeyboardEvent) {
    const target = e.target as Element, key = e.key;
    if (input.format === "media" || target.closest(editors + ",video,audio,[role=tablist],.ar-nav-tabs")) return;
    if (target.closest("button") && (!target.closest(".ar-reader-header,.doc-ws-tools") || !["ArrowLeft","ArrowRight","PageUp","PageDown"].includes(key))) return;
    const pdf = input.format === "pdf", paged = input.mode !== "continuous";
    const selected = Boolean(window.getSelection()?.toString());
    if (key === " ") {
      if (selected && !pdf) return;
      e.preventDefault();
      if (e.repeat) { tap.current = false; return; }
      if (pdf && !e.shiftKey) {
        tap.current = true;
        setPan(true);
      } else spaceStep(e,!e.shiftKey);
      return;
    }
    if (e.shiftKey) return;
    if (pdf && (key === "Home" || key === "End")) {
      e.preventDefault();
      go(key === "Home" ? 0 : input.count - 1);
      return;
    }
    if (key === "ArrowUp" || key === "ArrowDown") {
      if (!pdf && (paged || selected)) return;
      e.preventDefault();
      const scrollHost = e.currentTarget.querySelector<HTMLElement>(".ar-reader-scroll");
      if (pdf) {
        const down = key === "ArrowDown";
        if (scrollHost && (input.mode === "continuous" || (scrollHost.scrollHeight - scrollHost.clientHeight > 1.5 && (down ? scrollHost.scrollTop < scrollHost.scrollHeight - scrollHost.clientHeight - 1.5 : scrollHost.scrollTop > 1.5)))) {
          scrollHost.scrollBy({ top: down ? 56 : -56, behavior: "smooth" });
        } else {
          turn(down);
        }
      } else {
        scrollHost?.scrollBy({top:key === "ArrowDown" ? 56 : -56,behavior:"instant"});
      }
      return;
    }
    if (key === "PageDown" || key === "PageUp" || ((pdf || paged && !selected) && (key === "ArrowLeft" || key === "ArrowRight"))) {
      e.preventDefault();
      turn(key === "PageDown" || key === "ArrowRight");
    }
  }
  return { spacePan, keyUp, pageKey, cancel };
}

function decodeTocFragment(raw?: string) {
  if (!raw) return undefined;
  let decoded = raw;
  try { decoded = decodeURIComponent(raw); } catch { decoded = raw; }
  decoded = decoded.replace(/^#/, "");
  return decoded || undefined;
}

export function findEpubTocItem(outline: TocItem[], page: number, fragment?: string): string | undefined {
  const want = decodeTocFragment(fragment);
  if (!want) return undefined;
  for (const row of flattenReaderToc(outline)) {
    if (row.item.pageIndex === page && decodeTocFragment(row.item.anchor) === want) return row.item.id;
  }
  return undefined;
}

export function useReadingProgress(port: Port, input: PagingStepInput, outline?: TocItem[], layout?: string) {
  const {mode, format, page} = input;
  const reflow = format === "epub" || format === "markdown";
  const [headingPages,setHeadingPages] = useState<ReadonlyMap<string,number>>();
  const [headingID,setHeadingID] = useState<string>();
  const [position,setPosition] = useState({local:0,pages:1,index:0,previous:false,next:false});
  useLayoutEffect(() => {
    const host = port.current;
    if (!reflow || !host) return;
    let headings: {id:string; top:number}[] = [];
    const size = new ResizeObserver(() => measure());
    let sheet: Element | null = null;
    function measure(event?: Event) {
      if (!host) return;
      const active = host.querySelector('[data-reader-sheet="' + page + '"]');
      if (active !== sheet) {
        if (sheet) size.unobserve(sheet);
        sheet = active;
        if (sheet) size.observe(sheet);
      }
      const view = epubViewport(host);
      if (outline?.length && format === "markdown") {
        if (!event) {
          const rows = flattenReaderToc(outline);
          const origin = host.getBoundingClientRect().top - host.scrollTop;
          headings = markdownHeadings(host).slice(0, rows.length).map((el,i) =>
            ({id:rows[i].item.id, top:el.getBoundingClientRect().top - origin}));
          setHeadingPages(new Map(headings.map(({id,top}) => [id,textPageAt(top,view.maximum,view.stride)+1])));
        }
        const edge = host.scrollTop + 1;
        let low = 0, high = headings.length;
        while (low < high) {
          const mid = (low + high) >>> 1;
          if (headings[mid].top <= edge) low = mid + 1;
          else high = mid;
        }
        setHeadingID(headings[low - 1]?.id);
      } else if (outline?.length && format === "epub") {
        const pageRows = flattenReaderToc(outline).filter(row => row.item.pageIndex === page);
        if (!pageRows.some(row => Boolean(row.item.anchor))) {
          setHeadingID(undefined);
        } else {
          const rootItem = pageRows.find(row => !row.item.anchor)?.item ?? pageRows[0]?.item;
          const article = active?.querySelector<HTMLElement>(".ar-reader-article");
          let resolved = rootItem?.id;
          if (article) {
            const hostRect = host.getBoundingClientRect();
            const sheetRect = active?.getBoundingClientRect();
            if (view.axis === "x") {
              if (host.scrollLeft > 1 && view.stride > 0) {
                for (const row of pageRows) {
                  const frag = decodeTocFragment(row.item.anchor);
                  if (!frag) continue;
                  const el = article.querySelector<HTMLElement>("#" + CSS.escape("reader-anchor-" + frag));
                  if (!el) continue;
                  const x = el.getBoundingClientRect().left - hostRect.left + host.scrollLeft;
                  if (Math.floor(x / view.stride) <= view.step) resolved = row.item.id;
                }
              }
            } else {
              const continuous = mode === "continuous" && sheetRect;
              const offset = continuous ? hostRect.top - sheetRect.top : host.scrollTop;
              if (offset > 1) {
                const edge = offset + 2;
                for (const row of pageRows) {
                  const frag = decodeTocFragment(row.item.anchor);
                  if (!frag) continue;
                  const el = article.querySelector<HTMLElement>("#" + CSS.escape("reader-anchor-" + frag));
                  if (!el) continue;
                  const top = continuous
                    ? el.getBoundingClientRect().top - sheetRect.top
                    : el.getBoundingClientRect().top - hostRect.top + host.scrollTop;
                  if (top <= edge) resolved = row.item.id;
                }
              }
            }
          }
          setHeadingID(resolved);
        }
      }
      const continuous = format === "epub" && mode === "continuous" && active;
      const top = continuous ? host.getBoundingClientRect().top - continuous.getBoundingClientRect().top : host.scrollTop;
      const max = continuous ? Math.max(0, continuous.getBoundingClientRect().height - host.clientHeight) : view.maximum;
      const local = continuous ? (max > 1 ? Math.max(0,Math.min(1,top/max)) : 0) : view.fraction;
      const quantizedLocal = Math.round(local * 200) / 200;
      const index = continuous ? Math.min(Math.floor(max/view.stride), Math.max(0,Math.floor(top/view.stride))) : view.index;
      const pages = continuous ? Math.ceil(max/view.stride)+1 : view.pages;
      const previous = continuous ? top > 1 : view.step > 0;
      const next = continuous ? top < max-1 : view.step+1 < view.views;
      setPosition(old => old.local===quantizedLocal && old.pages===pages && old.index===index && old.previous===previous && old.next===next
        ? old : {local:quantizedLocal,pages,index,previous,next});
    }
    const SCROLL_THROTTLE_MS = 96;
    let raf = 0;
    let fallbackTimer = 0;
    let lastMeasured = 0;
    const flushMeasure = (event?: Event) => {
      if (raf) { cancelAnimationFrame(raf); raf = 0; }
      if (fallbackTimer) { window.clearTimeout(fallbackTimer); fallbackTimer = 0; }
      lastMeasured = performance.now();
      measure(event);
    };
    const onScroll = (event: Event) => {
      const now = performance.now();
      if (document.hidden) {
        flushMeasure(event);
        return;
      }
      const elapsed = now - lastMeasured;
      if (elapsed >= SCROLL_THROTTLE_MS) {
        if (!raf) raf = requestAnimationFrame(() => flushMeasure(event));
      }
      if (!fallbackTimer) {
        fallbackTimer = window.setTimeout(() => flushMeasure(event), Math.max(32, SCROLL_THROTTLE_MS - elapsed + 16));
      }
    };
    measure();
    size.observe(host);
    const changes = new MutationObserver(() => measure());
    changes.observe(host,{childList:true,subtree:true,attributes:true,attributeFilter:["data-epub-leaves","data-epub-stride"]});
    host.addEventListener("scroll",onScroll,{passive:true});
    return () => { if (raf) cancelAnimationFrame(raf); if (fallbackTimer) window.clearTimeout(fallbackTimer); size.disconnect(); changes.disconnect(); host.removeEventListener("scroll",onScroll); };
  },[port,mode,page,format,reflow,outline,layout]);
  return { ...position, headingID, headingPages, reflow, canPrev:reflow && position.previous || canStepReaderPage(input,false),
    canNext:reflow && position.next || canStepReaderPage(input,true) };
}
