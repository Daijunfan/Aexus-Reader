import { useEffect, useLayoutEffect, useRef, useState, type RefObject } from "react";
import { api } from "../../api/tauri";
import { acquirePdfTileUrl, usePdfTileUrl } from "../../api/pdfRaster";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, PdfRenderedTile, PdfTextSpan, ThemePreset } from "../../types/aexus";
import { pdfPageSource } from "./pdfSelectionLines";

function rasterScale(width:number,dpr:number,points:number) {
  return Math.max(1, Math.min(3.5, Math.ceil(width*dpr/points*2)/2));
}

// Keep only pending IPCs. Foreground promotion reaches the PDFium owner once per physical request.
function pendingRequests<T>(){
  const flights=new Map<string,{background:boolean;result:Promise<T>}>();
  return (key:string,start:()=>Promise<T>,background=false)=>{
    const old=flights.get(key);
    if(old && (background || !old.background))return old.result;
    const flight={background,result:start()};
    flights.set(key,flight);
    const clear=()=>{if(flights.get(key)===flight)flights.delete(key);};
    void flight.result.then(clear,clear);
    return flight.result;
  };
}
const requestTile=pendingRequests<PdfRenderedTile>(),requestText=pendingRequests<PdfTextSpan[]>();

const decoded=(img:HTMLImageElement|null)=>Boolean(img?.complete && img.naturalWidth>0);
function intersectsPort(paper:HTMLElement,port:HTMLElement) {
  const sheet=(paper.closest(".ar-page-slice")??paper).getBoundingClientRect(),view=port.getBoundingClientRect();
  return Math.min(sheet.right,view.right)>Math.max(sheet.left,view.left) && Math.min(sheet.bottom,view.bottom)>Math.max(sheet.top,view.top);
}
type RasterResult={source:string;paint:string;tile:PdfRenderedTile|null;error:string};
type TextResult={source:string;spans:PdfTextSpan[];error:string};
const emptySpans:PdfTextSpan[]=[];

export function usePdfPageContent(doc:AexusDocument,index:number,generation:number,retry:number,theme:ThemePreset,
  active:boolean,width:number,dpr:number,paper:RefObject<HTMLDivElement|null>,image:RefObject<HTMLImageElement|null>,
  onTile:(tile:PdfRenderedTile)=>void,onError:(e:unknown)=>void) {
  const db=useAexusStore(s=>s.dbPath),preserve=useAexusStore(s=>s.settings["reader.preserve-image-colors"]!=="false");
  const {sourceId,sourcePage}=pdfPageSource(doc,index);
  const pdf=doc.format==="pdf";
  const source=JSON.stringify([db,doc.id,doc.filePath,doc.fileSize,doc.virtualPDF?.pages[index]?.id,sourceId,sourcePage,generation,retry]);
  const [rendered,setRendered]=useState<RasterResult|null>(null);
  const [text,setText]=useState<TextResult|null>(null);
  const lastPaint=useRef("");
  const handlers=useRef({onTile,onError});
  useLayoutEffect(()=>{handlers.current={onTile,onError};},[onTile,onError]);
  // Only use a preview from this exact source. Upgrade small-format pages after PDFium
  // reports their width, without issuing a second request just to downsample a larger page.
  const displayed=rendered?.source===source?rendered:null;
  const tile=displayed?.tile??null;
  const tileUrl=usePdfTileUrl(tile);
  const scale=width>0?rasterScale(width,dpr,Math.min(612,tile?.pageWidthPt||612)):0;
  useLayoutEffect(()=>{
    const el=paper.current;
    if(!pdf||!el)return;
    const port=el.closest<HTMLElement>(".ar-reader-scroll");
    if(!scale)return; // Wait for the measured width, including a newly revealed pane.
    const paint=JSON.stringify([source,theme,scale,preserve]);
    if(lastPaint.current===paint)return;
    let current=true,started=false,foreground=false,complete=false;
    let timer:number|undefined;
    let observer:IntersectionObserver|undefined;
    async function draw(background:boolean){
      if(!current||complete||foreground||(started&&background))return;
      started=true;
      if(!background)foreground=true;
      const owns=()=>current&&(!background||!foreground);
      try {
        const tile=await requestTile(paint,()=>api.renderPdfPage(sourceId,sourcePage,scale,theme,background),background);
        if(!owns())return;
        // A fresh continuous sheet keeps the previous viewport until its own
        // mounted image decodes. Avoid decoding a second, detached copy first.
        // When replacing an existing raster, hold the old image until ready.
        if(displayed?.tile || !el?.closest(".ar-mode-continuous")){
          const nextImage=new Image(),lease=acquirePdfTileUrl(tile);
          try { nextImage.src=lease.url;await nextImage.decode(); }
          finally { lease.release(); }
          if(!owns())return;
        }
        complete=true;
        observer?.disconnect();
        lastPaint.current=paint;
        setRendered({source,paint,tile,error:""});
        handlers.current.onTile(tile);
      }catch(error){
        if(!owns())return;
        // Background admission may fail under load. Only a visible page gets one promotion.
        if(background){promote();return;}
        lastPaint.current="";
        setRendered(old=>({source,paint,tile:old?.source===source?old.tile:null,error:String(error)}));
      }
    }
    function promote(){
      if(current&&!complete&&!foreground&&el&&port&&intersectsPort(el,port))void draw(false);
    }
    function prefetch(){
      if(started||timer!==undefined)return;
      timer=window.setTimeout(()=>{
        timer=undefined;
        const first=port?.querySelector<HTMLElement>('.ar-reader-page[data-pdf-primary="true"]');
        if(first && !first.dataset.tileError && !decoded(first.querySelector("img")))return;
        void draw(true);
      },0);
    }
    if(active||!port||intersectsPort(el,port))void draw(false);
    else {
      if(typeof IntersectionObserver==="function"){
        observer=new IntersectionObserver(entries=>{
          if(entries.some(entry=>entry.isIntersecting))void draw(false);
        },{root:port});
        observer.observe(el.closest(".ar-page-slice")??el);
      }else{
        port.addEventListener("scroll",promote,{passive:true});
        window.addEventListener("resize",promote);
      }
      prefetch();
      port.addEventListener("load",prefetch,true);
      port.addEventListener("error",prefetch,true);
      port.addEventListener("aexus-primary-raster",prefetch);
    }
    return ()=>{
      current=false;window.clearTimeout(timer);observer?.disconnect();
      port?.removeEventListener("load",prefetch,true);port?.removeEventListener("error",prefetch,true);
      port?.removeEventListener("scroll",promote);window.removeEventListener("resize",promote);
      port?.removeEventListener("aexus-primary-raster",prefetch);
    };
  },[pdf,source,theme,scale,preserve,active,sourceId,sourcePage,paper]);

  const paintKey=scale>0?JSON.stringify([source,theme,scale,preserve]):"";
  const raster=paintKey && rendered?.paint===paintKey ? rendered : null;
  useEffect(()=>{
    if(!active||!pdf||!raster)return;
    const port=paper.current?.closest(".ar-reader-scroll");
    if(raster.error||decoded(image.current))port?.dispatchEvent(new Event("aexus-primary-raster"));
  },[pdf,active,raster,tileUrl,paper,image]);
  const finished=text?.source===source?text:null;
  useEffect(()=>{
    const el=paper.current,img=image.current;
    if(!pdf||!raster?.tile||raster.error||!tileUrl||finished||!el||!img)return;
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
        void requestText(source,()=>api.getPdfTextSpans(sourceId,sourcePage)).then(spans=>{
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
  },[pdf,source,sourceId,sourcePage,raster,tileUrl,finished,active,paper,image]);

  // A previous scale/theme of this exact source is safe to display, but cannot acknowledge the requested paint.
  return {paintKey:raster&&!raster.error&&tileUrl?paintKey:"",tile,tileUrl,tileGeneration:raster?generation:-1,tileError:raster?.error??"",
    spans:finished?.spans??emptySpans,textGeneration:finished?generation:-1,
    textStatus:finished?(finished.error?"error":"ready"):"loading",textError:finished?.error??""};
}
