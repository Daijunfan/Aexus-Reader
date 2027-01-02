import { useLayoutEffect, useRef, type ReactNode } from "react";
import { isInsideFloatingOverlay } from "../common/AxSelect";

export type CardPanel="review-actions"|"color"|"comment-actions"|"image"|"formula"|"hierarchy"|"more";
export interface CardAnchor {panel:CardPanel;button:HTMLElement;block?:string;point?:{x:number;y:number}}

export function focusCardAnchor(element:HTMLElement){
  if(!element.isConnected||!element.getClientRects().length||element.closest("[inert]")||
    element instanceof HTMLButtonElement&&element.disabled)return;
  element.focus({preventScroll:true});
}

const inset=12, gap=8, arrowMargin=22;
const clamp=(value:number,min:number,max:number)=>Math.max(min,Math.min(max,value));

function placeMenu(panel:HTMLElement,arrow:HTMLElement|null,anchor:CardAnchor,stage:Element){
  const {button,point}=anchor;
  if(!button.isConnected||!stage.isConnected||!button.getClientRects().length)return false;
  const bounds=stage.getBoundingClientRect(),a=button.getBoundingClientRect();
  const left=Math.max(0,bounds.left)+inset,right=Math.min(innerWidth,bounds.right)-inset;
  const top=Math.max(0,bounds.top)+inset,bottom=Math.min(innerHeight,bounds.bottom)-inset;
  const scroller=button.closest(".study-card-paper")?.getBoundingClientRect();
  if(right<=left||bottom<=top||a.right<=left||a.left>=right||
     a.bottom<=Math.max(top,scroller?.top??top)||a.top>=Math.min(bottom,scroller?.bottom??bottom))return false;

  panel.style.maxWidth=(right-left)+"px";
  if(point)panel.style.maxHeight=(bottom-top)+"px";
  const size=panel.getBoundingClientRect(),width=size.width;
  let x:number,y:number;
  if(point){
    x=clamp(point.x+width>right?point.x-width:point.x,left,right-width);
    y=clamp(point.y+size.height>bottom?point.y-size.height:point.y,top,bottom-size.height);
  }else{
    // Header and comment controls prefer a bottom arrow. Keep the toolbar outside the available area.
    const preferAbove=anchor.panel==="color"||anchor.panel==="review-actions"||anchor.panel==="comment-actions";
    const above=a.top-top-gap,below=bottom-a.bottom-gap;
    // Measure overflow without expanding a constrained menu and resetting its current scroll.
    const wanted=size.height+Math.max(0,panel.scrollHeight-panel.clientHeight);
    const useAbove=preferAbove ? above>=wanted || above>=below : below<wanted && above>below;
    const available=Math.max(0,useAbove?above:below);
    if(!available)return false;
    panel.style.maxHeight=available+"px";
    const height=panel.getBoundingClientRect().height,center=a.left+a.width/2;
    x=clamp(center-width/2,left,right-width);
    y=clamp(useAbove?a.top-gap-height:a.bottom+gap,top,bottom-height);
    if(arrow){
      const margin=Math.min(arrowMargin,width/2);
      arrow.style.left=clamp(center,x+margin,x+width-margin)+"px";
      arrow.style.top=(useAbove?y+height:y)+"px";
      arrow.dataset.edge=useAbove?"bottom":"top";
    }
  }
  panel.style.left=x+"px";panel.style.top=y+"px";
  return true;
}

export function StudyCardPopover({anchor,label,close,children}:{anchor:CardAnchor;label:string;close:()=>void;children:ReactNode}){
  const ref=useRef<HTMLDivElement>(null),arrow=useRef<HTMLSpanElement>(null);
  const reposition=useRef<(()=>void)|null>(null);
  const closeRef=useRef(close);
  useLayoutEffect(()=>{closeRef.current=close;});
  useLayoutEffect(()=>{
    const el=ref.current,editor=el?.closest(".study-rich-card");
    const stage=editor?.closest(".study-shell")?.querySelector(".study-stage");
    if(!el||!editor||!stage||!editor.contains(anchor.button)){closeRef.current();return;}
    const position=()=>{
      if(!editor.contains(anchor.button)||!placeMenu(el,arrow.current,anchor,stage))closeRef.current();
    };
    reposition.current=position;
    let pending=0;
    const schedule=()=>{if(!pending)pending=requestAnimationFrame(()=>{pending=0;position();});};
    const ob=new ResizeObserver(schedule);
    for(const target of [el,anchor.button,stage,editor])ob.observe(target);
    const outside=(event:PointerEvent)=>{if(event.target instanceof Node&&!isInsideFloatingOverlay(event.target)&&!el.contains(event.target)&&!anchor.button.contains(event.target))closeRef.current();};
    const keys=(event:KeyboardEvent)=>{
      if(event.defaultPrevented||event.isComposing||event.keyCode===229)return;
      const active=document.activeElement,inside=el.contains(active);
      if(!inside&&!anchor.button.contains(active))return;
      const dialog=active?.closest('dialog[open],[role="dialog"]');
      if(dialog&&dialog!==el&&!dialog.contains(anchor.button))return;
      if(event.key==="Escape"){event.preventDefault();event.stopImmediatePropagation();closeRef.current();focusCardAnchor(anchor.button);return;}
      if(!inside)return;
      const buttons=Array.from(el.querySelectorAll<HTMLButtonElement>("button:not(:disabled)"));
      if(!buttons.length)return;
      const at=buttons.indexOf(document.activeElement as HTMLButtonElement);
      if(event.key==="ArrowDown"||event.key==="ArrowUp"){
        event.preventDefault();buttons[(at+(event.key==="ArrowDown"?1:-1)+buttons.length)%buttons.length].focus();
      }
    };
    const frame=requestAnimationFrame(()=>el.querySelector<HTMLButtonElement>("button:not(:disabled)")?.focus({preventScroll:true}));
    document.addEventListener("pointerdown",outside,true);window.addEventListener("keydown",keys,true);
    window.addEventListener("resize",schedule);window.addEventListener("scroll",schedule,true);
    return()=>{
      reposition.current=null;cancelAnimationFrame(pending);cancelAnimationFrame(frame);ob.disconnect();
      document.removeEventListener("pointerdown",outside,true);window.removeEventListener("keydown",keys,true);
      window.removeEventListener("resize",schedule);window.removeEventListener("scroll",schedule,true);
    };
  },[anchor]);
  // Dragging the editor changes its committed position without resizing the trigger or the menu.
  useLayoutEffect(()=>{reposition.current?.();});
  return <>
    <div ref={ref} role="dialog" aria-label={label} data-card-panel={anchor.panel} data-comment-id={anchor.block}
      className="study-card-popover">{children}</div>
    {!anchor.point&&<span ref={arrow} className="study-card-popover-arrow" aria-hidden="true"/>}
  </>;
}
