import { useEffect, useEffectEvent } from "react";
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
      const delta=Math.abs(event.deltaX)>Math.abs(event.deltaY)?event.deltaX:event.deltaY;
      if(!Number.isFinite(delta)||Math.abs(delta)<.01)return;
      event.preventDefault();
      const now=event.timeStamp;
      if(event.deltaMode!==WheelEvent.DOM_DELTA_PIXEL){
        if(now-lastTurn>=120){lastTurn=now;turnPage(delta>0);}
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
