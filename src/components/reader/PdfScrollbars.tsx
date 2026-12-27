import { useLayoutEffect, useRef } from "react";
import { interruptContinuousJump } from "./readerContinuousViewport";

/** Classic OS scrollbars take space out of a WebView's scrollport. Keep the real scrollbar in a
 * narrow overlay when that happens so PDFKit's full-width paper fit and native thumb input can coexist. */
export function PdfScrollbars({port,documentId}:{port:{current:HTMLDivElement|null};documentId:string}){
  const vertical=useRef<HTMLDivElement>(null),horizontal=useRef<HTMLDivElement>(null);
  useLayoutEffect(()=>{
    const page=port.current,y=vertical.current,x=horizontal.current;
    const ys=y?.firstElementChild as HTMLElement|null,xs=x?.firstElementChild as HTMLElement|null;
    if(!page||!x||!y||!xs||!ys)return;
    const main=page,barX=x,barY=y,spaceX=xs,spaceY=ys;
    let classic=false,thickness=0,writtenX=0,writtenY=0,stack:Element|null=null;
    function syncTracks(){
      const maxY=Math.max(0,main.scrollHeight-main.clientHeight),maxX=Math.max(0,main.scrollWidth-main.clientWidth);
      barY.hidden=maxY<1;barX.hidden=maxX<1;
      if(!barY.hidden){
        barY.style.width=thickness+1+"px";
        barY.style.bottom=(!barX.hidden?thickness:0)+"px";
        spaceY.style.height=barY.clientHeight+maxY+"px";
      }
      if(!barX.hidden){
        barX.style.height=thickness+1+"px";
        barX.style.insetInlineEnd=(!barY.hidden?thickness:0)+"px";
        spaceX.style.width=barX.clientWidth+maxX+"px";
      }
    }
    function mirror(){
      if(!classic)return;
      syncTracks();
      if(!barX.hidden && barX.scrollLeft!==main.scrollLeft){barX.scrollLeft=main.scrollLeft;writtenX=barX.scrollLeft;}
      if(!barY.hidden && barY.scrollTop!==main.scrollTop){barY.scrollTop=main.scrollTop;writtenY=barY.scrollTop;}
    }
    function metrics(){
      if(!main.isConnected||!main.offsetWidth||!main.offsetHeight)return;
      if(!classic){
        // The port has no CSS borders. Overlay scrollbars report zero loss on both axes.
        thickness=Math.max(main.offsetWidth-main.clientWidth,main.offsetHeight-main.clientHeight);
        if(thickness<=0)return;
        classic=true;main.classList.add("ar-pdf-overlay-host");
      }
      syncTracks();
      mirror();
      // Scroll events produced by changing a spacer (including browser clamping) belong to the mirror.
      writtenX=barX.scrollLeft;writtenY=barY.scrollTop;
    }
    function fromVertical(){
      if(!classic||barY.hidden||barY.scrollTop===writtenY)return;
      interruptContinuousJump(main);writtenY=barY.scrollTop;main.scrollTop=writtenY;
    }
    function fromHorizontal(){
      if(!classic||barX.hidden||barX.scrollLeft===writtenX)return;
      interruptContinuousJump(main);writtenX=barX.scrollLeft;main.scrollLeft=writtenX;
    }
    const size=new ResizeObserver(metrics);
    function observeStack(){
      const next=main.querySelector(":scope > .ar-page-stack");
      if(stack!==next){if(stack)size.unobserve(stack);stack=next;if(stack)size.observe(stack);}
      metrics();
    }
    const children=new MutationObserver(observeStack);
    children.observe(main,{childList:true});size.observe(main);observeStack();
    main.addEventListener("scroll",mirror,{passive:true});
    barY.addEventListener("scroll",fromVertical,{passive:true});
    barX.addEventListener("scroll",fromHorizontal,{passive:true});
    return ()=>{
      size.disconnect();children.disconnect();
      main.removeEventListener("scroll",mirror);
      barY.removeEventListener("scroll",fromVertical);barX.removeEventListener("scroll",fromHorizontal);
      main.classList.remove("ar-pdf-overlay-host");barY.hidden=true;barX.hidden=true;
    };
  },[port,documentId]);
  return <>
    <div ref={vertical} className="ar-pdf-scrollbar ar-pdf-scrollbar-y" tabIndex={-1} aria-hidden="true" hidden><div/></div>
    <div ref={horizontal} className="ar-pdf-scrollbar ar-pdf-scrollbar-x" tabIndex={-1} aria-hidden="true" hidden><div/></div>
  </>;
}
