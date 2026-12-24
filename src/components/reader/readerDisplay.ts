import { useEffect, useEffectEvent, useLayoutEffect } from "react";
import type { RefObject } from "react";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument } from "../../types/aexus";
import { epubViewport, scrollEpubView } from "./epubPagination";

export type ReaderDisplay="single"|"spread"|"continuous";
const nativeModes={single:"singlePage",spread:"twoPage",continuous:"continuous"} as const;
export function displayForFormat(format:AexusDocument["format"],stored:string|undefined):ReaderDisplay {
  if(format!=="pdf" && format!=="epub" && format!=="markdown")return "single";
  if(stored==="twoPage")return format==="markdown"?"single":"spread";
  return stored==="singlePage"?"single":"continuous";
}
export async function persistReaderDisplay(mode:ReaderDisplay) {
  const {settings,setSetting}=useAexusStore.getState();
  const value=nativeModes[mode];
  if((settings["reader.display-mode"]??settings["reader.display_mode"])===value)return;
  await setSetting("reader.display-mode",value);
  if(useAexusStore.getState().settings["reader.display-mode"]!==value)throw new Error("The reading direction could not be saved");
}

/** One trackpad gesture turns one measured text viewport, even if momentum continues. */
export function useTextPageWheel(port:RefObject<HTMLDivElement|null>,paged:boolean,turn:(forward:boolean)=>void) {
  const turnPage = useEffectEvent(turn);
  useEffect(()=>{
    const host=port.current;
    if(!paged||!host)return;
    let previous=0,lastTurn=0,travel=0,turned=false;
    function wheel(event:WheelEvent) {
      if(event.ctrlKey||event.metaKey||event.altKey||event.defaultPrevented)return;
      const block=event.target instanceof Element&&event.target.closest(".ar-reader-article :is(table,pre,figure,.katex-display)");
      const horizontal=Math.abs(event.deltaX)>Math.abs(event.deltaY);
      if(block&&(horizontal||event.shiftKey?block.scrollWidth>block.clientWidth:block.scrollHeight>block.clientHeight))return;
      const delta=horizontal?event.deltaX:event.deltaY;
      if(!Number.isFinite(delta)||Math.abs(delta)<.01)return;
      event.preventDefault();
      const now=event.timeStamp;
      const isMac=useAexusStore.getState().platform==="macos";
      const discreteNotch = event.deltaMode!==WheelEvent.DOM_DELTA_PIXEL
        || (!isMac && event.deltaX===0 && Math.abs(event.deltaY)>=48 && now-previous>=60);
      if(discreteNotch){
        previous=now;
        if(now-lastTurn>=140){turned=true;lastTurn=now;turnPage(delta>0);}
        return;
      }
      if(now-previous>250){travel=0;turned=false;}
      previous=now;
      if(turned)return;
      if(travel*delta<0)travel=0;
      travel+=delta;
      if(Math.abs(travel)>=24){turned=true;lastTurn=now;turnPage(travel>0);}
    }
    host.addEventListener("wheel",wheel,{passive:false});
    return ()=>host.removeEventListener("wheel",wheel);
  },[port,paged]);
}

export function moveTextViewport(port:HTMLElement,direction:number) {
  const view=epubViewport(port);
  void scrollEpubView(port,Math.max(0,Math.min(view.views-1,view.step+direction)));
}

export function readerStackWidth(doc:AexusDocument,viewportWidth:number,mode:ReaderDisplay,
  continuousSpread:boolean,paperWidth:number,zoom:number) {
  if(doc.format==="pdf" && viewportWidth){
    const available=viewportWidth-(viewportWidth>=980?32:0);
    return Math.min(available,mode!=="spread"&&!continuousSpread&&paperWidth>=420?paperWidth*1.32:Infinity)*zoom;
  }
  if(doc.format==="epub" && mode!=="spread" && viewportWidth>0){
    if(doc.smartCropEnabled||viewportWidth<=420)return viewportWidth;
    const available=Math.max(0,viewportWidth-(viewportWidth>=640?36:20));
    return Math.min(available,Math.max(240,820*Math.max(.25,Math.min(1.85,zoom))));
  }
  if(doc.format==="image"&&viewportWidth>0)return viewportWidth*zoom;
  return ((doc.format==="epub"||doc.format==="markdown"?1:zoom)*100)+"%";
}

export function useActiveReaderRow(list:RefObject<HTMLElement|null>,active:string|number|null,tab:number) {
  useLayoutEffect(()=>{
    const host=list.current;
    const row=host?.querySelector<HTMLElement>('[aria-current="location"],[data-current-page="true"]');
    if(!host||!row||active===null)return;
    const item=row.getBoundingClientRect(),view=host.getBoundingClientRect();
    if(item.top<view.top)host.scrollTop+=item.top-view.top;
    else if(item.bottom>view.bottom)host.scrollTop+=item.bottom-view.bottom;
  },[list,active,tab]);
}
