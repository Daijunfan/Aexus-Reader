import { useCallback, useLayoutEffect, useRef, type RefObject } from "react";
import { useAexusStore } from "../../store/useAexusStore";
import type { MindMapWorkspaceHandle } from "../mindmap/MindMapWorkspace";
import type { StudyCardTitleOptions, StudyCardTitleSession, StudyCardTitleSource } from "../mindmap/StudyCardTitleEdit";

/** Bind a card's title-only session to this connected study and workbook host. */
export function useStudyCardTitleEditing(studySetID:string,stage:RefObject<HTMLDivElement|null>,mind:RefObject<MindMapWorkspaceHandle|null>) {
  const dbPath=useAexusStore(state=>state.dbPath),scope=useRef<object|null>(null);
  useLayoutEffect(()=>{
    const owner={};scope.current=owner;
    return ()=>{if(scope.current===owner)scope.current=null;};
  },[studySetID,dbPath]);
  return useCallback(async(source:StudyCardTitleSource,options:StudyCardTitleOptions):Promise<StudyCardTitleSession>=>{
    const owner=scope.current,host=stage.current,destination=mind.current;
    const route=useAexusStore.getState().route,map=host?.querySelector<HTMLElement>(".study-map .mm-workspace");
    const {signal,ownsSource:cardOwns}=options;
    const ownsSource=()=>{
      const state=useAexusStore.getState();
      if(signal?.aborted||!owner||scope.current!==owner||state.dbPath!==dbPath||
          state.route!==route||route.kind!=="study"||route.studySetId!==studySetID||source.studySetID!==studySetID||
          !host?.isConnected||stage.current!==host||!mind.current||!map?.isConnected||
          host.querySelector(".study-map .mm-workspace")!==map||
          !state.studySets.some(study=>study.id===studySetID&&!study.isTrashed))return false;
      try{return cardOwns();}catch{return false;}
    };
    if(!destination||!ownsSource())throw new Error("The title editor no longer belongs to this study workspace");
    // Normal render changes the imperative handle. The stable DOM/source lease,
    // followed by the provider's exact revision guard, owns the full title session.
    return destination.beginCardTitleEdit(source,{ownsSource,signal});
  },[studySetID,dbPath,stage,mind]);
}
