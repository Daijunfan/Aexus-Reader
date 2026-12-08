import { useEffect, useRef, useState } from "react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, CodableRect, Excerpt } from "../../types/aexus";

export interface PdfSelectionLines {
  status: "loading" | "ready" | "error";
  byExcerpt?: ReadonlyMap<string, CodableRect[]>;
  error?: string;
}
const ready:PdfSelectionLines={status:"ready"},loading:PdfSelectionLines={status:"loading"};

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
  const [resolved,setResolved]=useState<{key:string;value:PdfSelectionLines}|null>(null);
  useEffect(()=>{
    if(!key)return;
    let current=true;
    const rects=inputs.flatMap(e=>e.rects);
    async function load() {
      let request:typeof flight.current=null;
      try {
        request=flight.current?.key===key?flight.current:{key,promise:api.getPdfSelectionLines(sourceId,sourcePage,rects)};
        flight.current=request;
        const groups=await request.promise;
        if(!current)return;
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
        if(current){
          const error=reason instanceof Error?reason.message:String(reason);
          setResolved({key,value:{status:"error",error}});onError(reason);
        }
      }finally{
        if(flight.current===request)flight.current=null;
      }
    }
    void load();
    return ()=>{current=false;};
  },[key,onError]);
  if(doc.format!=="pdf")return ready;
  if(!active)return loading;
  if(!key)return ready;
  return resolved?.key===key?resolved.value:loading;
}
