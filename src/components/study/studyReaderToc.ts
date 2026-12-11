import { useCallback, useLayoutEffect, useRef, type RefObject } from "react";
import { useAexusStore } from "../../store/useAexusStore";
import type { MindMapWorkspaceHandle } from "../mindmap/MindMapWorkspace";
import type { StudyTocImportOptions, StudyTocImportReceipt, StudyTocImportRequest } from "../mindmap/StudyTocImportPlan";

/** Forward a visible reader's captured TOC intent to its connected workbook owner. */
export function useStudyReaderToc(studySetID:string,stage:RefObject<HTMLDivElement|null>,mind:RefObject<MindMapWorkspaceHandle|null>) {
  const dbPath=useAexusStore(state=>state.dbPath),scope=useRef<object|null>(null);
  useLayoutEffect(()=>{
    scope.current={};
    return ()=>{scope.current=null;};
  },[studySetID,dbPath]);
  return useCallback(async(request:StudyTocImportRequest,options:StudyTocImportOptions):Promise<StudyTocImportReceipt>=>{
    const owner=scope.current,host=stage.current,destination=mind.current;
    const route=useAexusStore.getState().route,signal=options.signal,sourceOwns=options.ownsSource;
    const map=host?.querySelector<HTMLElement>(".study-map .mm-workspace");
    const readers=Array.from(host?.querySelectorAll<HTMLElement>(".ar-reader[data-reader-document-id]")??[])
      .filter(reader=>reader.dataset.readerDocumentId===request.documentID);
    const reader=readers.length===1?readers[0]:null;
    const ownsSource=()=>{
      const state=useAexusStore.getState();
      if(signal?.aborted || !owner || scope.current!==owner || state.dbPath!==dbPath ||
          state.route!==route || route.kind!=="study" || route.studySetId!==studySetID || request.studySetID!==studySetID ||
          !host?.isConnected || stage.current!==host || !mind.current ||
          !map?.isConnected || host.querySelector(".study-map .mm-workspace")!==map ||
          !reader?.isConnected || !reader.getClientRects().length || !host.contains(reader) ||
          reader.dataset.readerDocumentId!==request.documentID ||
          !state.studySets.some(study=>study.id===studySetID && !study.isTrashed && study.documentIDs.includes(request.documentID)) ||
          !state.documents.some(document=>document.id===request.documentID && !document.isTrashed))return false;
      try{return sourceOwns();}catch{return false;}
    };
    if(!destination || !ownsSource())throw new Error("The TOC source no longer belongs to this study workspace");
    // The destination owns one revision CAS and its history. A successful receipt
    // remains successful if source ownership is lost after that commit.
    return destination.importTOC(request,{ownsSource,signal});
  },[studySetID,dbPath,stage,mind]);
}
