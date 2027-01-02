import type { LayoutRelationship, Sheet, SheetLayout, Topic } from "../../types/aexus";
import { contains, type Box, type Point } from "./GraphSurfaceGeometry";
import { annotationSummaryTextRect, boundaryLabelRect, relationPoint, relationshipAnchor } from "./GraphSurfaceLabels";
export { annotationSummaryTextRect } from "./GraphSurfaceLabels";
import { frameOpacity, frameTransition } from "./GraphSurfaceMotion";

export type GraphAnnotationHit =
  | {kind:"relationship";id:string}
  | {kind:"boundary";id:string}
  | {kind:"summary";id:string}
  | {kind:"callout";id:string};

function paddedContains(box:Box,point:Point,padding:number) {
  return contains(expandAnnotationRect(box,padding),point);
}
export function expandAnnotationRect(box:Box,x:number,y=x):Box {
  return {x:box.x-x,y:box.y-y,width:box.width+x*2,height:box.height+y*2};
}
export function annotationVisible(record:object) {
  return frameOpacity(record)>0 && frameTransition(record)?.phase!=="retiring";
}
export function annotationRelationshipStraight(sheet:Sheet,edge:LayoutRelationship) {
  return sheet.relationships.find(item=>item.id===edge.id)?.lineShape?.toLowerCase()==="straight" || edge.lineStyle==="straight";
}
// A cubic stays inside its control hull; this only rejects distant candidates.
function relationshipBounds(edge:LayoutRelationship,straight:boolean):Box {
  const points=straight?[edge.p0,edge.p3]:[edge.p0,edge.c1,edge.c2,edge.p3];
  const left=Math.min(...points.map(point=>point.x)),right=Math.max(...points.map(point=>point.x));
  const top=Math.min(...points.map(point=>point.y)),bottom=Math.max(...points.map(point=>point.y));
  return {x:left,y:top,width:right-left,height:bottom-top};
}

export function annotationExists(sheet:Sheet,topics:ReadonlyMap<string,Topic>,annotation:GraphAnnotationHit):boolean {
  switch(annotation.kind){
    case "boundary":return sheet.boundaries.some(item=>item.id===annotation.id);
    case "summary":return sheet.summaries.some(item=>item.id===annotation.id);
    case "relationship":return sheet.relationships.some(item=>item.id===annotation.id);
    case "callout":return !!topics.get(annotation.id)?.callout?.trim();
  }
}
export function annotationText(sheet:Sheet,topics:ReadonlyMap<string,Topic>,annotation:GraphAnnotationHit):string|null {
  switch(annotation.kind){
    case "boundary":return sheet.boundaries.find(item=>item.id===annotation.id)?.title??null;
    case "summary":return sheet.summaries.find(item=>item.id===annotation.id)?.title??null;
    case "relationship":return sheet.relationships.find(item=>item.id===annotation.id)?.title??null;
    case "callout":return topics.get(annotation.id)?.callout??null;
  }
}

/**
 * World-space hit testing after topic hit testing. Mirrors the active MapCanvas
 * relationship -> summary -> boundary order, not the retained MindMapEngine.
 */
export function annotationHit(
  ctx:CanvasRenderingContext2D,layout:SheetLayout,sheet:Sheet,topics:ReadonlyMap<string,Topic>,point:Point,zoom:number,
):GraphAnnotationHit|null {
  if(layout.sheetId!==sheet.id||!Number.isFinite(zoom)||zoom<=0)return null;
  const curves=new Map(layout.relationships.map(item=>[item.id,item]));
  const lineTolerance=8/zoom,labelTolerance=3/zoom;
  for(let index=sheet.relationships.length-1;index>=0;index--){
    const model=sheet.relationships[index],edge=curves.get(model.id);
    if(!edge||!annotationVisible(edge)||!topics.has(model.source)||!topics.has(model.target))continue;
    const straight=model.lineShape?.toLowerCase()==="straight"||edge.lineStyle==="straight";
    if(edge.title&&paddedContains(relationshipAnchor(ctx,edge,straight),point,labelTolerance))
      return {kind:"relationship",id:edge.id};
    if(!paddedContains(relationshipBounds(edge,straight),point,lineTolerance+4))continue;
    const steps=straight?24:48;
    for(let step=0;step<=steps;step++){
      const sample=relationPoint(edge,straight,step/steps);
      if(Math.hypot(sample.x-point.x,sample.y-point.y)<lineTolerance)return {kind:"relationship",id:edge.id};
    }
  }
  const tolerance=Math.max(6,7/zoom),summaries=new Map(layout.summaries.map(item=>[item.id,item]));
  for(let index=sheet.summaries.length-1;index>=0;index--){
    const summary=summaries.get(sheet.summaries[index].id);
    if(!summary||!annotationVisible(summary))continue;
    if(summary.title&&contains(expandAnnotationRect(annotationSummaryTextRect(ctx,summary),9,6),point))
      return {kind:"summary",id:summary.id};
    const horizontal=summary.braceShape.endsWith(":h");
    const brace=horizontal?(()=>{
      const direction=summary.labelY<summary.braceX?-1:1;
      return {x:summary.braceY1,y:Math.min(summary.braceX,summary.braceX+24*direction),
        width:Math.max(0,summary.braceY2-summary.braceY1),height:24};
    })():(()=>{
      const direction=summary.labelX<summary.braceX?-1:1;
      return {x:Math.min(summary.braceX,summary.braceX+24*direction),y:summary.braceY1,
        width:24,height:Math.max(0,summary.braceY2-summary.braceY1)};
    })();
    if(paddedContains(brace,point,tolerance))return {kind:"summary",id:summary.id};
  }
  const boundaries=new Map(layout.boundaries.map(item=>[item.id,item]));
  for(let index=sheet.boundaries.length-1;index>=0;index--){
    const boundary=boundaries.get(sheet.boundaries[index].id);
    if(!boundary||!annotationVisible(boundary))continue;
    if(boundary.title.trim()&&paddedContains(boundaryLabelRect(ctx,boundary),point,labelTolerance))
      return {kind:"boundary",id:boundary.id};
    if(paddedContains(boundary,point,tolerance)&&!contains(expandAnnotationRect(boundary,-tolerance),point))
      return {kind:"boundary",id:boundary.id};
  }
  return null;
}

/** Native annotation editor anchor in world coordinates; text sizing happens in CSS pixels. */
export function annotationEditorRect(
  ctx:CanvasRenderingContext2D,layout:SheetLayout,sheet:Sheet,topics:ReadonlyMap<string,Topic>,annotation:GraphAnnotationHit,_zoom?:number,
):Box|null {
  if(layout.sheetId!==sheet.id||!annotationExists(sheet,topics,annotation))return null;
  switch(annotation.kind){
    case "boundary":{
      const boundary=layout.boundaries.find(item=>item.id===annotation.id);
      if(!boundary||!annotationVisible(boundary))return null;
      return boundary.title.trim()?boundaryLabelRect(ctx,boundary):
        {x:boundary.x+14,y:boundary.y-12,width:110,height:24};
    }
    case "summary":{
      const summary=layout.summaries.find(item=>item.id===annotation.id);
      if(!summary||!annotationVisible(summary))return null;
      if(summary.title)return expandAnnotationRect(annotationSummaryTextRect(ctx,summary),8,4);
      return {x:summary.labelX-55,y:summary.labelY-12,width:110,height:24};
    }
    case "relationship":{
      const edge=layout.relationships.find(item=>item.id===annotation.id);
      if(!edge||!annotationVisible(edge))return null;
      const straight=annotationRelationshipStraight(sheet,edge);
      if(edge.title)return relationshipAnchor(ctx,edge,straight);
      const center=relationPoint(edge,straight,.5);
      return {x:center.x-56,y:center.y-13,width:112,height:26};
    }
    case "callout":{
      const item=(layout.callouts??[]).find(value=>value.topicId===annotation.id);
      return item&&annotationVisible(item)?item.body:null;
    }
  }
}

