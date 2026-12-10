import { useLayoutEffect, useState, type RefObject } from "react";

/** The study shell borrows width after opening. Hold the initial placement during that resize. */
export function useInspectorPlacement(host:RefObject<HTMLDivElement|null>,visible:boolean,codeVisible:boolean,
  onWidthChanged?: (minimumPaneWidth:number)=>void) {
  const [floating,setFloating]=useState(true);
  const hosted=!!onWidthChanged;
  useLayoutEffect(()=>{
    const element=host.current;
    if(!visible || !element)return;
    let placement:boolean|undefined;
    const measure=(width:number)=>{
      if(width<=0)return;
      const next=placement===undefined?width<920:placement?width<968:width<=872;
      if(next!==placement){
        placement=next;
        setFloating(next);
      }
    };
    measure(element.clientWidth);
    if(hosted && placement!==undefined)return;
    const observer=new ResizeObserver(entries=>{
      measure(entries[0].contentRect.width);
      if(hosted && placement!==undefined)observer.disconnect();
    });
    observer.observe(element);
    return ()=>observer.disconnect();
  },[host,visible,hosted]);

  const required=visible?704:codeVisible?680:0;
  useLayoutEffect(()=>onWidthChanged?.(required),[required,onWidthChanged]);
  useLayoutEffect(()=>()=>onWidthChanged?.(0),[onWidthChanged]);
  return floating;
}
