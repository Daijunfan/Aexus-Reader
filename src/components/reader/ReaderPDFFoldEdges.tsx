import { useLayoutEffect, useMemo, useRef, useState, type PointerEvent, type RefObject } from "react";
import type { PdfReadingFold } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { useSystemAccentColor } from "../../store/useSystemAccentColor";
import { interruptContinuousJump } from "./readerContinuousViewport";
import { boundReaderFoldPosition, readerFoldBands, readerFoldSpans, READER_FOLD_MOVE_EPSILON, type ReaderFoldSpan } from "./readerFoldGeometry";
import { projectReaderFoldEdge, readReaderFoldViewport, readerFoldSourcePosition, type ReaderFoldRect, type ReaderFoldViewport } from "./readerFoldViewport";
import "./ReaderPDFFoldEdges.css";

export interface ReaderFoldEdgeEdit {
  commit:(next:PdfReadingFold,ownsSource:()=>boolean)=>Promise<boolean>;
}
interface Props {
  scopeKey:string;pageCount:number;previews:readonly PdfReadingFold[];port:RefObject<HTMLDivElement|null>;busy:boolean;
  prepare:(fold:PdfReadingFold,ownsSource:()=>boolean)=>Promise<ReaderFoldEdgeEdit|null>;
  onError:(reason:unknown)=>void;
}
type Box=Pick<ReaderFoldRect,"left"|"top"|"width"|"height">;
interface Handle { key:string;span:ReaderFoldSpan;start:boolean;rect:ReaderFoldRect }
interface DrawnHandle { key:string;label:string;box:Box }
type Phase="preparing"|"dragging"|"saving";
interface Drag {
  key:string;pointerID:number;span:ReaderFoldSpan;start:boolean;phase:Phase;
  origin:{x:number;y:number};pointer:{x:number;y:number};offset:number;position:number;moved:boolean;
  prepared:ReaderFoldEdgeEdit|null;
}
interface View { box:Box;handles:DrawnHandle[];phase:Phase|null }
interface Controller {
  begin:(event:PointerEvent<HTMLButtonElement>,key:string)=>void;
  move:(event:PointerEvent<HTMLDivElement>)=>void;
  end:(event:PointerEvent<HTMLDivElement>)=>void;
  cancel:(pointerID?:number)=>void;lost:(pointerID:number)=>void;schedule:()=>void;
}
const DRAG_THRESHOLD=2;
// AppKit supplies its own autoscroll velocity; this browser equivalent is time-based.
const SCROLL_RATE={minimum:120,maximum:900,acceleration:12,maxFrameMs:40};
const sameBox=(a:Box,b:Box)=>a.left===b.left&&a.top===b.top&&a.width===b.width&&a.height===b.height;
const contains=(box:ReaderFoldRect,x:number,y:number)=>x>=box.left&&x<=box.right&&y>=box.top&&y<=box.bottom;
function scrollVelocity(value:number,first:number,last:number) {
  const distance=value<first?value-first:value>last?value-last:0;
  return Math.sign(distance)*Math.min(SCROLL_RATE.maximum,SCROLL_RATE.minimum+Math.abs(distance)*SCROLL_RATE.acceleration);
}

export function ReaderPDFFoldEdges(props:Props) {
  const t=useText(),layer=useRef<HTMLDivElement>(null),controller=useRef<Controller|null>(null);
  const latest=useRef({props,t}),[view,setView]=useState<View|null>(null);
  const accent=useSystemAccentColor(props.previews.length>0);
  const signature=useMemo(()=>JSON.stringify([props.pageCount,props.previews]),[props.pageCount,props.previews]);
  useLayoutEffect(()=>{latest.current={props,t};});
  useLayoutEffect(()=>{controller.current?.schedule();},[props.busy,t]);
  useLayoutEffect(()=>{
    const mountedPort=props.port.current,mountedOverlay=layer.current;
    if(!mountedPort||!mountedOverlay)return;
    const port:HTMLDivElement=mountedPort,overlay:HTMLDivElement=mountedOverlay;
    const initial=latest.current.props;
    const spans=initial.previews.flatMap(fold=>readerFoldSpans(fold,initial.pageCount));
    let live=true,frame=0,lastFrame=0,operation:Drag|null=null,stack:Element|null=null;
    const valid=()=>live&&port.isConnected&&initial.port.current===port&&overlay.isConnected&&layer.current===overlay&&
      !port.closest("[hidden],[inert]")&&!port.dataset.pdfTransition&&port.getClientRects().length>0;
    function release(drag:Drag) {
      if(overlay.isConnected&&overlay.hasPointerCapture(drag.pointerID))overlay.releasePointerCapture(drag.pointerID);
    }
    function schedule(){if(live&&!frame)frame=requestAnimationFrame(paint);}
    function cancel(pointerID?:number) {
      const drag=operation;
      if(!drag||(pointerID!==undefined&&drag.pointerID!==pointerID))return;
      operation=null;release(drag);schedule();
    }
    function handles(viewport:ReaderFoldViewport):Handle[] {
      const result:Handle[]=[];
      spans.forEach((span,index)=>{
        for(const start of [true,false]){
          const key=index+":"+(start?"start":"end");
          const position=operation?.key===key?operation.position:start?span.range.lower:span.range.upper;
          const edge=projectReaderFoldEdge(viewport,position,start);
          if(edge)result.push({key,span,start,rect:edge.rect});
        }
      });
      return result;
    }
    function movePosition(viewport:ReaderFoldViewport,drag:Drag) {
      if(!drag.moved&&Math.hypot(drag.pointer.x-drag.origin.x,drag.pointer.y-drag.origin.y)<DRAG_THRESHOLD)return;
      drag.moved=true;
      const pointer=readerFoldSourcePosition(viewport,drag.pointer.x,drag.pointer.y);
      if(pointer===null)return;
      const next=boundReaderFoldPosition(drag.span,pointer+drag.offset,drag.start);
      if(Math.abs(next-drag.position)>READER_FOLD_MOVE_EPSILON)drag.position=next;
    }
    function paint(time:number) {
      frame=0;
      const elapsed=lastFrame?Math.min(SCROLL_RATE.maxFrameMs,Math.max(0,time-lastFrame))/1000:0;
      lastFrame=time;
      if(!valid()){cancel();setView(null);return;}
      let viewport=readReaderFoldViewport(port),scrolled=false;
      if(operation?.phase==="dragging"){
        movePosition(viewport,operation);
        if(operation.moved&&viewport.windows.length){
          const x=scrollVelocity(operation.pointer.x,viewport.bounds.left,viewport.bounds.right);
          const y=scrollVelocity(operation.pointer.y,viewport.bounds.top,viewport.bounds.bottom);
          if(x||y){
            const left=port.scrollLeft,top=port.scrollTop;
            port.scrollBy({left:x*elapsed,top:y*elapsed,behavior:"instant"});
            scrolled=left!==port.scrollLeft||top!==port.scrollTop;
            if(scrolled){viewport=readReaderFoldViewport(port);movePosition(viewport,operation);}
          }
        }
      }
      const bounds=viewport.bounds,outer=overlay.getBoundingClientRect();
      const sx=overlay.clientWidth?outer.width/overlay.clientWidth:1,sy=overlay.clientHeight?outer.height/overlay.clientHeight:1;
      if(!(sx>0&&sy>0&&bounds.width>0&&bounds.height>0)){setView(null);return;}
      const box:Box={left:(bounds.left-outer.left)/sx,top:(bounds.top-outer.top)/sy,width:bounds.width/sx,height:bounds.height/sy};
      const next:View={box,phase:operation?.phase??null,handles:handles(viewport).map(handle=>({
        key:handle.key,label:latest.current.t(handle.start?"调整折叠起点":"调整折叠终点",handle.start?"Adjust fold start":"Adjust fold end")+": "+handle.span.fold.title,
        box:{left:(handle.rect.left-bounds.left)/sx,top:(handle.rect.top-bounds.top)/sy,width:handle.rect.width/sx,height:handle.rect.height/sy},
      }))};
      setView(previous=>previous&&previous.phase===next.phase&&sameBox(previous.box,next.box)&&previous.handles.length===next.handles.length&&
        previous.handles.every((handle,index)=>{const other=next.handles[index];return handle.key===other.key&&handle.label===other.label&&sameBox(handle.box,other.box);})?previous:next);
      if(scrolled)schedule();
    }
    function begin(event:PointerEvent<HTMLButtonElement>,key:string) {
      if(event.button!==0||!event.isPrimary||latest.current.props.busy||operation||!valid())return;
      const viewport=readReaderFoldViewport(port);
      const hits=handles(viewport).filter(handle=>contains(handle.rect,event.clientX,event.clientY));
      hits.sort((left,right)=>Math.abs(left.rect.top+left.rect.height/2-event.clientY)-Math.abs(right.rect.top+right.rect.height/2-event.clientY));
      const handle=hits[0]??handles(viewport).find(candidate=>candidate.key===key);
      const pointer=readerFoldSourcePosition(viewport,event.clientX,event.clientY);
      if(!handle||pointer===null||!contains(handle.rect,event.clientX,event.clientY))return;
      event.preventDefault();event.stopPropagation();interruptContinuousJump(port);port.focus({preventScroll:true});
      const position=handle.start?handle.span.range.lower:handle.span.range.upper;
      const drag:Drag={key:handle.key,pointerID:event.pointerId,span:{...handle.span,fold:structuredClone(handle.span.fold)},start:handle.start,
        origin:{x:event.clientX,y:event.clientY},pointer:{x:event.clientX,y:event.clientY},offset:position-pointer,position,moved:false,phase:"preparing",prepared:null};
      operation=drag;
      try{overlay.setPointerCapture(event.pointerId);}catch(reason){cancel();latest.current.props.onError(reason);return;}
      const owns=()=>operation===drag&&valid();
      const prepare=latest.current.props.prepare;
      schedule();
      void (async()=>{
        try{
          const prepared=await prepare(drag.span.fold,owns);
          if(!owns())return;
          if(!prepared){cancel();return;}
          drag.prepared=prepared;drag.phase="dragging";schedule();
        }catch(reason){if(owns()){cancel();latest.current.props.onError(reason);}}
      })();
    }
    function move(event:PointerEvent<HTMLDivElement>) {
      const drag=operation;
      if(!drag||drag.pointerID!==event.pointerId||drag.phase==="saving")return;
      if(!valid()){cancel(event.pointerId);return;}
      event.preventDefault();event.stopPropagation();
      drag.pointer={x:event.clientX,y:event.clientY};schedule();
    }
    function end(event:PointerEvent<HTMLDivElement>) {
      const drag=operation;
      if(!drag||drag.pointerID!==event.pointerId||drag.phase==="saving")return;
      event.preventDefault();event.stopPropagation();
      if(drag.phase==="preparing"||!drag.prepared||!valid()){cancel();return;}
      drag.pointer={x:event.clientX,y:event.clientY};
      movePosition(readReaderFoldViewport(port),drag);
      const previous=drag.start?drag.span.range.lower:drag.span.range.upper;
      if(Math.abs(drag.position-previous)<=READER_FOLD_MOVE_EPSILON){cancel();return;}
      const prepared=drag.prepared;
      drag.phase="saving";release(drag);schedule();
      const owns=()=>operation===drag&&valid();
      const next={...drag.span.fold,bands:readerFoldBands(drag.span,drag.start,drag.position)};
      void (async()=>{
        try{if(owns())await prepared.commit(next,owns);}
        catch(reason){if(owns())latest.current.props.onError(reason);}
        finally{if(operation===drag){operation=null;release(drag);schedule();}}
      })();
    }
    const owner:Controller={begin,move,end,cancel,schedule,lost:id=>{if(operation?.pointerID===id&&operation.phase!=="saving")cancel();}};
    controller.current=owner;
    const resize=new ResizeObserver(schedule);
    function observeStack(){
      const next=port.querySelector(":scope > .ar-page-stack");
      if(stack!==next){if(stack)resize.unobserve(stack);stack=next;if(stack)resize.observe(stack);}
      schedule();
    }
    const changes=new MutationObserver(observeStack);
    changes.observe(port,{subtree:true,childList:true,attributes:true,attributeFilter:[
      "class","style","data-pdf-transition","data-pdf-paint-key","data-pdf-paint-ready","data-crop-state","data-reader-source-crop","data-paper-width","data-tile-error",
    ]});
    resize.observe(port);observeStack();
    const blur=()=>cancel(),hidden=()=>{if(document.hidden)cancel();};
    const escape=(event:KeyboardEvent)=>{
      if(operation&&event.key==="Escape"&&!event.isComposing&&event.keyCode!==229){event.preventDefault();event.stopPropagation();cancel();}
    };
    port.addEventListener("scroll",schedule,{passive:true});
    window.addEventListener("resize",schedule);window.addEventListener("blur",blur);
    document.addEventListener("visibilitychange",hidden);document.addEventListener("keydown",escape,true);
    cancelAnimationFrame(frame);frame=0;paint(performance.now());
    return()=>{
      live=false;cancelAnimationFrame(frame);frame=0;
      const drag=operation;operation=null;if(drag)release(drag);
      resize.disconnect();changes.disconnect();
      port.removeEventListener("scroll",schedule);window.removeEventListener("resize",schedule);window.removeEventListener("blur",blur);
      document.removeEventListener("visibilitychange",hidden);document.removeEventListener("keydown",escape,true);
      if(controller.current===owner)controller.current=null;
    };
  },[props.scopeKey,props.port,signature]);
  return <div ref={layer} className="ar-pdf-fold-edges" aria-busy={!!view?.phase}
    style={accent?{color:`rgba(${accent.r*255},${accent.g*255},${accent.b*255},${accent.a})`}:undefined}
    onPointerMove={event=>controller.current?.move(event)} onPointerUp={event=>controller.current?.end(event)}
    onPointerCancel={event=>controller.current?.cancel(event.pointerId)} onLostPointerCapture={event=>controller.current?.lost(event.pointerId)}>
    {view&&<div className="ar-pdf-fold-edge-viewport" style={view.box}>
      {view.handles.map(handle=><button key={handle.key} type="button" tabIndex={-1} className="ar-pdf-fold-edge"
        style={handle.box} disabled={props.busy||!!view.phase} aria-label={handle.label}
        onPointerDown={event=>controller.current?.begin(event,handle.key)}>
        <span className="ar-pdf-fold-edge-line" aria-hidden="true"/><span className="ar-pdf-fold-edge-knob" aria-hidden="true"/>
      </button>)}
    </div>}
  </div>;
}
