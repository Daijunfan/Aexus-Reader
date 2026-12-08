import { useLayoutEffect, useRef, useState, type ReactNode } from "react";

export type CardPanel="review-actions"|"color"|"comment-actions"|"image"|"formula"|"hierarchy"|"more";
export interface CardAnchor {panel:CardPanel;button:HTMLButtonElement;block?:string}

export function StudyCardPopover({anchor,label,close,children}:{anchor:CardAnchor;label:string;close:()=>void;children:ReactNode}){
  const ref=useRef<HTMLDivElement>(null);
  const [point,setPoint]=useState<{left:number;top:number}|null>(null);
  const closeRef=useRef(close);
  useLayoutEffect(()=>{closeRef.current=close;});
  useLayoutEffect(()=>{
    const el=ref.current;if(!el)return;
    function position(){
      if(!anchor.button.isConnected){closeRef.current();return;}
      const a=anchor.button.getBoundingClientRect(),p=el!.getBoundingClientRect();
      const leading=anchor.panel==="comment-actions";
      const below=anchor.panel==="review-actions"||anchor.panel==="color";
      let x=leading?a.left-p.width-7:a.left+a.width/2-p.width/2;
      let y=leading?a.top+a.height/2-p.height/2:below?a.bottom+6:a.top-p.height-6;
      if(leading&&x<6)x=a.right+6;
      if(below&&y+p.height>innerHeight-5&&a.top>p.height)y=a.top-p.height-6;
      if(!leading&&!below&&y<5&&a.bottom+p.height<innerHeight)y=a.bottom+6;
      setPoint({left:Math.max(5,Math.min(innerWidth-p.width-5,x)),top:Math.max(5,Math.min(innerHeight-p.height-5,y))});
    }
    position();
    const ob=new ResizeObserver(position);ob.observe(el);ob.observe(anchor.button);
    const outside=(event:PointerEvent)=>{if(event.target instanceof Node&&!el.contains(event.target)&&!anchor.button.contains(event.target))closeRef.current();};
    const keys=(event:KeyboardEvent)=>{
      if(event.key==="Escape"&&!event.isComposing){event.preventDefault();event.stopImmediatePropagation();closeRef.current();anchor.button.focus();return;}
      if(!el.contains(document.activeElement))return;
      const buttons=Array.from(el.querySelectorAll<HTMLButtonElement>("button:not(:disabled)"));
      if(!buttons.length)return;
      const at=buttons.indexOf(document.activeElement as HTMLButtonElement);
      if(event.key==="ArrowDown"||event.key==="ArrowUp"){
        event.preventDefault();buttons[(at+(event.key==="ArrowDown"?1:-1)+buttons.length)%buttons.length].focus();
      }
    };
    const frame=requestAnimationFrame(()=>el.querySelector<HTMLButtonElement>("button:not(:disabled)")?.focus({preventScroll:true}));
    document.addEventListener("pointerdown",outside,true);window.addEventListener("keydown",keys,true);
    window.addEventListener("resize",position);window.addEventListener("scroll",position,true);
    return()=>{cancelAnimationFrame(frame);ob.disconnect();document.removeEventListener("pointerdown",outside,true);window.removeEventListener("keydown",keys,true);window.removeEventListener("resize",position);window.removeEventListener("scroll",position,true);};
  },[anchor]);
  return <div ref={ref} role="dialog" aria-label={label} data-card-panel={anchor.panel} data-comment-id={anchor.block}
    className="study-card-popover" style={{left:point?.left??0,top:point?.top??0,visibility:point?"visible":"hidden"}}>{children}</div>;
}
