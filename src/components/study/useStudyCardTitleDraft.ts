import { useLayoutEffect, useRef, useState, type RefObject } from "react";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import type { StudyCardTitleOptions, StudyCardTitleReceipt, StudyCardTitleSession, StudyCardTitleSource } from "../mindmap/StudyCardTitleEdit";
import { editText, keepRichDraft, richDraft } from "./StudyCardModel";

export type BeginCardTitleEdit=(source:StudyCardTitleSource,options:StudyCardTitleOptions)=>Promise<StudyCardTitleSession>;
interface Props {
  source: StudyCardTitleSource|null;
  draftKey: string;
  db: string|null;
  host: RefObject<HTMLElement|null>;
  begin?: BeginCardTitleEdit;
}
interface Owner {
  key: string;
  db: string|null;
  source: StudyCardTitleSource|null;
  element: HTMLElement|null;
  disposed: boolean;
  halted: boolean;
  composing: boolean;
  desired: string;
  intent: number;
  pending: number;
  active: Segment|null;
  segments: Set<Segment>;
}
interface Segment {
  owner: Owner;
  abort: AbortController;
  ready: Promise<StudyCardTitleSession>;
  service?: StudyCardTitleSession;
  lastIntent: string;
  lastQueuedIntent: number|null;
  closing: boolean;
  settled: boolean;
  cancelled: boolean;
  finishing?: Promise<boolean>;
}

/** Window drafts and input lifetime stay separate from the workbook's storage/history queue. */
export function useStudyCardTitleDraft({source,draftKey,db,host,begin}:Props) {
  const t=useText(),latest=useRef({source,begin}),current=useRef<Owner|null>(null);
  const [,redraw]=useState(0),[pending,setPending]=useState(false),[error,setError]=useState("");
  const scope=JSON.stringify([db,source?.studySetID,source?.sheetID,source?.topicID,draftKey]);
  useLayoutEffect(()=>{latest.current={source,begin};});
  useLayoutEffect(()=>{
    const owner:Owner={key:draftKey,db,source,element:host.current,disposed:false,halted:false,composing:false,
      desired:richDraft(draftKey).title?.text??source?.expectedTitle??"",intent:0,pending:0,active:null,segments:new Set()};
    current.current=owner;setPending(false);setError("");
    return()=>{
      owner.disposed=true;
      for(const segment of owner.segments){segment.cancelled=true;segment.abort.abort();segment.service?.dispose();}
      if(current.current===owner)current.current=null;
    };
  },[scope,host]);

  function owns(owner:Owner) {
    const state=useAexusStore.getState(),actual=latest.current.source,origin=owner.source;
    return current.current===owner&&!owner.disposed&&!!origin&&!!actual&&state.dbPath===owner.db&&
      state.route.kind==="study"&&state.route.studySetId===origin.studySetID&&
      actual.studySetID===origin.studySetID&&actual.sheetID===origin.sheetID&&actual.topicID===origin.topicID&&
      host.current===owner.element&&!!owner.element?.isConnected&&
      owner.element.dataset.studyId===origin.studySetID&&owner.element.dataset.nodeId===origin.topicID;
  }
  function count(owner:Owner,delta:number) {
    owner.pending=Math.max(0,owner.pending+delta);
    if(owns(owner))setPending(owner.pending>0);
  }
  function stop(owner:Owner,message:string) {
    if(owner.halted)return;
    owner.halted=true;
    if(owns(owner))setError(message);
  }
  function failed(owner:Owner,reason:unknown) {
    stop(owner,t("标题提交未完成确认，草稿已保留：","The title write was not confirmed. Your draft is retained: ")+String(reason));
  }
  function accept(segment:Segment,receipt:StudyCardTitleReceipt,intent:number) {
    const owner=segment.owner;
    if(segment.cancelled)return false;
    if(!receipt.committed){
      stop(owner,t("标题来源已更改，草稿已保留。请核对当前卡片。","The title source changed. Your draft is retained; review the current card."));
      return false;
    }
    if(!receipt.adopted){
      stop(owner,t("标题已保存，但当前编辑器已更改。草稿已保留，请核对已保存版本。","The title was saved, but this editor changed. Your draft is retained; review the saved version."));
      return false;
    }
    if(!owns(owner)||segment.cancelled)return false;
    // Matching text alone is insufficient: A -> B -> A -> B has two distinct B intents.
    const draft=richDraft(owner.key),isLatest=intent===owner.intent&&receipt.title===owner.desired;
    keepRichDraft(owner.key,{...draft,title:isLatest?undefined:{base:receipt.title,text:owner.desired}});
    redraw(value=>value+1);
    return true;
  }
  function finishSegment(segment:Segment):Promise<boolean> {
    if(segment.finishing)return segment.finishing;
    segment.closing=true;count(segment.owner,1);
    const intent=segment.lastQueuedIntent??segment.owner.intent;
    const finished=segment.ready.then(service=>service.finish()).then(receipt=>accept(segment,receipt,intent))
      .catch(reason=>{if(!segment.cancelled)failed(segment.owner,reason);return false;})
      .finally(()=>{segment.settled=true;count(segment.owner,-1);segment.owner.segments.delete(segment);});
    segment.finishing=finished;
    return finished;
  }
  function ensure(owner:Owner):Segment|null {
    if(!owns(owner)||owner.halted)return null;
    const running=owner.active;
    if(running&&!running.closing)return running;
    const factory=latest.current.begin,actual=latest.current.source;
    if(!factory||!actual)return null;
    const predecessor=running&&!running.settled?running:null,draft=richDraft(owner.key);
    const expected=predecessor?.lastIntent??actual.expectedTitle;
    if(!predecessor&&draft.title&&draft.title.base!==expected&&draft.title.text!==expected){
      stop(owner,t("标题在别处已修改。保留的草稿尚未覆盖它。","The title changed elsewhere. Your retained draft has not overwritten it."));
      return null;
    }
    const captured={...actual,expectedTitle:expected},abort=new AbortController();
    const options:StudyCardTitleOptions={signal:abort.signal,ownsSource:()=>owns(owner)};
    let prepared:Promise<StudyCardTitleSession>;
    try{
      prepared=predecessor?finishSegment(predecessor).then(saved=>{
        if(!saved||!owns(owner)||owner.halted)throw new Error("The preceding title edit did not finish");
        return factory(captured,options);
      }):factory(captured,options);
    }catch(reason){prepared=Promise.reject(reason);}
    const segment:Segment={owner,abort,ready:prepared,lastIntent:expected,lastQueuedIntent:null,closing:false,settled:false,cancelled:false};
    owner.active=segment;owner.segments.add(segment);count(owner,1);
    segment.ready=prepared.then(service=>{
      segment.service=service;
      if(!owns(owner)||segment.cancelled){service.dispose();throw new Error("The card editor closed or changed");}
      return service;
    }).catch(reason=>{if(!segment.cancelled)failed(owner,reason);throw reason;}).finally(()=>count(owner,-1));
    void segment.ready.catch(()=>undefined);
    return segment;
  }
  function queue(segment:Segment,value:string,requestedAt=performance.now()) {
    const intent=segment.owner.intent;
    if(segment.closing||segment.owner.halted||segment.lastIntent===value&&segment.lastQueuedIntent===intent)return;
    const expected=segment.lastIntent;segment.lastIntent=value;segment.lastQueuedIntent=intent;
    count(segment.owner,1);
    void segment.ready.then(service=>service.update(expected,value,requestedAt)).then(receipt=>accept(segment,receipt,intent))
      .catch(reason=>{if(!segment.cancelled)failed(segment.owner,reason);}).finally(()=>count(segment.owner,-1));
  }
  function focus() {
    const owner=current.current;if(!owner||!owns(owner))return;
    if(!owner.active||owner.active.settled)owner.desired=richDraft(owner.key).title?.text??latest.current.source?.expectedTitle??"";
  }
  function change(value:string,composing=false) {
    const requestedAt=performance.now();
    const owner=current.current,actual=latest.current.source;
    if(!owner||!actual||!owns(owner))return;
    if(value!==owner.desired)owner.intent++;
    owner.desired=value;owner.composing=composing;
    if(!composing&&!owner.halted)setError("");
    const draft=richDraft(owner.key),hasIntent=!!draft.title||value!==actual.expectedTitle||
      !!owner.active&&owner.active.lastIntent!==value;
    // Keep A after A -> B -> A until the A receipt: B may already be stored when this view leaves.
    const title=latest.current.begin?(hasIntent?{base:draft.title?.base??actual.expectedTitle,text:value}:undefined)
      :editText(draft.title,actual.expectedTitle,value);
    keepRichDraft(owner.key,{...draft,title});
    redraw(version=>version+1);
    if(!latest.current.begin||!title&&(!owner.active||owner.active.settled))return;
    const segment=ensure(owner);
    if(segment&&!composing)queue(segment,value,requestedAt);
  }
  async function finish() {
    const owner=current.current;
    if(!owner||!owns(owner))return false;
    if(!latest.current.begin)return true;
    if(owner.composing){
      setError(t("请先完成标题输入法组合。草稿已保留。","Finish composing the title first. Your draft is retained."));
      return false;
    }
    if(owner.halted)return false;
    let segment=owner.active;
    if((!segment||segment.settled)&&!richDraft(owner.key).title)return true;
    if(!segment||segment.settled){
      segment=ensure(owner);
      if(!segment)return false;
    }
    if(!segment.closing)queue(segment,owner.desired);
    return finishSegment(segment);
  }
  function cancel() {
    const owner=current.current;if(!owner)return;
    for(const segment of owner.segments){segment.cancelled=true;segment.abort.abort();segment.service?.dispose();}
    owner.segments.clear();owner.active=null;owner.halted=false;owner.composing=false;
    owner.desired=latest.current.source?.expectedTitle??"";
    if(owns(owner)){setError("");setPending(false);}
  }
  return {change,focus,finish,cancel,pending,error};
}
