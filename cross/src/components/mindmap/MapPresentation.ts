import { useContext, useEffect, useLayoutEffect, useRef, useState } from "react";
import type { RefObject } from "react";
import type { PresentationRequest } from "../../types/presentation";
import { finishPresentation } from "../../store/presentationAck";
import { StandaloneOwnerContext } from "../../store/standaloneOwner";

export const isMapRequest=(d:PresentationRequest|undefined)=>d?.surface==="mindmap-style"||d?.surface==="mindmap-filter";

export function useMapPresentation(host:RefObject<HTMLDivElement|null>, studyId:string|undefined, styleOpen:boolean,filterOpen:boolean,
  apply:(request:PresentationRequest)=>boolean) {
  const scope=useContext(StandaloneOwnerContext);
  const [request,setRequest]=useState<PresentationRequest|null>(null);
  const pending=useRef<PresentationRequest|null>(null);
  const applyRef=useRef(apply);
  applyRef.current=apply;
  useLayoutEffect(()=>{
    const receive=(event:WindowEventMap["aexus-presentation"])=>{
      const req=event.detail;
      if(scope?.active()===false||!isMapRequest(req)||(req.studySetID&&req.studySetID!==studyId))return;
      if(pending.current && pending.current.id!==req.id)finishPresentation(pending.current,false,"Request superseded");
      if(!applyRef.current(req)){finishPresentation(req,false,"Requested topic or sheet is unavailable");pending.current=null;setRequest(null);return;}
      pending.current=req;setRequest(req);
    };
    window.addEventListener("aexus-presentation",receive);
    return ()=>{window.removeEventListener("aexus-presentation",receive);if(pending.current)finishPresentation(pending.current,false,"Editor closed");pending.current=null;};
  },[studyId,scope]);
  useEffect(()=>{
    if(!request||pending.current!==request)return;
    const frame=requestAnimationFrame(()=>{
      if(pending.current!==request)return;
      if(scope?.active()===false){finishPresentation(request,false,"Workbook is no longer active");pending.current=null;return;}
      const panel=host.current?.querySelector(request.surface==="mindmap-style"?".mi-panel":"#map-filter-panel");
      const visible=!!panel?.getClientRects().length && !!panel?.getBoundingClientRect().height;
      const actual=request.surface==="mindmap-style"?styleOpen:filterOpen;
      const ok=actual===request.isPresented && visible===request.isPresented;
      finishPresentation(request,ok,ok?undefined:"Requested panel could not be displayed");
      pending.current=null;
    });
    return ()=>cancelAnimationFrame(frame);
  },[request,styleOpen,filterOpen,host,scope]);
}
