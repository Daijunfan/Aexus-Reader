import { useLayoutEffect, useRef } from "react";
import { api } from "../../api/tauri";
import { useLiveCommands, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import type { Workbook } from "../../types/aexus";
import { isMapActionName, planMapAction, type MapActionName } from "./MapLiveActions";
import type { MapTelemetry } from "./MapLiveCommands";

interface Owner {
  host():HTMLElement|null;
  book():Workbook;
  active():{sheetId:string;ids:string[];checkRemoval(ids:string[]):void};
  revision():number|null;
  available():boolean;
  commitInput():Promise<boolean>;
  apply(before:Workbook,next:Workbook,revision:number|null):Promise<Workbook|null>;
  select(sheetId:string,ids:string[]):void;
  ready(book:Workbook,sheetId:string):boolean;
  inspect():MapTelemetry;
}

export function useMapActionCommands(owner:Owner){
  const current=useRef(owner),running=useRef(false);
  useLayoutEffect(()=>{current.current=owner;});
  async function perform(action:MapActionName,request:LiveRequest):Promise<LiveResult>{
    const initial=current.current,host=initial.host(),start=initial.active();
    const check=()=>{
      const rect=host?.getBoundingClientRect();
      if(request.signal?.aborted||!host||current.current.host()!==host||!rect?.width||!rect.height)throw new Error("The map workspace was closed or is not visible");
    };
    check();
    if(!initial.available())throw new Error("Another workbook operation is in progress");
    const themes=action==="theme"?(await api.getLiveCodeTemplates()).themes:undefined;
    check();
    if(!await initial.commitInput())throw new Error("Could not commit the pending workbook edits");
    check();
    const model=current.current,selected=model.active();
    if(!model.available()||start.sheetId!==selected.sheetId||start.ids.length!==selected.ids.length||start.ids.some((id,i)=>id!==selected.ids[i]))throw new Error("Workbook or selection changed during input commit");
    const before=model.book();
    const {studySetID: _study,...args}=request.args;
    const next=planMapAction(before,selected,action,args,themes);
    const applied=next.workbook===before?before:await model.apply(before,next.workbook,model.revision());
    if(applied===null)throw new Error("Workbook changed before the action could be applied");
    check();
    current.current.select(next.sheetId,next.ids);
    const deadline=performance.now()+3000;
    while(true){
      check();
      const active=current.current;
      if(active.book()!==applied)throw new Error("Workbook changed during the live action");
      if(active.ready(applied,next.sheetId))return {...active.inspect(),applied:true,action};
      if(performance.now()>deadline)throw new Error("The action was applied but the workspace did not confirm the new layout in time");
      await new Promise(resolve=>setTimeout(resolve,16));
    }
  }
  useLiveCommands(request=>{
    if(!request.command.startsWith("mind."))return undefined;
    const action=request.command.slice(5);
    if(!isMapActionName(action))return undefined;
    if(running.current)throw new Error("A map action is already in progress");
    running.current=true;
    return perform(action,request).finally(()=>{running.current=false;});
  });
  return ()=>running.current;
}
