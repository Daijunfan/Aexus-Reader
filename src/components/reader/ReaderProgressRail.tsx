import { epubViewport } from "./epubPagination";
import { ReaderImmersiveLocator } from "./ReaderImmersiveLocator";
import { useEffect, useMemo, useRef, useState } from "react";
import type { RefObject } from "react";
import { Bookmark, ChevronLeft, ChevronRight } from "lucide-react";
import type { AexusDocument, ParsedEpub, TocItem } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { isSpreadPairMode, type useReadingProgress } from "./readerPaging";
import { useRangeDrag } from "./readerRangeDrag";
import { ReaderThumbnailImage } from "./ReaderThumbnailImage";
import type { ReaderDisplay, useReaderLiveControls } from "./readerLiveControls";
import { tocPageNumber, type ReaderTocState } from "./readerToc";

function jumpTarget(input:string,total:number){
  const raw=input.trim().replace(/％/g,"%");
  if(raw.endsWith("%")){
    const s=raw.slice(0,-1).trim(),n=Number(s);
    return s && /^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(s) && Number.isFinite(n)&&n>=0&&n<=100?{command:"seek" as const,value:String(n/100)}:null;
  }
  if(!/^[+-]?\d+$/.test(raw))return null;
  const value=Number(raw);
  return Number.isSafeInteger(value)?{command:"page" as const,value:String(Math.min(total,Math.max(1,value))-1)}:null;
}
function tocList(toc:TocItem[]){
  const flat:TocItem[]=[],stack=[...toc].reverse(),seen=new Set<string>();
  while(stack.length && flat.length<300){const item=stack.pop()!;if(seen.has(item.id))continue;seen.add(item.id);flat.push(item);stack.push(...(item.children??[]).slice().reverse());}
  return flat;
}
const clamp=(v:number)=>Math.max(0,Math.min(1,v));
export function ReaderProgressRail({doc,epub,toc:contents,page,count,display,continuousSpread=false,immersive=false,port,controls,progress:scroll,turn,go,reference,open,setOpen,onError}:{
  doc:AexusDocument;epub:ParsedEpub|null;toc:ReaderTocState;page:number;count:number;display:ReaderDisplay;continuousSpread?:boolean;immersive?:boolean;port:RefObject<HTMLDivElement|null>;
  progress:ReturnType<typeof useReadingProgress>;turn:(forward:boolean)=>void;go?:(page:number,fragment?:string)=>void;reference:boolean;
  controls:ReturnType<typeof useReaderLiveControls>;open:boolean;setOpen:(open:boolean)=>void;onError:(error:unknown)=>void
}){
  const t=useText(),footer=useRef<HTMLElement>(null),track=useRef<HTMLInputElement>(null);
  const [hover,setHover]=useState<number|null>(null);
  const markdown=doc.format==="markdown",current=markdown?scroll.index:page,totalPages=markdown?scroll.pages:count;
  const [input,setInput]=useState(String(current+1));
  const previousOpen=useRef(false);
  useEffect(()=>{if(open&&!previousOpen.current)setInput(String(current+1));previousOpen.current=open;},[open,current]);
  const chapters=epub?.chapters;
  const lengths=useMemo(()=>chapters?.map(c=>Math.max(1,c.plainText.length))??[],[chapters]);
  const prefix=useMemo(()=>{const values=[0];for(const n of lengths)values.push(values[values.length-1]+n);return values;},[lengths]);
  const total=prefix.at(-1)||1,book=doc.format==="epub";
  const pairedPdf=isSpreadPairMode({format:doc.format,mode:display,continuousSpread});
  const spreadCount=Math.ceil(count/2);
  const spreadSteps=Math.max(1,spreadCount-1);
  const maximum=scroll.reflow?1:pairedPdf?spreadSteps:Math.max(1,count-1);
  const enabled=scroll.reflow?(count>1||scroll.pages>1):pairedPdf?spreadCount>1:count>1;
  const {scrub,onPointerDown,onChange}=useRangeDrag(commit,maximum);
  const epubLocal=book && page>=count-1 && (!scroll.next || scroll.pages<=1) ? 1 : scroll.local;
  const fraction=markdown?scroll.local:book&&lengths.length?clamp(((prefix[page]??0)+epubLocal*(lengths[page]??1))/total):pairedPdf?(spreadCount<=1?1:clamp(Math.floor(page/2)/spreadSteps)):count<=1?1:page/Math.max(1,count-1);
  const preview=scrub??hover,shown=preview??fraction;
  function sectionAt(f:number){
    if(pairedPdf)return Math.min(count-1,Math.round(clamp(f)*spreadSteps)*2);
    if(!book||!lengths.length)return Math.round(f*Math.max(0,count-1));
    const index=prefix.findIndex((sum,i)=>i>0 && sum>f*total);return index<0?lengths.length-1:index-1;
  }
  const displayed=preview===null?page:sectionAt(shown),spreadStart=Math.floor(displayed/2)*2;
  const range=pairedPdf && spreadStart+1<count?(spreadStart+1)+"-"+(spreadStart+2):String(displayed+1);
  const bookRange=book&&preview===null
    ? (display==="spread"
      ? String(scroll.index+1)+(scroll.index+1<scroll.pages?"-"+(scroll.index+2):"")+" / "+scroll.pages
      : display==="single" && scroll.pages>1
        ? `${page+1}/${count} · P.${scroll.index+1}/${scroll.pages}`
        : null)
    : null;
  const textProgress=(f:number,index=Math.round(f*(scroll.pages-1)))=>(index+1)+" / "+scroll.pages+" · "+Math.round(f*100)+"%";
  const label=markdown?textProgress(shown,preview===null?scroll.index:undefined):(bookRange??(range+" / "+count))+(book?" · "+Math.round(shown*100)+"%":"");
  const toc=useMemo(()=>tocList(contents.items),[contents.items]);
  const previewTitle=preview===null||markdown?null:book?chapters?.[displayed]?.title:
    toc.filter(c=>c.pageIndex<=displayed && c.title.trim()).sort((a,b)=>b.pageIndex-a.pageIndex||b.level-a.level)[0]?.title;
  const sectionPercent=Math.round(100*clamp((shown*total-(prefix[displayed]??0))/(lengths[displayed]??1)));
  const bookmarks=doc.bookmarks.filter(p=>p>=0&&p<count).sort((a,b)=>a-b).slice(0,7);
  const start=Math.min(Math.max(0,page-2),Math.max(0,count-5)),nearby=Array.from({length:Math.min(5,count)},(_,i)=>start+i);
  const target=jumpTarget(input,totalPages);
  function submit(){
    if(!target)return;
    if(markdown && target.command==="page" && port.current){
      const view=epubViewport(port.current);
      send("seek",String(clamp(Number(target.value)*view.stride/Math.max(1,view.maximum))),true);
    }else send(target.command,target.value,true);
  }
  const dismiss=()=>{
    const trigger=footer.current?.querySelector<HTMLButtonElement>(".ar-page-counter"),viewport=port.current;
    setOpen(false);window.setTimeout(()=>{(trigger?.isConnected?trigger:viewport)?.focus({preventScroll:true});},0);
  };
  const send=(command:"page"|"seek",value:string,close=false)=>{
    if(close)dismiss();
    void controls.run(command,value).catch(onError);
  };
  function commit(f:number){
    setHover(null);
    if(scroll.reflow)send("seek",String(clamp(f)));
    else if(pairedPdf)send("page",String(Math.min(count-1,Math.round(clamp(f)*spreadSteps)*2)));
    else send("page",String(Math.round(clamp(f)*(count-1))));
  }
  const hoverPosition=()=>{
    const rail=footer.current?.getBoundingClientRect(),bar=track.current?.getBoundingClientRect();
    if(!rail||!bar)return undefined;
    return Math.max(Math.min(88,rail.width/2),Math.min(rail.width-88,bar.left-rail.left+clamp(shown)*bar.width));
  };
  const jumpDialog = open ? <form role="dialog" aria-label={t("跳转页码","Go to page")} data-toc-status={contents.status} className="ar-reader-pop ar-jump" onKeyDown={e=>{
      if(e.key==="Escape" && !e.nativeEvent.isComposing && e.nativeEvent.keyCode!==229){e.preventDefault();e.stopPropagation();dismiss();}
    }} onSubmit={e=>{e.preventDefault();submit();}}>
      <header className="ar-jump-heading"><strong>{book?t("章节与阅读进度","Chapter and reading progress"):t("跳转页码","Go to page")}</strong><small>{current+1} / {totalPages}</small></header>
      <div className="ar-jump-entry"><input autoFocus type="text" aria-label={t("页码、章节或百分比","Page, chapter, or percentage")} placeholder={"1–"+totalPages+t(" 或 50%"," or 50%")} value={input} onFocus={e=>e.target.select()} onChange={e=>setInput(e.target.value)}/>
        <button type="submit" disabled={!target}>{t("跳转","Go")}</button></div>
      <small>{markdown?label:book?t("输入章节编号，或用百分比定位全文。","Enter a chapter number or a percentage of the book."):t("输入实际页码，或用百分比定位文档。","Enter a page number or a percentage of the document.")}</small>
      {book&&chapters?.[page]&&<small>{chapters[page].title} · {scroll.index+1} / {scroll.pages} · {Math.round(fraction*100)}%</small>}
      <div className="ar-jump-turn"><button type="button" disabled={!scroll.canPrev} onClick={()=>turn(false)}><ChevronLeft size={12}/>{t("上一页","Previous page")}</button>
        <button type="button" disabled={!scroll.canNext} onClick={()=>turn(true)}>{t("下一页","Next page")}<ChevronRight size={12}/></button></div>
      <div className="ar-jump-thumbs">{nearby.map(i=><button type="button" key={i} aria-label={t("跳转至","Go to ")+(i+1)} aria-current={i===page?"page":undefined} onClick={()=>send("page",String(i),true)}>
        <ReaderThumbnailImage doc={doc} page={i}/><small>{i+1}</small></button>)}</div>
      {bookmarks.length>0&&<div className="ar-jump-marks"><Bookmark size={13}/>{bookmarks.map(i=><button key={i} type="button" onClick={()=>send("page",String(i),true)}>{i+1}</button>)}</div>}
      {(contents.status==="idle"||contents.status==="loading")&&<small role="status">{t("正在读取目录…","Loading contents…")}</small>}
      {contents.status==="error"&&<div role="alert"><small>{contents.error}</small><button type="button" onClick={contents.retry}>{t("重试目录","Retry contents")}</button></div>}
      {contents.status==="ready"&&!toc.length&&<small>{t("这份文档没有目录","This document has no table of contents")}</small>}
      {contents.status==="ready"&&toc.length>0&&<div className="ar-jump-chapters">{toc.map(c=><button type="button" key={c.id} aria-current={(contents.jumpToHeading?c.id===(contents.headingID??toc[0]?.id):c.pageIndex===page)?"page":undefined}
        style={{paddingInlineStart:Math.max(0,Math.min(c.level,6))*9}} onClick={()=>{if(contents.jumpToHeading){dismiss();contents.jumpToHeading(c);}else if(c.anchor&&go){dismiss();go(c.pageIndex,c.anchor);}else send("page",String(c.pageIndex),true);}}><span>{c.title}</span><small>{tocPageNumber(contents,c)}</small></button>)}</div>}
    </form> : null;
  if(immersive)return <><ReaderImmersiveLocator fraction={fraction} reference={reference} enabled={enabled} label={label}
    previewLabel={value=>markdown?textProgress(value):(sectionAt(value)+1)+" / "+count+(book?" · "+Math.round(value*100)+"%":"")} onCommit={commit}/>{jumpDialog}</>;
  return <footer ref={footer} className="ar-reader-footer">
    <button type="button" className="ar-page-counter ar-menu-trigger" aria-expanded={open} aria-label={t("页码或百分比跳转","Go to page or percentage")}
      title={t("页码与阅读进度 · 跳转","Page and reading progress · Go to page")+" (Ctrl/⌘ G)"} onClick={()=>setOpen(!open)}>{label}</button>
    <div className="ar-page-track">
      <button type="button" disabled={!scroll.canPrev} data-control-id={reference?undefined:"reader.rail.prevPage"} aria-label={t("上一页","Previous page")} onClick={()=>turn(false)}><ChevronLeft size={15}/></button>
      <input ref={track} type="range" min="0" max={maximum} step={scroll.reflow ? .005 : 1} value={scroll.reflow?scrub??fraction:Math.round((scrub??fraction)*maximum)}
        disabled={!enabled} aria-label={t("阅读进度","Reading progress")} aria-valuetext={label} onPointerDown={onPointerDown} onChange={onChange}
        onPointerMove={e=>{const b=e.currentTarget.getBoundingClientRect();setHover(clamp((e.clientX-b.left)/Math.max(1,b.width)));}}
        onPointerLeave={()=>setHover(null)}/>
      <button type="button" disabled={!scroll.canNext} data-control-id={reference?undefined:"reader.rail.nextPage"} aria-label={t("下一页","Next page")} onClick={()=>turn(true)}><ChevronRight size={15}/></button>
    </div>
    {preview!==null&&!open&&<aside className="ar-rail-preview" style={{left:hoverPosition()}} aria-hidden="true">
      <ReaderThumbnailImage doc={doc} page={displayed}/>{previewTitle&&<strong>{previewTitle}</strong>}
      <small>{markdown?textProgress(shown):book?t("第 "+(displayed+1)+" 章 · 章内 "+sectionPercent+"%","Chapter "+(displayed+1)+" · "+sectionPercent+"%"):
        t("第 "+(displayed+1)+" 页 / "+count,"Page "+(displayed+1)+" / "+count)}</small></aside>}
    {jumpDialog}
  </footer>;
}
