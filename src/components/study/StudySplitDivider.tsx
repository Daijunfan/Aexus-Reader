import { useLayoutEffect, type RefObject } from "react";
import { useText } from "../../store/i18n";

export const dividerThickness = 1;
const snapRatios = [.382, .46, .50, .54, .618];

export interface StudySplitDrag {
  id: number;
  host: HTMLElement;
  divider: HTMLDivElement;
  frame: number | null;
  position: number;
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
  useLayoutEffect(() => () => {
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
    active.host.style.setProperty("--study-first", next + "fr");
    active.host.style.setProperty("--study-second", (1 - next) + "fr");
    active.divider.setAttribute("aria-valuenow", String(Math.round(next * 100)));
  }

  function finish(pointerID: number, commit: boolean) {
    const active = drag.current;
    if (!active || active.id !== pointerID) return;
    if (commit && active.frame !== null) {
      cancelAnimationFrame(active.frame);
      preview(active);
    }
    clearPreview(active);
    drag.current = null;
    active.divider.setAttribute("aria-valuenow", String(Math.round(ratio * 100)));
    if (commit && Math.abs(active.ratio - ratio) > .000001) save(active.ratio);
  }

  return <div role="separator" tabIndex={0} aria-label={t("调整分栏比例", "Resize split")}
    aria-orientation={horizontal ? "vertical" : "horizontal"} aria-valuemin={0} aria-valuemax={100}
    aria-valuenow={Math.round(ratio * 100)} className={"study-splitter " + (horizontal ? "vertical" : "horizontal")} style={{ order: 1 }}
    onPointerDown={e => {
      const host = e.currentTarget.parentElement;
      if (e.button !== 0 || drag.current || !host) return;
      e.preventDefault();
      e.currentTarget.setPointerCapture(e.pointerId);
      begin();
      drag.current = { id: e.pointerId, host, divider: e.currentTarget, frame: null, ratio, position: 0, snap: false };
    }}
    onPointerMove={e => {
      const active = drag.current;
      if (!active || active.id !== e.pointerId) return;
      active.position = horizontal ? e.clientX : e.clientY;
      active.snap = !e.altKey;
      if (active.frame === null) active.frame = requestAnimationFrame(() => preview(active));
    }}
    onPointerUp={e => finish(e.pointerId, true)}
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
    onDoubleClick={() => save(.5)}
  />;
}
