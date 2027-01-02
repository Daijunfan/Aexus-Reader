import type {LayoutRelationship,LayoutSummary} from "../../types/aexus";
import type {Box,Point} from "./GraphSurfaceGeometry";
export const systemFont='-apple-system, BlinkMacSystemFont, "Segoe UI", "Microsoft YaHei", sans-serif';
export const labelFont=(weight:number)=>weight+" 12px "+systemFont;
let measureContext:CanvasRenderingContext2D|null=null;
export function labelContext(){return measureContext??=document.createElement("canvas").getContext("2d");}
function measure(ctx:CanvasRenderingContext2D|null,text:string,weight:number){
  const lines=text.split(/\r?\n/);
  if(!ctx){
    const width=Math.max(0,...lines.map(line=>[...line].length*12));
    return {width,height:14*lines.length,lineHeight:14,lines};
  }
  ctx.save();ctx.font=labelFont(weight);
  const metrics=lines.map(line=>ctx.measureText(line));
  ctx.restore();
  const measured=metrics[0].fontBoundingBoxAscent+metrics[0].fontBoundingBoxDescent;
  const lineHeight=Number.isFinite(measured)&&measured>0?measured:14;
  const width=Math.max(0,...metrics.map(m=>m.width));
  return {width,height:lineHeight*lines.length,lineHeight,lines};
}
export function labelRect(ctx:CanvasRenderingContext2D|null,text:string,p:Point,weight=550):Box {
  const size=measure(ctx,text,weight),width=size.width+16,height=size.height+7;
  return {x:p.x-width/2,y:p.y-height/2,width,height};
}
/** The active AnnotationLayout uses 13-point medium summary text. */
export function annotationSummaryTextRect(ctx:CanvasRenderingContext2D|null,summary:LayoutSummary):Box {
  const lines=summary.title.split(/\r?\n/);
  let width=0,lineHeight=16;
  if(ctx){
    ctx.save();
    try{
      ctx.font="500 13px "+systemFont;
      const metrics=lines.map(line=>ctx.measureText(line));
      width=Math.max(0,...metrics.map(metric=>metric.width));
      const measured=metrics[0].fontBoundingBoxAscent+metrics[0].fontBoundingBoxDescent;
      if(Number.isFinite(measured)&&measured>0)lineHeight=measured;
    }finally{ctx.restore();}
  }else width=Math.max(0,...lines.map(line=>[...line].length*13));
  const height=lineHeight*lines.length;
  return {x:summary.labelX-width/2,y:summary.labelY-height/2,width,height};
}
export function boundaryLabelRect(ctx:CanvasRenderingContext2D|null,b:Box&{title:string}):Box{
  const size=measure(ctx,b.title.trim(),600),width=Math.ceil(size.width)+14,height=Math.max(18,Math.ceil(size.height)+6);
  return {x:b.x+5,y:b.y-height-6,width,height};
}
export function relationPoint(r:LayoutRelationship,straight:boolean,t:number):Point {
  const u=1-t;
  if(straight)return {x:u*r.p0.x+t*r.p3.x,y:u*r.p0.y+t*r.p3.y};
  return {x:u*u*u*r.p0.x+3*u*u*t*r.c1.x+3*u*t*t*r.c2.x+t*t*t*r.p3.x,y:u*u*u*r.p0.y+3*u*u*t*r.c1.y+3*u*t*t*r.c2.y+t*t*t*r.p3.y};
}
export function relationshipAnchor(ctx:CanvasRenderingContext2D|null,r:LayoutRelationship,straight:boolean):Box {
  const p=relationPoint(r,straight,.5);
  return r.title?labelRect(ctx,r.title,p,500):{x:p.x-18,y:p.y-12,width:36,height:24};
}
