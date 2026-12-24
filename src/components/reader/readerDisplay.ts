import { usePagedWheel } from "./readerPaging";
import { useLayoutEffect } from "react";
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

export function useTextPageWheel(port:RefObject<HTMLDivElement|null>,paged:boolean,turn:(forward:boolean)=>void) {
  usePagedWheel(port,paged,{respectOverflow:false,turn});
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
