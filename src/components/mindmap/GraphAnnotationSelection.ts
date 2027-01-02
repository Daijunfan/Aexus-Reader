import type { LayoutSummary, Sheet, SheetLayout, Topic } from "../../types/aexus";
import type { Box, Point } from "./GraphSurfaceGeometry";
import { boundaryLabelRect, labelFont, relationshipAnchor, systemFont } from "./GraphSurfaceLabels";
import { frameOpacity } from "./GraphSurfaceMotion";
import { resolveCalloutPaint } from "./GraphCalloutPaint";
import { resolveCalloutPalette } from "./GraphSurfacePalette";
import {
  annotationExists, annotationRelationshipStraight, annotationSummaryTextRect, annotationVisible,
  expandAnnotationRect, type GraphAnnotationHit,
} from "./GraphAnnotationHit";

type Context=CanvasRenderingContext2D;
export interface GraphAnnotationSelectionTones {paper:string;ink:string;dark?:boolean;editing?:GraphAnnotationHit|null}

// CanvasTokens.Colors: the native summary pill is distinct from the canvas paper.
export function annotationSummaryFill(dark:boolean){return dark?"rgba(43.35,48.45,58.65,.96)":"rgba(244.8,247.35,249.9,.96)";}
export function annotationEditorColors(annotation:GraphAnnotationHit|null,sheet:Sheet,layout:SheetLayout|null,tones:GraphAnnotationSelectionTones,topics?:ReadonlyMap<string,Topic>){
  if(annotation?.kind==="callout"){
    const palette=resolveCalloutPalette(layout),owner=layout?.nodes.find(item=>item.id===annotation.id);
    const colors=owner?resolveCalloutPaint(topics?.get(annotation.id),owner,palette):null;
    return {background:colors?.fill??palette.calloutFill,foreground:colors?.ink??palette.calloutText};
  }
  if(annotation?.kind==="boundary"){
    const background=layout?.boundaries.find(item=>item.id===annotation.id)?.borderColor??sheet.boundaries.find(item=>item.id===annotation.id)?.borderColor??tones.ink;
    return {background,foreground:contrastedInk(background,tones.ink)};
  }
  if(annotation?.kind==="summary"){
    const style=sheet.summaries.find(item=>item.id===annotation.id)?.topicStyle;
    return {background:style?.fill??tones.paper,foreground:style?.textColor??tones.ink};
  }
  return {background:tones.paper,foreground:tones.ink};
}

/** Shared outline for the normal painter and the selected annotation overlay. */
export function traceAnnotationBoundary(ctx:Context,box:Box,shape:string){
  const {x,y,width,height}=box;
  ctx.beginPath();
  if(shape==="rectangle"||shape==="rect"){ctx.rect(x,y,width,height);return;}
  const wave=shape==="wave"||shape==="waves",scallop=shape==="scallop"||shape==="cloud";
  if(!wave&&!scallop&&shape!=="tension"){ctx.roundRect(x,y,width,height,Math.min(14,width/2,height/2));return;}
  const corners=[{x,y},{x:x+width,y},{x:x+width,y:y+height},{x,y:y+height}];
  ctx.moveTo(x,y);
  for(let side=0;side<4;side++){
    const a=corners[side],b=corners[(side+1)%4],dx=b.x-a.x,dy=b.y-a.y,length=Math.max(1,Math.hypot(dx,dy));
    const count=shape==="tension"?1:Math.min(500,Math.max(2,Math.round(length/(wave?18:20))));
    for(let index=0;index<count;index++){
      const end=(index+1)/count,mid=(index+.5)/count;
      const offset=shape==="tension"?-Math.min(14,Math.min(width,height)*.14):scallop?6:(index%2?-4.5:4.5);
      ctx.quadraticCurveTo(a.x+mid*dx+dy/length*offset,a.y+mid*dy-dx/length*offset,a.x+end*dx,a.y+end*dy);
    }
  }
  ctx.closePath();
}

export function summaryIsHorizontal(summary:LayoutSummary):boolean {
  return summary.braceShape.endsWith(":h");
}

/** MapCanvasAnnotations.summaryBracePath / StructureGeometry.curlyBracePoints. */
export function traceAnnotationSummary(ctx:Context,summary:LayoutSummary){
  const baseShape=summary.braceShape.endsWith(":h")?summary.braceShape.slice(0,-2):summary.braceShape;
  if(summaryIsHorizontal(summary)){
    const lo=summary.braceY1,hi=summary.braceY2,y=summary.braceX,mid=(lo+hi)/2;
    const direction=summary.labelY<y?-1:1,rail=y+12*direction,tip=y+24*direction;
    ctx.beginPath();ctx.moveTo(lo,y);
    switch(baseShape){
      case "square":case "bracket":
        ctx.lineTo(lo,rail);ctx.lineTo(hi,rail);ctx.lineTo(hi,y);ctx.moveTo(mid,rail);ctx.lineTo(mid,tip);return;
      case "round":{
        const radius=Math.min(14,(hi-lo)*.35);
        ctx.quadraticCurveTo(lo,rail,lo+radius,rail);ctx.lineTo(hi-radius,rail);
        ctx.quadraticCurveTo(hi,rail,hi,y);ctx.moveTo(mid,rail);ctx.lineTo(mid,tip);return;
      }
      case "angled":case "angle":ctx.lineTo(mid,tip);ctx.lineTo(hi,y);return;
    }
    const leftSpan=Math.min(Math.max(Math.abs(y-tip)*1.1,6),Math.max(.5,mid-lo)*.48);
    const rightSpan=Math.min(Math.max(Math.abs(y-tip)*1.1,6),Math.max(.5,hi-mid)*.48);
    function cubic(a:Point,b:Point,c:Point,d:Point){
      for(let index=1;index<=12;index++){
        const t=index/12,u=1-t;
        ctx.lineTo(u*u*u*a.x+3*u*u*t*b.x+3*u*t*t*c.x+t*t*t*d.x,
          u*u*u*a.y+3*u*u*t*b.y+3*u*t*t*c.y+t*t*t*d.y);
      }
    }
    cubic({x:lo,y},{x:lo,y:rail},{x:lo+leftSpan*.32,y:rail},{x:lo+leftSpan,y:rail});
    const leftJoin=mid-leftSpan;
    if(leftJoin>lo+leftSpan+.5)ctx.lineTo(leftJoin,rail);
    cubic({x:Math.max(lo+leftSpan,leftJoin),y:rail},{x:mid-leftSpan*.32,y:rail},{x:mid,y:rail},{x:mid,y:tip});
    cubic({x:mid,y:tip},{x:mid,y:rail},{x:mid+rightSpan*.32,y:rail},{x:mid+rightSpan,y:rail});
    const rightJoin=hi-rightSpan;
    if(rightJoin>mid+rightSpan+.5)ctx.lineTo(rightJoin,rail);
    cubic({x:Math.max(mid+rightSpan,rightJoin),y:rail},{x:hi-rightSpan*.32,y:rail},{x:hi,y:rail},{x:hi,y});
    return;
  }
  const lo=summary.braceY1,hi=summary.braceY2,x=summary.braceX,mid=(lo+hi)/2;
  const direction=summary.labelX<x?-1:1,rail=x+12*direction,tip=x+24*direction;
  ctx.beginPath();ctx.moveTo(x,lo);
  switch(baseShape){
    case "square":case "bracket":
      ctx.lineTo(rail,lo);ctx.lineTo(rail,hi);ctx.lineTo(x,hi);ctx.moveTo(rail,mid);ctx.lineTo(tip,mid);return;
    case "round":{
      const radius=Math.min(14,(hi-lo)*.35);
      ctx.quadraticCurveTo(rail,lo,rail,lo+radius);ctx.lineTo(rail,hi-radius);
      ctx.quadraticCurveTo(rail,hi,x,hi);ctx.moveTo(rail,mid);ctx.lineTo(tip,mid);return;
    }
    case "angled":case "angle":ctx.lineTo(tip,mid);ctx.lineTo(x,hi);return;
  }
  const upper=Math.min(Math.max(Math.abs(x-tip)*1.1,6),Math.max(.5,mid-lo)*.48);
  const lower=Math.min(Math.max(Math.abs(x-tip)*1.1,6),Math.max(.5,hi-mid)*.48);
  function cubic(a:Point,b:Point,c:Point,d:Point){
    for(let index=1;index<=12;index++){
      const t=index/12,u=1-t;
      ctx.lineTo(u*u*u*a.x+3*u*u*t*b.x+3*u*t*t*c.x+t*t*t*d.x,
        u*u*u*a.y+3*u*u*t*b.y+3*u*t*t*c.y+t*t*t*d.y);
    }
  }
  cubic({x,y:lo},{x:rail,y:lo},{x:rail,y:lo+upper*.32},{x:rail,y:lo+upper});
  const upperJoin=mid-upper;
  if(upperJoin>lo+upper+.5)ctx.lineTo(rail,upperJoin);
  cubic({x:rail,y:Math.max(lo+upper,upperJoin)},{x:rail,y:mid-upper*.32},{x:rail,y:mid},{x:tip,y:mid});
  cubic({x:tip,y:mid},{x:rail,y:mid},{x:rail,y:mid+lower*.32},{x:rail,y:mid+lower});
  const lowerJoin=hi-lower;
  if(lowerJoin>mid+lower+.5)ctx.lineTo(rail,lowerJoin);
  cubic({x:rail,y:Math.max(mid+lower,lowerJoin)},{x:rail,y:hi-lower*.32},{x:rail,y:hi},{x,y:hi});
}

/** Active native arrow geometry; reusable by the unselected relationship painter. */
export function paintAnnotationArrow(ctx:Context,tip:Point,from:Point,style:string,color:string,width:number){
  const kind=style.toLowerCase();
  if(!kind||kind==="none")return;
  ctx.save();ctx.translate(tip.x,tip.y);ctx.rotate(Math.atan2(tip.y-from.y,tip.x-from.x));
  ctx.fillStyle=color;ctx.strokeStyle=color;ctx.lineWidth=width;ctx.beginPath();
  const length=Math.max(8,width*4.5);
  if(kind==="dot"||kind==="circle"){ctx.arc(0,0,Math.max(3.2,width*1.8),0,Math.PI*2);ctx.fill();}
  else if(kind==="diamond"){
    const half=length*.58*.6;
    ctx.moveTo(0,0);ctx.lineTo(-length/2,half);ctx.lineTo(-length,0);ctx.lineTo(-length/2,-half);ctx.closePath();ctx.fill();
  }else{
    const angle=kind==="open" ? .48 : .44,dx=-length*Math.cos(angle),dy=length*Math.sin(angle);
    ctx.moveTo(dx,dy);ctx.lineTo(0,0);ctx.lineTo(dx,-dy);
    if(kind==="open")ctx.stroke();else{ctx.closePath();ctx.fill();}
  }
  ctx.restore();
}
function rounded(ctx:Context,box:Box){
  ctx.beginPath();ctx.roundRect(box.x,box.y,box.width,box.height,Math.min(6,box.width/2,box.height/2));
}
function contrastedInk(color:string,fallback:string){
  const hex=color.match(/^#([a-f\d]{6})$/i),rgb=color.match(/^rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)/i);
  const values=hex?[0,2,4].map(offset=>Number.parseInt(hex[1].slice(offset,offset+2),16)):
    rgb?rgb.slice(1,4).map(Number):null;
  if(!values)return fallback;
  const channels=values.map(value=>{const s=value/255;return s<=.04045?s/12.92:Math.pow((s+.055)/1.055,2.4);});
  const luminance=.2126*channels[0]+.7152*channels[1]+.0722*channels[2];
  return luminance>.179?"#000000":"#FFFFFF";
}
function pill(ctx:Context,box:Box,text:string,background:string,ink:string,weight:number,border?:string,borderWidth=1,shadow=0){
  rounded(ctx,box);
  ctx.save();
  if(shadow){ctx.shadowColor="rgba(0,0,0,"+shadow+")";ctx.shadowBlur=3;ctx.shadowOffsetY=1;}
  ctx.fillStyle=background;ctx.fill();ctx.restore();
  if(border){ctx.strokeStyle=border;ctx.lineWidth=borderWidth;ctx.stroke();}
  ctx.font=labelFont(weight);ctx.fillStyle=ink;ctx.textAlign="center";ctx.textBaseline="middle";
  const lines=text.split(/\r?\n/);
  const cx=box.x+box.width/2;
  if(lines.length<=1){ctx.fillText(text,cx,box.y+box.height/2);return;}
  const padY=3.5,innerH=Math.max(1,box.height-padY*2),lineH=innerH/lines.length;
  lines.forEach((line,index)=>ctx.fillText(line,cx,box.y+padY+lineH*(index+.5)));
}
export function paintAnnotationSummaryLabel(ctx:Context,summary:LayoutSummary,fill:string,ink:string,border:string,zoom:number,selected=false){
  if(!summary.title)return;
  const rect=annotationSummaryTextRect(ctx,summary),box=expandAnnotationRect(rect,7,4);
  rounded(ctx,box);ctx.fillStyle=fill;ctx.fill();
  ctx.save();ctx.globalAlpha*=selected?1:.55;ctx.strokeStyle=border;
  ctx.lineWidth=Math.max(.75/zoom,selected?1.8:1.1);ctx.stroke();ctx.restore();
  ctx.font="500 13px "+systemFont;ctx.fillStyle=ink;ctx.textAlign="center";ctx.textBaseline="middle";
  const lines=summary.title.split(/\r?\n/),lineHeight=rect.height/lines.length;
  lines.forEach((line,index)=>ctx.fillText(line,summary.labelX,rect.y+lineHeight*(index+.5)));
}
function pattern(value:string){
  return value==="solid"?[]:value==="dot"||value==="dotted"?[1.5,4]:[6,4];
}
function halo(ctx:Context,width:number,opacity:number,trace:()=>void){
  ctx.save();ctx.globalAlpha*=opacity;ctx.lineWidth=width;ctx.setLineDash([]);trace();ctx.stroke();ctx.restore();
}

/** Paint in world coordinates after annotation bodies and before topic nodes. */
export function paintAnnotationSelection(
  ctx:Context,annotation:GraphAnnotationHit,layout:SheetLayout,sheet:Sheet,topics:ReadonlyMap<string,Topic>,
  zoom:number,accent:string,tones?:GraphAnnotationSelectionTones,
){
  if(layout.sheetId!==sheet.id||!Number.isFinite(zoom)||zoom<=0||!annotationExists(sheet,topics,annotation))return;
  const paper=tones?.paper??layout.canvasPalette?.paper??"transparent",ink=tones?.ink??layout.canvasPalette?.ink??accent;
  const editing=tones?.editing?.kind===annotation.kind&&tones.editing.id===annotation.id;
  ctx.save();ctx.lineCap="round";ctx.lineJoin="round";ctx.strokeStyle=accent;ctx.setLineDash([]);
  try{
    if(annotation.kind==="boundary"){
      const boundary=layout.boundaries.find(item=>item.id===annotation.id);
      if(!boundary||!annotationVisible(boundary))return;
      ctx.globalAlpha*=frameOpacity(boundary);
      const width=Math.max(.85/zoom,Math.max(2.2,Math.max(.5,Math.min(8,boundary.borderWidth))+.6));
      traceAnnotationBoundary(ctx,boundary,boundary.shape);ctx.lineWidth=width;ctx.setLineDash(pattern(boundary.lineStyle));ctx.stroke();
      halo(ctx,5/zoom,.20,()=>traceAnnotationBoundary(ctx,boundary,boundary.shape));ctx.setLineDash([]);
      if(!editing&&boundary.title.trim())pill(ctx,boundaryLabelRect(ctx,boundary),boundary.title,accent,contrastedInk(accent,ink),600,undefined,1,tones?.dark ? .25 : .10);
    }else if(annotation.kind==="summary"){
      const summary=layout.summaries.find(item=>item.id===annotation.id);
      if(!summary||!annotationVisible(summary))return;
      ctx.globalAlpha*=frameOpacity(summary);
      halo(ctx,5/zoom,.22,()=>traceAnnotationSummary(ctx,summary));
      traceAnnotationSummary(ctx,summary);ctx.lineWidth=Math.max(.85/zoom,2.2);ctx.stroke();
      if(!editing&&summary.title){
        const model=sheet.summaries.find(item=>item.id===summary.id);
        paintAnnotationSummaryLabel(ctx,summary,model?.topicStyle?.fill??annotationSummaryFill(!!tones?.dark),model?.topicStyle?.textColor??ink,accent,zoom,true);
      }
    }else if(annotation.kind==="relationship"){
      const edge=layout.relationships.find(item=>item.id===annotation.id);
      if(!edge||!annotationVisible(edge))return;
      ctx.globalAlpha*=frameOpacity(edge);
      const straight=annotationRelationshipStraight(sheet,edge),width=Math.max(.85/zoom,edge.lineWidth);
      const trace=()=>{ctx.beginPath();ctx.moveTo(edge.p0.x,edge.p0.y);
        if(straight)ctx.lineTo(edge.p3.x,edge.p3.y);else ctx.bezierCurveTo(edge.c1.x,edge.c1.y,edge.c2.x,edge.c2.y,edge.p3.x,edge.p3.y);};
      halo(ctx,width+4/zoom,.20,trace);
      ctx.setLineDash(pattern(edge.lineStyle));ctx.lineWidth=width;trace();ctx.stroke();ctx.setLineDash([]);
      paintAnnotationArrow(ctx,edge.p0,straight?edge.p3:edge.c1,edge.startArrow,accent,width);
      paintAnnotationArrow(ctx,edge.p3,straight?edge.p0:edge.c2,edge.endArrow,accent,width);
      if(!editing&&edge.title){
        const rect=relationshipAnchor(ctx,edge,straight);
        pill(ctx,rect,edge.title,paper,ink,500,undefined,1,tones?.dark ? .30 : .09);
        ctx.save();ctx.globalAlpha*=.9;ctx.strokeStyle=accent;ctx.lineWidth=Math.max(.75/zoom,1);
        rounded(ctx,rect);ctx.stroke();ctx.restore();
      }
    }
    // Callouts draw their own selection ring in the owner topic layer.
  }finally{ctx.restore();}
}

/** Paint interactive relationship endpoint/control handles above topic nodes so cards never bury them. */
export function paintAnnotationSelectionHandles(
  ctx:Context,annotation:GraphAnnotationHit,layout:SheetLayout,sheet:Sheet,topics:ReadonlyMap<string,Topic>,
  zoom:number,accent:string,tones?:GraphAnnotationSelectionTones,
){
  if(annotation.kind!=="relationship"||layout.sheetId!==sheet.id||!Number.isFinite(zoom)||zoom<=0||!annotationExists(sheet,topics,annotation))return;
  const edge=layout.relationships.find(item=>item.id===annotation.id);
  if(!edge||!annotationVisible(edge))return;
  const paper=tones?.paper??layout.canvasPalette?.paper??"transparent";
  const straight=annotationRelationshipStraight(sheet,edge);
  ctx.save();ctx.lineCap="round";ctx.lineJoin="round";ctx.strokeStyle=accent;ctx.setLineDash([]);
  ctx.globalAlpha*=frameOpacity(edge);
  try{
    if(!straight){
      ctx.save();ctx.globalAlpha*=.52;ctx.lineWidth=1/zoom;ctx.setLineDash([3/zoom,3/zoom]);
      ctx.beginPath();ctx.moveTo(edge.p0.x,edge.p0.y);ctx.lineTo(edge.c1.x,edge.c1.y);
      ctx.moveTo(edge.p3.x,edge.p3.y);ctx.lineTo(edge.c2.x,edge.c2.y);ctx.stroke();ctx.restore();
      for(const point of [edge.c1,edge.c2]){
        ctx.beginPath();ctx.arc(point.x,point.y,5/zoom,0,Math.PI*2);
        ctx.fillStyle=tones?.dark?"#FFD60A":"#FFCC00";ctx.fill();ctx.lineWidth=1.5/zoom;ctx.stroke();
      }
    }
    for(const point of [edge.p0,edge.p3]){
      ctx.beginPath();ctx.arc(point.x,point.y,4.5/zoom,0,Math.PI*2);
      ctx.fillStyle=paper;ctx.fill();ctx.lineWidth=1.6/zoom;ctx.stroke();
    }
  }finally{ctx.restore();}
}
