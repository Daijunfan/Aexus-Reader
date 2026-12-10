import { useLayoutEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";
import { useLiveCommands, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import type { Workbook } from "../../types/aexus";
import { api } from "../../api/tauri";
import { createMapSnapshot, decodeMapUpdate, validateFileMapUpdate } from "./MapExecSnapshot";
import type { MapTelemetry } from "./MapLiveCommands";

interface ExecOwner {
  studySetId?:string;
  accepting():boolean;
  host():HTMLElement|null;
  book():Workbook;
  active():{sheetId:string};
  revision():number|null;
  generation():number;
  inspect():MapTelemetry;
  commitInput():Promise<boolean>;
  replace(expected:Workbook,next:Workbook,revision:number|null):Promise<Workbook|null>;
  ready(book:Workbook):boolean;
}
interface Lease {
  token:string;
  host:HTMLElement;
  book:Workbook;
  sheet:string;
  revision:number|null;
  generation:number;
  expires:number;
}

function mounted(owner:ExecOwner,req:LiveRequest){
  const element=owner.host();
  if(req.signal?.aborted)throw new Error("Live request expired");
  const rect=element?.getBoundingClientRect();
  if(!element||!rect?.width||!rect.height)throw new Error("The workbook editor is not visible");
  return element;
}

export function useWorkbookExec(owner:ExecOwner){
  const current=useRef(owner),issued=useRef<Lease|null>(null),busy=useRef(false);
  useLayoutEffect(()=>{current.current=owner;});
  useLayoutEffect(()=>()=>{issued.current=null;},[]);

  async function handle(request:LiveRequest,snapshot:boolean):Promise<LiveResult>{
    const model=current.current,element=mounted(model,request);
    model.inspect();
    const lease=issued.current,file=request.command==="mind.exec-apply-file";
    const leaseFlag=request.args.leaseOnly;
    if(snapshot&&leaseFlag!==undefined&&!["true","false"].includes(leaseFlag))throw new Error("leaseOnly must be a boolean");
    if(!snapshot){
      if(!lease||lease.host!==element||request.args.token!==lease.token||Date.now()>lease.expires)throw new Error("Snapshot token is invalid or expired. Take a fresh snapshot.");
      if(file){
        const path=request.args.inputPath;
        if(typeof path!=="string"||!path.toLowerCase().endsWith(".json")||
          !(/^(?:\/|[a-zA-Z]:[\\/]|\\\\)/.test(path))||Object.keys(request.args).some(k=>k!=="token"&&k!=="inputPath"))throw new Error("An absolute JSON workbook input path is required");
      }else if(typeof request.args.workbookJSON!=="string"||!request.args.workbookJSON.length)throw new Error("The updated workbook JSON is missing");
      issued.current=null;
    }
    if(!await model.commitInput())throw new Error("Pending workbook edits could not be committed");
    const editor=current.current;
    if(mounted(editor,request)!==element)throw new Error("Workbook editor changed");
    const book=editor.book(),sheet=editor.active().sheetId;
    if(snapshot){
      if(!book.sheets.some(row=>row.id===sheet))throw new Error("The active sheet no longer exists");
      const leaseOnly=leaseFlag==="true";
      const result=leaseOnly?{token:crypto.randomUUID(),activeSheetID:sheet,leaseOnly:true}:createMapSnapshot(book,sheet);
      issued.current={token:result.token,host:element,book,sheet,revision:editor.revision(),generation:editor.generation(),expires:Date.now()+300000};
      const {standalone,sessionID,filePath,fileRevision,revision,isDirty,sheetIndex}=editor.inspect();
      return {...result,standalone,sessionID,filePath,fileRevision,revision,isDirty,sheetIndex,studySetID:editor.studySetId??null,resourcesComplete:!leaseOnly&&(!book.resources||Object.keys(book.resources).length===0)};
    }
    if(!lease || lease.book!==book || lease.sheet!==sheet || lease.revision!==editor.revision() || lease.generation!==editor.generation())throw new Error("The workbook changed after the snapshot. Take a fresh snapshot.");
    const next=file?validateFileMapUpdate((await api.openWorkbookFile(request.args.inputPath)).workbook,book):decodeMapUpdate(request.args.workbookJSON,book);
    const checked=current.current;
    if(mounted(checked,request)!==element||Date.now()>lease.expires||checked.book()!==book||checked.active().sheetId!==sheet||
      checked.revision()!==lease.revision||checked.generation()!==lease.generation)throw new Error("The workbook changed while loading the update. Take a fresh snapshot.");
    const applied=next===book?book:await checked.replace(book,next,lease.revision);
    if(applied===null)throw new Error("Could not apply the workbook to its original revision. Inspect the editor and take a fresh snapshot.");
    const deadline=performance.now()+3000;
    while(true){
      const active=current.current;
      if(mounted(active,request)!==element||active.book()!==applied)throw new Error("Workbook was replaced while awaiting the applied state");
      if(active.ready(applied))return {...active.inspect(),applied:true};
      if(performance.now()>=deadline)throw new Error("The workbook was applied but its new layout is not ready. Inspect status before retrying.");
      await new Promise(resolve=>setTimeout(resolve,16));
    }
  }
  async function saveSnapshot(request:LiveRequest):Promise<LiveResult>{
    const lease=issued.current,path=request.args.outputPath;
    if(!lease||request.args.token!==lease.token||typeof path!=="string"||!path.toLowerCase().endsWith(".json")||
       Object.keys(request.args).some(k=>k!=="token"&&k!=="outputPath"))throw new Error("A current snapshot token and a new JSON output path are required");
    function verify(){
      const model=current.current;
      if(!lease||issued.current!==lease||Date.now()>lease.expires||mounted(model,request)!==lease.host||
        model.book()!==lease.book||model.active().sheetId!==lease.sheet||model.revision()!==lease.revision||
        model.generation()!==lease.generation)throw new Error("The workbook changed after the snapshot. Take a fresh snapshot.");
      model.inspect();
    }
    verify();
    const digest=await invoke<string>("create_workbook_file",{path,workbook:lease.book});
    if(!/^[a-f0-9]{64}$/i.test(digest))throw new Error("No content digest was returned for the new snapshot file");
    verify();return {token:lease.token,resourcesComplete:true,outputPath:path,sha256:digest};
  }
  useLiveCommands(request=>{
    if(!["mind.exec-snapshot","mind.exec-apply","mind.exec-apply-file","mind.snapshot-file"].includes(request.command))return undefined;
    if(busy.current||!current.current.accepting())throw new Error("Another workbook operation is in progress");
    busy.current=true;
    const operation=request.command==="mind.snapshot-file"?saveSnapshot(request):handle(request,request.command==="mind.exec-snapshot");
    return operation.finally(()=>{busy.current=false;});
  });
  return ()=>busy.current;
}
