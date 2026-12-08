import { useEffect, useLayoutEffect, useRef, useState } from "react";
import type { ComponentProps } from "react";
import { useText } from "../../store/i18n";
import { NotePaper,NoteMargin } from "./NotePaper";
import { useAexusStore } from "../../store/useAexusStore";
import { readerFrame } from "./readerLiveControls";
import { observeContinuousSheet } from "./readerContinuousViewport";
import { ReaderPage } from "./ReaderPage";
import { usePdfSelectionLines } from "./pdfSelectionLines";
import type { CodableRect } from "../../types/aexus";
import { fullPage,smartCrop } from "./smartCrop";
import { pageRect,unit } from "./pageGeometry";

export function ReaderSheet({continuous,activePage,onView,onExpand,focus,rowsGeneration,...props}:Omit<ComponentProps<typeof ReaderPage>,"selectionLines">&{
  rowsGeneration:number;
  focus?:{rects:CodableRect[];nonce:number;colorIndex?:number};continuous:boolean;activePage:boolean;onView:(p:number)=>void;onExpand:(id:string)=>void
}){
  const body=useRef<HTMLDivElement>(null);
  const opensMargin=useAexusStore(s=>(s.settings["reader.extended-note-mode"]??s.settings["reader.extended_note_mode"])==="margin");
  const preferredMargin=useAexusStore(s=>Number(s.settings["reader.extended-note-margin-width"]??s.settings["reader.extended_note_margin_width"])||0);
  const root=useRef<HTMLDivElement>(null), [observedNear,setNear]=useState(!continuous);
  const near=activePage||observedNear,generation=props.contentGeneration??0;
  const selectionLines=usePdfSelectionLines(props.doc,props.index,props.study,props.excerpts,generation,rowsGeneration===generation,near,props.onError);
  const [ratio,setRatio]=useState(1.4142), t=useText();
  const [metrics,setMetrics]=useState<{w:number;h:number;matrix?:readonly number[]}|null>(null);
  function measured(aspect:number,w:number,h:number,matrix?:readonly number[]){
    props.onRatio?.(aspect,w,h,matrix);setRatio(aspect);
    setMetrics(prev=>prev?.w===w && prev.h===h && prev.matrix?.join(",")===matrix?.join(",")?prev:{w,h,matrix});
  }
  const [crop,setCrop]=useState<CodableRect|null>(null);
  const shouldCrop=props.doc.format==="pdf" && props.doc.smartCropEnabled;
  useEffect(()=>{
    let alive=true;if(!shouldCrop || !near){setCrop(null);return;}
    const occurrence=props.doc.filePath?undefined:props.doc.virtualPDF?.pages[props.index];
    smartCrop(occurrence?.documentID??props.doc.id,occurrence?.pageIndex??props.index,props.doc.filePath+"|"+props.doc.fileSize+"|"+(props.contentGeneration??0))
      .then(r=>{if(alive)setCrop(r);}).catch(e=>{if(alive)props.onError(e);});
    return()=>{alive=false;};
  },[props.doc.id,props.doc.filePath,props.index,shouldCrop,near,props.contentGeneration]);
  const onViewRef=useRef(onView);onViewRef.current=onView;
  useEffect(()=>{
    if(!continuous){setNear(true);return;}
    const page=root.current,port=page?.closest<HTMLElement>(".ar-reader-scroll");if(!page||!port)return;
    return observeContinuousSheet(port,page,setNear,()=>onViewRef.current(props.index));
  },[continuous,props.index]);
  const collapsed=(props.doc.pdfReadingFolds??[]).filter(f=>f.collapsed).flatMap(f=>f.bands.filter(b=>b.pageIndex===props.index && b.to>b.from).map(b=>({...b,fold:f}))).sort((a,b)=>a.from-b.from);

  const known=focus?.rects.filter(r=>r.isNormalized || metrics || (r.isNormalized===undefined && Math.max(r.y,r.height)<=1))
    .map(r=>pageRect(r,metrics?.w??1,metrics?.h??1,metrics?.matrix))??[];
  const cropped=shouldCrop && crop?crop:fullPage;
  const outside=known.some(r=>r.x<cropped.x||r.y<cropped.y||r.x+r.width>cropped.x+cropped.width||r.y+r.height>cropped.y+cropped.height);
  const region=outside?fullPage:cropped;
  // Preview only those bands hiding the target. Without geometry the native reader reveals its page.
  const folds=collapsed.filter(b=>(!focus || (known.length>0 && !known.some(r=>r.y<=b.to && r.y+r.height>=b.from))) && b.to>region.y && b.from<region.y+region.height);
  const target=known[0],consumed=useRef<string|null>(null);
  const focusId=focus?[focus.nonce,props.index,target?.x,target?.y].join("|"):null;
  useLayoutEffect(()=>{
    if(!focusId){consumed.current=null;return;}
    if(!near || consumed.current===focusId || (props.doc.format==="pdf" && !metrics))return;
    const pending=new AbortController();
    void readerFrame(pending.signal).then(()=>{
      if(pending.signal.aborted)return;
      const sheet=root.current;if(!sheet)return;
      const candidates=Array.from(sheet.querySelectorAll<HTMLElement>(target?'[data-reader-pulse="'+focus?.nonce+'"]':".ar-highlight-current"));
      const hit=candidates.find(el=>{
        const r=el.getBoundingClientRect(),clip=el.closest(".ar-page-slice")?.getBoundingClientRect();
        return r.height>0 && (!clip || (r.top<clip.bottom && r.bottom>clip.top));
      });
      if(hit){hit.scrollIntoView({block:"center",inline:"nearest"});consumed.current=focusId;sheet.dataset.readerFocus=String(focus?.nonce);}
      else if(!focus?.rects.length){sheet.scrollIntoView({block:"start",inline:"nearest"});consumed.current=focusId;}
    }).catch(()=>{});
    return()=>pending.abort();
  },[focusId,near,metrics,target?.y,props.activeExcerpt,props.excerpts.length]);
  const pdf=props.doc.format==="pdf",paperWidth=Math.max(1,(metrics?.w??612)*region.width);
  const visibleNotes=(pdf?props.notes:[]).filter(n=>n.anchorY>=region.y && n.anchorY<=region.y+region.height && !folds.some(f=>n.anchorY>f.from && n.anchorY<f.to))
    .map(n=>opensMargin&&n.displayMode==="collapsed"?{...n,displayMode:"margin" as const}:n).sort((a,b)=>a.anchorY-b.anchorY);
  const openPaper=(n:typeof props.notes[number])=>props.onEditNote(props.notes.find(original=>original.id===n.id)??n);
  const margins=visibleNotes.filter(n=>n.displayMode==="margin"),gutter=pdf && (opensMargin||margins.length>0);
  const gutterWidth=preferredMargin>0?preferredMargin:Math.min(320,Math.max(180,paperWidth*.45));
  const pageProps={...props,estimatedPdfAspect:ratio,activePdfPage:activePage,selectionLines,notes:pdf?[]:props.notes,onRatio:measured,jumpRect:target,jumpKey:focus?.nonce,jumpColor:focus?.colorIndex};
  const displaySlice=(from:number,to:number,key:string)=><div key={key} className="ar-page-slice" style={{paddingTop:(to-from)*ratio*100/region.width+"%"}}>
    <div style={{position:"absolute",top:0,width:(100/region.width)+"%",left:(-region.x*100/region.width)+"%",marginTop:(-from*ratio*100/region.width)+"%"}}><ReaderPage {...pageProps}/></div>
  </div>;
  const rows:{y:number;end:number;key:string;content:import("react").ReactNode}[]=[
    ...folds.map((b,i)=>({y:Math.max(region.y,unit(b.from)),end:Math.min(region.y+region.height,unit(b.to)),key:b.fold.id+"-"+i,
      content:<button className="ar-fold-band" title={t("展开折叠区域","Expand folded region")} onClick={()=>onExpand(b.fold.id)}>⋯ {b.fold.title} ⋯</button>})),
    ...visibleNotes.map(note=>({y:note.anchorY,end:note.anchorY,key:note.id,content:note.displayMode==="margin"?<div data-margin-anchor={note.id}/>:
      <NotePaper note={note} widthPt={paperWidth} onOpen={()=>openPaper(note)}/>}))
  ].sort((a,b)=>a.y-b.y || a.end-b.end);
  let start=region.y;
  const source=!rows.length && region===fullPage?<ReaderPage {...pageProps}/>:<>
    {rows.map(row=>{
      const from=start;start=Math.max(start,row.end);
      return <div key={row.key}>{row.y>from && displaySlice(from,row.y,"before")}{row.content}</div>;
    })}
    {start<region.y+region.height && displaySlice(start,region.y+region.height,"tail")}
  </>;
  return <div ref={root} data-reader-sheet={props.index} data-crop-state={shouldCrop?(crop?"applied":"loading"):"off"} className="ar-reader-sheet">
    {!near?<div style={{aspectRatio:"1/"+ratio}}/>:gutter?<div className="ar-extended-page" style={{gridTemplateColumns:paperWidth+"fr "+gutterWidth+"fr"}}>
      <div ref={body} className="ar-extended-source">{source}</div>
      <NoteMargin notes={margins} widthPt={gutterWidth} source={body} onOpen={openPaper}/>
    </div>:source}
  </div>;
}
