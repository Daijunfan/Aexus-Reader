import { useLayoutEffect, useRef, type RefObject } from "react";
import type { SplitOrientation, StudyViewMode } from "../../types/aexus";
import { useLiveCommands } from "../../store/liveCommands";
import { guardLiveDeparture } from "../../store/liveReaderActions";
import { waitForLiveValue } from "../../store/liveWait";
import { useAexusStore } from "../../store/useAexusStore";

export type StudyQuickAction = "splitDocMap" | "splitDocOutline" | "biDocCompare";
export type StudyQuickActionReceipt = {
  studySetID:string;workspaceMode:StudyViewMode;splitOrientation:SplitOrientation;
  splitRatio:number;referenceDocumentID:string|null;
};
interface Options {
  stage:RefObject<HTMLDivElement|null>;state:StudyQuickActionReceipt;primaryDocumentID:string|null;
  hasPendingEdit:()=>boolean;
  apply:(action:StudyQuickAction,ensureOwner:()=>void)=>Promise<StudyQuickActionReceipt>;
}

function sameState(left:StudyQuickActionReceipt,right:StudyQuickActionReceipt) {
  return left.studySetID===right.studySetID && left.workspaceMode===right.workspaceMode &&
    left.splitOrientation===right.splitOrientation && left.splitRatio===right.splitRatio &&
    left.referenceDocumentID===right.referenceDocumentID;
}

/** Private mounted-workspace actions; receipts come from committed DOM and the refreshed store. */
export function useStudyQuickActions(options:Options) {
  const dbPath=useAexusStore(state=>state.dbPath);
  const current=useRef(options),scope=useRef<object|null>(null),inFlight=useRef<object|null>(null);
  useLayoutEffect(()=>{current.current=options;});
  useLayoutEffect(()=>{
    scope.current={};
    return ()=>{scope.current=null;inFlight.current=null;};
  },[options.state.studySetID,dbPath]);
  useLiveCommands(request=>{
    if(request.command!=="study.quick-action")return;
    return (async()=>{
      const initial=current.current,action=request.args.action;
      if(request.studySetID!==initial.state.studySetID || request.documentID!=null ||
          request.nodeID!=null || request.folderID!=null || Object.keys(request.args).length!==1 ||
          (action!=="splitDocMap" && action!=="splitDocOutline" && action!=="biDocCompare"))
        throw new Error("Study quick actions require this study and one supported action");
      if(inFlight.current)throw new Error("A study quick action is already in progress");
      const state=useAexusStore.getState(),route=state.route,owner=scope.current,stage=initial.stage.current;
      const operation={},sourceDocumentID=initial.primaryDocumentID;
      const ensureOwner=()=>{
        const latest=useAexusStore.getState(),mounted=current.current;
        if(request.signal?.aborted || !owner || scope.current!==owner || latest.dbPath!==dbPath ||
            latest.route!==route || route.kind!=="study" || route.studySetId!==initial.state.studySetID ||
            !latest.studySets.some(item=>item.id===initial.state.studySetID && !item.isTrashed) ||
            !stage?.isConnected || !stage.getClientRects().length || mounted.stage.current!==stage ||
            mounted.primaryDocumentID!==sourceDocumentID ||
            (sourceDocumentID && !latest.documents.some(item=>item.id===sourceDocumentID && !item.isTrashed)))
          throw new Error("The study quick action expired or its workspace changed");
        guardLiveDeparture(request,route);
        if(mounted.hasPendingEdit())throw new Error("Finish the current study edit before changing its layout");
      };
      ensureOwner();
      inFlight.current=operation;
      try {
        const expected=await initial.apply(action,ensureOwner);
        ensureOwner();
        return await waitForLiveValue(()=>{
          ensureOwner();
          const mounted=current.current,latest=useAexusStore.getState();
          const study=latest.studySets.find(item=>item.id===expected.studySetID && !item.isTrashed);
          const storedMode=study?.viewMode==="reviewMode" ? "splitDocAndMindMap" : study?.viewMode;
          const shell=stage?.closest<HTMLElement>(".study-shell");
          const reference=stage?.querySelector<HTMLElement>(".study-reference");
          const changesMap=action!=="biDocCompare" || initial.state.workspaceMode!==expected.workspaceMode;
          const mapMode=expected.workspaceMode==="splitDocAndOutline"?"outline":"map";
          const map=stage?.querySelector<HTMLElement>(".study-map .mm-workspace");
          if(changesMap && map?.dataset.mapMode!==mapMode)return null;
          if(!study || !stage || !sameState(mounted.state,expected) || storedMode!==expected.workspaceMode ||
              stage.dataset.studyMode!==expected.workspaceMode || Number(stage.dataset.splitRatio)!==expected.splitRatio ||
              shell?.dataset.splitOrientation!==expected.splitOrientation ||
              (reference?.dataset.referenceDocumentId??null)!==expected.referenceDocumentID)return null;
          if(action==="splitDocMap" && (study.splitOrientation!==expected.splitOrientation || study.splitRatio!==expected.splitRatio))return null;
          if(expected.referenceDocumentID && (!study.documentIDs.includes(expected.referenceDocumentID) ||
              !latest.documents.some(item=>item.id===expected.referenceDocumentID && !item.isTrashed)))return null;
          return {...mounted.state};
        },request.signal);
      } finally {
        if(inFlight.current===operation)inFlight.current=null;
      }
    })();
  });
}
