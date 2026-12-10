import { useEffect, useState } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import type { CommentBlock } from "../../types/aexus";

export function NoteResource({block}:{block:CommentBlock}){
  const [src,setSrc]=useState(""),[error,setError]=useState(""),t=useText();
  useEffect(()=>{
    let alive=true;setSrc("");setError("");
    if(block.kind==="image" && block.imagePath)api.readMediaBase64(block.imagePath)
      .then(value=>{if(alive)setSrc(value);}).catch(e=>{if(alive)setError(String(e));});
    return()=>{alive=false;};
  },[block.kind,block.imagePath]);
  if(block.kind==="image"){
    if(src)return <img className="ar-note-asset" src={src} alt={block.content||t("笔记图片","Note image")}/>;
    return <p role={error?"alert":"status"}>{error||(block.imagePath?t("正在载入图片…","Loading image…"):t("缺少图片资源","Missing image resource"))}</p>;
  }
  if(!block.drawingStrokes?.length)return <p>{t("空白绘图","Empty drawing")}</p>;
  let minX=Infinity,minY=Infinity,maxX=-Infinity,maxY=-Infinity;
  for(const line of block.drawingStrokes)for(const p of line){
    minX=Math.min(minX,p.x);minY=Math.min(minY,p.y);maxX=Math.max(maxX,p.x);maxY=Math.max(maxY,p.y);
  }
  if(!Number.isFinite(minX))return null;
  const box=[minX,minY,Math.max(.01,maxX-minX),Math.max(.01,maxY-minY)].join(" ");
  return <svg className="ar-note-asset" viewBox={box} aria-label={t("手绘笔记","Drawing note")} role="img">
    {block.drawingStrokes.map((points,i)=><polyline key={i} fill="none" stroke="currentColor" strokeWidth="1.5"
      vectorEffect="non-scaling-stroke" strokeLinecap="round" points={points.map(p=>p.x+","+p.y).join(" ")}/>)}
  </svg>;
}
