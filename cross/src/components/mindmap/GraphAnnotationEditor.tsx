import { forwardRef, useImperativeHandle, useLayoutEffect, useRef, useState, type CSSProperties } from "react";
import { useText } from "../../store/i18n";
import type { Box } from "./GraphSurfaceGeometry";
import type { GraphAnnotationHit } from "./GraphAnnotationHit";
import type { CanvasKeys } from "./MapCanvasLive";
import { systemFont } from "./GraphSurfaceLabels";
import "./GraphAnnotationEditor.css";

export type GraphAnnotationCommitReason="keyboard"|"blur"|"external";
export interface GraphAnnotationEditorHandle {
  active():boolean;
  insert(text:string):void;
  key(input:CanvasKeys):boolean;
  commit():boolean;
  isComposing():boolean;
  position(rect:Box,zoom:number):void;
}
export interface GraphAnnotationEditorProps {
  annotation:GraphAnnotationHit;
  /** The live annotation anchor in CSS pixels, relative to the canvas container. */
  rect:Box;
  value:string;
  zoom:number;
  viewportWidth:number;
  background:string;
  foreground:string;
  accent:string;
  onChange(value:string):void;
  onCommit(value:string,reason:GraphAnnotationCommitReason):void;
  onCancel():void;
  onCompositionChange?(composing:boolean):void;
}
const metrics={minWidth:44,minHeight:18,annotationWidth:110,annotationHeight:28,minFont:9,maxFont:48,
  horizontalInset:6,verticalInset:4,viewportMargin:32,naturalWidthInset:22,contentHeightInset:10};
interface TextMeasurement {value:string;font:number;naturalWidth:number;width:number;contentHeight:number}
const graphemes=typeof Intl.Segmenter==="function"?new Intl.Segmenter(undefined,{granularity:"grapheme"}):null;
function caretStops(value:string):number[] {
  const stops=[0];
  if(graphemes)for(const part of graphemes.segment(value))stops.push(part.index+part.segment.length);
  else {let offset=0;for(const character of value){offset+=character.length;stops.push(offset);}}
  return stops;
}
function adjacentCaret(stops:readonly number[],at:number,forward:boolean):number {
  if(forward)return stops.find(stop=>stop>at)??stops[stops.length-1];
  for(let index=stops.length-1;index>=0;index--)if(stops[index]<at)return stops[index];
  return 0;
}
function moveCaret(input:HTMLTextAreaElement,keys:CanvasKeys):boolean {
  if(!["ArrowLeft","ArrowRight","ArrowUp","ArrowDown","Home","End"].includes(keys.key))return false;
  const {value,selectionStart:start,selectionEnd:end,selectionDirection:direction}=input;
  const anchor=direction==="backward"?end:start,focus=direction==="backward"?start:end,stops=caretStops(value);
  const lineStart=focus>0?value.lastIndexOf("\n",focus-1)+1:0;
  const nextBreak=value.indexOf("\n",focus),lineEnd=nextBreak<0?value.length:nextBreak;
  let target=focus;
  if(keys.key==="ArrowLeft")target=!keys.shiftKey&&start!==end?start:adjacentCaret(stops,focus,false);
  else if(keys.key==="ArrowRight")target=!keys.shiftKey&&start!==end?end:adjacentCaret(stops,focus,true);
  else if(keys.key==="Home")target=lineStart;
  else if(keys.key==="End")target=lineEnd;
  else if(keys.key==="ArrowUp"){
    const previousEnd=Math.max(0,lineStart-1),previousStart=previousEnd>0?value.lastIndexOf("\n",previousEnd-1)+1:0;
    target=lineStart?Math.min(previousStart+focus-lineStart,previousEnd):0;
  }else{
    const nextStart=Math.min(value.length,lineEnd+1),nextEnd=value.indexOf("\n",nextStart);
    target=lineEnd<value.length?Math.min(nextStart+focus-lineStart,nextEnd<0?value.length:nextEnd):value.length;
  }
  // Logical-line movement must never leave the caret inside a Unicode cluster.
  if(!stops.includes(target))target=adjacentCaret(stops,target,false);
  if(keys.shiftKey)input.setSelectionRange(Math.min(anchor,target),Math.max(anchor,target),target<anchor?"backward":target>anchor?"forward":"none");
  else input.setSelectionRange(target,target);
  return true;
}

export const GraphAnnotationEditor=forwardRef<GraphAnnotationEditorHandle,GraphAnnotationEditorProps>(function GraphAnnotationEditor(props,ref){
  const t=useText(),field=useRef<HTMLTextAreaElement>(null),probe=useRef<HTMLDivElement>(null);
  const current=useRef(props);current.current=props;
  const alive=useRef(false),finished=useRef(false),marked=useRef(false);
  const [composing,setComposing]=useState(false);
  const positioned=useRef({rect:props.rect,zoom:props.zoom}),measurement=useRef<TextMeasurement|null>(null);
  function position(rect:Box,zoom:number){
    const input=field.current,measure=probe.current,model=current.current;
    if(!input||!measure||!Number.isFinite(zoom)||zoom<=0)return;
    positioned.current={rect,zoom};
    const baseFont=model.annotation.kind==="summary"?13:model.annotation.kind==="callout"?11:12;
    const font=Math.max(metrics.minFont,Math.min(metrics.maxFont,baseFont*zoom));
    const value=input.value,lineHeight=font+5;
    input.style.fontSize=font+"px";input.style.lineHeight=lineHeight+"px";
    measure.style.fontSize=font+"px";measure.style.lineHeight=lineHeight+"px";
    measure.textContent=value+"\u200b";
    let cached=measurement.current;
    if(!cached||cached.value!==value||cached.font!==font){
      measure.style.width="max-content";measure.style.whiteSpace="pre";
      cached={value,font,naturalWidth:Math.ceil(measure.getBoundingClientRect().width),width:0,contentHeight:0};
    }
    const minWidth=Math.max(metrics.minWidth,metrics.annotationWidth*Math.min(1,zoom));
    const width=Math.min(Math.max(minWidth,rect.width,cached.naturalWidth+metrics.naturalWidthInset),Math.max(140,model.viewportWidth-metrics.viewportMargin));
    const textWidth=Math.max(1,width-metrics.horizontalInset*2);
    if(cached.width!==textWidth){
      measure.style.width=textWidth+"px";measure.style.whiteSpace="pre-wrap";
      cached={...cached,width:textWidth,contentHeight:Math.max(Math.ceil(measure.getBoundingClientRect().height),value.split("\n").length*lineHeight)};
    }
    measurement.current=cached;
    const minHeight=Math.max(metrics.minHeight,metrics.annotationHeight*Math.min(1,zoom));
    const height=Math.max(minHeight,rect.height,cached.contentHeight+metrics.contentHeightInset);
    const insetY=Math.max(metrics.verticalInset,Math.floor((height-cached.contentHeight)*.5));
    input.style.left=rect.x+rect.width/2-width/2+"px";
    input.style.top=rect.y+rect.height/2-height/2+"px";
    input.style.width=width+"px";input.style.height=height+"px";
    input.style.padding=insetY+"px "+metrics.horizontalInset+"px";
  }
  function finish(reason:GraphAnnotationCommitReason):boolean {
    if(!alive.current||marked.current)return false;
    if(finished.current)return true;
    const input=field.current;if(!input)return false;
    finished.current=true;
    current.current.onCommit(input.value,reason);
    return true;
  }
  function cancel(){
    if(!alive.current||finished.current||marked.current)return;
    finished.current=true;current.current.onCancel();
  }
  function active():boolean {
    const input=field.current;
    return alive.current&&!finished.current&&!marked.current&&!!input&&input.isConnected&&
      input===document.activeElement&&!input.readOnly&&!input.disabled&&input.getClientRects().length>0;
  }
  function publishInput(){
    const input=field.current;
    if(!input||!alive.current||finished.current)return;
    current.current={...current.current,value:input.value};
    current.current.onChange(input.value);
    position(positioned.current.rect,positioned.current.zoom);
  }
  function insert(text:string):void {
    const input=field.current;
    if(!input||!active())throw new Error("No unmarked annotation editor is active");
    input.setRangeText(text,input.selectionStart,input.selectionEnd,"end");
    publishInput();
  }
  function routeKey(keys:CanvasKeys,nativeText=false):boolean {
    const input=field.current;
    if(!input||!active())return false;
    const count=Number(keys.shiftKey)+Number(keys.altKey)+Number(keys.metaKey)+Number(keys.ctrlKey);
    if(keys.key==="Escape"&&!count){cancel();return true;}
    if(keys.key==="Enter"){
      if(!count)return finish("keyboard");
      if(count===1){insert("\n");return true;}
      return false;
    }
    if(keys.key==="Tab"&&!keys.altKey&&!keys.metaKey&&!keys.ctrlKey)return finish("keyboard");
    // Physical text editing keeps the browser's native selection, undo and input
    // events. Live commands use these same textarea operations, never a draft copy.
    if(nativeText||keys.altKey)return false;
    const mod=keys.metaKey||keys.ctrlKey;
    if(mod&&keys.key.toLowerCase()==="a"){input.select();return true;}
    if(mod)return false;
    if(moveCaret(input,keys))return true;
    if(keys.key==="Backspace"||keys.key==="Delete"){
      const start=input.selectionStart,end=input.selectionEnd;
      if(start===end){
        const stops=caretStops(input.value);
        input.setSelectionRange(keys.key==="Backspace"?adjacentCaret(stops,start,false):start,
          keys.key==="Delete"?adjacentCaret(stops,end,true):end);
      }
      insert("");return true;
    }
    if([...keys.key].length===1){insert(keys.key);return true;}
    return false;
  }
  useImperativeHandle(ref,()=>({active,insert,key:(input:CanvasKeys)=>routeKey(input),
    commit:()=>finish("external"),isComposing:()=>marked.current,position}));
  useLayoutEffect(()=>{
    alive.current=true;finished.current=false;marked.current=false;setComposing(false);
    const input=field.current;input?.focus({preventScroll:true});input?.select();
    return ()=>{alive.current=false;finished.current=true;if(marked.current)current.current.onCompositionChange?.(false);marked.current=false;};
  },[props.annotation.kind,props.annotation.id]);
  useLayoutEffect(()=>{position(props.rect,props.zoom);},
    [props.rect.x,props.rect.y,props.rect.width,props.rect.height,props.zoom,props.viewportWidth,props.value,props.annotation.kind]);
  useLayoutEffect(()=>{
    const refresh=()=>{measurement.current=null;position(positioned.current.rect,positioned.current.zoom);};
    document.fonts.addEventListener("loadingdone",refresh);
    return ()=>document.fonts.removeEventListener("loadingdone",refresh);
  },[]);
  const style={backgroundColor:props.background,color:props.foreground,caretColor:props.foreground,
    "--annotation-accent":props.accent,fontFamily:systemFont} as CSSProperties;
  return <>
    <textarea ref={field} className="gs-annotation-editor" style={style} value={props.value}
      aria-label={t("编辑注释文字","Edit annotation text")} spellCheck={false}
      data-annotation-kind={props.annotation.kind} data-annotation-id={props.annotation.id}
      data-workbook-editing="true" data-composing={composing?"true":"false"}
      onPointerDown={event=>event.stopPropagation()} onDoubleClick={event=>event.stopPropagation()}
      onChange={publishInput}
      onCompositionStart={()=>{marked.current=true;setComposing(true);current.current.onCompositionChange?.(true);}}
      onCompositionEnd={()=>{
        marked.current=false;setComposing(false);publishInput();current.current.onCompositionChange?.(false);
      }}
      onBlur={()=>{
        if(marked.current){
          queueMicrotask(()=>{if(alive.current&&marked.current)field.current?.focus({preventScroll:true});});
          return;
        }
        finish("blur");
      }}
      onKeyDown={event=>{
        event.stopPropagation();
        if(event.defaultPrevented||marked.current||event.nativeEvent.isComposing||event.nativeEvent.keyCode===229)return;
        if(routeKey(event,true))event.preventDefault();
      }}/>
    <div ref={probe} className="gs-annotation-editor-measure" style={{fontFamily:systemFont}} aria-hidden="true"/>
  </>;
});
