import { useRangeDrag } from "./readerRangeDrag";
import { useEffect, useRef, useState, type CSSProperties } from "react";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import "./ReaderImmersiveLocator.css";

export function ReaderImmersiveLocator({fraction,reference,enabled,label,previewLabel,onCommit}:{fraction:number;reference:boolean;enabled:boolean;label:string;previewLabel:(fraction:number)=>string;onCommit:(fraction:number)=>void}){
  const t=useText(),headless=useAexusStore(s=>s.headlessHost),[hover,setHover]=useState<number|null>(null),[awake,setAwake]=useState(true),[focused,setFocused]=useState(false);
  const {scrub,onPointerDown,onChange}=useRangeDrag(value=>{setHover(null);onCommit(value);});
  const timer=useRef<ReturnType<typeof setTimeout>|undefined>(undefined),input=useRef<HTMLInputElement>(null);
  useEffect(()=>{setAwake(true);if(timer.current)clearTimeout(timer.current);if(!headless&&!focused&&hover===null&&scrub===null)timer.current=setTimeout(()=>setAwake(false),1800);return()=>{if(timer.current)clearTimeout(timer.current);};},[fraction,hover,scrub,headless,focused]);
  const current=scrub??fraction,preview=scrub??hover;
  return <div className="reader-immersive-locator" data-control-id={reference?undefined:"reader.immersive.locator"}>
    <div className="reader-immersive-locator-track" data-awake={awake||hover!==null||scrub!==null} style={{"--locator-fraction":current} as CSSProperties}>
      <span className="reader-immersive-locator-clip" aria-hidden="true"><span className="reader-immersive-locator-knob" data-disabled={!enabled}/></span>
      <input ref={input} type="range" min="0" max="1" step="any" value={current} disabled={!enabled} aria-label={t("沉浸阅读进度","Immersive reading progress")} aria-valuetext={label} data-control-id={reference?undefined:"reader.immersive.locator.slider"}
        onFocus={()=>setFocused(true)} onBlur={()=>{setFocused(false);setHover(null);}}
        onPointerDown={onPointerDown} onChange={onChange}
        onPointerMove={e=>{const box=e.currentTarget.getBoundingClientRect();setHover(Math.max(0,Math.min(1,(e.clientY-box.top-9)/Math.max(1,box.height-18))));}}
        onPointerLeave={()=>setHover(null)}/>
      {preview!==null&&<output className="reader-immersive-locator-preview" style={{top:(preview*100)+"%"}}>{previewLabel(preview)}</output>}
    </div>
  </div>;
}
