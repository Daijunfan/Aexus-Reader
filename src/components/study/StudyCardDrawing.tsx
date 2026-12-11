import { useEffect, useRef, useState, type PointerEvent } from "react";
import type { CodablePoint } from "../../types/aexus";
import { useText } from "../../store/i18n";

type Strokes=CodablePoint[][];
function curve(points:CodablePoint[]){
  if(points.length<2)return "";
  const first=points[0],last=points[points.length-1],segments=["M"+first.x+" "+first.y];
  for(let i=1;i<points.length-1;i++){
    const p=points[i],q=points[i+1];
    segments.push("Q"+p.x+" "+p.y+" "+(p.x+q.x)/2+" "+(p.y+q.y)/2);
  }
  segments.push("L"+last.x+" "+last.y);
  return segments.join(" ");
}

export function drawingPng(strokes:Strokes,ink:string){
  let right=0;
  for(const stroke of strokes)for(const point of stroke){
    if(!Number.isFinite(point.x)||!Number.isFinite(point.y))throw new Error("Invalid drawing coordinates");
    right=Math.max(right,point.x);
  }
  const width=Math.max(260,Math.ceil(right+12))*2;
  if(width>16384)throw new Error("Drawing exceeds the image size limit");
  const canvas=document.createElement("canvas");
  canvas.width=width;canvas.height=248;
  try{
    const ctx=canvas.getContext("2d");
    if(!ctx)throw new Error("Drawing canvas is unavailable");
    ctx.scale(2,2);ctx.strokeStyle=ink;ctx.lineWidth=2.2;ctx.lineCap="round";ctx.lineJoin="round";
    for(const stroke of strokes)if(stroke.length>1)ctx.stroke(new Path2D(curve(stroke)));
    const encoded=canvas.toDataURL("image/png");
    if(!encoded.startsWith("data:image/png;base64,"))throw new Error("Drawing could not be encoded");
    return encoded.slice(encoded.indexOf(",")+1);
  }finally{canvas.width=canvas.height=1;}
}

interface Edit {before:Strokes;after:Strokes;ink:string}
export function StudyCardDrawing({strokes,disabled,save}:{strokes:Strokes;disabled:boolean;save:(edit:Edit)=>Promise<boolean>}){
  const t=useText(),pad=useRef<SVGSVGElement>(null),preview=useRef<SVGPathElement>(null);
  const drag=useRef<{id:number;rect:DOMRect;points:CodablePoint[]}|null>(null),raf=useRef(0);
  const [width,setWidth]=useState(2.2),[pending,setPending]=useState<Edit|null>(null);
  useEffect(()=>()=>cancelAnimationFrame(raf.current),[]);
  async function commit(edit:Edit){
    setPending(edit);
    if(await save(edit))setPending(null);
  }
  function change(after:Strokes){
    if(pad.current && !pending && !disabled)void commit({before:strokes,after,ink:getComputedStyle(pad.current).color});
  }
  function cancel(){
    drag.current=null;cancelAnimationFrame(raf.current);raf.current=0;
    preview.current?.removeAttribute("d");
  }
  function addPoint(e:PointerEvent<SVGSVGElement>){
    const active=drag.current;if(active?.id!==e.pointerId)return;
    const r=active.rect,x=Math.max(2,Math.min(r.width-2,e.clientX-r.left)),y=Math.max(2,Math.min(r.height-2,e.clientY-r.top));
    const last=active.points.at(-1);
    if(!last || last.x!==x || last.y!==y)active.points.push({x,y});
    if(!raf.current)raf.current=requestAnimationFrame(()=>{raf.current=0;if(drag.current)preview.current?.setAttribute("d",curve(drag.current.points));});
  }
  const shown=pending?.after??strokes,blocked=disabled||!!pending;
  return <div className="study-card-drawing">
    <svg ref={pad} aria-label={t("手绘批注","Handwritten comment")} strokeWidth={width} onPointerDown={e=>{
      if(blocked||!e.isPrimary||e.button!==0)return;
      e.preventDefault();e.currentTarget.setPointerCapture(e.pointerId);
      drag.current={id:e.pointerId,rect:e.currentTarget.getBoundingClientRect(),points:[]};addPoint(e);
    }} onPointerMove={addPoint} onPointerUp={e=>{
      const active=drag.current;if(active?.id!==e.pointerId)return;
      addPoint(e);const points=active.points;
      if(points.length===1)points.push({x:points[0].x+.8,y:points[0].y+.8});
      cancel();change([...strokes,points]);
    }} onPointerCancel={cancel} onLostPointerCapture={cancel}>
      {shown.map((points,i)=><path key={i} d={curve(points)}/>)}<path ref={preview}/>
      {!shown.length&&<text x="50%" y="52%" textAnchor="middle">{t("触控板 / 鼠标手写批注","Draw with a trackpad or mouse")}</text>}
    </svg>
    <div>{[1.5,2.2,3.4].map(w=><button key={w} aria-pressed={w===width} aria-label={t("笔宽 ","Pen width ")+w} onClick={()=>setWidth(w)}><i style={{width:w*2.5,height:w*2.5}}/></button>)}
      <span className="study-card-spacer"/>
      {pending&&!disabled?<><button onClick={()=>void commit(pending)}>{t("重试","Retry")}</button><button onClick={()=>setPending(null)}>{t("放弃","Discard")}</button></>:
        !!shown.length&&<><button disabled={blocked} onClick={()=>change(strokes.slice(0,-1))}>{t("撤销","Undo")}</button><button disabled={blocked} onClick={()=>change([])}>{t("清空","Clear")}</button></>}
    </div>
  </div>;
}
