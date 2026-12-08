import { useEffect, useLayoutEffect, useRef, type RefObject } from "react";
import { invoke } from "@tauri-apps/api/core";
import { api } from "../../api/tauri";
import { useLiveCommands, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";
import type { Flashcard, ReviewLog } from "../../types/aexus";
import { drawerNames, parseQueuedReview, sortNames, type QueuedReview } from "./ReviewQueueState";

export interface ReviewRead {cards:Flashcard[]; logs:ReviewLog[]; command:QueuedReview|null; stamp:number}
interface Owner {
  root:RefObject<HTMLElement|null>;study:string|null;blocked:()=>boolean;
  apply:(read:ReviewRead)=>void;error:(message:string)=>void;
}

function storedReceipt(raw:string|null): {requestID?:string;applied?:boolean}|null {
  if(!raw)return null;
  try { const obj=JSON.parse(raw);return obj && typeof obj==="object"?obj:null; } catch{return null;}
}

function matchesCommand(state:LiveResult,cmd:QueuedReview) {
  for(const [key,value] of Object.entries(cmd.patch)) {
    if(key==="tab" && state.tab!==(value==="incorrect"?"cramAllStage":value))return false;
    if(key==="sort" && state.sort!==sortNames[cmd.patch.sort!])return false;
    if(key==="selectedCardIDs" && JSON.stringify(state.selectedCardIDs)!==JSON.stringify([...cmd.patch.selectedCardIDs!].sort()))return false;
    if(!["tab","sort","selectedCardIDs"].includes(key) && state[key]!==value)return false;
  }
  return (!cmd.cardID || state.cardID===cmd.cardID) &&
    (cmd.back===undefined || state.isBackRevealed===cmd.back) &&
    (cmd.leftSidebar===undefined || state.leftSidebar===cmd.leftSidebar) &&
    (!cmd.drawer || state.rightDrawer===(cmd.drawer==="closed"?"closed":drawerNames[cmd.drawer]));
}

const readQueue=()=>invoke<{command:string|null;applied:string|null}>("get_review_ui_state");

function committed(root:HTMLElement, stamp:number): LiveResult|null {
  if(root.dataset.reviewRead!==String(stamp)||!root.isConnected||!root.getClientRects().length)return null;
  const summary=root.dataset.reviewState;
  if(!summary)return null;
  const actual:LiveResult=JSON.parse(summary);
  if(actual.leftSidebar!==!!root.querySelector(".rv-queue") || (actual.rightDrawer!=="closed")!==!!root.querySelector(".rv-source"))return null;
  const page=root.querySelector<HTMLElement>("[data-review-page]");
  if(!page || page.dataset.reviewPage!==actual.tab)return null;
  if(actual.cardID && actual.tab==="cardBrowser" &&
      root.querySelector<HTMLElement>("[data-review-browser-preview]")?.dataset.reviewBrowserPreview!==actual.cardID)return null;
  if(actual.cardID && (actual.tab==="cramAllStage"||actual.tab==="dueStage") &&
      root.querySelector<HTMLElement>(".rv-paper")?.dataset.cardId!==actual.cardID)return null;
  if(actual.tab==="cardBrowser"){
    if(page.classList.contains("compact")!==actual.compact)return null;
    const selected=Array.from(page.querySelectorAll<HTMLElement>("[data-review-browser-card]"))
      .filter(row=>row.querySelector<HTMLInputElement>('input[type="checkbox"]')?.checked).map(row=>row.dataset.reviewBrowserCard).sort();
    if(JSON.stringify(selected)!==JSON.stringify(actual.selectedCardIDs))return null;
  }
  const flip=root.querySelector("[data-review-flip]")?.getAttribute("aria-pressed");
  if(flip!==String(actual.isBackRevealed))return null;
  if(actual.cardID && actual.rightDrawer!=="closed"){
    const source=root.querySelector<HTMLElement>(".rv-source");
    const perspective=source?.dataset.sourcePerspective as keyof typeof drawerNames|undefined;
    if(source?.dataset.sourceCard!==actual.cardID || !perspective || drawerNames[perspective]!==actual.rightDrawer)return null;
  }
  if(actual.tab==="statsHeatmap" && !page.querySelector(".rv-stats"))return null;
  return actual;
}

function waitForRender(read:()=>LiveResult|null,check:()=>void):Promise<LiveResult>{
  return new Promise((resolve,reject)=>{
    let frame=0,wakeup=0,finished=false;
    const deadline=window.setTimeout(()=>{finish();reject(new Error("Review state did not finish rendering"));},2400);
    function finish(){finished=true;clearTimeout(deadline);clearTimeout(wakeup);cancelAnimationFrame(frame);}
    function next(){
      if(finished)return;
      clearTimeout(wakeup);cancelAnimationFrame(frame);
      try {
        check();
        const result=read();
        if(result){finish();resolve(result);return;}
        frame=requestAnimationFrame(next);
        wakeup=window.setTimeout(next,24);
      }catch(reason){finish();reject(reason);}
    }
    next();
  });
}

export function useReviewReload(owner:Owner, epoch:number){
  const current=useRef(owner),serial=useRef(0),alive=useRef(false);
  useLayoutEffect(()=>{current.current=owner;});
  const refresh=async(request?:LiveRequest):Promise<LiveResult>=>{
    const id=++serial.current,scope=current.current.study,root=current.current.root.current;
    function check(){
      const route=useAexusStore.getState().route;
      if(!alive.current||serial.current!==id||request?.signal?.aborted||route.kind!=="review"||(route.studySetId??null)!==scope||
         !root?.isConnected||current.current.root.current!==root)throw new Error("Review request superseded or workspace closed");
      if(current.current.blocked())throw new Error("Finish editing or close the current review dialog before reloading");
    }
    check();
    const [studies,cards,logs,delivery]=await Promise.all([api.listStudySets(true),api.listFlashcards(scope,false),
      invoke<ReviewLog[]>("list_review_logs",{studySetId:scope}),
      readQueue().then(queue=>({queue,error:""}),reason=>({queue:{command:null,applied:null},error:String(reason)}))]);
    const {command:raw,applied:receipt}=delivery.queue;
    check();
    const available=new Set(studies.filter(s=>!s.isTrashed).map(s=>s.id));
    if(scope&&!available.has(scope))return {scopeUnavailable:true};
    let cmd=raw?parseQueuedReview(raw):null;
    const prior=storedReceipt(receipt);
    if(cmd && ((cmd.studySetID!==null && cmd.studySetID!==scope) || (prior?.applied && prior.requestID===cmd.requestID)))cmd=null;
    if(cmd && ((await readQueue()).command!==raw || (cmd.expiresAt!==undefined && cmd.expiresAt<=Date.now())))cmd=null;
    check();
    const read={cards:cards.filter(c=>available.has(c.studySetID)),logs,command:cmd,stamp:id};
    try {current.current.apply(read);}
    catch(error){
      if(cmd){current.current.apply({...read,command:null});current.current.error(String(error));}
      throw error;
    }
    const result=await waitForRender(()=>root?committed(root,id):null,check);
    if(delivery.error)throw new Error(delivery.error);
    if(cmd && raw){
      check();
      if(cmd.expiresAt!==undefined && cmd.expiresAt<=Date.now())throw new Error("The review command expired");
      if(!matchesCommand(result,cmd))throw new Error("The review UI no longer matches this command");
      const appliedState={...result,studySetID:scope,requestID:cmd.requestID,applied:true};
      const accepted=await invoke<boolean>("acknowledge_review_ui",{expectedCommand:raw,appliedState});
      if(!accepted)throw new Error("Review command was replaced before acknowledgement");
    }
    return {activeReviewDeckID:scope,review:result};
  };
  useLiveCommands(req=>{
    if(req.command!=="workspace.reload")return undefined;
    if(Object.keys(req.args).length || (req.studySetID && req.studySetID!==current.current.study))throw new Error("Unexpected review reload context");
    return refresh(req);
  });
  useEffect(()=>{
    alive.current=true;
    const reload=()=>{const expected=serial.current+1;void refresh().catch(reason=>{
      if(alive.current&&serial.current===expected&&!current.current.blocked())current.current.error(String(reason));
    });};
    reload();
    window.addEventListener("aexus-workspace-reload",reload);
    return()=>{alive.current=false;serial.current++;window.removeEventListener("aexus-workspace-reload",reload);};
  },[epoch,owner.study]);
}
