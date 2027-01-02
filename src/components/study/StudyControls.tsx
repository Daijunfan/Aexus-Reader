import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { MoveUpRight, Square, TextCursorInput } from "lucide-react";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { hasOpenFloatingOverlay, isInsideFloatingOverlay } from "../common/AxSelect";
import { useReaderPopover } from "../common/useReaderPopover";
import type { ReaderToolMode, SplitOrientation, StudySet, StudyViewMode } from "../../types/aexus";
import { api } from "../../api/tauri";
import { StudyReaderGlyph } from "./StudyReaderGlyph";
import "./StudyPopup.css";

const toolLabels:Record<ReaderToolMode,[ReactNode,string,string]> = {
  selectText: [<StudyReaderGlyph kind="mousePointer"/>, "选择 / 划词摘录", "Select / Text excerpt"],
  extendNote: [<StudyReaderGlyph kind="pageNote"/>, "扩展笔记", "Extended note"],
  rectExcerpt: [<StudyReaderGlyph kind="marqueeSelect"/>, "矩形截图摘录", "Rectangle excerpt"],
  lassoExcerpt: [<ReaderGlyph kind="lasso"/>, "自由套索摘录", "Lasso excerpt"],
  ocrBox: [<StudyReaderGlyph kind="visionOCR"/>, "框选离线 OCR", "Offline OCR"],
  pen: [<ReaderGlyph kind="pen"/>, "钢笔批注", "Pen"],
  highlighter: [<ReaderGlyph kind="highlighter"/>, "荧光涂抹", "Highlighter"],
  eraser: [<ReaderGlyph kind="eraser"/>, "橡皮擦", "Eraser"],
  shapeRect: [<Square/>, "矩形标注", "Rectangle annotation"],
  shapeArrow: [<MoveUpRight/>, "箭头标注", "Arrow annotation"],
  textbox: [<TextCursorInput/>, "文本框", "Text box"],
  hand: [<ReaderGlyph kind="hand"/>, "抓手平移", "Pan"],
};
const readerTool = (id:ReaderToolMode) => [id,...toolLabels[id]] as const;
export const readerMenuTools = (Object.keys(toolLabels) as ReaderToolMode[]).map(readerTool);
export const toolsForReader = (["hand","selectText","rectExcerpt","lassoExcerpt","extendNote","pen","highlighter","eraser","ocrBox"] as const).map(readerTool);
export const orientations: [SplitOrientation, string, string, number][] = [
  ["leftMapRightDoc", "左图右文", "Map left", .54], ["leftDocRightMap", "左文右图", "Document left", .46],
  ["topMapBottomDoc", "上图下文", "Map above", .5], ["topDocBottomMap", "上文下图", "Document above", .5]
];
export const modes: [StudyViewMode, string, string][] = [
  ["splitDocAndMindMap", "文档与脑图", "Document and map"], ["docOnly", "独立文档", "Document"],
  ["mindMapOnly", "独立脑图", "Mind map"], ["splitDocAndOutline", "文档与大纲", "Document and outline"],
  ["outlineOnly", "独立大纲", "Outline"], ["reviewMode", "复习", "Review"]
];

export function Control({ label, active, disabled, readerTool, controlId, onClick, children }: {
  label: string; active?: boolean; disabled?: boolean; readerTool?: boolean; controlId?: string; onClick: () => void; children: ReactNode;
}) {
  return <button type="button" data-control-id={controlId} className={readerTool ? "study-control study-reader-tool" : "study-control"} title={label} aria-label={label} aria-pressed={active} disabled={disabled} onClick={onClick}>{children}</button>;
}

export interface StudyPopupLayoutInput {
  anchor: Pick<DOMRect, "left" | "right" | "top" | "bottom"> | null;
  toolbar?: Pick<DOMRect, "left" | "width" | "top" | "bottom"> | null;
  boxWidth: number;
  boxHeight: number;
  viewportWidth: number;
  viewportHeight: number;
}

export interface StudyPopupPosition {
  left: number;
  top: number;
  maxHeight: number;
  placement: "above" | "below";
}

export function computeStudyPopupPosition({
  anchor, toolbar, boxWidth, boxHeight, viewportWidth, viewportHeight,
}: StudyPopupLayoutInput): StudyPopupPosition {
  const margin = 6;
  const gap = 4;
  const rawLeft = toolbar
    ? toolbar.left + (toolbar.width - boxWidth) / 2
    : anchor
      ? (anchor.left + boxWidth > viewportWidth - margin ? anchor.right - boxWidth : anchor.left)
      : 12;
  const left = Math.max(margin, Math.min(rawLeft, viewportWidth - boxWidth - margin));
  const anchorTop = toolbar?.top ?? anchor?.top ?? 35;
  const anchorBottom = toolbar?.bottom ?? anchor?.bottom ?? 35;
  const rawBelow = Math.max(0, viewportHeight - anchorBottom - gap - margin);
  const rawAbove = Math.max(0, anchorTop - gap - margin);
  const placeAbove = boxHeight > rawBelow && rawAbove > rawBelow;
  if (placeAbove) {
    const maxHeight = Math.max(48, rawAbove);
    const height = Math.min(boxHeight, maxHeight);
    return { left, top: Math.max(margin, anchorTop - height - gap), maxHeight, placement: "above" };
  }
  const maxHeight = Math.max(48, rawBelow);
  const height = Math.min(boxHeight, maxHeight);
  return {
    left,
    top: Math.max(margin, Math.min(anchorBottom + gap, viewportHeight - height - margin)),
    maxHeight,
    placement: "below",
  };
}

export function Popup({ anchor, close, children, label, trigger, centerOnToolbar, restoreFocus = true, className = "" }: {
  anchor: DOMRect | null; close: () => void; children: ReactNode; label: string; trigger?:HTMLElement|null; centerOnToolbar?: boolean; className?:string;
  restoreFocus?: boolean | React.RefObject<boolean>;
}) {
  const el = useRef<HTMLDivElement>(null);
  const dismiss=useRef(close);
  dismiss.current=close;
  const dismissedOutside=useRef(false);
  const opener=useRef<HTMLElement|null>(null);
  const [pos, setPos] = useState<{ left: number; top: number; maxHeight?: number }>({left: 8, top: 64});
  useReaderPopover(true, () => {
    dismissedOutside.current = true;
    dismiss.current();
  });
  useLayoutEffect(() => {
    const place = () => {
      const box = el.current?.getBoundingClientRect();
      const toolbar = centerOnToolbar ? trigger?.closest(".study-toolbar")?.getBoundingClientRect() : null;
      const next = computeStudyPopupPosition({
        anchor,
        toolbar,
        boxWidth: box?.width ?? 260,
        boxHeight: box?.height ?? 320,
        viewportWidth: window.innerWidth,
        viewportHeight: window.innerHeight,
      });
      setPos(prev => prev.left === next.left && prev.top === next.top && prev.maxHeight === next.maxHeight
        ? prev
        : { left: next.left, top: next.top, maxHeight: next.maxHeight });
    };
    place();
    const observer = new ResizeObserver(place);
    if (el.current) observer.observe(el.current);
    window.addEventListener("resize", place);
    const previousFocus = document.activeElement;
    const surface=el.current;
    const opened=(event:Event)=>{
      if((event as CustomEvent<HTMLElement>).detail===surface)return;
      dismissedOutside.current=true;
      dismiss.current();
    };
    document.addEventListener("aexus-study-popup-opened",opened);
    document.dispatchEvent(new CustomEvent("aexus-study-popup-opened",{detail:surface}));
    dismissedOutside.current=false;
    opener.current=trigger ?? (previousFocus instanceof HTMLElement && previousFocus.matches(".study-menu-trigger") ? previousFocus : null);
    (el.current?.querySelector<HTMLElement>("[autofocus], [data-autofocus]") ?? el.current?.querySelector<HTMLElement>("input, select") ?? el.current?.querySelector<HTMLElement>("button") ?? el.current)?.focus();
    return () => {
      observer.disconnect();
      document.removeEventListener("aexus-study-popup-opened",opened);
      window.removeEventListener("resize",place);
      const active=document.activeElement, target=trigger??previousFocus;
      const restore=typeof restoreFocus==="boolean"?restoreFocus:restoreFocus.current;
      if(restore && !dismissedOutside.current && (active===document.body || !active || surface?.contains(active)) && target instanceof HTMLElement && target.isConnected && target.getClientRects().length>0)
        target.focus({preventScroll:true});
    };
  }, [anchor,trigger,centerOnToolbar,restoreFocus]);
  useEffect(() => {
    let seenOutsidePointerDown = false;
    const onPointerDown = (event: Event) => {
      const target=event.target;
      if(!(target instanceof Node) || isInsideFloatingOverlay(target) || el.current?.contains(target) || opener.current?.contains(target))return;
      seenOutsidePointerDown = true;
      dismissedOutside.current=true;
      close();
    };
    const onClick = (event: Event) => {
      // Ignore the mouse-release click from a pointerdown that opened this popup (e.g. canvas badge).
      if(!seenOutsidePointerDown && event instanceof MouseEvent && event.detail > 0)return;
      const target=event.target;
      if(!(target instanceof Node) || isInsideFloatingOverlay(target) || el.current?.contains(target) || opener.current?.contains(target))return;
      dismissedOutside.current=true;
      close();
    };
    const esc = (e: KeyboardEvent) => {
      if(e.key==="Escape" && !e.defaultPrevented && !e.isComposing && e.keyCode!==229){
        if(hasOpenFloatingOverlay() || document.querySelector('dialog[open],[aria-modal="true"]'))return;
        e.preventDefault();e.stopPropagation();close();
      }
    };
    document.addEventListener("pointerdown",onPointerDown,true);
    document.addEventListener("click",onClick,true);
    window.addEventListener("keydown",esc,true);
    return () => {
      document.removeEventListener("pointerdown",onPointerDown,true);
      document.removeEventListener("click",onClick,true);
      window.removeEventListener("keydown",esc,true);
    };
  }, [close]);
  return createPortal(<div tabIndex={-1} className={"study-popup "+className} ref={el} role="dialog" aria-label={label} style={pos}>{children}</div>, document.body);
}

// Read the latest persisted entity at the head of each queued partial update.
const studies = new Map<string, Promise<unknown>>();
export function updateStudy(id: string, patch: (latest: StudySet) => Partial<StudySet>) {
  const write = async () => {
    const latest = (await api.listStudySets()).find(s => s.id === id);
    if (!latest) throw new Error("Study set unavailable");
    return api.updateStudySet({ ...latest, ...patch(latest) });
  };
  return trackStudyJob(id,(studies.get(id) ?? Promise.resolve()).then(write,write));
}

function trackStudyJob<T>(id:string, job:Promise<T>) {
  studies.set(id,job);
  const clear=()=>{ if (studies.get(id)===job) studies.delete(id); };
  void job.then(clear,clear);
  return job;
}

// A later local write is queued behind the read and invalidates its UI acknowledgement.
export function withIdleStudy<T>(id:string,read:(checkQueue:()=>void)=>Promise<T>) {
  if (studies.has(id)) throw new Error("The study has a pending local update");
  const job:Promise<T>=Promise.resolve().then(()=>read(()=>{
    if (studies.get(id)!==job) throw new Error("The study changed while its layout was being read");
  }));
  return trackStudyJob(id,job);
}
