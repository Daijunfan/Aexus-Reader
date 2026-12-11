import { useLayoutEffect, useState } from "react";
import type { RefObject, ReactNode } from "react";
import type { ExcerptPageMargin } from "./ReaderExcerptMenu";

export function useEpubColumns(ref:RefObject<HTMLDivElement|null>,enabled:boolean,content:ReactNode,pageMargin:ExcerptPageMargin="none"){
  const [layout,setLayout]=useState({leaves:0,width:0,height:0,outer:0,gutter:0,verticalMargin:0,pageWidth:0,pageHeight:0,stride:0});
  useLayoutEffect(()=>{
    const surface=ref.current,port=surface?.closest<HTMLElement>(".ar-reader-scroll"),article=surface?.querySelector<HTMLElement>(".ar-reader-article");
    if(!enabled||!surface||!port||!article){setLayout(v=>v.leaves?{leaves:0,width:0,height:0,outer:0,gutter:0,verticalMargin:0,pageWidth:0,pageHeight:0,stride:0}:v);return;}
    let alive=true;
    function measure(){
      if(!alive||!surface||!port||!article)return;
      const bounds=port.getBoundingClientRect(),width=bounds.width,height=bounds.height;
      if(width<=0||height<=0)return;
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
      const walk=document.createTreeWalker(article,NodeFilter.SHOW_TEXT),range=document.createRange();
      while(walk.nextNode()){
        if(!walk.currentNode.textContent?.trim())continue;
        range.selectNodeContents(walk.currentNode);
        for(const rect of Array.from(range.getClientRects()))if(rect.width>0&&rect.height>0)right=Math.max(right,rect.right);
      }
      article.querySelectorAll("img,table").forEach(el=>{for(const rect of Array.from(el.getClientRects()))right=Math.max(right,rect.right);});
      const leaves=Math.max(1,Math.ceil((right-origin-.25)/leafWidth));
      surface.style.setProperty("--epub-flow-width",((Math.ceil(leaves/2)-1)*stride+width)+"px");
      setLayout(old=>old.leaves===leaves&&old.width===width&&old.height===height?old:{leaves,width,height,outer,gutter,verticalMargin,pageWidth,pageHeight,stride});
    }
    measure();const resize=new ResizeObserver(measure);resize.observe(port);resize.observe(article);
    article.addEventListener("load",measure,true);void document.fonts.ready.then(measure);
    return()=>{alive=false;resize.disconnect();article.removeEventListener("load",measure,true);};
  },[enabled,ref,content,pageMargin]);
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
