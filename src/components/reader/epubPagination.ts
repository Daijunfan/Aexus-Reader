import { useLayoutEffect, useState } from "react";
import type { RefObject } from "react";
import type { ExcerptPageMargin } from "./ReaderExcerptMenu";

import { epubOffset,epubGlyph } from "./epubInkGeometry";
import type { ParsedEpub } from "../../types/aexus";

type Columns={stride:number;starts:Range[];anchor?:{step:number;marker:Range}};
const spreads=new WeakMap<HTMLElement,Columns>();
const restoredLines=new WeakMap<HTMLElement,{top:number;offset:number}>();
function spreadMarker(columns:Columns,step:number){
  return columns.anchor?.step===step?columns.anchor.marker:columns.starts[step];
}

export function useEpubColumns(ref:RefObject<HTMLDivElement|null>,enabled:boolean,pageMargin:ExcerptPageMargin="none"){
  // A spread can change size or reflow without changing chapters. Retain the
  // first character of each spread, as EPUBNativeSpreadView does for TextKit.
  const [layout,setLayout]=useState({leaves:0,width:0,height:0,outer:0,gutter:0,verticalMargin:0,pageWidth:0,pageHeight:0,stride:0});
  useLayoutEffect(()=>{
    const surface=ref.current,port=surface?.closest<HTMLElement>(".ar-reader-scroll"),article=surface?.querySelector<HTMLElement>(".ar-reader-article");
    if(!enabled||!surface||!port||!article){if(article)spreads.delete(article);setLayout(v=>v.leaves?{leaves:0,width:0,height:0,outer:0,gutter:0,verticalMargin:0,pageWidth:0,pageHeight:0,stride:0}:v);return;}
    let alive=true;
    function measure(){
      if(!alive||!surface||!port||!article)return;
      const bounds=port.getBoundingClientRect(),width=bounds.width,height=bounds.height;
      if(width<=0||height<=0)return;
      const old=spreads.get(article),spread=old?Math.round(port.scrollLeft/old.stride):0;
      const anchor=old&&spreadMarker(old,spread);
      surface.style.setProperty("--epub-port-width",width+"px");
      surface.style.setProperty("--epub-port-height",height+"px");
      const style=getComputedStyle(article);
      // EPUBNativeSpreadView uses real paper margins and a gutter, then reflows
      // the same source through the two visible page containers.
      const outer=width>600?16:6,gutter=width>600?16:10,verticalMargin=height>400?12:4;
      const pageWidth=Math.max(100,(width-outer*2-gutter)/2),pageHeight=Math.max(80,height-verticalMargin*2);
      surface.style.setProperty("--epub-half-gutter",gutter/2+"px");
      surface.style.setProperty("--epub-seam-inset",6-verticalMargin+"px");
      const inset=Math.min(parseFloat(style.getPropertyValue("--ar-inline-inset"))||52,Math.max(16,pageWidth*.16));
      const requestedMargin=parseFloat(style.getPropertyValue("--ar-note-margin"))||0;
      const noteMargin=Math.min(requestedMargin,pageWidth*.35);
      const leftMargin=requestedMargin>0?noteMargin*(parseFloat(style.getPropertyValue("--ar-note-margin-left"))||0)/requestedMargin:0;
      const topMargin=parseFloat(style.getPropertyValue("--ar-note-margin-top"))||0;
      const bottomMargin=parseFloat(style.getPropertyValue("--ar-note-margin-bottom"))||0;
      const vertical=Math.min(parseFloat(style.getPropertyValue("--ar-block-inset"))||41.6,Math.max(16,pageHeight*.12));
      const leafWidth=pageWidth+gutter,stride=leafWidth*2;
      surface.style.setProperty("--epub-column-gap",(inset*2+gutter+noteMargin)+"px");
      surface.style.setProperty("--epub-article-width",(pageWidth*2-inset*2+gutter-noteMargin)+"px");
      surface.style.setProperty("--epub-content-height",Math.max(80,pageHeight-vertical*2-topMargin-bottomMargin)+"px");
      surface.style.setProperty("--epub-text-left",(outer+inset+leftMargin)+"px");
      surface.style.setProperty("--epub-text-top",(verticalMargin+vertical+topMargin)+"px");
      const origin=article.getBoundingClientRect().left;
      // The multicolumn article itself remains viewport-wide. Read real line and image fragments
      // to count the last occupied leaf, including a short chapter with a blank facing page.
      let right=origin;
      const starts:Range[]=[];
      const walk=document.createTreeWalker(article,NodeFilter.SHOW_TEXT),range=document.createRange();
      while(walk.nextNode()){
        if(!walk.currentNode.textContent?.trim())continue;
        range.selectNodeContents(walk.currentNode);
        for(const rect of range.getClientRects()){
          if(!rect.width||!rect.height)continue;
          right=Math.max(right,rect.right);
          const page=Math.floor((rect.left-origin+.5)/stride);
          if(page<1||starts[page])continue;
          // A paragraph may span several spreads. Locate the first glyph on
          // the new spread without measuring every character in the chapter.
          const node=walk.currentNode as Text,marker=document.createRange();
          let lo=0,hi=node.length-1;
          while(lo<hi){
            const mid=(lo+hi)>>1;
            marker.setStart(node,mid);marker.setEnd(node,mid+1);
            if(marker.getBoundingClientRect().left-origin+.5<page*stride)lo=mid+1;else hi=mid;
          }
          marker.setStart(node,lo);marker.setEnd(node,lo+1);starts[page]=marker;
        }
      }
      article.querySelectorAll("img,table").forEach(el=>{for(const rect of Array.from(el.getClientRects()))right=Math.max(right,rect.right);});
      const leaves=Math.max(1,Math.ceil((right-origin-.25)/leafWidth));
      surface.style.setProperty("--epub-flow-width",((Math.ceil(leaves/2)-1)*stride+width)+"px");
      const columns:Columns={stride,starts};
      spreads.set(article,columns);
      if(spread||anchor){
        const marker=anchor&&article.contains(anchor.startContainer)?anchor:undefined;
        const target=marker?Math.floor((marker.getBoundingClientRect().left-origin+.5)/stride):spread;
        const step=Math.max(0,Math.min(Math.ceil(leaves/2)-1,target));
        // A slider drag can reflow the same passage many times. Keep its actual
        // glyph instead of walking backwards to each newly computed spread start.
        if(marker)columns.anchor={step,marker};
        port.scrollLeft=step*stride;
      }
      setLayout(old=>old.leaves===leaves&&old.width===width&&old.height===height?old:{leaves,width,height,outer,gutter,verticalMargin,pageWidth,pageHeight,stride});
    }
    measure();const resize=new ResizeObserver(measure);resize.observe(port);resize.observe(article);
    const changes=new MutationObserver(measure);
    changes.observe(article,{childList:true,attributes:true,attributeFilter:["style"]});
    article.addEventListener("load",measure,true);void document.fonts.ready.then(measure);
    return()=>{alive=false;resize.disconnect();changes.disconnect();article.removeEventListener("load",measure,true);};
  },[enabled,ref,pageMargin]);
  return layout;
}
export function epubViewport(port:HTMLElement){
  const spread=port.querySelector<HTMLElement>(".ar-epub-flow[data-epub-leaves]");
  if(spread){
    const pages=Math.max(1,Number(spread.dataset.epubLeaves)||1),stride=Math.max(1,Number(spread.dataset.epubStride)||port.clientWidth),views=Math.ceil(pages/2);
    const index=Math.max(0,Math.min(views-1,Math.round(port.scrollLeft/stride)));
    return {axis:"x" as const,pages,index:index*2,views,step:index,stride,maximum:Math.max(0,(views-1)*stride),fraction:views>1?index/(views-1):0};
  }
  const height=Math.max(1,port.clientHeight),maximum=Math.max(0,port.scrollHeight-height),stride=Math.max(1,height-Math.min(32,height*.08));
  const pages=Math.ceil(maximum/stride)+1,index=port.scrollTop>=maximum-.5?pages-1:Math.max(0,Math.floor(port.scrollTop/stride+.001));
  return {axis:"y" as const,pages,index,views:pages,step:index,stride,maximum,fraction:maximum?Math.max(0,Math.min(1,port.scrollTop/maximum)):0};
}
function chapterArticle(port:HTMLElement,page:number) {
  return port.querySelector<HTMLElement>('[data-reader-sheet="'+page+'"] .ar-epub-article');
}

export function epubAnchor(port:HTMLElement,page:number) {
  const article=chapterArticle(port,page);
  if(!article)return;
  const bounds=article.getBoundingClientRect(),view=port.getBoundingClientRect();
  const columns=spreads.get(article),step=columns?Math.round(port.scrollLeft/columns.stride):0;
  const fraction=columns?epubViewport(port).fraction:
    Math.max(0,Math.min(1,(view.top-bounds.top)/Math.max(1,bounds.height-port.clientHeight)));
  // Reflow may wrap the old first glyph into the middle of a line. Keep that
  // exact character until scrolling changes the paragraph under the viewport.
  const line=restoredLines.get(article);
  if(line&&!columns&&Math.abs(view.top-bounds.top-line.top)<1)return {offset:line.offset,fraction};
  if(line)restoredLines.delete(article);
  const marker=columns&&spreadMarker(columns,step);
  const offset=!marker&&fraction===0?0:epubOffset(article,marker,{
    x:bounds.left+parseFloat(getComputedStyle(article).paddingLeft)+2,y:view.top+4,
  });
  return {offset,fraction};
}

export function readEpubPosition(port:HTMLElement,page:number,book:ParsedEpub) {
  const position=epubAnchor(port,page);
  if(!position)return;
  const {offset,fraction}=position;
  let total=0,read=0;
  book.chapters.forEach((chapter,i)=>{
    const length=Math.max(1,chapter.plainText.length);
    total+=length;if(i<=page)read+=length*(i===page?fraction:1);
  });
  return {offset,progress:read/Math.max(1,total)};
}

export function restoreEpubPosition(port:HTMLElement,page:number,offset:number){
  const article=chapterArticle(port,page);
  if(!article)return;
  const columns=spreads.get(article),view=port.getBoundingClientRect();
  restoredLines.delete(article);
  const point=offset?epubGlyph(article,offset):null;
  if(columns){
    const step=point?Math.floor((point.x-article.getBoundingClientRect().left+.5)/columns.stride):0;
    columns.anchor=point?{step,marker:point.range}:undefined;
    port.scrollLeft=step*columns.stride;
  }else{
    port.scrollTop+=(point?.y??article.getBoundingClientRect().top)-view.top;
    if(point)restoredLines.set(article,{top:view.top-article.getBoundingClientRect().top,offset});
  }
}

const spreadTurns = new WeakMap<HTMLElement, { outgoing: HTMLElement; layers: Animation[] }>();

export function cancelEpubSpreadTurn(port: HTMLElement) {
  const turn = spreadTurns.get(port);
  if (!turn) return;
  spreadTurns.delete(port);
  turn.outgoing.remove();
  turn.layers.forEach(layer => layer.cancel());
}

export async function scrollEpubView(port:HTMLElement,index:number,animate=false){
  const v=epubViewport(port),position=Math.min(v.maximum,Math.max(0,index)*v.stride);
  if (v.axis === "y") {
    port.scrollTo({top:position,behavior:"instant"});
    return;
  }
  const previous = port.scrollLeft, parent = port.parentElement, width = port.clientWidth;
  cancelEpubSpreadTurn(port);
  if (!animate || document.hidden || !parent || !width || Math.abs(previous - position) < 1 || matchMedia("(prefers-reduced-motion: reduce)").matches) {
    port.scrollTo({left:position,top:0,behavior:"instant"});
    return;
  }

  // EPUBNativeSpreadView pushes the entire outgoing spread while the newly
  // committed spread enters from the other side, even for a nonadjacent seek.
  const outgoing = port.cloneNode(true) as HTMLElement;
  outgoing.classList.replace("ar-reader-scroll", "ar-epub-turn-outgoing");
  outgoing.inert = true;
  outgoing.setAttribute("aria-hidden", "true");
  outgoing.removeAttribute("tabindex");
  for (const element of outgoing.querySelectorAll("[id],[data-reader-sheet],[data-page-index],[data-excerpt-id],[data-epub-leaf],[data-control-id]")) {
    for (const name of ["id", "data-reader-sheet", "data-page-index", "data-excerpt-id", "data-epub-leaf", "data-control-id"]) {
      element.removeAttribute(name);
    }
  }
  parent.append(outgoing);
  outgoing.scrollTo({left:previous,top:0,behavior:"instant"});
  port.scrollTo({left:position,top:0,behavior:"instant"});

  const offset = position > previous ? width : -width;
  const timing = { duration: 160, easing: "cubic-bezier(0.22, 1, 0.36, 1)" };
  const layers = [
    outgoing.animate([{ transform: "translateX(0)" }, { transform: `translateX(${-offset}px)` }], timing),
    port.animate([{ transform: `translateX(${offset}px)` }, { transform: "translateX(0)" }], timing),
  ];
  spreadTurns.set(port, { outgoing, layers });
  let finishTimer: number | undefined;
  try {
    // A background WKWebView can pause its compositor while CLI commands keep running.
    await Promise.race([
      Promise.all(layers.map(layer => layer.finished)),
      new Promise<void>(resolve => { finishTimer = window.setTimeout(resolve, timing.duration + 50); }),
    ]);
  } catch (error) {
    if (!(error instanceof DOMException && error.name === "AbortError")) throw error;
  } finally {
    window.clearTimeout(finishTimer);
    if (spreadTurns.get(port)?.outgoing === outgoing) cancelEpubSpreadTurn(port);
  }
}
