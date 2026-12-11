import { useCallback, useLayoutEffect, useRef, useState, type RefObject } from "react";
import { flushSync } from "react-dom";
import { adoptCommittedStudy, useAexusStore } from "../../store/useAexusStore";
import type { StudySet } from "../../types/aexus";
import type { RecordedStudyHost } from "../mindmap/RecordedStudyHost";
import { isStudyLayoutStyle } from "../mindmap/StudyMapAppearance";
import { modes, orientations } from "./StudyControls";

const graphSelector = ".study-map .mm-workspace";
const primarySelector = '.study-doc .ar-reader[data-reader-role="primary"]';

function validReceipt(study: StudySet, id: string) {
  const active = study.activeDocumentID;
  return study.id === id && !study.isTrashed && isStudyLayoutStyle(study.layoutStyle) &&
    modes.some(([mode]) => mode === study.viewMode) &&
    orientations.some(([orientation]) => orientation === study.splitOrientation) &&
    Number.isFinite(study.splitRatio) && study.splitRatio > 0 && study.splitRatio < 1 &&
    (active == null || (study.documentIDs.includes(active) &&
      useAexusStore.getState().documents.some(doc => doc.id === active && !doc.isTrashed)));
}

function renderedStudy(study: StudySet, shell: HTMLElement, stage: HTMLElement, graph: HTMLElement) {
  const current = useAexusStore.getState().studySets.find(item => item.id === study.id);
  const active = study.activeDocumentID ?? undefined;
  const reader = stage.querySelector<HTMLElement>(primarySelector);
  const mode = study.viewMode === "reviewMode" ? "splitDocAndMindMap" : study.viewMode;
  if (!current || current.layoutStyle !== study.layoutStyle || current.viewMode !== study.viewMode ||
      current.splitOrientation !== study.splitOrientation || current.splitRatio !== study.splitRatio ||
      (current.activeDocumentID ?? undefined) !== active || shell.dataset.activeDocumentId !== active ||
      (active == null ? !!reader : reader?.dataset.readerDocumentId !== active) ||
      shell.dataset.splitOrientation !== study.splitOrientation || stage.dataset.studyMode !== mode ||
      stage.dataset.splitRatio !== String(study.splitRatio)) return false;

  const map = stage.querySelector<HTMLElement>(".study-map");
  const doc = stage.querySelector<HTMLElement>(".study-doc");
  const bar = stage.querySelector<HTMLElement>(".study-splitter");
  const wantsMap = mode !== "docOnly", wantsDoc = mode !== "mindMapOnly" && mode !== "outlineOnly";
  const outline = mode === "outlineOnly" || mode === "splitDocAndOutline";
  const mapFirst = study.splitOrientation === "leftMapRightDoc" || study.splitOrientation === "topMapBottomDoc";
  if (!map || !doc || Boolean(map.offsetWidth) !== wantsMap || Boolean(doc.offsetWidth) !== wantsDoc ||
      map.style.order !== (mapFirst ? "0" : "2") || doc.style.order !== (mapFirst ? "2" : "0") ||
      (wantsMap && (!graph.getClientRects().length || graph.dataset.mapMode !== (outline ? "outline" : "map")))) return false;
  if (!wantsMap || !wantsDoc) return !bar;
  return !!bar?.getClientRects().length &&
    bar.getAttribute("aria-orientation") === (study.splitOrientation.startsWith("left") ? "vertical" : "horizontal") &&
    bar.getAttribute("aria-valuenow") === String(Math.round(study.splitRatio * 100));
}

/** Owns only Study UI adoption. The graph session owns the queue, the workbook and the history ledger. */
export function useRecordedStudyHost(
  studyID: string, stage: RefObject<HTMLElement | null>, drag: RefObject<unknown>,
  applyRecordedStudy: (study: StudySet) => void,
  onHistoryAdopted?: () => void,
) {
  const mount = useRef<symbol | null>(null);
  const intent = useRef(0);
  const pending = useRef(new Set<symbol>());
  const [studyChangePending, setStudyChangePending] = useState(false);
  const noteIntent = useCallback(() => { intent.current++; }, []);
  const beginPending = useCallback(() => {
    noteIntent();
    const token = Symbol();
    pending.current.add(token);
    setStudyChangePending(true);
    return () => {
      pending.current.delete(token);
      if (pending.current.size === 0) setStudyChangePending(false);
    };
  }, [noteIntent]);

  useLayoutEffect(() => {
    mount.current = Symbol();
    // A route or database change invalidates in-flight work even if the user immediately returns.
    const unsubscribe = useAexusStore.subscribe((state, previous) => {
      if (state.route !== previous.route || state.dbPath !== previous.dbPath) noteIntent();
    });
    return () => { mount.current = null; unsubscribe(); };
  }, [studyID, noteIntent]);

  const captureRecordedStudyHost = useCallback((): RecordedStudyHost | null => {
    const { route, dbPath, studySets } = useAexusStore.getState();
    const original = studySets.find(item => item.id === studyID && !item.isTrashed);
    const generation = mount.current, version = intent.current, host = stage.current;
    const shell = host?.closest<HTMLElement>(".study-shell");
    const graph = host?.querySelector<HTMLElement>(graphSelector);
    if (!generation || !host || !shell || !graph || !original || route.kind !== "study" ||
        route.studySetId !== studyID) return null;

    const canAdopt = () => {
      const state = useAexusStore.getState();
      return state.ready && state.dbPath === dbPath && state.route === route && mount.current === generation &&
        intent.current === version && pending.current.size === 0 && drag.current == null &&
        state.studySets.some(item => item.id === studyID && !item.isTrashed) &&
        stage.current === host && host.isConnected && host.closest(".study-shell") === shell &&
        shell.dataset.studySetId === studyID && shell.dataset.organizerExpanded !== "true" &&
        !shell.querySelector(".study-exit-immersive") && graph.isConnected &&
        host.querySelector(graphSelector) === graph && host.getClientRects().length > 0;
    };
    if (!canAdopt()) return null;

    let attempted = false;
    return {
      expectedStyle: original.layoutStyle,
      canAdopt,
      async adopt(study, publishWorkbook, check) {
        if (attempted) return false;
        attempted = true;
        check();
        if (!canAdopt() || (study !== null && !validReceipt(study, studyID))) return false;

        let published = false;
        flushSync(() => {
          check();
          if (!canAdopt()) return;
          if (study !== null) {
            if (!adoptCommittedStudy(study, dbPath)) return;
            if (!canAdopt()) return;
            applyRecordedStudy(study);
          }
          publishWorkbook();
          published = true;
        });
        if (!published) return false;
        check();
        const ok = canAdopt() && (study === null || renderedStudy(study, shell, host, graph));
        if (ok) onHistoryAdopted?.();
        return ok;
      },
    };
  }, [studyID, stage, drag, applyRecordedStudy, onHistoryAdopted]);

  return { captureRecordedStudyHost, noteIntent, beginPending, studyChangePending };
}
