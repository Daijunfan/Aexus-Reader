import { useEffect, useLayoutEffect, useRef, useState, type RefObject } from "react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, PdfRenderedTile, PdfTextSpan, ThemePreset } from "../../types/aexus";
import { pdfPageSource } from "./pdfSelectionLines";

function rasterScale(width:number) {
  return Math.max(1, Math.min(3, Math.ceil(width * (window.devicePixelRatio || 1) / 612 * 2) / 2));
}

const tiles=new Map<string,Promise<PdfRenderedTile>>();
const texts=new Map<string,Promise<PdfTextSpan[]>>();
// Folded and cropped occurrences can mount several views of the same physical page.
function sharePending<T>(pending:Map<string,Promise<T>>,key:string,start:()=>Promise<T>):Promise<T>{
  const existing=pending.get(key);
  if(existing)return existing;
  const result=start();
  pending.set(key,result);
  const clear=()=>{if(pending.get(key)===result)pending.delete(key);};
  void result.then(clear,clear);
  return result;
}

const decoded=(img:HTMLImageElement|null)=>Boolean(img?.complete && img.naturalWidth>0);
function intersectsPort(paper:HTMLElement,port:HTMLElement) {
  const sheet=(paper.closest(".ar-page-slice")??paper).getBoundingClientRect(),view=port.getBoundingClientRect();
  return Math.min(sheet.right,view.right)>Math.max(sheet.left,view.left) && Math.min(sheet.bottom,view.bottom)>Math.max(sheet.top,view.top);
}
type RasterResult={source:string;paint:string;tile:PdfRenderedTile|null;error:string};
type TextResult={source:string;spans:PdfTextSpan[];error:string};
const emptySpans:PdfTextSpan[]=[];

export function usePdfPageContent(doc:AexusDocument,index:number,generation:number,retry:number,theme:ThemePreset,
  active:boolean,width:number,paper:RefObject<HTMLDivElement|null>,image:RefObject<HTMLImageElement|null>,
  onTile:(tile:PdfRenderedTile)=>void,onError:(e:unknown)=>void) {
  const db=useAexusStore(s=>s.dbPath);
  const {sourceId,sourcePage}=pdfPageSource(doc,index);
  const pdf=doc.format==="pdf";
  const source=JSON.stringify([db,doc.id,doc.filePath,doc.fileSize,doc.virtualPDF?.pages[index]?.id,sourceId,sourcePage,generation,retry]);
  const [rendered,setRendered]=useState<RasterResult|null>(null);
  const [text,setText]=useState<TextResult|null>(null);
  const saved=useRef<RasterResult|null>(null);
  const handlers=useRef({onTile,onError});handlers.current={onTile,onError};
  const scale=width>0?rasterScale(width):0;
  useLayoutEffect(()=>{
    const el=paper.current;
    if(!pdf||!el)return;
    const port=el.closest<HTMLElement>(".ar-reader-scroll");
    const measured=el.clientWidth;
    if(!measured)return; // The page ResizeObserver will resubmit when the real column acquires width.
    const actualScale=rasterScale(measured);
    const paint=JSON.stringify([source,theme,actualScale]);
    if(saved.current?.paint===paint)return;
    let current=true,started=false;
    let timer:number|undefined;
    async function draw(){
      if(!current||started)return;
      started=true;
      let next:RasterResult;
      try {
        const tile=await sharePending(tiles,paint,()=>api.renderPdfPage(sourceId,sourcePage,actualScale,theme));
        next={source,paint,tile,error:""};
      }catch(error){next={source,paint,tile:null,error:String(error)};}
      if(!current)return;
      saved.current=next;setRendered(next);
      if(next.tile)handlers.current.onTile(next.tile);
    }
    function prefetch(){
      if(started||timer!==undefined)return;
      timer=window.setTimeout(()=>{
        timer=undefined;
        const first=port?.querySelector<HTMLElement>('.ar-reader-page[data-pdf-primary="true"]');
        if(first && !first.dataset.tileError && !decoded(first.querySelector("img")))return;
        void draw();
      },0);
    }
    if(active||!port)void draw();
    else {
      prefetch();
      port.addEventListener("load",prefetch,true);
      port.addEventListener("error",prefetch,true);
      port.addEventListener("scroll",prefetch,{passive:true});
      port.addEventListener("aexus-primary-raster",prefetch);
    }
    return ()=>{
      current=false;window.clearTimeout(timer);
      port?.removeEventListener("load",prefetch,true);port?.removeEventListener("error",prefetch,true);
      port?.removeEventListener("scroll",prefetch);port?.removeEventListener("aexus-primary-raster",prefetch);
    };
  },[pdf,source,theme,scale,active,sourceId,sourcePage,paper]);

  const raster=rendered?.source===source?rendered:null;
  useEffect(()=>{
    if(!active||!pdf||!raster)return;
    const port=paper.current?.closest(".ar-reader-scroll");
    if(raster.error||decoded(image.current))port?.dispatchEvent(new Event("aexus-primary-raster"));
  },[pdf,active,raster,paper,image]);
  const finished=text?.source===source?text:null;
  useEffect(()=>{
    const el=paper.current,img=image.current;
    if(!pdf||!raster?.tile||finished||!el||!img)return;
    const port=el.closest<HTMLElement>(".ar-reader-scroll");
    let current=true,started=false,timer:number|undefined;
    function schedule(){
      if(started||timer!==undefined||!decoded(img))return;
      if(!active&&port&&el&&!intersectsPort(el,port))return;
      // Let the decoded page, viewport receipt and input commit before submitting synchronous native text extraction.
      timer=window.setTimeout(()=>{
        timer=undefined;
        if(!current||!decoded(img)||(!active&&port&&el&&!intersectsPort(el,port)))return;
        started=true;
        void sharePending(texts,source,()=>api.getPdfTextSpans(sourceId,sourcePage)).then(spans=>{
          if(current)setText({source,spans,error:""});
        },reason=>{
          if(current){setText({source,spans:emptySpans,error:String(reason)});handlers.current.onError(reason);}
        });
      },0);
    }
    img.addEventListener("load",schedule);
    port?.addEventListener("scroll",schedule,{passive:true});
    window.addEventListener("resize",schedule);
    const observer=typeof IntersectionObserver==="function"?new IntersectionObserver(schedule,{root:port}):null;
    observer?.observe(el);schedule();
    return ()=>{
      current=false;window.clearTimeout(timer);observer?.disconnect();
      img.removeEventListener("load",schedule);port?.removeEventListener("scroll",schedule);window.removeEventListener("resize",schedule);
    };
  },[pdf,source,sourceId,sourcePage,raster,finished,active,paper,image]);

  return {tile:raster?.tile??null,tileGeneration:raster?generation:-1,tileError:raster?.error??"",
    spans:finished?.spans??emptySpans,textGeneration:finished?generation:-1,
    textStatus:finished?(finished.error?"error":"ready"):"loading",textError:finished?.error??""};
}
