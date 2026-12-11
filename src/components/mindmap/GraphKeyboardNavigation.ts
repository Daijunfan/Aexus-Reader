import { useCallback, useLayoutEffect, useMemo, useRef } from "react";
import type { LayoutNode, Sheet, SkeletonKey, Topic } from "../../types/aexus";
import { topicIndex } from "./MapLayoutResources";

export interface GraphKeyboardNavigationOptions {
  sheet:Sheet;
  nodes:readonly LayoutNode[];
  selectedIds:ReadonlySet<string>;
  selectedId:string|null;
  /** Reuse the surface's model index when it is already available. */
  topics?:ReadonlyMap<string,Topic>;
}

export interface GraphKeyboardDestination {
  id:string;
  ids:string[];
}

type ArrowKey="ArrowLeft"|"ArrowRight"|"ArrowUp"|"ArrowDown";
interface NavigationMemory {
  sheetID:string;
  lead:string|null;
  selection:Set<string>;
  lastVisitedChild:Map<string,string>;
}

const verticalSkeletons=new Set<SkeletonKey>([
  "organization","organizationUp","timelineHorizontal","timelineHorizontalUp",
  "timelineHorizontalDown","matrix","treeTableVertical",
]);

function isArrowKey(key:string):key is ArrowKey {
  return key==="ArrowLeft"||key==="ArrowRight"||key==="ArrowUp"||key==="ArrowDown";
}
function sameSelection(left:ReadonlySet<string>,right:ReadonlySet<string>):boolean {
  if(left.size!==right.size)return false;
  for(const id of left)if(!right.has(id))return false;
  return true;
}
function enterSheet(memory:NavigationMemory,sheetID:string):NavigationMemory {
  if(memory.sheetID!==sheetID){
    memory.sheetID=sheetID;memory.lead=null;
    memory.selection.clear();memory.lastVisitedChild.clear();
  }
  return memory;
}
function midX(node:LayoutNode):number{return node.x+node.width/2;}
function midY(node:LayoutNode):number{return node.y+node.height/2;}

/**
 * Active MapCanvasInteraction navigation: topology first, then directional
 * geometry. Selection and camera ownership remain with GraphSurface.
 */
export function useGraphKeyboardNavigation(options:GraphKeyboardNavigationOptions) {
  const {sheet,nodes,selectedIds,selectedId}=options;
  const topics=useMemo(()=>options.topics??topicIndex(sheet),[sheet,options.topics]);
  const byID=useMemo(()=>{
    const result=new Map<string,LayoutNode>();
    for(const node of nodes)if(topics.has(node.id))result.set(node.id,node);
    return result;
  },[nodes,topics]);
  const memory=useRef<NavigationMemory>({
    sheetID:sheet.id,lead:null,selection:new Set(),lastVisitedChild:new Map(),
  });
  const current=useRef({sheet,topics,byID,selectedIds,selectedId});
  current.current={sheet,topics,byID,selectedIds,selectedId};

  useLayoutEffect(()=>{
    const state=enterSheet(memory.current,sheet.id);
    // Remember only real parent/child pairs, including currently folded children.
    // Deleted branches cannot accumulate in the navigation history.
    for(const [parent,child] of state.lastVisitedChild){
      if(!topics.get(parent)?.children.some(topic=>topic.id===child))
        state.lastVisitedChild.delete(parent);
    }
  },[sheet.id,topics]);

  const reset=useCallback(()=>{
    const state=enterSheet(memory.current,current.current.sheet.id);
    state.lead=null;state.selection.clear();
  },[]);

  const destination=useCallback((key:string,extend:boolean):GraphKeyboardDestination|null=>{
    if(!isArrowKey(key))return null;
    const snapshot=current.current,{sheet,topics,byID,selectedIds,selectedId}=snapshot;
    const state=enterSheet(memory.current,sheet.id);
    const remembered=sameSelection(state.selection,selectedIds)?state.lead:null;
    const lead=remembered&&selectedIds.has(remembered)&&byID.has(remembered)?remembered:selectedId;
    const node=lead?byID.get(lead):undefined;
    if(!node)return null;

    const left=key==="ArrowLeft",right=key==="ArrowRight";
    const up=key==="ArrowUp",down=key==="ArrowDown";
    const parent=node.parentId?byID.get(node.parentId):undefined;
    const skeleton=parent?.resolvedSkeleton??node.resolvedSkeleton;
    const childrenOf=(id:string):LayoutNode[]=>{
      const result:LayoutNode[]=[];
      for(const child of topics.get(id)?.children??[]){
        const visible=byID.get(child.id);if(visible)result.push(visible);
      }
      return result;
    };
    const children=topics.get(node.id)?.collapsed?[]:childrenOf(node.id);
    const preferredChild=(owner:LayoutNode,children:readonly LayoutNode[],side?:number):string|undefined=>{
      const filtered=side===undefined?children:
        children.filter(child=>side>0?midX(child)>=midX(owner):midX(child)<midX(owner));
      if(!filtered.length)return;
      const last=state.lastVisitedChild.get(owner.id);
      if(last&&filtered.some(child=>child.id===last))return last;
      return filtered[Math.floor(filtered.length/2)].id;
    };
    let target:string|undefined;

    if(verticalSkeletons.has(skeleton)){
      const inverted=skeleton==="organizationUp";
      const toParent=inverted?down:up,toChild=inverted?up:down;
      if(toParent&&parent){
        state.lastVisitedChild.set(parent.id,node.id);target=parent.id;
      }else if(toChild){
        target=preferredChild(node,children);
      }else if((left||right)&&parent){
        const siblings=childrenOf(parent.id),position=siblings.findIndex(sibling=>sibling.id===node.id);
        if(position>=0)target=siblings[position+(right?1:-1)]?.id;
      }
    }else if(node.id===sheet.root.id&&(left||right)){
      target=preferredChild(node,children,right?1:-1);
    }else if(parent){
      const onRight=midX(node)>=midX(parent),toParent=onRight?left:right,toChild=onRight?right:left;
      if(toParent){
        state.lastVisitedChild.set(parent.id,node.id);target=parent.id;
      }else if(toChild){
        target=preferredChild(node,children);
      }else if(up||down){
        const siblings=childrenOf(parent.id)
          .filter(sibling=>parent.id!==sheet.root.id||(midX(sibling)>=midX(parent))===onRight)
          .sort((a,b)=>midY(a)-midY(b));
        const position=siblings.findIndex(sibling=>sibling.id===node.id);
        if(position>=0)target=siblings[position+(down?1:-1)]?.id;
      }
    }else if(left||right){
      target=preferredChild(node,children,right?1:-1);
    }

    if(target===undefined){
      const horizontal=left||right,sign=left||up?-1:1;
      let best=Infinity;
      for(const candidate of byID.values()){
        if(candidate.id===node.id)continue;
        const dx=midX(candidate)-midX(node),dy=midY(candidate)-midY(node);
        const major=(horizontal?dx:dy)*sign,minor=Math.abs(horizontal?dy:dx);
        if(major<=1)continue;
        const score=major+minor*2.4+minor*minor/Math.max(1,major)*.3;
        if(score<best){best=score;target=candidate.id;}
      }
    }
    if(target===undefined)return null;
    const ids=extend?new Set([...selectedIds,target]):new Set([target]);
    state.lead=target;state.selection=ids;
    return {id:target,ids:[...ids]};
  },[]);

  return {destination,reset};
}
