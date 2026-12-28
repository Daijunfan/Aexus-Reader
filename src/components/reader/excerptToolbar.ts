import { useLayoutEffect, type RefObject } from "react";
import { useAexusStore } from "../../store/useAexusStore";
import { isContinuousJumpPending } from "./readerContinuousViewport";
import { excerptPage, excerptRegion, type ExcerptSelection } from "./ReaderExcerptMenuActions";

/** Anchor the bar to the whole selection, including wrapped lines and folded slices. */
export function useExcerptToolbar(root:RefObject<HTMLElement|null>,hud:RefObject<HTMLElement|null>,selection:ExcerptSelection|null){
  useLayoutEffect(()=>{
    const host=root.current,bar=hud.current,port=host?.querySelector<HTMLElement>(".ar-reader-scroll");
    if(!host||!bar||!port||!selection)return;
    const motion=!useAexusStore.getState().headlessHost&&!matchMedia("(prefers-reduced-motion: reduce)").matches;
    if(!selection.rects.length){
      delete bar.dataset.hudWaiting;
      delete bar.dataset.anchored;
      bar.style.removeProperty("left");
      bar.style.removeProperty("top");
      return;
    }
    const saved="id" in selection;
    const selector=saved?'[data-excerpt-id="'+CSS.escape(selection.id)+'"]':"[data-draft-selection]";
    const page='[data-reader-sheet="'+excerptPage(selection)+'"]';
    let flip:Animation|undefined;
    const wait=()=>{
      flip?.cancel();
      bar.dataset.hudWaiting="true";
      delete bar.dataset.anchored;
    };
    const place=()=>{
      if(isContinuousJumpPending(port)||port.dataset.pdfTransition)return wait();
      const sheet=port.querySelector<HTMLElement>(page);
      if(!sheet)return wait();
      const base=host.getBoundingClientRect(),view=port.getBoundingClientRect();
      const hits:DOMRect[]=[];
      function include(r:DOMRect,clip?:DOMRect){
        const left=Math.max(r.left,clip?.left??r.left),right=Math.min(r.right,clip?.right??r.right);
        const top=Math.max(r.top,clip?.top??r.top),bottom=Math.min(r.bottom,clip?.bottom??r.bottom);
        if(right>left&&bottom>top&&right>view.left&&left<view.right&&bottom>view.top&&top<view.bottom)
          hits.push(new DOMRect(left,top,right-left,bottom-top));
      }
      for(const el of sheet.querySelectorAll(selector)){
        include(el.getBoundingClientRect(),el.closest(".ar-page-slice")?.getBoundingClientRect());
      }
      if(!saved&&!hits.length){
        const rect=excerptRegion(selection,port);
        if(rect){
          for(const paper of sheet.querySelectorAll<HTMLElement>(".ar-reader-page")){
            const p=paper.getBoundingClientRect();
            if(p.width>0&&p.height>0)include(new DOMRect(p.left+rect.x*p.width,p.top+rect.y*p.height,rect.width*p.width,rect.height*p.height),
              paper.closest(".ar-page-slice")?.getBoundingClientRect());
          }
        }
      }
      if(!hits.length)return wait();
      const center=(Math.min(...hits.map(r=>r.left))+Math.max(...hits.map(r=>r.right)))/2;
      const first=Math.min(...hits.map(r=>r.top)),last=Math.max(...hits.map(r=>r.bottom));
      const room=Math.max(0,view.width-16);
      bar.style.setProperty("--excerpt-room",room+"px");
      const w=Math.min(bar.offsetWidth,room),h=bar.offsetHeight;
      const x=Math.max(view.left+8,Math.min(Math.max(view.left+8,view.right-w-8),center-w/2));
      // The arrow is 7pt high and leaves 10pt between its tip and the text.
      const topLimit=Math.max(base.top+8,view.top+8);
      const above=first-h-17>=topLimit;
      const y=Math.max(topLimit-base.top,Math.min(view.bottom-h-8,above?first-h-17:last+17)-base.top);
      if(motion&&bar.dataset.anchored&&bar.dataset.above!==String(above)){
        flip?.cancel();
        flip=bar.animate([{transform:"translateY("+(bar.offsetTop-y)+"px)"},{transform:"none"}],
          {duration:220,easing:"cubic-bezier(.2,.9,.25,1.05)"});
      }
      bar.dataset.above=String(above);bar.style.setProperty("--excerpt-arrow",(center-x)+"px");
      bar.dataset.anchored="true";bar.style.left=(x-base.left)+"px";bar.style.top=y+"px";
      delete bar.dataset.hudWaiting;
    };
    place();
    if(motion&&bar.dataset.anchored)bar.animate([{opacity:0},{opacity:1}],{duration:140,easing:"ease-out"});
    const size=new ResizeObserver(place);
    size.observe(bar);size.observe(port);
    const stack=port.querySelector(".ar-page-stack");
    if(stack)size.observe(stack);
    const changes=new MutationObserver(place);
    changes.observe(port,{subtree:true,childList:true,attributes:true,
      attributeFilter:["data-pdf-transition","data-reader-focus","data-excerpt-id","data-draft-selection"]});
    const events=["scroll","aexus-pdf-painted","aexus-reader-jump"];
    for(const event of events)port.addEventListener(event,place,{passive:true});
    return()=>{
      flip?.cancel();size.disconnect();changes.disconnect();
      for(const event of events)port.removeEventListener(event,place);
    };
  },[root,hud,selection]);
}
