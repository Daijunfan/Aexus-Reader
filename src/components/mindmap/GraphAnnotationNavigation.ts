import type { LayoutRelationship, Sheet, SheetLayout } from "../../types/aexus";
import type { Point } from "./GraphSurfaceGeometry";
import { annotationRelationshipStraight, annotationVisible } from "./GraphAnnotationHit";
import { inheritFrameTransition } from "./GraphSurfaceMotion";
import { projectCalloutGeometry } from "./GraphCalloutGeometry";
import type { GraphCalloutDragPreview } from "./useGraphCalloutDrag";

export type GraphRelationshipHandle="control1"|"control2"|"source"|"target";
export interface GraphRelationshipDragPreview {
  sheetID:string;
  id:string;
  pointerId:number;
  handle:GraphRelationshipHandle;
  /** World coordinates, including camera changes during edge auto-pan. */
  point:Point;
  targetID:string|null;
  moved:boolean;
}
interface RelationshipHandleHit {handle:GraphRelationshipHandle;point:Point}
const HANDLE_RADIUS=10;

function finitePoint(point:Point):boolean {
  return Number.isFinite(point.x)&&Number.isFinite(point.y);
}

/** Active canvas order: both curve controls, then the start and end endpoints. */
export function relationshipDragHandleAt(
  sheet:Sheet,layout:SheetLayout,id:string,point:Point,zoom:number,
):RelationshipHandleHit|null {
  if(layout.sheetId!==sheet.id||!finitePoint(point)||!Number.isFinite(zoom)||zoom<=0)return null;
  const model=sheet.relationships.find(item=>item.id===id);
  const curve=layout.relationships.find(item=>item.id===id);
  if(!model||!curve||!annotationVisible(curve)||curve.sourceId!==model.source||curve.targetId!==model.target)return null;
  const candidates:Array<readonly [GraphRelationshipHandle,Point]>=annotationRelationshipStraight(sheet,curve)?[]:
    [["control1",curve.c1],["control2",curve.c2]];
  candidates.push(["source",curve.p0],["target",curve.p3]);
  for(const [handle,anchor] of candidates){
    if(finitePoint(anchor)&&Math.hypot(point.x-anchor.x,point.y-anchor.y)<HANDLE_RADIUS/zoom)
      return {handle,point:{...anchor}};
  }
  return null;
}

/**
 * Apply only to the already sampled motion layout. Passing this layout back to
 * motion.targets would interpolate towards the pointer instead of following it.
 * The unchanged control stays fixed while an endpoint follows the pointer.
 */
export function previewRelationshipLayout(
  layout:SheetLayout|null,preview:GraphRelationshipDragPreview|null,
):SheetLayout|null {
  if(!layout||!preview?.moved||layout.sheetId!==preview.sheetID||!finitePoint(preview.point))return layout;
  const index=layout.relationships.findIndex(item=>item.id===preview.id);
  if(index<0)return layout;
  const original=layout.relationships[index];
  if(!annotationVisible(original))return layout;
  const property: "c1"|"c2"|"p0"|"p3"=preview.handle==="control1"?"c1":
    preview.handle==="control2"?"c2":preview.handle==="source"?"p0":"p3";
  if(original[property].x===preview.point.x&&original[property].y===preview.point.y)return layout;
  const replacement:LayoutRelationship=inheritFrameTransition(original,{...original,[property]:{...preview.point}});
  const relationships=layout.relationships.slice();relationships[index]=replacement;
  return {...layout,relationships};
}

/** Follow the pointer after motion sampling; preserve node identity and transition metadata. */
export function previewCalloutLayout(
  layout:SheetLayout|null,preview:GraphCalloutDragPreview|null,
):SheetLayout|null {
  if(!layout||!preview?.moved||layout.sheetId!==preview.sheetID||!finitePoint(preview.center))return layout;
  const items=layout.callouts??[],index=items.findIndex(item=>item.topicId===preview.topicId);
  if(index<0)return layout;
  const original=items[index],owner=layout.nodes.find(node=>node.id===preview.topicId);
  if(!owner||!annotationVisible(owner)||!annotationVisible(original))return layout;
  const body={...original.body,x:preview.center.x-original.body.width/2,y:preview.center.y-original.body.height/2};
  const projected=projectCalloutGeometry(original,owner,body);
  if(projected===original)return layout;
  const callouts=items.slice();callouts[index]=inheritFrameTransition(original,projected);
  return {...layout,callouts};
}
