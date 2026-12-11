import { flushSync } from "react-dom";
import { beginZoomHold } from "./readerContinuousViewport";
import { readReaderFoldViewport, type ReaderFoldRect } from "./readerFoldViewport";

interface WheelHost {
  available(): boolean;
  scale(): number | null;
  clamp(value: number): number;
  apply(value: number): void;
  publish(value: number, owns: () => boolean): Promise<void>;
  report(error: unknown): void;
}

const SETTLE_MS = 100;
const LOG_SCALE_PER_PIXEL = .0045;
const PIXELS_PER_LINE = 6;
const controls = 'input,textarea,select,[role="textbox"],[contenteditable]:not([contenteditable=false])';
const covers = 'dialog[open],[aria-modal=true],[role=menu],.ar-reader-pop,.study-popup,.study-card-popover';
const contains = (rect: ReaderFoldRect,x: number,y: number) => x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom;

function capture(port: HTMLElement, x: number, y: number) {
  const view = readReaderFoldViewport(port);
  if (view.blocked.some(rect => contains(rect,x,y))) return;
  const source = view.windows.find(window => contains(window.visible,x,y));
  const paper = source?.element, stack = paper?.closest<HTMLElement>(".ar-page-stack");
  const sheet = paper?.closest<HTMLElement>("[data-reader-sheet]");
  if (!source || !paper || !stack || !sheet || stack.parentElement !== port) return;
  const page = source.pageIndex, crop = sheet.dataset.readerSourceCrop, layout = stack.className;
  const width = stack.getBoundingClientRect().width;
  if (!(width > 0)) return;
  const u = (x-source.full.left)/source.full.width, v = (y-source.full.top)/source.full.height;
  return {
    stack, width,
    valid: () => paper.isConnected && port.contains(stack) && stack.contains(sheet) && sheet.contains(paper) &&
      stack.className === layout && sheet.dataset.readerSourceCrop === crop && paper.dataset.pageIndex === String(page) &&
      !paper.dataset.tileError && !port.dataset.pdfTransition && paper.getClientRects().length > 0,
    correct() {
      // The translated full page may briefly be outside the port after a large change in width.
      const rect = paper.getBoundingClientRect();
      if (!rect.width || !rect.height) return;
      port.scrollBy({left: rect.left+u*rect.width-x, top: rect.top+v*rect.height-y, behavior:"instant"});
    },
  };
}

type Anchor = NonNullable<ReturnType<typeof capture>>;
interface Preview {
  anchor: Anchor;
  initial: number;
  requested: number;
  release: () => void;
}

export function installReaderWheelZoom(port: HTMLElement, owner: WheelHost) {
  let preview: Preview | undefined, frame = 0, timer = 0;
  let disposed = false, composing = false, generation = 0;
  function visible() {
    return !disposed && port.isConnected && port.clientWidth > 0 && port.clientHeight > 0 &&
      !document.hidden && !port.closest('[inert],[hidden],[data-reader-pending-edit=true]') && owner.available();
  }
  function clear(restore = false) {
    const entry = preview;
    preview = undefined;
    cancelAnimationFrame(frame); frame = 0;
    clearTimeout(timer); timer = 0;
    if (!entry) return;
    entry.anchor.stack.style.removeProperty("--ar-wheel-width");
    delete port.dataset.readerWheelZoom;
    if (restore && !disposed && entry.anchor.valid()) entry.anchor.correct();
    entry.release();
  }
  function cancel() {
    generation++;
    clear(true);
  }
  function draw() {
    frame = 0;
    if (!preview) return;
    if (!visible() || !preview.anchor.valid()) return cancel();
    const {anchor, requested, initial} = preview;
    anchor.stack.style.setProperty("--ar-wheel-width", anchor.width*requested/initial+"px");
    anchor.correct();
  }
  function settle() {
    if (!preview) return;
    if (!visible() || !preview.anchor.valid()) return cancel();
    const {anchor, requested} = preview, token = generation;
    const owns = () => generation === token && visible();
    // Remove the preview width before deriving the new fit multiplier from the committed layout.
    anchor.stack.style.removeProperty("--ar-wheel-width");
    try {
      flushSync(() => owner.apply(requested));
      if (!owns() || !anchor.valid()) return;
      anchor.correct();
      const scale = owner.scale();
      if (scale === null || Math.abs(scale-requested) > .01) return;
      void owner.publish(requested,owns).catch(error => { if (owns()) owner.report(error); });
    } finally {
      clear();
    }
  }
  function wheel(event: WheelEvent) {
    if (!event.ctrlKey && !event.metaKey) {
      if (preview) settle();
      return;
    }
    if (event.ctrlKey === event.metaKey || event.altKey || event.shiftKey || event.buttons ||
        !event.cancelable || event.defaultPrevented || composing || !visible() ||
        !Number.isFinite(event.deltaY) || !event.deltaY || event.deltaMode === WheelEvent.DOM_DELTA_PAGE ||
        !(event.target instanceof Element) || event.target.closest(".ar-reader-scroll") !== port ||
        event.target.closest("button") || event.target.closest(controls) || document.activeElement?.closest(controls) || [...document.querySelectorAll(covers)].some(el => el.getClientRects().length && !el.closest("[hidden],[inert]"))) return;
    if (preview && !preview.anchor.valid()) cancel();
    if (!preview) {
      const anchor = capture(port,event.clientX,event.clientY), initial = owner.scale();
      if (!anchor || initial === null || !Number.isFinite(initial) || initial <= 0) return;
      preview = {anchor, initial, requested:initial, release:beginZoomHold(port)};
      port.dataset.readerWheelZoom = "preview";
      generation++;
    }
    event.preventDefault();
    const units = event.deltaMode === WheelEvent.DOM_DELTA_LINE ? PIXELS_PER_LINE : 1;
    preview.requested = owner.clamp(preview.requested * Math.exp(-event.deltaY*units*LOG_SCALE_PER_PIXEL));
    if (!frame) frame = requestAnimationFrame(draw);
    clearTimeout(timer);
    timer = window.setTimeout(settle, SETTLE_MS);
  }
  function startComposition() { composing = true; cancel(); }
  function endComposition() { composing = false; }
  function onVisibility() { if (document.hidden) cancel(); }
  function interrupt() { if (preview) settle(); }
  port.addEventListener("wheel",wheel,{passive:false});
  port.addEventListener("pointerdown",interrupt,true);
  document.addEventListener("compositionstart",startComposition,true);
  document.addEventListener("compositionend",endComposition,true);
  document.addEventListener("visibilitychange",onVisibility);
  window.addEventListener("blur",cancel);
  return {
    cancel,
    active: () => !!preview,
    dispose() {
      disposed = true;
      cancel();
      port.removeEventListener("wheel",wheel);
      port.removeEventListener("pointerdown",interrupt,true);
      document.removeEventListener("compositionstart",startComposition,true);
      document.removeEventListener("compositionend",endComposition,true);
      document.removeEventListener("visibilitychange",onVisibility);
      window.removeEventListener("blur",cancel);
    },
  };
}
