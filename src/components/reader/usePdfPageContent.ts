import { useEffect, useLayoutEffect, useRef, useState, type RefObject } from "react";
import { api } from "../../api/tauri";
import { acquirePdfTileUrl, usePdfTileUrl } from "../../api/pdfRaster";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, PdfRenderedTile, PdfTextSpan, ThemePreset } from "../../types/aexus";
import type { PdfPageLink } from "./pdfLinks";
import { cachePdfTile, clearPdfCache, findFallbackCachedTile, getCachedPdfTile, pdfLinksCache, pdfSourceKey, pdfSpansCache } from "./pdfTileCache";
import { pdfPageSource } from "./pdfSelectionLines";

useAexusStore.subscribe((state, previous) => {
  if (state.dbPath !== previous.dbPath) clearPdfCache();
});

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
const requestTile=pendingRequests<PdfRenderedTile>(),requestText=pendingRequests<PdfTextSpan[]>(),requestLinks=pendingRequests<PdfPageLink[]>();

const decoded=(img:HTMLImageElement|null)=>Boolean(img?.complete && img.naturalWidth>0);
function intersectsPort(paper:HTMLElement,port:HTMLElement) {
  const sheet=(paper.closest(".ar-page-slice")??paper).getBoundingClientRect(),view=port.getBoundingClientRect();
  return Math.min(sheet.right,view.right)>Math.max(sheet.left,view.left) && Math.min(sheet.bottom,view.bottom)>Math.max(sheet.top,view.top);
}
type RasterResult={physical:string;paint:string;tile:PdfRenderedTile|null;error:string};
type TextResult={source:string;spans:PdfTextSpan[];error:string};
type LinksResult={source:string;items:PdfPageLink[]};
const emptySpans:PdfTextSpan[]=[],emptyLinks:PdfPageLink[]=[];

export function usePdfPageContent(doc:AexusDocument,index:number,generation:number,retry:number,theme:ThemePreset,
  active:boolean,width:number,dpr:number,paper:RefObject<HTMLDivElement|null>,image:RefObject<HTMLImageElement|null>,
  onTile:(tile:PdfRenderedTile)=>void,onError:(e:unknown)=>void) {
  const db=useAexusStore(s=>s.dbPath),preserve=useAexusStore(s=>s.settings["reader.preserve-image-colors"]!=="false");
  const {sourceId,sourcePage}=pdfPageSource(doc,index);
  const pdf=doc.format==="pdf";
  const physical=pdfSourceKey(db,doc,index,{sourceId,sourcePage});
  const source=JSON.stringify([physical,generation,retry]);
  const [rendered,setRendered]=useState<RasterResult|null>(()=>{
    const initial=pdf && findFallbackCachedTile(source,theme,preserve);
    return initial?{physical,paint:initial.paint,tile:initial.tile,error:""}:null;
  });
  const [text,setText]=useState<TextResult|null>(()=>{
    const cached=pdf?pdfSpansCache.get(source):undefined;
    return cached?{source,spans:cached,error:""}:null;
  });
  const [linksState,setLinksState]=useState<LinksResult|null>(()=>{
    const cached=pdf?pdfLinksCache.get(source):undefined;
    return cached?{source,items:cached}:null;
  });
  const lastPaint=useRef(rendered?.paint??"");
  const activeRef=useRef(active);
  activeRef.current=active;
  const promoteRef=useRef<(() => void) | null>(null);
  const handlers=useRef({onTile,onError});
  useLayoutEffect(()=>{handlers.current={onTile,onError};},[onTile,onError]);
  const displayed=rendered?.physical===physical?rendered:null;
  const displayedTileRef=useRef(displayed?.tile??null);
  displayedTileRef.current=displayed?.tile??null;
  const tile=displayed?.tile??null;
  const tileUrl=usePdfTileUrl(tile);
  useLayoutEffect(()=>{if(tile)handlers.current.onTile(tile);},[tile,active]);
  const scale=width>0?rasterScale(width,dpr,Math.min(612,tile?.pageWidthPt||612)):0;
  const paintKey=scale>0?JSON.stringify([source,theme,scale,preserve]):"";
  useLayoutEffect(()=>{
    const el=paper.current;
    if(!pdf||!el)return;
    const port=el.closest<HTMLElement>(".ar-reader-scroll");
    if(!scale)return;
    const paint=paintKey;
    if(lastPaint.current===paint)return;
    const cached=getCachedPdfTile(paint);
    if(cached){
      lastPaint.current=paint;
      setRendered({physical,paint,tile:cached.tile,error:""});
      return;
    }
    let current=true,started=false,foreground=false,complete=false;
    let timer:number|undefined;
    let observer:IntersectionObserver|undefined;
    async function draw(background:boolean){
      if(!current||complete||foreground||(started&&background))return;
      started=true;
      if(!background)foreground=true;
      const owns=()=>current&&(!background||!foreground);
      try {
        const nextTile=await requestTile(paint,()=>api.renderPdfPage(sourceId,sourcePage,scale,theme,background),background);
        cachePdfTile({source,theme,preserve,paint,tile:nextTile},acquirePdfTileUrl(nextTile));
        if(!owns())return;
        // Only pre-decode offscreen when replacing an already painted raster so we avoid double decode memory spikes.
        if(displayedTileRef.current){
          const nextImage=new Image(),lease=acquirePdfTileUrl(nextTile);
          try { nextImage.src=lease.url;await nextImage.decode(); }
          finally { lease.release(); }
          if(!owns())return;
        }
        complete=true;
        observer?.disconnect();
        lastPaint.current=paint;
        setRendered({physical,paint,tile:nextTile,error:""});
      }catch(error){
        if(!owns())return;
        if(background){promote();return;}
        lastPaint.current="";
        setRendered(old=>({physical,paint,tile:old?.physical===physical?old.tile:null,error:String(error)}));
      }
    }
    function promote(){
      if(current&&!complete&&!foreground&&el&&(activeRef.current||!port||intersectsPort(el,port)))void draw(false);
    }
    promoteRef.current=promote;
    function prefetch(){
      if(started||timer!==undefined)return;
      timer=window.setTimeout(()=>{
        timer=undefined;
        const first=port?.querySelector<HTMLElement>('.ar-reader-page[data-pdf-primary="true"]');
        if(first && !first.dataset.tileError && !decoded(first.querySelector("img")))return;
        void draw(true);
      },0);
    }
    if(activeRef.current||!port||intersectsPort(el,port))void draw(false);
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
      current=false;if(promoteRef.current===promote)promoteRef.current=null;
      window.clearTimeout(timer);observer?.disconnect();
      port?.removeEventListener("load",prefetch,true);port?.removeEventListener("error",prefetch,true);
      port?.removeEventListener("scroll",promote);window.removeEventListener("resize",promote);
      port?.removeEventListener("aexus-primary-raster",prefetch);
    };
  },[pdf,source,physical,paintKey,theme,scale,preserve,sourceId,sourcePage,paper]);

  useLayoutEffect(()=>{
    if(active)promoteRef.current?.();
  },[active,paintKey]);

  const raster=paintKey && rendered?.paint===paintKey ? rendered : null;
  useEffect(()=>{
    if(!active||!pdf||!raster)return;
    const port=paper.current?.closest(".ar-reader-scroll");
    if(raster.error||decoded(image.current))port?.dispatchEvent(new Event("aexus-primary-raster"));
  },[pdf,active,raster,tileUrl,paper,image]);
  const finished=text?.source===source?text:null;
  const finishedLinks=linksState?.source===source?linksState:null;
  useEffect(()=>{
    const el=paper.current,img=image.current;
    if(!pdf||!raster?.tile||raster.error||!tileUrl||(finished&&finishedLinks)||!el||!img)return;
    const cachedSpans=pdfSpansCache.get(source),cachedLinks=pdfLinksCache.get(source);
    if(cachedSpans&&!finished)setText({source,spans:cachedSpans,error:""});
    if(cachedLinks&&!finishedLinks)setLinksState({source,items:cachedLinks});
    if(cachedSpans&&cachedLinks)return;
    const port=el.closest<HTMLElement>(".ar-reader-scroll");
    let current=true,started=false,timer:number|undefined;
    function schedule(){
      if(started||timer!==undefined||!decoded(img))return;
      if(!active&&port&&el&&!intersectsPort(el,port))return;
      timer=window.setTimeout(()=>{
        timer=undefined;
        if(!current||!decoded(img)||(!active&&port&&el&&!intersectsPort(el,port)))return;
        started=true;
        if(!cachedSpans){
          void requestText(source,()=>api.getPdfTextSpans(sourceId,sourcePage)).then(spans=>{
            pdfSpansCache.set(source,spans);
            if(current)setText({source,spans,error:""});
          },reason=>{
            if(current)setText({source,spans:emptySpans,error:String(reason)});
          });
        }
        if(!cachedLinks){
          void requestLinks(source,()=>api.getPdfPageLinks(sourceId,sourcePage)).then(items=>{
            pdfLinksCache.set(source,items);
            if(current)setLinksState({source,items});
          },()=>{
            if(current)setLinksState({source,items:emptyLinks});
          });
        }
      },0);
    }
    img.addEventListener("load",schedule);
    window.addEventListener("resize",schedule);
    const observer=typeof IntersectionObserver==="function"?new IntersectionObserver(entries=>{
      if(entries.some(e=>e.isIntersecting))schedule();
    },{root:port}):null;
    observer?.observe(el);schedule();
    return ()=>{
      current=false;window.clearTimeout(timer);observer?.disconnect();
      img.removeEventListener("load",schedule);window.removeEventListener("resize",schedule);
    };
  },[pdf,source,sourceId,sourcePage,raster,tileUrl,finished,finishedLinks,active,paper,image]);

  return {paintKey:raster&&!raster.error&&tileUrl?paintKey:"",tile,tileUrl,tileGeneration:raster?generation:-1,tileError:raster?.error??"",
    spans:finished?.spans??emptySpans,links:finishedLinks?.items??emptyLinks,textGeneration:finished?generation:-1,
    textStatus:finished?(finished.error?"error":"ready"):"loading",textError:finished?.error??""};
}
