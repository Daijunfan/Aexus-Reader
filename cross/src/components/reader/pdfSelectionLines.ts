import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { api } from "../../api/tauri";
import { isRetryablePdfSelectionError } from "../../api/pdfSelection";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, CodableRect, Excerpt } from "../../types/aexus";

export interface PdfSelectionLines {
  status: "loading" | "ready" | "error";
  byExcerpt?: ReadonlyMap<string, CodableRect[]>;
  error?: string;
}
const ready:PdfSelectionLines={status:"ready"},loading:PdfSelectionLines={status:"loading"};
// Three retries span a brief queue overload without replaying admitted native work.
const selectionRetryDelaysMs = [250, 1000, 4000] as const;

export function pdfPageSource(doc:AexusDocument,index:number) {
  const occurrence=doc.filePath?undefined:doc.virtualPDF?.pages[index];
  return {sourceId:occurrence?.documentID??doc.id, sourcePage:occurrence?.pageIndex??index};
}

function inputRect(r:CodableRect):CodableRect {
  return {x:r.x,y:r.y,width:r.width,height:r.height,
    isNormalized:r.isNormalized??(Math.max(r.x,r.y,r.width,r.height)<=1)};
}

// One logical sheet owns this request. Its cropped and folded views consume the same ordered rows.
export function usePdfSelectionLines(doc:AexusDocument,page:number,study:string,excerpts:Excerpt[],
  generation:number,rowsReady:boolean,near:boolean,onError:(reason:unknown)=>void):PdfSelectionLines {
  const db=useAexusStore(s=>s.dbPath);
  const {sourceId,sourcePage}=pdfPageSource(doc,page);
  const active=doc.format==="pdf" && near && rowsReady;
  const inputs=active?excerpts.filter(e=>e.kind==="text"&&e.rects.length).map(e=>({id:e.id,rects:e.rects.map(inputRect)})):[];
  const key=inputs.length?JSON.stringify([db,study,doc.id,page,doc.filePath,doc.fileSize,doc.virtualPDF?.pages[page]?.id,
    sourceId,sourcePage,generation,inputs]):"";
  const flight=useRef<{key:string;promise:Promise<CodableRect[][]>}|null>(null);
  const currentKey=useRef(key);
  const report=useRef(onError);
  const [resolved,setResolved]=useState<{key:string;value:PdfSelectionLines}|null>(null);
  // An abandoned concurrent render must not invalidate the committed page request.
  useLayoutEffect(()=>{
    currentKey.current=key;
    report.current=onError;
  },[key,onError]);
  useEffect(()=>{
    if(!key)return;
    let current=true;
    let retry=0;
    let retryTimer:number|undefined;
    const ownsRequest=()=>current && currentKey.current===key;
    const rects=inputs.flatMap(e=>e.rects);
    setResolved({key,value:loading});
    async function load() {
      if(!ownsRequest())return;
      let request:typeof flight.current=null;
      try {
        request=flight.current?.key===key?flight.current:{key,promise:api.getPdfSelectionLines(sourceId,sourcePage,rects)};
        flight.current=request;
        const groups=await request.promise;
        if(!ownsRequest())return;
        if(!Array.isArray(groups)||groups.length!==rects.length)throw new Error("Incomplete PDF selection line response");
        const byExcerpt=new Map<string,CodableRect[]>();let offset=0;
        for(const item of inputs){
          const lines:CodableRect[]=[];
          for(let i=0;i<item.rects.length;i++){
            const group=groups[offset++];
            if(!Array.isArray(group)||group.some(r=>!r || r.isNormalized!==true || ![r.x,r.y,r.width,r.height].every(Number.isFinite) || r.width<=0 || r.height<=0))
              throw new Error("Invalid PDF selection line geometry");
            // Keep PDFKit/PDFium's selection order and every genuine overlap across logical lines.
            for(const line of group)lines.push(line);
          }
          byExcerpt.set(item.id,lines);
        }
        setResolved({key,value:{status:"ready",byExcerpt}});
      }catch(reason){
        if(!ownsRequest())return;
        const delay=selectionRetryDelaysMs[retry];
        if(isRetryablePdfSelectionError(reason) && delay!==undefined){
          retry+=1;
          retryTimer=window.setTimeout(()=>{
            retryTimer=undefined;
            void load();
          },delay);
          return;
        }
        const error=reason instanceof Error?reason.message:String(reason);
        setResolved({key,value:{status:"error",error}});
        report.current(reason);
      }finally{
        if(flight.current===request)flight.current=null;
      }
    }
    void load();
    return ()=>{
      current=false;
      if(retryTimer!==undefined)window.clearTimeout(retryTimer);
    };
  },[key]);
  if(doc.format!=="pdf")return ready;
  if(!active)return loading;
  if(!key)return ready;
  return resolved?.key===key?resolved.value:loading;
}
