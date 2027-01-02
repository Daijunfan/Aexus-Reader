import { useCallback, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { Relationship, Sheet, SheetLayout, Topic } from "../../types/aexus";
import type { Point } from "./GraphSurfaceGeometry";
import { annotationVisible } from "./GraphAnnotationHit";
import { relationshipDragHandleAt, type GraphRelationshipDragPreview } from "./GraphAnnotationNavigation";
import { topicIndex } from "./MapLayoutResources";

export interface RelationshipControlPoint extends Point {
  controlSpace?: "relative";
}

export type GraphRelationshipDragCommit=
  | {kind:"controls";sheetID:string;id:string;control1:RelationshipControlPoint;control2:RelationshipControlPoint}
  | {kind:"retarget";sheetID:string;id:string;source:string;target:string};

export interface GraphRelationshipDragOptions {
  sheet:Sheet;
  layout:SheetLayout|null;
  topics?:ReadonlyMap<string,Topic>;
  selectedRelationshipId:string|null;
  readOnly:boolean;
  /** Include both active canvas ownership and the current IME composition guard. */
  canAct():boolean;
  presentedLayout?():SheetLayout|null;
  hitTopic(point:Point):string|null;
  /** One synchronous history transaction. Retargeting clears both control points. */
  commit?:(change:GraphRelationshipDragCommit)=>void;
}
export interface GraphRelationshipPointer {
  pointerId:number;
  screen:Point;
  point:Point;
}
interface BeginRelationshipPointer extends GraphRelationshipPointer {zoom:number}
interface RelationshipSnapshot {
  source:string;
  target:string;
  lineShape:string|null;
  lineStyle:string|null;
  control1:Point|null;
  control2:Point|null;
}
interface DragSession {
  sheetID:string;
  relationship:RelationshipSnapshot;
  start:Point;
  preview:GraphRelationshipDragPreview;
}
type CurrentOptions=GraphRelationshipDragOptions & {topics:ReadonlyMap<string,Topic>};
const DRAG_THRESHOLD=3;

function finitePoint(point:Point):boolean {
  return Number.isFinite(point.x)&&Number.isFinite(point.y);
}
function snapshotRelationship(model:Relationship):RelationshipSnapshot {
  return {source:model.source,target:model.target,lineShape:model.lineShape??null,lineStyle:model.lineStyle??null,
    control1:model.control1?{...model.control1}:null,control2:model.control2?{...model.control2}:null};
}
function samePoint(value:Point|null|undefined,expected:Point|null):boolean {
  return expected===null?value==null:!!value&&value.x===expected.x&&value.y===expected.y;
}
function sameRelationship(model:Relationship,expected:RelationshipSnapshot):boolean {
  return model.source===expected.source&&model.target===expected.target&&
    (model.lineShape??null)===expected.lineShape&&(model.lineStyle??null)===expected.lineStyle&&
    samePoint(model.control1,expected.control1)&&samePoint(model.control2,expected.control2);
}
function available(session:DragSession,owner:CurrentOptions):boolean {
  // Committing a label on pointerdown clones the sheet before this new gesture
  // renders. Keep that gesture, but reject changed endpoints, routing or controls.
  if(owner.readOnly||!owner.commit||!owner.canAct()||owner.sheet.id!==session.sheetID||
    owner.selectedRelationshipId!==session.preview.id||!owner.layout||owner.layout.sheetId!==owner.sheet.id)return false;
  const model=owner.sheet.relationships.find(item=>item.id===session.preview.id);
  return !!model&&sameRelationship(model,session.relationship)&&
    owner.topics.has(model.source)&&owner.topics.has(model.target)&&
    owner.layout.relationships.some(item=>item.id===session.preview.id&&annotationVisible(item));
}

/** Handle and endpoint motion is presentation-only until one matching pointerup. */
export function useGraphRelationshipDrag(options:GraphRelationshipDragOptions) {
  const topics=useMemo(()=>options.topics??topicIndex(options.sheet),[options.sheet,options.topics]);
  const current=useRef<CurrentOptions>({...options,topics});current.current={...options,topics};
  const session=useRef<DragSession|null>(null);
  const [preview,setPreview]=useState<GraphRelationshipDragPreview|null>(null);
  const publish=useCallback((value:DragSession|null)=>{
    session.current=value;setPreview(value?.preview??null);
  },[]);

  // Callback ownership can change without changing the sheet or selection.
  useLayoutEffect(()=>{
    const active=session.current;
    if(active&&!available(active,current.current))publish(null);
  });
  useLayoutEffect(()=>()=>{session.current=null;},[]);

  const cancel=useCallback((pointerId?:number):boolean=>{
    const active=session.current;
    if(!active||(pointerId!==undefined&&active.preview.pointerId!==pointerId))return false;
    publish(null);return true;
  },[publish]);

  const begin=useCallback((input:BeginRelationshipPointer):boolean=>{
    const owner=current.current;
    if(owner.readOnly||!owner.commit||!owner.canAct()||!owner.selectedRelationshipId||
      !finitePoint(input.screen)||!finitePoint(input.point)||!Number.isFinite(input.pointerId))return false;
    if(session.current){
      if(available(session.current,owner))return false;
      publish(null);
    }
    const layout=owner.presentedLayout?owner.presentedLayout():owner.layout;
    const model=owner.sheet.relationships.find(item=>item.id===owner.selectedRelationshipId);
    if(!layout||!model)return false;
    const hit=relationshipDragHandleAt(owner.sheet,layout,owner.selectedRelationshipId,input.point,input.zoom);
    if(!hit)return false;
    const next:DragSession={sheetID:owner.sheet.id,relationship:snapshotRelationship(model),start:{...input.screen},preview:{
      sheetID:owner.sheet.id,id:owner.selectedRelationshipId,pointerId:input.pointerId,
      handle:hit.handle,point:hit.point,targetID:null,moved:false,
    }};
    if(!available(next,owner))return false;
    publish(next);return true;
  },[publish]);

  const move=useCallback((input:GraphRelationshipPointer):boolean=>{
    const active=session.current,owner=current.current;
    if(!active||active.preview.pointerId!==input.pointerId)return false;
    if(!available(active,owner)||!finitePoint(input.screen)||!finitePoint(input.point)){
      publish(null);return false;
    }
    const previous=active.preview;
    const moved=previous.moved||Math.hypot(input.screen.x-active.start.x,input.screen.y-active.start.y)>DRAG_THRESHOLD;
    if(!moved)return true;
    const endpoint=previous.handle==="source"||previous.handle==="target";
    const hit=endpoint?owner.hitTopic(input.point):null;
    const targetID=hit&&owner.topics.has(hit)?hit:null;
    if(previous.moved&&previous.point.x===input.point.x&&previous.point.y===input.point.y&&previous.targetID===targetID)return true;
    publish({...active,preview:{...previous,moved:true,point:{...input.point},targetID}});
    return true;
  },[publish]);

  const end=useCallback((pointerId:number):boolean=>{
    const active=session.current,owner=current.current;
    if(!active||active.preview.pointerId!==pointerId)return false;
    const permitted=available(active,owner);
    // Revoke before invoking an owner callback: repeated pointerup and reentrant
    // selection/model changes cannot commit the same drag a second time.
    publish(null);
    if(!permitted)return false;
    const value=active.preview;
    if(!value.moved)return true;
    const model=owner.sheet.relationships.find(item=>item.id===value.id);
    if(!model)return true;
    let change:GraphRelationshipDragCommit;
    if(value.handle==="source"||value.handle==="target"){
      if(!value.targetID)return true;
      const source=value.handle==="source"?value.targetID:model.source;
      const target=value.handle==="target"?value.targetID:model.target;
      if(source===target||!owner.topics.has(source)||!owner.topics.has(target))return true;
      change={kind:"retarget",sheetID:owner.sheet.id,id:value.id,source,target};
    }else{
      const shown=owner.presentedLayout?owner.presentedLayout():owner.layout;
      const curve=shown?.sheetId===owner.sheet.id?shown.relationships.find(item=>item.id===value.id):undefined;
      if(!curve||!annotationVisible(curve))return true;
      const sourceNode=shown?.nodes.find(node=>node.id===curve.sourceId);
      const targetNode=shown?.nodes.find(node=>node.id===curve.targetId);
      if(!sourceNode||!targetNode)return true;
      const sourceCenter={x:sourceNode.x+sourceNode.width/2,y:sourceNode.y+sourceNode.height/2};
      const targetCenter={x:targetNode.x+targetNode.width/2,y:targetNode.y+targetNode.height/2};
      const rawC1=value.handle==="control1"?value.point:curve.c1;
      const rawC2=value.handle==="control2"?value.point:curve.c2;
      const control1:RelationshipControlPoint={x:rawC1.x-sourceCenter.x,y:rawC1.y-sourceCenter.y,controlSpace:"relative"};
      const control2:RelationshipControlPoint={x:rawC2.x-targetCenter.x,y:rawC2.y-targetCenter.y,controlSpace:"relative"};
      if(!finitePoint(control1)||!finitePoint(control2))return true;
      change={kind:"controls",sheetID:owner.sheet.id,id:value.id,control1,control2};
    }
    owner.commit?.(change);return true;
  },[publish]);

  const readCurrent=useCallback(()=>{
    const active=session.current;
    return active&&available(active,current.current)?active.preview:null;
  },[]);
  return {preview,begin,move,end,cancel,current:readCurrent};
}
