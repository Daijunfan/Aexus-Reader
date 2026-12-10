import { useLayoutEffect } from "react";
import type { RefObject } from "react";
import type { CodableRect } from "../../types/aexus";
import { pageRect } from "./pageGeometry";

/** Keep the compact excerpt controls at their physical selection as the page scrolls or reflows. */
export function useExcerptToolbar(root:RefObject<HTMLElement|null>,hud:RefObject<HTMLElement|null>,id:string|undefined,page:number|undefined,rect:CodableRect|undefined,changed:boolean){
  useLayoutEffect(()=>{
    const host=root.current,bar=hud.current,port=host?.querySelector<HTMLElement>(".ar-reader-scroll");
    if(!host||!bar||!port)return;
    function place(){
      if(!host||!bar||!port)return;
      const base=host.getBoundingClientRect(),view=port.getBoundingClientRect();
      const hits=id?Array.from(port.querySelectorAll<HTMLElement>('[data-excerpt-id="'+CSS.escape(id)+'"]')).map(el=>el.getBoundingClientRect()):[];
      let box=hits.find(r=>r.bottom>view.top&&r.top<view.bottom&&r.right>view.left&&r.left<view.right);
      if(!box&&rect&&page!==undefined){
        const paper=port.querySelector<HTMLElement>('[data-reader-sheet="'+page+'"] .ar-reader-page');
        if(paper){const p=paper.getBoundingClientRect(),width=Number(paper.dataset.paperWidth)||p.width;
          const r=pageRect(rect,width,width*p.height/Math.max(1,p.width),paper.dataset.displayToPage?.split(",").map(Number));box=new DOMRect(p.left+r.x*p.width,p.top+r.y*p.height,r.width*p.width,r.height*p.height);}
      }
      if(!box){bar.style.removeProperty("left");bar.style.removeProperty("top");bar.removeAttribute("data-anchored");return;}
      const w=bar.offsetWidth,h=bar.offsetHeight;
      const x=Math.max(view.left+5,Math.min(view.right-w-5,box.left+box.width/2-w/2));
      const top=box.top-h-6>=view.top?box.top-h-6:Math.min(view.bottom-h-5,Math.max(view.top+5,box.bottom+6));
      bar.dataset.above=String(top<box.top);bar.style.setProperty("--excerpt-arrow",(box.left+box.width/2-x)+"px");
      bar.dataset.anchored="true";bar.style.left=(x-base.left)+"px";bar.style.top=(Math.max(4,top-base.top))+"px";
    }
    place();const observer=new ResizeObserver(place);observer.observe(bar);observer.observe(port);
    port.addEventListener("scroll",place,{passive:true});window.addEventListener("resize",place);
    return()=>{observer.disconnect();port.removeEventListener("scroll",place);window.removeEventListener("resize",place);};
  },[root,hud,id,page,rect,changed]);
}
