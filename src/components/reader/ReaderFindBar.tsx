import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { RefObject } from "react";
import { ChevronDown, ChevronUp } from "lucide-react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import type { AexusDocument, ParsedEpub } from "../../types/aexus";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { pdfPageSource } from "./pdfSelectionLines";
import { domText, literalMatches, matchRange } from "./readerFindText";
import "./ReaderFindBar.css";

interface FindHit { page:number; occurrence:number; ocr:boolean }
interface Result { query:string; hits:FindHit[]; limited:boolean }
interface Props {
  doc:AexusDocument; epub:ParsedEpub|null; source:string; generation:number;
  port:RefObject<HTMLDivElement|null>; onLocate:(page:number)=>void; onClose:()=>void;
}
const empty:Result={query:"",hits:[],limited:false};
const sessionQueries = new Map<string, string>();

export function ReaderFindBar({doc,epub,source,generation,port,onLocate,onClose}:Props) {
  const t=useText(),input=useRef<HTMLInputElement>(null);
  const [query,setQueryState]=useState(() => sessionQueries.get(doc.id) ?? ""),[result,setResult]=useState<Result>(empty),[selected,setSelected]=useState(0);
  const [composing,setComposing] = useState(false);
  const autoJump = useRef(false);
  const setQuery = (next: string) => { autoJump.current = true; sessionQueries.set(doc.id, next); setQueryState(next); };
  useEffect(() => { autoJump.current = false; setQueryState(sessionQueries.get(doc.id) ?? ""); }, [doc.id]);
  const [busy,setBusy]=useState(false),[error,setError]=useState(""),[navigation,setNavigation]=useState(0);
  const locate=useRef(onLocate);locate.current=onLocate;
  const cache=useRef(new Map<string,Promise<string>>()),worker=useRef(Promise.resolve());
  const identity=useMemo(()=>JSON.stringify([doc.id,doc.filePath,doc.fileSize,doc.virtualPDF,generation]),
    [doc.id,doc.filePath,doc.fileSize,doc.virtualPDF,generation]);
  useLayoutEffect(()=>{input.current?.focus();},[]);
  useEffect(()=>{cache.current.clear();},[identity]);
  useEffect(()=>{
    const pending=new AbortController(),term=query.trim();
    if(composing || !term){setBusy(false);setError("");setResult(empty);return()=>pending.abort();}
    setBusy(true);setError("");setResult(empty);setSelected(0);
    const timer=window.setTimeout(()=>{
      // Only one page extraction is in flight. A replacement query waits for that
      // page, then an aborted search exits before reading another one.
      worker.current=worker.current.catch(()=>{}).then(async()=>{
        const hits:FindHit[]=[];let limited=false;
        let index:ReturnType<typeof api.getDocumentSearchIndex>|undefined;
        const indexed=()=>index??=api.getDocumentSearchIndex(doc.id,doc.format==="pdf");
        let ocrByPage:Map<number,string>|undefined;
        const add=(hit:FindHit,limit:number)=>{if(hits.length===limit){limited=true;return false;}hits.push(hit);return true;};
        try {
          if(pending.signal.aborted)return;
          if(doc.format==="pdf") {
            const count=doc.virtualPDF?.pages.length??doc.pageCount;
            for(let page=0;page<count;page++) {
              if(pending.signal.aborted)return;
              const {sourceId,sourcePage}=pdfPageSource(doc,page),key=sourceId+"|"+sourcePage;
              let pendingText=cache.current.get(key);
              if(!pendingText){
                const request=api.getPdfPageText(sourceId,sourcePage);
                pendingText=request;
                cache.current.set(key,request);
                void request.catch(()=>{if(cache.current.get(key)===request)cache.current.delete(key);});
                if(cache.current.size>256)cache.current.delete(cache.current.keys().next().value!);
              }
              const text=await pendingText;if(pending.signal.aborted)return;
              const matches=literalMatches(text,term,10_001-hits.length);
              if(matches.length) {
                for(let occurrence=0;occurrence<matches.length;occurrence++)if(!add({page,occurrence,ocr:false},10_000))break;
              } else {
                if(!ocrByPage){
                  const rows=await indexed();
                  if(pending.signal.aborted)return;
                  ocrByPage=new Map(rows.map(row=>[row.pageIndex,row.ocrText] as const));
                }
                const ocr=ocrByPage.get(page);
                if(ocr&&literalMatches(ocr,term,1).length)add({page,occurrence:0,ocr:true},10_000);
              }
              if(limited)break;
            }
          } else if(doc.format==="epub") {
            for(const chapter of epub?.chapters??[]) {
              if(pending.signal.aborted)return;
              if(literalMatches(chapter.plainText,term,1).length||literalMatches(chapter.title,term,1).length) {
                if(!add({page:chapter.index,occurrence:0,ocr:false},2_000))break;
              }
            }
          } else if(doc.format==="markdown"&&literalMatches(source,term,1).length) {
            add({page:0,occurrence:0,ocr:false},2_000);
          }
          if(!hits.length&&doc.format!=="pdf") {
            for(const row of await indexed())if(literalMatches(row.rawText+"\n"+row.ocrText,term,1).length) {
              if(!add({page:row.pageIndex,occurrence:0,ocr:doc.format==="image"},2_000))break;
            }
          }
          if(pending.signal.aborted)return;
          setResult({query:term,hits,limited});setSelected(0);setBusy(false);
          if(hits.length && autoJump.current) {
            autoJump.current = false;
            setNavigation(value=>value+1);
            locate.current(hits[0].page);
          }
        }catch(reason){if(!pending.signal.aborted){setError(String(reason));setBusy(false);}}
      });
    },150);
    return()=>{pending.abort();window.clearTimeout(timer);};
  },[query,composing,identity,doc.format,doc.pageCount,epub,source]);

  const hit=result.hits[selected];
  function step(delta:number) {
    if(!result.hits.length)return;
    const index=(selected+delta+result.hits.length)%result.hits.length;
    setSelected(index);setNavigation(value=>value+1);locate.current(result.hits[index].page);
  }
  useLayoutEffect(()=>{
    const viewport=port.current;if(!viewport||!result.query)return;
    let frame=0,consumed=false;
    const overlays:HTMLElement[]=[];
    function clear(){for(const overlay of overlays)overlay.remove();overlays.length=0;}
    function paint(){
      frame=0;clear();
      for(const paper of viewport!.querySelectorAll<HTMLElement>(".ar-reader-page")) {
        resize.observe(paper);
        const page=Number(paper.dataset.pageIndex),textRoot=paper.querySelector<HTMLElement>(".ar-pdf-text,.ar-reader-article");
        if(!textRoot)continue;
        const text=domText(textRoot,doc.format==="pdf"?"\n":"");
        const matches=literalMatches(text.text,result.query,Math.max(129,hit?.page===page?hit.occurrence+1:0));
        const overlay=document.createElement("span");overlay.className="ar-find-highlights";overlay.setAttribute("aria-hidden","true");
        const box=paper.getBoundingClientRect();
        let active:DOMRect|undefined;
        for(const [index,match] of matches.entries()) {
          if(index>=128&&!(hit?.page===page&&hit.occurrence===index))continue;
          const range=matchRange(text.nodes,match);if(!range)continue;
          const current=hit?.page===page&&!hit.ocr&&(doc.format!=="pdf"||index===hit.occurrence);
          for(const rect of range.getClientRects()) {
            if(rect.width<=0||rect.height<=0)continue;
            const mark=document.createElement("i");mark.dataset.current=String(current);
            Object.assign(mark.style,{left:rect.left-box.left+"px",top:rect.top-box.top+"px",width:rect.width+"px",height:rect.height+"px"});
            overlay.append(mark);if(current&&!active)active=rect;
          }
        }
        if(overlay.childElementCount){paper.append(overlay);overlays.push(overlay);}
        if(active&&!consumed&&navigation>0) {
          const rect=viewport!.getBoundingClientRect();
          if(doc.format==="epub"&&paper.classList.contains("ar-epub-flow")) {
            const stride=Number(paper.dataset.epubStride)||rect.width;
            const left=viewport!.scrollLeft+active.left-rect.left;
            viewport!.scrollTo({left:Math.max(0,Math.floor(left/stride)*stride),behavior:"instant"});
          } else {
            viewport!.scrollBy({top:active.top-rect.top-rect.height/2,left:Math.max(0,active.left-rect.right),behavior:"instant"});
          }
          consumed=true;
        }
      }
    }
    const schedule=()=>{if(!frame)frame=requestAnimationFrame(paint);};
    const changes=new MutationObserver(records=>{
      if(records.some(record=>record.type==="characterData"||!Array.from([...record.addedNodes,...record.removedNodes]).every(node=>node instanceof Element&&node.classList.contains("ar-find-highlights"))))schedule();
    });
    changes.observe(viewport,{childList:true,subtree:true,characterData:true});
    const resize=new ResizeObserver(schedule);resize.observe(viewport);
    viewport.addEventListener("load",schedule,true);paint();
    return()=>{changes.disconnect();resize.disconnect();viewport.removeEventListener("load",schedule,true);cancelAnimationFrame(frame);clear();};
  },[result,selected,navigation,doc.format,port]);

  const status=busy?t("搜索中…","Searching…"):error?t("搜索不可用","Search unavailable"):result.hits.length?
    (selected+1)+" / "+result.hits.length+(result.limited?"+":"")+(hit?.ocr?t(" · OCR 页级"," · OCR page"):""):t("无匹配","No matches");
  return <div className="ar-find-bar" role="search" aria-label={t("文档内查找","Find in document")} data-find-busy={busy} data-find-count={result.hits.length} data-find-error={error||undefined} onKeyDown={event=>{if(event.key==="Escape"&&!event.nativeEvent.isComposing&&event.nativeEvent.keyCode!==229){event.preventDefault();event.stopPropagation();onClose();}}}>
    <ReaderGlyph kind="search" size={17.5}/>
    <input ref={input} type="search" aria-label={t("在当前文档中检索词句","Find text in the current document")} placeholder={t("在当前文档中检索词句…","Find text in the current document…")} value={query}
      onCompositionStart={()=>setComposing(true)}
      onCompositionEnd={event=>{setQuery(event.currentTarget.value);setComposing(false);}}
      onChange={event=>setQuery(event.target.value)} onKeyDown={event=>{
        if(event.nativeEvent.isComposing||event.nativeEvent.keyCode===229)return;
        if(event.key==="Enter"){event.preventDefault();event.stopPropagation();step(event.shiftKey?-1:1);}
        else if(event.key==="Escape"){event.preventDefault();event.stopPropagation();onClose();}
      }}/>
    {query.trim()&&<><span role="status" className="ar-find-status" data-failed={!busy&&(!!error||!result.hits.length)} title={error||(result.limited?t("结果数量达到上限，请缩小搜索范围","Result limit reached; narrow the search"):status)}>{status}</span>
      <button type="button" disabled={!result.hits.length} title={t("上一处匹配","Previous match")} aria-label={t("上一处匹配","Previous match")} onClick={()=>step(-1)}><ChevronUp size={17.5}/></button>
      <button type="button" disabled={!result.hits.length} title={t("下一处匹配","Next match")} aria-label={t("下一处匹配","Next match")} onClick={()=>step(1)}><ChevronDown size={17.5}/></button></>}
    <button type="button" title={t("关闭文档检索","Close document search")} aria-label={t("关闭文档检索","Close document search")} onClick={onClose}><ReaderGlyph kind="close" size={17.5}/></button>
  </div>;
}
