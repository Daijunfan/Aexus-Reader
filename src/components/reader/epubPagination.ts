import { useLayoutEffect, useState } from "react";
import type { RefObject, ReactNode } from "react";

export function useEpubColumns(ref:RefObject<HTMLDivElement|null>,enabled:boolean,content:ReactNode){
  const [layout,setLayout]=useState({leaves:0,width:0,height:0});
  useLayoutEffect(()=>{
    const surface=ref.current,port=surface?.closest<HTMLElement>(".ar-reader-scroll"),article=surface?.querySelector<HTMLElement>(".ar-reader-article");
    if(!enabled||!surface||!port||!article){setLayout(v=>v.leaves?{leaves:0,width:0,height:0}:v);return;}
    let alive=true;
    function measure(){
      if(!alive||!surface||!port||!article)return;
      const width=Math.floor(port.clientWidth),height=Math.floor(port.clientHeight);
      if(width<=0||height<=0)return;
      surface.style.setProperty("--epub-port-width",width+"px");
      surface.style.setProperty("--epub-port-height",height+"px");
      const padding=parseFloat(getComputedStyle(article).paddingInlineStart)||0;
      surface.style.setProperty("--epub-column-gap",Math.min(width*.45,padding*2)+"px");
      const origin=article.getBoundingClientRect().left,leafWidth=width/2;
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
      surface.style.setProperty("--epub-flow-width",Math.ceil(leaves/2)*width+"px");
      setLayout(old=>old.leaves===leaves&&old.width===width&&old.height===height?old:{leaves,width,height});
    }
    measure();const resize=new ResizeObserver(measure);resize.observe(port);resize.observe(article);
    article.addEventListener("load",measure,true);void document.fonts.ready.then(measure);
    return()=>{alive=false;resize.disconnect();article.removeEventListener("load",measure,true);};
  },[enabled,ref,content]);
  return layout;
}
export function epubViewport(port:HTMLElement){
  const spread=port.querySelector<HTMLElement>(".ar-epub-flow[data-epub-leaves]");
  if(spread){
    const pages=Math.max(1,Number(spread.dataset.epubLeaves)||1),stride=Math.max(1,port.clientWidth),views=Math.ceil(pages/2);
    const index=Math.max(0,Math.min(views-1,Math.round(port.scrollLeft/stride)));
    return {axis:"x" as const,pages,index:index*2,views,step:index,stride,maximum:Math.max(0,(views-1)*stride),fraction:views>1?index/(views-1):0};
  }
  const height=Math.max(1,port.clientHeight),maximum=Math.max(0,port.scrollHeight-height),stride=Math.max(1,height-Math.min(32,height*.08));
  const pages=Math.ceil(maximum/stride)+1,index=port.scrollTop>=maximum-.5?pages-1:Math.max(0,Math.floor(port.scrollTop/stride+.001));
  return {axis:"y" as const,pages,index,views:pages,step:index,stride,maximum,fraction:maximum?Math.max(0,Math.min(1,port.scrollTop/maximum)):0};
}
export function scrollEpubView(port:HTMLElement,index:number){
  const v=epubViewport(port),position=Math.min(v.maximum,Math.max(0,index)*v.stride);
  if(v.axis==="x")port.scrollTo({left:position,top:0,behavior:"instant"});else port.scrollTo({top:position,behavior:"instant"});
}
