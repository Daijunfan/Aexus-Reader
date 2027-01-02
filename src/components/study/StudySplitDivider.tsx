import { useLayoutEffect, useRef, type RefObject } from "react";
import { useText } from "../../store/i18n";

export const dividerThickness = 1;
const snapRatios = [.382, .46, .50, .54, .618];

export interface StudySplitDrag {
  id: number;
  host: HTMLElement;
  divider: HTMLDivElement;
  frame: number | null;
  position: number;
  start: number;
  snap: boolean;
  ratio: number;
}

function constrain(value: number, span: number, snap: boolean) {
  const min = span > 0 ? Math.min(.5, Math.max(.16, 220 / span)) : .5;
  const clamp = (n: number) => Math.max(min, Math.min(1 - min, n));
  const fraction = clamp(value);
  const nearest = snap ? snapRatios.find(pt => Math.abs(pt - fraction) < .011) : undefined;
  return clamp(nearest ?? fraction);
}

function clearPreview(active: StudySplitDrag) {
  if (active.frame !== null) cancelAnimationFrame(active.frame);
  active.host.style.removeProperty("--study-map-min");
  active.host.style.removeProperty("--study-first");
  active.host.style.removeProperty("--study-second");
}

/** Preview a split locally, without reconciling the workbook and reader on every pointer event. */
export function StudySplitDivider({ horizontal, drag, ratio, begin, save }: {
  horizontal: boolean;
  drag: RefObject<StudySplitDrag | null>;
  ratio: number;
  begin: () => void;
  save: (value: number) => void;
}) {
  const t = useText();
  const reset=useRef<Animation|null>(null);
  const lastTap=useRef<{time:number;pos:number}|null>(null);
  useLayoutEffect(() => () => {
    reset.current?.cancel();
    if (drag.current) clearPreview(drag.current);
    drag.current = null;
  }, [drag, horizontal]);

  function preview(active: StudySplitDrag) {
    active.frame = null;
    if (drag.current !== active) return;
    const rect = active.host.getBoundingClientRect();
    const span = (horizontal ? rect.width : rect.height) - dividerThickness;
    if (span <= 0) return;
    const point = active.position - (horizontal ? rect.left : rect.top) - dividerThickness / 2;
    const next = constrain(point / span, span, active.snap);
    if (next === active.ratio) return;
    active.ratio = next;
    active.host.style.setProperty("--study-map-min","0px");
    active.host.style.setProperty("--study-first", next + "fr");
    active.host.style.setProperty("--study-second", (1 - next) + "fr");
    active.divider.setAttribute("aria-valuenow", String(Math.round(next * 100)));
  }

  function center(divider:HTMLElement){
    const host=divider.parentElement;
    if(!host||drag.current)return;
    const span=(horizontal?host.clientWidth:host.clientHeight)-dividerThickness;
    const axis=horizontal?"gridTemplateColumns":"gridTemplateRows";
    const from=getComputedStyle(host)[axis];
    reset.current?.cancel();
    if(!document.hidden&&!matchMedia("(prefers-reduced-motion: reduce)").matches&&Math.abs(parseFloat(from)-span/2)>1.5){
      const to=span/2+"px "+dividerThickness+"px "+span/2+"px";
      reset.current=host.animate([{[axis]:from},{[axis]:to}],{duration:240,easing:"cubic-bezier(.333333,1,.666667,1)"});
    }
    save(.5);
  }

  function finish(pointerID: number, commit: boolean) {
    const active = drag.current;
    if (!active || active.id !== pointerID) return;
    clearPreview(active);
    drag.current = null;
    active.divider.setAttribute("aria-valuenow", String(Math.round(ratio * 100)));
    if (commit && Math.abs(active.ratio - ratio) > .000001) save(active.ratio);
  }

  return <div role="separator" tabIndex={0}
    data-control-id={horizontal ? "study.split.verticalDivider" : "study.split.horizontalDivider"}
    aria-label={t("调整分栏比例", "Resize split")}
    aria-orientation={horizontal ? "vertical" : "horizontal"} aria-valuemin={0} aria-valuemax={100}
    aria-valuenow={Math.round(ratio * 100)} className={"study-splitter " + (horizontal ? "vertical" : "horizontal")} style={{ order: 1 }}
    onPointerDown={e => {
      const host = e.currentTarget.parentElement;
      if (e.button !== 0 || !host) return;
      e.preventDefault();
      const start = horizontal ? e.clientX : e.clientY;
      const now = performance.now();
      const prev = lastTap.current;
      if (e.detail >= 2 || (prev && now - prev.time < 450 && Math.abs(start - prev.pos) < 12)) {
        lastTap.current = null;
        if (drag.current) {
          clearPreview(drag.current);
          drag.current = null;
        }
        center(e.currentTarget);
        return;
      }
      if (drag.current) return;
      reset.current?.cancel();
      try { e.currentTarget.setPointerCapture(e.pointerId); } catch { /* synthetic pointer */ }
      begin();
      drag.current = { id: e.pointerId, host, divider: e.currentTarget, frame: null, ratio, position:start, start, snap:false };
    }}
    onPointerMove={e => {
      const active = drag.current;
      if (!active || active.id !== e.pointerId) return;
      active.position = horizontal ? e.clientX : e.clientY;
      active.snap = !e.altKey;
      if (active.frame === null) active.frame = requestAnimationFrame(() => preview(active));
    }}
    onPointerUp={e => {
      const end=horizontal?e.clientX:e.clientY;
      const active=drag.current;
      const moved=active && active.id===e.pointerId
        ? Math.abs(end-active.start)>3||Math.abs(active.position-active.start)>3
        : false;
      if(active && active.id===e.pointerId){
        if(moved){
          if(active.frame!==null)cancelAnimationFrame(active.frame);
          active.position=end;
          active.snap=!e.altKey;
          preview(active);
        }
        finish(e.pointerId,moved);
      }
      if(!moved){
        const now=performance.now(), prev=lastTap.current;
        if(prev && now-prev.time<450 && Math.abs(end-prev.pos)<12){
          lastTap.current=null;
          center(e.currentTarget);
        }else{
          lastTap.current={time:now,pos:end};
        }
      }else{
        lastTap.current=null;
      }
    }}
    onPointerCancel={e => finish(e.pointerId, false)}
    onLostPointerCapture={e => finish(e.pointerId, false)}
    onKeyDown={e => {
      const keys = horizontal ? ["ArrowLeft", "ArrowRight"] : ["ArrowUp", "ArrowDown"];
      const host = e.currentTarget.parentElement;
      if (!host || !keys.includes(e.key) || drag.current) return;
      e.preventDefault();
      const span = (horizontal ? host.clientWidth : host.clientHeight) - dividerThickness;
      save(constrain(ratio + (e.key === keys[0] ? -.02 : .02), span, false));
    }}
    onDoubleClick={e => center(e.currentTarget)}
  />;
}
