import { flushSync } from "react-dom";
import { api } from "../../api/tauri";
import type { LiveRequest } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";
import type { StudySet } from "../../types/aexus";
import type { MindMapWorkspaceHandle } from "../mindmap/MindMapWorkspace";
import { studySession } from "../mindmap/WorkbookSession";
import { hasLiveCodeDraft } from "../mindmap/LiveCodeDrafts";
import { hasStudyCardDraft } from "./StudyCardModel";
import { modes, orientations, withIdleStudy } from "./StudyControls";

type Layout = Pick<StudySet,"splitOrientation"|"splitRatio"|"viewMode"|"layoutStyle">;
type Editor = Pick<MindMapWorkspaceHandle,"inspect"|"reloadLayoutWorkbook">;
const outlined=(view:string|undefined)=>view==="outlineOnly" || view==="splitDocAndOutline";

function matchesLayout(stage:HTMLElement,layout:Layout):boolean {
  const {splitOrientation,splitRatio,viewMode}=layout;
  const map=stage.querySelector<HTMLElement>(".study-map"), doc=stage.querySelector<HTMLElement>(".study-doc");
  if (!map || !doc || !stage.getClientRects().length || stage.dataset.studyMode!==viewMode) return false;
  const wantsMap=viewMode!=="docOnly", wantsDoc=viewMode!=="mindMapOnly" && viewMode!=="outlineOnly";
  const mapFirst=splitOrientation==="leftMapRightDoc" || splitOrientation==="topMapBottomDoc";
  if (Boolean(map.offsetWidth)!==wantsMap || Boolean(doc.offsetWidth)!==wantsDoc ||
      Number(map.style.order)!==(mapFirst?0:2) || Number(doc.style.order)!==(mapFirst?2:0)) return false;
  const bar=stage.querySelector<HTMLElement>(".study-splitter");
  if (!wantsMap || !wantsDoc) return !bar;
  const horizontal=splitOrientation.startsWith("left");
  const track=horizontal ? stage.style.gridTemplateColumns : stage.style.gridTemplateRows;
  const fractions=Array.from(track.matchAll(/([\d.]+)fr/g),m=>Number(m[1]));
  // The grid enforces minimum pane widths, so the stored fraction can differ from the pixel fraction.
  return !!bar?.getClientRects().length && bar.getAttribute("aria-orientation")===(horizontal?"vertical":"horizontal") &&
    fractions.length===2 && Math.abs(fractions[0]-splitRatio)<0.00001 && Math.abs(fractions[1]-(1-splitRatio))<0.00001;
}

function withinDeadline<T>(promise:Promise<T>,signal:AbortSignal):Promise<T> {
  return new Promise<T>((resolve,reject)=>{
    const abort=()=>reject(new Error("The study layout reload timed out or was cancelled"));
    if (signal.aborted) abort(); else signal.addEventListener("abort",abort,{once:true});
    void promise.then(value=>{signal.removeEventListener("abort",abort);resolve(value);},
      error=>{signal.removeEventListener("abort",abort);reject(error);});
  });
}

export function reloadPersistedLayout(
  id:string,request:LiveRequest,getStage:()=>HTMLElement|null,getEditor:()=>Editor|null,
  dragging:()=>boolean,apply:(layout:Layout)=>void,allowMissing=false,pendingTitle=false,
):Promise<Record<string,unknown>> {
  return withIdleStudy(id,async checkQueue=>{
    const stage=getStage(),editor=getEditor();
    if (!stage || (!editor && !allowMissing)) throw new Error("The study layout is not mounted");
    const local=new AbortController();
    const cancel=()=>local.abort();
    const deadline=performance.now()+4500;
    const timeout=window.setTimeout(cancel,4500);
    const readStudy=async()=>(await withinDeadline(api.listStudySets(),local.signal)).find(item=>item.id===id && !item.isTrashed);
    request.signal?.addEventListener("abort",cancel,{once:true});
    function check() {
      checkQueue();
      const route=useAexusStore.getState().route;
      if (request.signal?.aborted || local.signal.aborted || performance.now()>=deadline || route.kind!=="study" || route.studySetId!==id ||
          getStage()!==stage || !stage?.isConnected || (!allowMissing && !getEditor())) throw new Error("Layout request expired or its study closed");
      if (dragging() || stage.closest(".study-shell")?.querySelector(".study-exit-immersive"))
        throw new Error("The study layout is currently being resized or hidden");
    }
    try {
      check();
      const stored=await readStudy();
      check();
      if (!stored && allowMissing) {
        const session=studySession(id).snapshot();
        if (pendingTitle || session.dirty || session.saving || session.conflict || hasStudyCardDraft(id) ||
            (session.book && hasLiveCodeDraft(session.book)) || stage.querySelector(
              '[data-reader-pending-edit="true"],[data-workbook-editing="true"],.gs-editor,.mm-tree-text input,.mm-sheetbar input,.mm-outline-notes,.mm-task-pop,.ma-dialog[open]'
            )) throw new Error("The deleted study still has local edits");
        return {scopeUnavailable:true,studySetID:id};
      }
      if (!editor || !stored || !orientations.some(o=>o[0]===stored.splitOrientation) || !modes.some(m=>m[0]===stored.viewMode) ||
          stored.viewMode==="reviewMode" || !Number.isFinite(stored.splitRatio) || stored.splitRatio<=0 || stored.splitRatio>=1)
        throw new Error("The saved layout cannot be applied to this study workspace");
      const previous=stage.dataset.studyMode;
      const mode=outlined(previous)!==outlined(stored.viewMode) ? (outlined(stored.viewMode) ? "outline" : "map") : undefined;
      const revision=await withinDeadline(editor.reloadLayoutWorkbook(local.signal,mode),local.signal);
      const latest=await readStudy();
      if (!latest || latest.splitRatio!==stored.splitRatio || latest.splitOrientation!==stored.splitOrientation ||
          latest.viewMode!==stored.viewMode || latest.layoutStyle!==stored.layoutStyle) throw new Error("The persisted layout changed during reload");
      check();
      if (stage.dataset.studyMode!==previous) throw new Error("Study view changed during layout reload");
      flushSync(()=>{
        apply(stored);
        useAexusStore.setState(state=>({studySets:state.studySets.map(item=>item.id===id ? {...item,
          splitOrientation:stored.splitOrientation,splitRatio:stored.splitRatio,viewMode:stored.viewMode,layoutStyle:stored.layoutStyle} : item)}));
      });
      for (;;) {
        check();
        const rendered=getEditor()?.inspect();
        if (!rendered || rendered.revision!==revision) throw new Error("Workbook changed before layout acknowledgement");
        const expectsMap=stored.viewMode!=="docOnly";
        const visibleEditor=!expectsMap || (rendered.mode==="outline"
          ? Boolean(stage.querySelector<HTMLElement>(".mm-outline")?.offsetWidth)
          : (rendered.mode!=="map" && rendered.mode!=="code") || !!(rendered.viewport?.width && rendered.viewport.height));
        if (visibleEditor && (!mode || rendered.mode===mode) && matchesLayout(stage,stored)) break;
        await withinDeadline(new Promise<void>(resolve=>window.setTimeout(resolve,16)),local.signal);
      }
      return {studySetID:id,splitOrientation:stored.splitOrientation,splitRatio:stored.splitRatio,
        viewMode:stored.viewMode,mindMapStyle:stored.layoutStyle};
    } finally {
      window.clearTimeout(timeout);
      request.signal?.removeEventListener("abort",cancel);
      local.abort();
    }
  });
}
