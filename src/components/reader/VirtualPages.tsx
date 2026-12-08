import { useEffect,useRef,useState } from "react";
import { ChevronDown,ChevronUp,Files,Plus,Trash2,X } from "lucide-react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument } from "../../types/aexus";
import {dropOccurrences,existingOccurrences,selectedPages,sourceSelection,stepOccurrences,type OrganizerMode,type SourcePageSelection} from "./virtualPageOrder";
import "./VirtualPages.css";

interface PageInfo {occurrenceID:string|null;canInheritSourceNotes:boolean}
interface Props {doc:AexusDocument;page:number;mode:OrganizerMode;study:string;selection?:SourcePageSelection;close:()=>void;
  beforeSave:()=>Promise<boolean>;onSaved:(updated:AexusDocument,open:boolean)=>Promise<void>;onPending:(dirty:boolean)=>void}

export function VirtualPages({doc,page,mode,study,selection,close,beforeSave,onSaved,onPending}:Props){
  const t=useText(),documents=useAexusStore(s=>s.documents),route=useRef(useAexusStore.getState().route);
  const pdfs=documents.filter(d=>!d.isTrashed&&d.format==="pdf"&&d.pageCount>0).sort((a,b)=>a.title.localeCompare(b.title));
  const [initial]=useState(()=>existingOccurrences(doc)),[title,setTitle]=useState(t("重组文档","Reorganized document"));
  const [rows,setRows]=useState(()=>mode==="edit"?initial:selection?selectedPages(selection.documentID,selection.firstPage,selection.lastPage,selection.kind,selection.excerptIDs):[]);
  const [sourceId,setSourceId]=useState(selection?.documentID??doc.id),[start,setStart]=useState(String(page+1)),[end,setEnd]=useState("");
  const [policy,setPolicy]=useState<"pages"|"contents">("pages"),[selected,select]=useState<Set<string>>(new Set());
  const [available,setAvailable]=useState<Set<string>>(new Set()),[error,setError]=useState(""),[saving,setSaving]=useState(false);
  const alive=useRef(false),lock=useRef(false),drag=useRef<Set<string>|null>(null),previous=useRef<string|null>(null);
  const [published,setPublished]=useState<{doc:AexusDocument;recovery:boolean}|null>(null);
  const frozen=saving||!!published;
  const source=pdfs.find(d=>d.id===sourceId),ifOrder=initial.map(p=>p.id),scope=study?{studyset:study}:{};
  const changed=mode==="edit"?rows.map(p=>p.id).join("|")!==ifOrder.join("|"):Boolean(rows.length);
  const dirty=(!published&&changed)||saving;
  useEffect(()=>{onPending(dirty);return()=>onPending(false);},[dirty,onPending]);
  function sameRoute(){return alive.current&&route.current===useAexusStore.getState().route;}
  async function recoveryList(){
    const data=await api.reorganizeDocument<PageInfo[]>("list",doc.id,scope);
    if(sameRoute())setAvailable(new Set(data.filter(x=>x.canInheritSourceNotes&&x.occurrenceID).map(x=>x.occurrenceID!)));
  }
  useEffect(()=>{
    alive.current=true;
    if(mode==="edit")void recoveryList().catch(e=>{if(alive.current)setError(String(e));});
    return()=>{alive.current=false;};
  },[mode,doc.id,study]);
  function add(all=false){
    if(!source||lock.current||published)return;
    const first=all?1:Number(start),last=all?source.pageCount:end.trim()?Number(end):first;
    if(!Number.isInteger(first)||!Number.isInteger(last)||first<1||last<first||last>source.pageCount){setError(t("页码范围超出来源文档","Page range is outside the source document"));return;}
    if(rows.length+last-first+1>65535){setError(t("清单最多可含 65535 页","A document can contain at most 65535 pages"));return;}
    setRows(old=>[...old,...selectedPages(source.id,first-1,last-1,policy)]);setStart(String(Math.min(source.pageCount,last+1)));setEnd("");setError("");
  }
  const group=(id:string)=>selected.has(id)?selected:new Set([id]);
  function remove(ids:Set<string>){setRows(old=>old.filter(p=>!ids.has(p.id)));select(prev=>new Set([...prev].filter(id=>!ids.has(id))));}
  function choose(id:string,multi:boolean,range:boolean){
    if(range&&previous.current){const a=rows.findIndex(p=>p.id===previous.current),b=rows.findIndex(p=>p.id===id);
      if(a>=0&&b>=0){const ids=rows.slice(Math.min(a,b),Math.max(a,b)+1).map(p=>p.id);select(new Set(multi?[...selected,...ids]:ids));return;}}
    previous.current=id;if(!multi){select(new Set([id]));return;}
    select(old=>{const next=new Set(old);if(next.has(id))next.delete(id);else next.add(id);return next;});
  }
  function acceptSource(e:React.DragEvent){
    if(frozen||!e.dataTransfer.types.includes("application/x-aexus-pdf-page"))return;
    e.preventDefault();try{const {documentID,pageIndex}=JSON.parse(e.dataTransfer.getData("application/x-aexus-pdf-page"));const source=pdfs.find(d=>d.id===documentID);if(!source||!Number.isInteger(pageIndex)||pageIndex<0||pageIndex>=source.pageCount)throw new Error(t("来源页已不可用","Source page unavailable"));if(rows.length===65535)throw new Error(t("已达书页数上限","Page limit reached"));setRows(old=>[...old,...selectedPages(source.id,pageIndex,pageIndex,policy)]);setError("");}catch(reason){setError(String(reason));}
  }
  const recoverable=[...selected].filter(id=>available.has(id)&&rows.some(p=>p.id===id));
  async function finish(result:AexusDocument,recover:boolean){
    if(!sameRoute()){await useAexusStore.getState().refreshLibrary();return;}
    await onSaved(result,!recover);
    if(recover&&sameRoute()){await recoveryList();setPublished(null);}else if(sameRoute())close();
  }
  async function save(recover=false){
    if(lock.current||!sameRoute()||!rows.length||recover&&!recoverable.length)return;
    lock.current=true;setSaving(true);setError("");
    try{
      if(published){await finish(published.doc,published.recovery);return;}
      if(!await beforeSave())return;
      if(!sameRoute())throw new Error(t("请在当前文档重新打开书页清单","Reopen the organizer in the current document"));
      let action:string, options:Record<string,unknown>={...scope},target:string|null=doc.id;
      if(recover){action="inherit";options={...options,ifOrder,occurrences:recoverable,kind:"contents"};}
      else if(mode!=="edit"){
        action=mode;if(action==="create"){target=null;options.title=title.trim()||t("重组文档","Reorganized document");if(doc.folderID)options.folder=doc.folderID;}
        else if(doc.virtualPDF)options.ifOrder=ifOrder;
        options.selections=rows.map(sourceSelection);
      }else{
        const order=rows.map(r=>r.id),kept=new Set(order),remaining=ifOrder.filter(id=>kept.has(id)),onlyOriginal=rows.every(r=>r.original);
        options.ifOrder=ifOrder;
        if(onlyOriginal&&order.length===initial.length){action="reorder";options.order=order;}
        else if(onlyOriginal&&order.every((id,i)=>id===remaining[i])){action="remove";options.occurrences=ifOrder.filter(id=>!kept.has(id));}
        else{action="edit";options.entries=rows.map(r=>r.original?{occurrenceID:r.id}:{selection:sourceSelection(r)});}
      }
      const result=await api.reorganizeDocument<AexusDocument>(action,target,options);
      if(!result?.id||!result.virtualPDF?.pages.length)throw new Error(t("服务未返回已保存的书页","The service did not return a saved layout"));
      if(alive.current)setPublished({doc:result,recovery:recover});
      await finish(result,recover);
    }catch(e){if(sameRoute())setError(String(e));}
    finally{lock.current=false;if(alive.current)setSaving(false);}
  }
  const heading=mode==="create"?t("重组为新文档","Create a reorganized document"):mode==="append"?t("追加书页","Append pages"):t("重组书页","Organize pages");
  return <section className="ar-reader-pop ar-virtual-pages" aria-modal="true" role="dialog" aria-label={heading} data-mode={mode} onDrop={acceptSource} onDragOver={e=>{if(!frozen&&e.dataTransfer.types.includes("application/x-aexus-pdf-page"))e.preventDefault();}}
    onKeyDown={e=>{if(e.nativeEvent.isComposing||e.keyCode===229)return;
      if(e.key==="Escape"){e.stopPropagation();e.preventDefault();if(!lock.current)close();return;}
      if((e.metaKey||e.ctrlKey)&&e.altKey&&!frozen){
        if(e.key==="ArrowUp"||e.key==="ArrowDown"){e.preventDefault();setRows(old=>stepOccurrences(old,selected,e.key==="ArrowUp"?-1:1));}
        if(e.key.toLowerCase()==="r"&&recoverable.length){e.preventDefault();void save(true);}
      }}}>
    <div className="ar-pop-head"><strong>{heading}</strong><button type="button" aria-label={t("关闭","Close")} disabled={saving} onClick={close}><X size={15}/></button></div>
    {mode==="create"?<input autoFocus data-control-id="virtualPDF.title" aria-label={t("文档名称","Document title")} value={title} disabled={frozen} onChange={e=>setTitle(e.target.value)}/>:<strong>{doc.title}</strong>}
    <form aria-label={t("来源页范围","Source page range")} onSubmit={e=>{e.preventDefault();add();}}>
      <select data-control-id="virtualPDF.source" aria-label={t("来源","Source")} disabled={frozen} value={sourceId} onChange={e=>{setSourceId(e.target.value);setStart("1");setEnd("");}}>
        {pdfs.map(d=><option key={d.id} value={d.id}>{d.title}</option>)}</select>
      <input data-control-id="virtualPDF.start" className="ar-virtual-index" type="number" required min={1} max={source?.pageCount??1} value={start} disabled={frozen} aria-label={t("起始页","First page")} onChange={e=>setStart(e.target.value)}/>
      <input data-control-id="virtualPDF.end" className="ar-virtual-index" type="number" min={Number(start)||1} max={source?.pageCount??1} value={end} disabled={frozen} placeholder={t("结束页","End")} aria-label={t("结束页","Last page")} onChange={e=>setEnd(e.target.value)}/>
      <button data-control-id="virtualPDF.add" disabled={frozen||!source}><Plus size={13}/>{t("加入","Add page")}</button>
      <button type="button" disabled={frozen||!source} onClick={()=>add(true)}>{t("加入全篇","Add all")}</button>
    </form>
    <label><input type="checkbox" checked={policy==="contents"} disabled={frozen} onChange={e=>setPolicy(e.target.checked?"contents":"pages")}/>{t("加入书页时继承来源笔记与摘录","Include source notes and excerpts when adding pages")}</label>
    {!rows.length?<div className="ar-virtual-empty"><Files size={25}/><strong>{t("选择 PDF 书页","Select PDF pages")}</strong><span>{t("选择来源文件并加入页码范围","Choose a source and add a page range")}</span></div>:
    <ol className="ar-virtual-order" data-control-id="virtualPDF.order" aria-label={t("书页顺序","Page order")}>
      {rows.map((p,i)=><li key={p.id} className={selected.has(p.id)?"is-selected":""} data-occurrence={p.id} draggable={!frozen}
        onDragStart={e=>{drag.current=group(p.id);e.dataTransfer.setData("application/x-aexus-occurrences",JSON.stringify([...drag.current]));e.dataTransfer.effectAllowed="move";}}
        onDragEnd={()=>{drag.current=null;}} onDragOver={e=>{if(drag.current&&!frozen)e.preventDefault();}} onDrop={e=>{if(!drag.current||frozen)return;e.preventDefault();const ids=drag.current;drag.current=null;setRows(old=>dropOccurrences(old,ids,p.id));}}>
        <button type="button" aria-pressed={selected.has(p.id)} disabled={saving} data-control-id={"virtualPDF.page."+(i+1)} onClick={e=>choose(p.id,e.metaKey||e.ctrlKey,e.shiftKey)}>
          <small>{i+1}</small><span>{pdfs.find(d=>d.id===p.sourceId)?.title??t("来源不可用","Source unavailable")}</span>
          {available.has(p.id)&&<em>{t("可补入来源","Source notes available")}</em>}<small>{t("原页 ","Source p. ")}{p.sourcePage+1}</small></button>
        <button title={t("上移","Move up")} disabled={frozen||i===0} onClick={()=>setRows(old=>stepOccurrences(old,group(p.id),-1))}><ChevronUp size={13}/></button>
        <button title={t("下移","Move down")} disabled={frozen||i===rows.length-1} onClick={()=>setRows(old=>stepOccurrences(old,group(p.id),1))}><ChevronDown size={13}/></button>
        <button title={t("移除","Remove")} disabled={frozen} onClick={()=>remove(new Set([p.id]))}><Trash2 size={13}/></button></li>)}
    </ol>}
    {error&&<div role="alert" className="ar-organizer-error">{error}</div>}
    {mode==="edit"&&available.size>0&&<button type="button" data-control-id="virtualPDF.recoverSourceNotes" disabled={saving||!recoverable.length} onClick={()=>void save(true)}>{t("补入来源摘录与批注","Recover source excerpts and annotations")}</button>}
    <footer><span>{rows.length}{t(" 页"," pages")}</span>{selected.size>1&&<button disabled={frozen} onClick={()=>remove(selected)}>{t("移除所选","Remove selected")}</button>}
      <button type="button" disabled={saving} onClick={close}>{t("取消","Cancel")}</button><button data-control-id="virtualPDF.save" type="button" disabled={saving||!published&&(!rows.length||mode==="edit"&&!changed)} onClick={()=>void save()}>
        {saving?t("正在保存…","Saving…"):published?t("重新载入已保存文档","Reload saved document"):mode==="create"?t("创建并打开","Create and open"):mode==="append"?t("追加并打开","Append and open"):t("保存页序","Save page order")}</button></footer>
  </section>;
}
