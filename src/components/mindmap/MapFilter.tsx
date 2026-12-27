import { useContext, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { Circle, CircleCheck } from "lucide-react";
import { isStudyCard } from "../study/StudyCardModel";
import { api } from "../../api/tauri";
import { HIGHLIGHT_PALETTE } from "../../types/aexus";
import type { Excerpt, Sheet, Topic } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { StandaloneOwnerContext } from "../../store/standaloneOwner";
import "./GraphSurface.css";

interface Criteria {
  tags:string[];
  documents:string[];
  colors:number[];
  withComments:boolean;
  withCloze:boolean;
}
const empty:Criteria={tags:[],documents:[],colors:[],withComments:false,withCloze:false};
const names=["Light Yellow","Light Green","Light Blue","Light Pink","Bright Yellow","Bright Green","Bright Cyan","Coral Red","Amber Orange","Forest Green","Royal Blue","Crimson Red","Ivory White","Light Gray","Slate Gray","Light Purple"];
const normTag=(t:string)=>t.trim().replace(/^#/,"").trim();
const key=(s:string)=>s.toLowerCase();
const objects=(v:unknown):Record<string,unknown>[]=>(Array.isArray(v)?v:[]).filter((x):x is Record<string,unknown>=>!!x&&typeof x==="object");
const asStrings=(v:unknown):string[]=>Array.isArray(v)?v.filter((x):x is string=>typeof x==="string" && !!x):[];

function collect(sheet?:Sheet) {
  const visible:Topic[]=[],all:Topic[]=[];
  const stack=(sheet?[sheet.root,...sheet.floating]:[]).map(topic=>({topic,shown:true})),seen=new Set<string>();
  while(stack.length){
    const {topic,shown}=stack.pop()!;
    if(seen.has(topic.id))continue;
    seen.add(topic.id);all.push(topic);if(shown)visible.push(topic);
    for(const child of topic.children)stack.push({topic:child,shown:shown&&!topic.collapsed});
  }
  return {all,visible};
}
export function excerptIndex(excerpts:Excerpt[]) {
  const byId=new Map<string,Excerpt>(),byNode=new Map<string,Excerpt[]>();
  for(const ex of excerpts){
    byId.set(key(ex.id),ex);
    if(!ex.linkedNodeID)continue;
    const id=key(ex.linkedNodeID),prev=byNode.get(id);
    if(prev)prev.push(ex);else byNode.set(id,[ex]);
  }
  return {byId,byNode};
}
export function matches(n:Topic,c:Criteria,excerpts:ReturnType<typeof excerptIndex>){
  if(c.tags.length&&!n.labels.some(l=>c.tags.includes(normTag(l))))return false;
  const ext=n.extras??{};
  const details=typeof ext["aexus.margin.nodeDetails"]==="object"&&ext["aexus.margin.nodeDetails"]!==null?ext["aexus.margin.nodeDetails"] as Record<string,unknown>:{};
  if(c.withComments&&!objects(details.comments).length&&!objects(ext.comments).length)return false;
  if(!c.colors.length&&!c.documents.length&&!c.withCloze)return true;
  const refs=objects(ext.aexusSources);
  const ordered=[...asStrings(ext["aexus.margin.excerptIDs"]),ext.aexusExcerptID,ext.excerptID,...refs.map(v=>v.excerptID)].filter((id):id is string=>typeof id==="string");
  const sources=ordered.map(id=>excerpts.byId.get(key(id))).filter((v):v is Excerpt=>!!v);
  for(const alias of [n.id,n.foreignID,ext["aexus.margin.legacyNodeID"]]){
    if(typeof alias==="string")sources.push(...(excerpts.byNode.get(key(alias))??[]));
  }
  const primary=sources[0];
  if(c.colors.length){
    const fill=n.style.fill?.toUpperCase();
    const indexed=HIGHLIGHT_PALETTE.find(sw=>sw.base===fill||sw.cardHeader===fill)?.index;
    const color=indexed??primary?.colorIndex??Number(ext.aexusColorIndex??ext.colorIndex??refs[0]?.colorIndex??0);
    if(!c.colors.includes(color))return false;
  }
  if(c.documents.length){
    const docs=[ext.aexusDocumentID,ext.documentID,details.documentID,...sources.map(s=>s.documentID),...refs.map(s=>s.documentID)];
    if(!docs.some(id=>typeof id==="string"&&c.documents.includes(key(id))))return false;
  }
  return !c.withCloze || /\{\{c/i.test(n.title+"\n"+n.notes+"\n"+(primary?.text??"")) || !!primary?.clozeSpans?.length;
}

function hasConditions(criteria:Criteria) {
  return Boolean(criteria.tags.length||criteria.documents.length||criteria.colors.length||criteria.withCloze||criteria.withComments);
}

export function useMapFilter(sheet:Sheet|undefined,studySetId:string|undefined,open:boolean,onActivate?:()=>void) {
  const [criteria,updateCriteria]=useState<Criteria>(empty),[enabled,updateEnabled]=useState(false);
  function setEnabled(next:boolean) {
    if(next&&hasConditions(criteria))onActivate?.();
    updateEnabled(next);
  }
  function setCriteria(next:Criteria|((previous:Criteria)=>Criteria)) {
    const updated=typeof next==="function"?next(criteria):next;
    if(hasConditions(updated))onActivate?.();
    updateCriteria(updated);updateEnabled(true);
  }
  const reset=()=>{updateCriteria(empty);setEnabled(false);};
  const [snapshot,setSnapshot]=useState<{study?:string;excerpts:Excerpt[]}>({excerpts:[]});
  const [loading,setLoading]=useState(false),[error,setError]=useState(""),[revision,retry]=useState(0);
  const docs=useAexusStore(s=>s.documents),sets=useAexusStore(s=>s.studySets);
  const hasCriteria=hasConditions(criteria);
  const active=enabled&&hasCriteria;
  const fetchSources=!!studySetId&&(open||active);
  useEffect(()=>{updateCriteria(empty);setEnabled(false);setError("");},[studySetId]);
  useEffect(()=>{
    if(!fetchSources){setLoading(false);return;}
    let current=true;setLoading(true);setError("");
    api.listExcerpts(studySetId).then(excerpts=>{if(current)setSnapshot({study:studySetId,excerpts});})
      .catch(e=>{if(current)setError(String(e));}).finally(()=>{if(current)setLoading(false);});
    return ()=>{current=false;};
  },[studySetId,fetchSources,sheet,revision]);
  const index=useMemo(()=>excerptIndex(snapshot.study===studySetId?snapshot.excerpts:[]),[snapshot,studySetId]);
  const matchesTopic=(topic:Topic)=>matches(topic,criteria,index);
  const disable=()=>setEnabled(false);
  function disableForEditing(topicID:string,latestSheet:Sheet):boolean {
    if(!active||topicID===latestSheet.root.id)return false;
    const topic=collect(latestSheet).all.find(candidate=>candidate.id===topicID);
    if(!topic)return false;
    // Native displayedSheet retains ancestors of matching descendants as well as matches themselves.
    const pending=[topic],seen=new Set<string>();
    while(pending.length){
      const candidate=pending.pop();if(!candidate||seen.has(candidate.id))continue;
      seen.add(candidate.id);if(matchesTopic(candidate))return false;
      pending.push(...candidate.children);
    }
    disable();return true;
  }
  const {all,visible}=useMemo(()=>collect(sheet),[sheet]);
  const tags=useMemo(()=>{
    if(!open)return [];
    const totals=new Map<string,number>();
    for(const t of all)for(const tag of new Set(t.labels.map(normTag).filter(Boolean)))totals.set(tag,(totals.get(tag)??0)+1);
    return [...totals].sort(([a,ac],[b,bc])=>bc-ac||a.localeCompare(b,undefined,{numeric:true}));
  },[all,open]);
  const {ids,count}=useMemo(()=>{
    if(!active||!sheet){
      const container=studySetId&&sheet&&!isStudyCard(sheet.root,sheet);
      return {ids:null,count:visible.length-(container?1:0)};
    }
    let count=0;
    const retained=new Set<string>([sheet.root.id]);
    // Reverse preorder keeps every matching topic and its ancestors, including collapsed branches.
    for(let position=all.length-1;position>=0;position--){
      const topic=all[position];
      const hit=matches(topic,criteria,index);
      if(hit&&(!studySetId||isStudyCard(topic,sheet)))count++;
      if(hit||topic.children.some(child=>retained.has(child.id)))retained.add(topic.id);
    }
    return {ids:retained,count};
  },[active,sheet,all,visible,criteria,index,studySetId]);
  const mounted=useMemo(()=>{
    if(!open)return [];
    const set=sets.find(s=>s.id===studySetId);
    const linked=new Set((set?.documentIDs??[]).map(key));
    if(!studySetId){
      for(const n of all){
        const ext=n.extras??{},details=ext["aexus.margin.nodeDetails"];
        if(typeof details==="object"&&details&&"documentID" in details&&typeof details.documentID==="string")linked.add(key(details.documentID));
        for(const id of [ext.aexusDocumentID,ext.documentID,...objects(ext.aexusSources).map(s=>s.documentID)])if(typeof id==="string")linked.add(key(id));
      }
    }
    const byID=new Map(docs.filter(d=>linked.has(key(d.id))&&!d.isTrashed).map(d=>[key(d.id),d]));
    return Array.from(linked).flatMap(id=>byID.get(id)??[]);
  },[sets,docs,studySetId,all,open]);
  return {criteria,setCriteria,enabled,setEnabled,hasCriteria,active,ids,tags,mounted,count,loading,error,retry:()=>retry(v=>v+1),reset,disable,matchesTopic,disableForEditing};
}
type Filter=ReturnType<typeof useMapFilter>;
export function MapFilter({filter:f,onClose,studyScene=false}:{filter:Filter;onClose:()=>void;studyScene?:boolean}){
  const tr=useText(),ref=useRef<HTMLDivElement>(null),scope=useContext(StandaloneOwnerContext);
  const done=useRef(onClose);done.current=onClose;
  useLayoutEffect(()=>{
    const el=ref.current,host=el?.offsetParent;
    const button=el?.closest(".mm-workspace")?.querySelector(".mm-excerpt-picker");
    if(!studyScene||!el||!host||!button)return;
    const place=()=>{
      const anchor=button.getBoundingClientRect(),area=host.getBoundingClientRect();
      el.style.left=Math.max(8,Math.min(area.width-el.offsetWidth-8,anchor.left+anchor.width/2-area.left-el.offsetWidth/2))+"px";
    };
    place();
    const observer=new ResizeObserver(place);observer.observe(host);
    return ()=>observer.disconnect();
  },[studyScene]);
  useEffect(()=>{
    const previous=document.activeElement instanceof HTMLElement?document.activeElement:null;
    if(scope?.active()!==false)ref.current?.focus({preventScroll:true});
    const outside=(e:globalThis.PointerEvent)=>{
      if(scope?.active()!==false&&e.target instanceof Element&&!ref.current?.contains(e.target)&&!e.target.closest('[aria-controls="map-filter-panel"]'))done.current();
    };
    document.addEventListener("pointerdown",outside,true);
    return ()=>{document.removeEventListener("pointerdown",outside,true);if(scope?.active()!==false&&previous?.isConnected&&document.activeElement===document.body)previous.focus({preventScroll:true});};
  },[scope]);
  function toggle(field:"tags"|"documents",value:string){
    f.setCriteria(v=>({...v,[field]:v[field].includes(value)?v[field].filter(key=>key!==value):[...v[field],value]}));
  }
  function row(title:string,checked:boolean,action:()=>void,count?:number,color?:string,rowKey=title){
    return <button key={rowKey} className="gs-filter-row" type="button" role="checkbox" aria-checked={checked} onClick={action}>
      {checked?<CircleCheck size={16} aria-hidden="true"/>:<Circle size={16} aria-hidden="true"/>}
      {color&&<i aria-hidden="true" style={{backgroundColor:color}}/>}<span>{title}</span>{count!=null&&<small>{count}</small>}
    </button>;
  }
  return <div ref={ref} id="map-filter-panel" data-map-study-scene={studyScene?"mindmap-filter-panel":undefined} aria-busy={f.loading} role="dialog" tabIndex={-1} aria-label={tr("筛选","Filters")} className="gs-filter"
    onKeyDown={e=>{if(e.key==="Escape"&&!e.nativeEvent.isComposing&&e.nativeEvent.keyCode!==229){e.preventDefault();e.stopPropagation();onClose();}}}>
    <header><strong>{tr("筛选","Filters")}</strong><button type="button" onClick={f.reset} disabled={!f.hasCriteria}>{tr("重置","Reset")}</button></header>
    <div className="gs-filter-body">
      {studyScene&&f.hasCriteria&&row(tr("仅显示匹配摘录的主题","Show only topics matching excerpts"),f.enabled,()=>f.setEnabled(!f.enabled))}
      <h4>{tr("标签","Tags")}</h4>
      {f.tags.length?f.tags.map(([tag,count])=>row("#"+tag,f.criteria.tags.includes(tag),()=>toggle("tags",tag),count)):<p>{tr("暂无标签","No tags")}</p>}
      <h4>{tr("文档","Documents")}</h4>
      {f.mounted.length?f.mounted.map(d=>row(d.title,f.criteria.documents.includes(key(d.id)),()=>toggle("documents",key(d.id)),undefined,undefined,d.id)):<p>{tr("暂无来源文档","No source documents")}</p>}
      <h4>{tr("颜色","Colors")}</h4>
      {HIGHLIGHT_PALETTE.map(s=>row(tr(s.name,names[s.index]),f.criteria.colors.includes(s.index),()=>f.setCriteria(v=>({...v,colors:v.colors.includes(s.index)?v.colors.filter(x=>x!==s.index):[...v.colors,s.index]})),undefined,s.base))}
      <h4>{tr("内容","Content")}</h4>
      {row(tr("含批注评论","With comments"),f.criteria.withComments,()=>f.setCriteria(v=>({...v,withComments:!v.withComments})))}
      {row(tr("含重点填空","With cloze deletions"),f.criteria.withCloze,()=>f.setCriteria(v=>({...v,withCloze:!v.withCloze})))}
      {f.error&&<p role="alert">{f.error} <button type="button" onClick={f.retry}>{tr("重试","Retry")}</button></p>}
    </div>
    <footer><span role="status">{f.loading?tr("正在读取来源…","Loading sources…"):f.count+" "+tr("张卡片","cards")}</span><button type="button" onClick={onClose}>{tr("完成","Done")}</button></footer>
  </div>;
}
