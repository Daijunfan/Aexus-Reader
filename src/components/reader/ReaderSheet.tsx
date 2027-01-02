import { memo, useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState } from "react";
import { readerSourcePulse } from "./readerSourcePulse";
import type { ComponentProps, RefObject, ReactElement } from "react";
import { useText } from "../../store/i18n";
import { NotePaper, NoteMargin, type InlineNoteEditorProps } from "./NotePaper";
import { useAexusStore } from "../../store/useAexusStore";
import { readerFrame } from "./readerFrame";
import { epubViewport,scrollEpubView } from "./epubPagination";
import { sourceWindowReady, destinationReady, observeContinuousStack, releaseContinuousAnchor } from "./readerContinuousViewport";
import { ReaderPage, tileAffine } from "./ReaderPage";
import { api } from "../../api/tauri";
import { pdfPageSource, usePdfSelectionLines } from "./pdfSelectionLines";
import { pdfGeometryCache, pdfSourceKey, sheetAspectCache } from "./pdfTileCache";
import type { AexusDocument, CodableRect, PdfExtendedNote } from "../../types/aexus";
import { fullPage,smartCrop } from "./smartCrop";
import { pageRect,unit } from "./pageGeometry";

type SheetMetrics = { key:string; w:number; h:number; matrix?:readonly number[] };
// The PDF renderer clamps requests to at least this scale; this bitmap is never displayed.
const GEOMETRY_RENDER_SCALE = .35;

// Offscreen pages retain only a proportional spacer. Measure the entire sheet
// (including notes, folded bands and margins) before it leaves the render range.
function spacer(index:number,ratio=1.4142){
  return <div key={index} data-reader-sheet={index} className="ar-reader-sheet" style={{aspectRatio:"1/"+ratio}}/>;
}

type Range = { first: number; end: number };
const EMPTY_SHEET_KEYS: readonly string[] = [];

type EpubLayoutEstimate = { aspect: number; width: number; fontSize: number; leading: number };
function parseEpubLayoutMetrics(layoutKey?: string): { width: number; fontSize: number; leading: number } | null {
  if (!layoutKey) return null;
  const parts = layoutKey.split("|");
  const width = Number(parts[0]), zoom = Number(parts[1]), fontSize = Number(parts[2]), leading = Number(parts[3]);
  if (!Number.isFinite(width) || width <= 0 || !Number.isFinite(fontSize) || fontSize <= 0 || !Number.isFinite(leading) || leading <= 0) return null;
  return { width, fontSize: fontSize * (Number.isFinite(zoom) && zoom > 0 ? zoom : 1), leading };
}

export function useContinuousSheets(port:RefObject<HTMLElement|null>, count:number, onView:(page:number)=>void,
  doc:AexusDocument, pageMargin:string, previewed:ReadonlySet<string>, notes:ReadonlyMap<number,PdfExtendedNote[]>, spread:boolean, epubLayoutKey?:string) {
  const focus=useEffectEvent(onView);
  const db=useAexusStore(s=>s.dbPath);
  const noteMode=useAexusStore(s=>s.settings["reader.extended-note-mode"]??s.settings["reader.extended_note_mode"]);
  const noteWidth=useAexusStore(s=>s.settings["reader.extended-note-margin-width"]??s.settings["reader.extended_note_margin_width"]);
  const keys=useMemo(()=>{
    if(!count)return EMPTY_SHEET_KEYS;
    if(doc.format==="epub"){
      return Array.from({length:count},(_,i)=>JSON.stringify(["epub",db,doc.id,i,epubLayoutKey??""]));
    }
    if(doc.format!=="pdf")return EMPTY_SHEET_KEYS;
    const bands=new Map<number,string[]>();
    for(const fold of doc.pdfReadingFolds??[]){
      if(previewed.has(fold.id))continue;
      for(const {pageIndex,from,to} of fold.bands){
        const row=bands.get(pageIndex)??[];
        row.push(from+":"+to);
        bands.set(pageIndex,row);
      }
    }
    return Array.from({length:count},(_,i)=>{
      const source=pdfSourceKey(db,doc,i,pdfPageSource(doc,i));
      const noteKey=notes.get(i)?.map(n=>[n.id,n.revision,n.displayMode]);
      return JSON.stringify([source,doc.smartCropEnabled,bands.get(i),pageMargin,[noteMode,noteWidth,noteKey]]);
    });
  },[count,db,doc.id,doc.format,doc.filePath,doc.fileSize,doc.virtualPDF,doc.smartCropEnabled,doc.pdfReadingFolds,
    previewed,pageMargin,notes,noteMode,noteWidth,epubLayoutKey]);
  const epubEstimates=useRef(new Map<number,EpubLayoutEstimate>());
  const epubDocKey=useRef("");
  const currentDocKey=db+"|"+doc.id;
  if(epubDocKey.current!==currentDocKey){epubDocKey.current=currentDocKey;epubEstimates.current.clear();}
  const blanksState=useRef<{keys:readonly string[];els:ReactElement[]}>({keys:EMPTY_SHEET_KEYS,els:[]});
  const blanks=useMemo(()=>{
    const prev=blanksState.current;
    const layoutMetrics=doc.format==="epub"?parseEpubLayoutMetrics(epubLayoutKey):null;
    const next=Array.from({length:count},(_,i)=>{
      const key=keys[i];
      if(key && prev.keys[i]===key && prev.els[i])return prev.els[i];
      let ratio=key?sheetAspectCache.get(key):undefined;
      if(ratio===undefined && doc.format==="epub" && layoutMetrics){
        const prior=epubEstimates.current.get(i);
        if(prior && prior.width>0 && prior.fontSize>0 && prior.leading>0){
          const scale=(prior.width/layoutMetrics.width)*((layoutMetrics.fontSize*layoutMetrics.leading)/(prior.fontSize*prior.leading));
          ratio=Math.max(0.5,Math.min(60,prior.aspect*scale));
        }
      }
      return spacer(i,ratio);
    });
    blanksState.current={keys,els:next};
    return next;
  },[count,keys,doc.format,epubLayoutKey]);
  const [range,setRange]=useState<Range>({first:0,end:0});
  const [destination,setDestination]=useState<Range|null>(null);
  const pinStack=useEffectEvent(()=>{
    const stack=port.current?.querySelector<HTMLElement>(".ar-page-stack");
    if(!stack)return;
    const height=stack.getBoundingClientRect().height;
    if(height>0)stack.style.minHeight=height+"px";
  });
  const prepare=useEffectEvent((next:Range|null)=>{pinStack();setDestination(next);});
  const record=useEffectEvent((index:number,el:Element)=>{
    if(!destinationReady(el)||el.querySelector("[data-tile-error]"))return;
    const {width,height}=el.getBoundingClientRect();
    if(!width||!height)return;
    const ratio=height/width;
    if(keys[index])sheetAspectCache.set(keys[index],ratio);
    if(doc.format==="epub"){
      const metrics=parseEpubLayoutMetrics(epubLayoutKey);
      if(metrics)epubEstimates.current.set(index,{aspect:ratio,...metrics});
    }
    blanks[index]=spacer(index,ratio);
  });
  useLayoutEffect(()=>{
    const stack=port.current?.querySelector<HTMLElement>(".ar-page-stack");
    if(stack?.style.minHeight)stack.style.minHeight="";
  },[port,range,destination,count,epubLayoutKey]);
  useLayoutEffect(()=>{
    const host=port.current,stack=host?.querySelector<HTMLElement>(".ar-page-stack");
    if(!count||!host||!stack)return;
    return observeContinuousStack(host,stack,{focus,prepare,record,range(first,end){
      for(let i=0;i<stack.children.length;i++){
        if(i<first||i>=end)record(i,stack.children[i]);
      }
      pinStack();
      setRange({first,end});
    }});
  },[port,count]);
  return (active:number,render:(index:number,priority?:boolean)=>ReactElement)=>{
    const pages=blanks.slice();
    for(let i=range.first;i<Math.min(count,range.end);i++)pages[i]=render(i);
    let nearby=destination;
    if(active>=0&&active<count&&(active<range.first||active>=range.end)&&(!nearby||active<nearby.first||active>=nearby.end)){
      const cols=spread?2:1, row=active-active%cols, first=Math.max(0,row-cols);
      const width=(port.current?.clientWidth||612)/cols;
      let end=row, remaining=(port.current?.clientHeight??0)*1.2;
      const aspect=(i:number)=>keys[i]?sheetAspectCache.get(keys[i])??1.4142:1.4142;
      while(end<count&&(remaining>0||end<row+2*cols)){
        remaining-=width*(spread?Math.max(aspect(end),aspect(end+1)):aspect(end));
        end+=cols;
      }
      nearby={first,end};
    }
    if(nearby)for(let i=nearby.first;i<Math.min(count,nearby.end);i++)pages[i]=render(i,true);
    return pages;
  };
}

export const ReaderSheet = memo(function ReaderSheet({continuous,activePage,onExpand,focus,rowsGeneration,previewedFolds,activeNote,noteEditor,...props}:Omit<ComponentProps<typeof ReaderPage>,"selectionLines">&{
  rowsGeneration:number;
  previewedFolds?:ReadonlySet<string>;
  activeNote?:PdfExtendedNote|null;
  noteEditor?:InlineNoteEditorProps;
  focus?:{rects:CodableRect[];nonce:number;colorIndex?:number;pulseOwner?:object;quoteId?:string;inkId?:string};
  continuous:boolean;activePage:boolean;onExpand:(id:string)=>void
}){
  const body=useRef<HTMLDivElement>(null);
  const opensMargin=useAexusStore(s=>(s.settings["reader.extended-note-mode"]??s.settings["reader.extended_note_mode"])==="margin");
  const preferredMargin=useAexusStore(s=>Number(s.settings["reader.extended-note-margin-width"]??s.settings["reader.extended_note_margin_width"])||0);
  const root=useRef<HTMLDivElement>(null);
  const generation=props.contentGeneration??0;
  const selectionLines=usePdfSelectionLines(props.doc,props.index,props.study,props.excerpts,generation,rowsGeneration===generation,props.onError);
  const t=useText();
  const {sourceId,sourcePage}=pdfPageSource(props.doc,props.index);
  const db=useAexusStore(state=>state.dbPath);
  const sourceKey=pdfSourceKey(db,props.doc,props.index,{sourceId,sourcePage});
  const cropKey=JSON.stringify([sourceKey,generation]);
  const [storedMetrics,setMetrics]=useState<SheetMetrics|null>(()=>{
    const value=props.doc.format==="pdf"&&pdfGeometryCache.get(sourceKey);
    return value?{key:cropKey,...value}:null;
  });
  const metrics=storedMetrics?.key===cropKey?storedMetrics:null;
  const ratio=metrics?metrics.h/metrics.w:1.4142;
  const geometryRequest=useRef<{key:string;result:Promise<Omit<SheetMetrics,"key">>;reported:boolean}|null>(null);
  function measured(aspect:number,w:number,h:number,matrix?:readonly number[]){
    props.onRatio?.(aspect,w,h,matrix,props.index);
    if(props.doc.format==="pdf")pdfGeometryCache.set(sourceKey,{w,h,matrix});
    setMetrics(prev=>prev?.key===cropKey && prev.w===w && prev.h===h && prev.matrix?.join(",")===matrix?.join(",")?prev:{key:cropKey,w,h,matrix});
  }
  const [cropResult,setCrop]=useState<{key:string;rect:CodableRect;error?:string}>();
  const currentCrop=cropResult?.key===cropKey?cropResult:undefined;
  const crop=currentCrop?.rect??null;
  const shouldCrop=props.doc.format==="pdf" && props.doc.smartCropEnabled;
  useEffect(()=>{
    if(!shouldCrop){setCrop(undefined);return;}
    let alive=true;
    setCrop(previous=>previous?.key===cropKey&&previous.error===undefined?previous:undefined);
    smartCrop(sourceId,sourcePage,cropKey).then(rect=>{if(alive)setCrop({key:cropKey,rect});})
      .catch(error=>{
        if(!alive)return;
        // A failed analysis still settles this generation with a usable full-page image.
        // Keeping the failure distinct allows CLI receipts to report the fallback honestly.
        setCrop({key:cropKey,rect:fullPage,error:error instanceof Error?error.message:String(error)});
      });
    return()=>{alive=false;};
  },[cropKey,sourceId,sourcePage,shouldCrop]);
  const collapsed=(props.doc.pdfReadingFolds??[]).filter(f=>previewedFolds?!previewedFolds.has(f.id):f.collapsed).flatMap(f=>f.bands.filter(b=>b.pageIndex===props.index && b.to>b.from).map(b=>({...b,fold:f}))).sort((a,b)=>a.from-b.from);

  const known=focus?.rects.filter(r=>r.isNormalized || metrics || (r.isNormalized===undefined && Math.max(r.y,r.height)<=1))
    .map(r=>pageRect(r,metrics?.w??1,metrics?.h??1,metrics?.matrix))??[];
  const cropped=shouldCrop && crop?crop:fullPage;
  const outside=known.some(r=>r.x<cropped.x||r.y<cropped.y||r.x+r.width>cropped.x+cropped.width||r.y+r.height>cropped.y+cropped.height);
  const region=outside?fullPage:cropped;
  // Preview only those bands hiding the target. Without geometry the native reader reveals its page.
  const folds=collapsed.filter(b=>(!focus || (known.length>0 && !known.some(r=>r.y<=b.to && r.y+r.height>=b.from))) && b.to>region.y && b.from<region.y+region.height);
  const foldedRanges=folds.map(b=>b.from+":"+b.to).join("|");
  useEffect(()=>{
    if(props.doc.format!=="pdf" || !activePage || metrics || root.current?.querySelector(".ar-reader-page"))return;
    const origin=props.selectionOwner.capture();let current=true;
    const owns=()=>current && useAexusStore.getState().dbPath===db && props.selectionOwner.isScopeCurrent(origin);
    if(!geometryRequest.current || geometryRequest.current.key!==cropKey){
      const result=api.renderPdfPage(sourceId,sourcePage,GEOMETRY_RENDER_SCALE,"lightWhite",true).then(tile=>{
        const w=tile.pageWidthPt,h=tile.pageHeightPt;
        if(!Number.isFinite(w)||!Number.isFinite(h)||w<=0||h<=0)throw new Error("The PDF page dimensions are invalid");
        return {w,h,matrix:tileAffine(tile)};
      });
      geometryRequest.current={key:cropKey,result,reported:false};
    }
    const request=geometryRequest.current;
    void request.result.then(value=>{if(owns())measured(value.h/value.w,value.w,value.h,value.matrix);},error=>{
      if(owns()&&!request.reported){request.reported=true;props.onError(error);}
    });
    return()=>{current=false;};
  },[cropKey,sourceId,sourcePage,activePage,Boolean(metrics),foldedRanges]);
  const target=known[0],nonce=focus?.nonce,owner=focus?.pulseOwner;
  const pulse=useMemo(()=>nonce===undefined ? undefined : readerSourcePulse(owner??{},cropKey),
    [owner,nonce,cropKey]);
  const consumed=useRef<{pulse:NonNullable<typeof pulse>;id:string}|null>(null);
  const focusId=focus?[focus.nonce,props.index,target?.x,target?.y].join("|"):null;
  useLayoutEffect(()=>{
    if(!focusId || !pulse){consumed.current=null;return;}
    if((consumed.current?.pulse===pulse && consumed.current.id===focusId) ||
       (props.doc.format==="pdf" && !metrics))return;
    const pending=new AbortController();
    void readerFrame(pending.signal).then(async()=>{
      const sheet=root.current;if(!sheet)return;
      const port=sheet.closest<HTMLElement>(".ar-reader-scroll");
      if(continuous){
        // Wait for every exposed slice before centering an excerpt. A queued
        // page-top alignment must not run later and move the excerpt away.
        const deadline=performance.now()+8000;
        while(!destinationReady(sheet)||(port&&!sourceWindowReady(port,props.index)))await readerFrame(pending.signal,deadline);
      }
      if(focus?.inkId&&props.doc.format==="epub"){
        // A newly mounted chapter resolves anchored ink after its text digest is ready.
        const deadline=performance.now()+1500;
        while(!sheet.querySelector('[data-reader-pulse="'+nonce+'"]'))await readerFrame(pending.signal,deadline);
      }
      if(pending.signal.aborted || pulse.expired() || sheet!==root.current || !sheet.isConnected)return;
      const candidates=Array.from(sheet.querySelectorAll<HTMLElement>(target?'[data-reader-pulse="'+nonce+'"]':".ar-highlight-current"));
      const hit=candidates.find(el=>{
        const r=el.getBoundingClientRect(),clip=el.closest(".ar-page-slice")?.getBoundingClientRect();
        return r.width>0 && r.height>0 && (!clip || (r.top<clip.bottom && r.bottom>clip.top));
      });
      if(hit){
        if(port&&props.epubSpread){
          const view=epubViewport(port);
          const x=hit.getBoundingClientRect().left-port.getBoundingClientRect().left+port.scrollLeft;
          void scrollEpubView(port,Math.floor(x/view.stride));
        }else if(port){
          const hitRect=hit.getBoundingClientRect(),portRect=port.getBoundingClientRect();
          const targetTop=port.scrollTop+hitRect.top-portRect.top-(port.clientHeight-hitRect.height)/2;
          port.scrollTo({top:Math.max(0,targetTop),behavior:"instant"});
        }else hit.scrollIntoView({block:"center",inline:"nearest"});
        if(port&&continuous)releaseContinuousAnchor(port,props.index,true);
        consumed.current={pulse,id:focusId};
        if(target)pulse.begin();
        sheet.dataset.readerFocus=String(nonce);
      }else if(!focus?.rects.length || continuous){
        if(port&&continuous)releaseContinuousAnchor(port,props.index);
        sheet.scrollIntoView({block:"start",inline:"nearest"});
        consumed.current={pulse,id:focusId};
      }
    }).catch(error=>{
      if(pending.signal.aborted)return;
      const port=root.current?.closest<HTMLElement>(".ar-reader-scroll");
      if(port&&continuous)releaseContinuousAnchor(port,props.index);
      props.onError(error);
    });
    return()=>pending.abort();
  },[focusId,pulse,metrics,target?.y,props.activeExcerpt,props.excerpts.length,continuous,props.epubSpread,props.doc.format,props.index]);
  const pdf=props.doc.format==="pdf",paperWidth=Math.max(1,(metrics?.w??612)*region.width);
  const pageNotes=useMemo(()=>{
    if(!pdf)return [] as PdfExtendedNote[];
    if(!activeNote || activeNote.pageIndex!==props.index)return props.notes;
    const exists=props.notes.some(n=>n.id===activeNote.id);
    return exists?props.notes.map(n=>n.id===activeNote.id?activeNote:n):[...props.notes,activeNote];
  },[pdf,props.notes,activeNote,props.index]);
  const visibleNotes=pageNotes.filter(n=>(n.id===activeNote?.id || (n.anchorY>=region.y && n.anchorY<=region.y+region.height && !folds.some(f=>n.anchorY>f.from && n.anchorY<f.to))))
    .map(n=>opensMargin&&n.displayMode==="collapsed"&&n.id!==activeNote?.id?{...n,displayMode:"margin" as const}:n).sort((a,b)=>a.anchorY-b.anchorY);
  const openPaper=(n:typeof props.notes[number])=>props.onEditNote(props.notes.find(original=>original.id===n.id)??n);
  const margins=visibleNotes.filter(n=>n.displayMode==="margin"),gutter=pdf && (opensMargin||margins.length>0);
  const gutterWidth=preferredMargin>0?preferredMargin:Math.min(320,Math.max(180,paperWidth*.45));
  const pageProps={...props,estimatedPdfAspect:ratio,activePdfPage:activePage,selectionLines,notes:pdf?[]:props.notes,onRatio:measured,jumpRect:target,jumpQuoteId:focus?.quoteId,jumpInkId:focus?.inkId,jumpKey:nonce,jumpColor:focus?.colorIndex,jumpMarkerRef:pulse?.attach};
  const displaySlice=(from:number,to:number,key:string)=><div key={key} className="ar-page-slice" style={{paddingTop:(to-from)*ratio*100/region.width+"%"}}>
    <div style={{position:"absolute",top:0,width:(100/region.width)+"%",left:(-region.x*100/region.width)+"%",marginTop:(-from*ratio*100/region.width)+"%"}}><ReaderPage {...pageProps}/></div>
  </div>;
  const rows:{y:number;end:number;key:string;content:import("react").ReactNode}[]=[
    ...folds.map((b,i)=>({y:Math.max(region.y,unit(b.from)),end:Math.min(region.y+region.height,unit(b.to)),key:b.fold.id+"-"+i,
      content:<button type="button" className="ar-fold-band" title={t("展开折叠区域","Expand folded region")} onClick={()=>onExpand(b.fold.id)}>⋯ {b.fold.title} ⋯</button>})),
    ...visibleNotes.map(note=>({y:note.anchorY,end:note.anchorY,key:note.id,content:note.displayMode==="margin"?<div data-margin-anchor={note.id}/>:
      <NotePaper note={note} widthPt={paperWidth} editor={activeNote?.id===note.id?noteEditor:undefined} onOpen={()=>openPaper(note)}/>}))
  ].sort((a,b)=>a.y-b.y || a.end-b.end);
  let start=region.y;
  const source=!rows.length && region===fullPage?<ReaderPage {...pageProps}/>:<>
    {rows.map(row=>{
      const from=start;start=Math.max(start,row.end);
      return <div key={row.key}>{row.y>from && displaySlice(from,row.y,"before")}{row.content}</div>;
    })}
    {start<region.y+region.height && displaySlice(start,region.y+region.height,"tail")}
  </>;
  const content=gutter?<div className="ar-extended-page" style={{gridTemplateColumns:paperWidth+"fr "+gutterWidth+"fr"}}>
    <div ref={body} className="ar-extended-source">{source}</div>
    <NoteMargin notes={margins} widthPt={gutterWidth} source={body} activeNoteId={activeNote?.id} editor={noteEditor} onOpen={openPaper}/>
  </div>:source;
  const expanded=(pdf||props.doc.format==="image")&&props.pageMargin&&props.pageMargin!=="none";
  // Match PageMarginExpansion in the native reader, in source-page points.
  const margin=props.pageMargin==="both"?{left:96,right:180,top:24,bottom:36}:{left:0,right:160,top:0,bottom:0};
  const expandedWidth=paperWidth+(gutter?gutterWidth:0)+margin.left+margin.right;
  const percent=(points:number)=>points/expandedWidth*100+"%";
  return <div ref={root} data-reader-sheet={props.index}
    data-reader-source-crop={[region.x,region.y,region.width,region.height].join(",")}
    data-reader-source-width-pt={metrics?metrics.w*region.width:undefined}
    data-crop-state={shouldCrop?(crop?(currentCrop?.error!==undefined?"fallback":"applied"):"loading"):"off"}
    data-crop-error={shouldCrop?currentCrop?.error:undefined} className="ar-reader-sheet">
    {expanded?<div className="ar-page-margin-expansion" style={{
      boxSizing:"border-box",paddingTop:percent(margin.top),paddingRight:percent(margin.right),
      paddingBottom:percent(margin.bottom),paddingLeft:percent(margin.left),
    }}>{content}</div>:content}
  </div>;
});
