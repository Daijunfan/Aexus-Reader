import { useLayoutEffect, useRef } from "react";
import type { StandaloneFileStatus } from "../../store/useAexusStore";
import { useLiveCommands, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import type { Topic, Workbook, MindMapViewTab } from "../../types/aexus";
import type { GraphCameraHandle } from "./GraphSurface";
import { entries } from "./workbookEditing";

export type MapDisplayMode=MindMapViewTab|"pitch"|"zen";
interface Owner {
  host():HTMLElement|null;
  camera():GraphCameraHandle|null;
  book():Workbook;
  active():{sheetId:string;ids:string[]};
  view:MapDisplayMode;
  focus:string|null;
  pendingLayout:boolean;
  revision():number|null;
  sessionID:string;
  fileStatus():StandaloneFileStatus|null;
  dirty():boolean;
  filePath?:string;
  history():{undoCount:number;redoCount:number};
  flush():Promise<boolean>;
  commitInput():Promise<boolean>;
  changeMode(mode:MapDisplayMode):Promise<void>;
  navigate(id:string):void;
  clear():void;
  setFocus(id:string|null):void;
  collapse(sheetId:string,id:string,value:boolean):void;
  undoRedo(redo:boolean):Promise<void>;
  studySetId?:string;
}
export interface MapTelemetry {
  standalone:boolean;fileRevision:string|null;editingID:string|null;showMinimap:boolean;sessionID:string;studySetID:string|null;filePath:string|null;isDirty:boolean;sheetIndex:number;selection:string[];canUndo:boolean;canRedo:boolean;
  activeSheetID:string|null; selectedNodeIDs:string[]; focusedNodeID:string|null; focusID:string|null; mode:MapDisplayMode;
  nodeCount:number; revision:number|null; zoom:number|null; viewport:ReturnType<GraphCameraHandle["telemetry"]>|null;
}
export function inspectMap(owner:Owner):MapTelemetry {
  const selection=owner.active();
  const sheet=owner.book().sheets.find(s=>s.id===selection.sheetId);
  const viewport=owner.view==="pitch"?null:owner.camera()?.telemetry()??null;
  const undo=owner.history(),file=owner.fileStatus();
  return {standalone:!!file,fileRevision:file?.fileRevision??null,showMinimap:viewport?.showMinimap??false,editingID:viewport?.editingID??null,sessionID:file?.sessionID??owner.sessionID,studySetID:owner.studySetId??null,filePath:file?.filePath??null,isDirty:!!file?.isDirty||owner.dirty(),sheetIndex:sheet?owner.book().sheets.indexOf(sheet):-1,
    selection:[...selection.ids],canUndo:undo.undoCount>0,canRedo:undo.redoCount>0,activeSheetID:sheet?.id??null,selectedNodeIDs:[...selection.ids],focusedNodeID:selection.ids[0]??null,focusID:owner.focus,
    nodeCount:sheet?entries(sheet).length:0,revision:owner.revision(),mode:owner.view,zoom:viewport?.zoom??null,viewport};
}

const commands=new Set(["status","select","focus","clear","collapse","expand","zoom","fit","center","mode","undo","redo","undo-status","minimap","gesture"]);
const modes=new Set(["map","outline","tasks","code","pitch","zen"]);
function findTarget(book:Workbook,query:string,sheetID?:string) {
  const lookup=query.trim().toLowerCase();
  if(!lookup)throw new Error("A topic ID or unique title is required");
  const sheets=sheetID?book.sheets.filter(s=>s.id.toLowerCase()===sheetID.toLowerCase()||s.foreignID?.toLowerCase()===sheetID.toLowerCase()):book.sheets;
  if(!sheets.length)throw new Error("Requested sheet not found");
  if(lookup==="root"&&sheets.length===1)return {sheet:sheets[0],topic:sheets[0].root};
  const all=sheets.flatMap(sheet=>entries(sheet).map(row=>({sheet,topic:row.topic})));
  const aliases=(n:Topic)=>[n.id,n.foreignID,n.extras["aexus.margin.legacyNodeID"]].filter((v):v is string=>typeof v==="string");
  let found=all.filter(({topic})=>aliases(topic).some(id=>id.toLowerCase()===lookup));
  if(!found.length)found=all.filter(({topic})=>topic.title.trim().toLowerCase()===lookup);
  if(!found.length)found=all.filter(({topic})=>aliases(topic).some(id=>id.toLowerCase().startsWith(lookup)));
  if(found.length!==1)throw new Error(found.length?"Topic is ambiguous":"Topic not found");
  return found[0];
}
function camera(owner:Owner) {
  const handle=owner.camera();
  if(!handle||owner.view==="pitch")throw new Error("The map canvas is not visible in this view");
  return handle;
}
function active(owner:Owner,request:LiveRequest,allowHiddenStudy=false) {
  owner.fileStatus();
  if(request.signal?.aborted)throw new Error("Live command expired");
  const el=owner.host();
  if(allowHiddenStudy && owner.studySetId && el?.closest(".study-shell")?.getBoundingClientRect().width)return;
  if(!el?.getBoundingClientRect().width||!el?.getBoundingClientRect().height)throw new Error("The map workspace is not visible");
}
export function useMapLiveCommands(owner:Owner) {
  const current=useRef(owner);
  useLayoutEffect(()=>{current.current=owner;});
  async function handle(command:string,r:LiveRequest,allowHiddenStudy=false):Promise<LiveResult> {
    let model=current.current;
    active(model,r,allowHiddenStudy);
    if(command==="minimap"||command==="gesture"){
      const args:unknown=command==="gesture"?JSON.parse(r.args.argvJSON??"null"):[];
      if(!Array.isArray(args)||args.length>6||!args.every((v):v is string=>typeof v==="string"))throw new Error("Expected a bounded array of canvas gesture arguments");
      const result=await camera(model).canvasAction(command,args,r.signal);
      active(current.current,r);return {...inspectMap(current.current),...result};
    }
    const value=r.args.value,query=r.nodeID||r.args.nodeID||r.args.id||r.args.topic;
    const targetSheet=r.args.sheetId||r.args.sheetID;
    if(targetSheet&&!query&&!["select","focus","collapse","expand"].includes(command)&&model.active().sheetId.toLowerCase()!==targetSheet.toLowerCase())throw new Error("Requested sheet is not active");
    if(command==="undo-status"){
      const h=model.history();
      return {undo:{...h,canUndo:h.undoCount>0,canRedo:h.redoCount>0,ownerKey:model.studySetId??"workbook"},...inspectMap(model)};
    }
    if(command==="status")return {...inspectMap(model)};
    const initial=model.active(), before=model.host();
    const targeted=!!query||["select","focus","collapse","expand"].includes(command);
    const scope=targetSheet??(query?.trim().toLowerCase()==="root"?initial.sheetId:undefined);
    let target=targeted?findTarget(model.book(),query??initial.ids[0]??"",scope):null;
    if(command==="mode"&&value!==undefined&&!modes.has(value))throw new Error("Unknown map mode");
    let scale:number|undefined;
    if(command==="zoom"&&value!==undefined){
      const input=value.trim();
      scale=input.endsWith("%")?Number(input.slice(0,-1))/100:Number(input);
      if(!Number.isFinite(scale)||scale<.002||scale>4)throw new Error("Zoom must be between 0.2% and 400%");
    }
    if(["fit","center","zoom"].includes(command))camera(model);
    const traceMode=(step:string)=>{if(command==="mode"&&value==="code")r.reportPhase?.("mind.mode code · "+step);};
    traceMode("commit active input");
    // Study history captures the original host and revokes the editor before its first await.
    const recordedHistory=!!model.studySetId&&(command==="undo"||command==="redo");
    if(!recordedHistory&&!await model.commitInput())throw new Error("Pending workbook edits could not be committed");
    model=current.current;active(model,r,allowHiddenStudy);
    const next=model.active();
    if(model.host()!==before||next.sheetId!==initial.sheetId||next.ids.length!==initial.ids.length||next.ids.some((id,i)=>id!==initial.ids[i]))throw new Error("Workspace or selection changed while committing the active edit");
    if(target)target=findTarget(model.book(),target.topic.id,target.sheet.id);
    const ownerElement=model.host();
    const waitUntil=async(test:(o:Owner)=>boolean)=>{
      const deadline=performance.now()+3000;
      while(performance.now()<deadline){
        active(current.current,r,allowHiddenStudy);
        if(current.current.host()!==ownerElement)throw new Error("Map workspace changed");
        if(test(current.current))return;
        await new Promise(resolve=>setTimeout(resolve,16));
      }
      throw new Error("Map did not apply the requested state before the deadline");
    };
    if(command==="undo"||command==="redo"){
      const h=model.history(),redo=command==="redo";
      if(!(redo?h.redoCount:h.undoCount))throw new Error(redo?"Nothing to redo":"Nothing to undo");
      await model.undoRedo(redo);
    }else if(command==="mode"){
      if(value!==undefined){
        traceMode("switch mounted editor");
        await model.changeMode(value as MapDisplayMode);
        traceMode("wait for React mode commit");
        await waitUntil(o=>o.view===value);
      }
    }else if(command==="clear"){
      model.setFocus(null);model.clear();
      await waitUntil(o=>!o.focus&&!o.active().ids.length);
    }else if(command==="select"||command==="focus"){
      const id=target!.topic.id;
      model.navigate(id);
      model.setFocus(command==="focus"?id:null);
      await waitUntil(o=>o.active().ids.includes(id)&&o.active().sheetId===target!.sheet.id&&o.focus===(command==="focus"?id:null));
      if(command==="focus" && (current.current.view==="map"||current.current.view==="code")){
        await waitUntil(o=>!o.pendingLayout&&!!o.camera()?.center(id));
      }
    }else if(command==="collapse"||command==="expand"){
      const next=command==="collapse";
      if(!target!.topic.children.length)throw new Error("This topic has no branches");
      if(target!.topic.collapsed!==next)model.collapse(target!.sheet.id,target!.topic.id,next);
      await waitUntil(o=>findTarget(o.book(),target!.topic.id).topic.collapsed===next);
    }else if(command==="zoom"){
      const c=camera(model);
      if(scale!==undefined)c.zoomTo(scale);
    }else if(command==="fit")camera(model).fit();
    else if(command==="center"){
      if(!camera(model).center(target?.topic.id??model.active().ids[0]))throw new Error("Topic is not in the active map layout");
    }
    traceMode("flush workbook storage");
    if(!await current.current.flush())throw new Error("Workbook changes are still pending");
    active(current.current,r,allowHiddenStudy);
    if(["collapse","expand","undo","redo","mode","focus","select"].includes(command)&&(current.current.view==="map"||current.current.view==="code")&&Boolean(current.current.host()?.getBoundingClientRect().width)){
      traceMode("wait for active layout and camera");
      await waitUntil(o=>!o.pendingLayout&&!!o.camera());
    }
    const state=inspectMap(current.current),h=current.current.history();
    return {...state,undo:{...h,canUndo:h.undoCount>0,canRedo:h.redoCount>0}};
  }
  useLiveCommands(request=>{
    const prefix=["mindmap.","mind."].find(v=>request.command.startsWith(v));
    const named=!!prefix,action=prefix?request.command.slice(prefix.length):request.command;
    if(!commands.has(action))return undefined;
    if(!named){
      if(!["undo","redo","undo-status"].includes(action))return undefined;
      const el=current.current.host();
      const context=request.args.context;
      if(context && context!=="mindmap")return undefined;
      const studyMounted=Boolean(current.current.studySetId && el?.closest(".study-shell")?.getBoundingClientRect().width);
      if(!el?.getBoundingClientRect().width && !studyMounted)return undefined;
      return handle(action,request,studyMounted);
    }
    return handle(action,request);
  });
}
