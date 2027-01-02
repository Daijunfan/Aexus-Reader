import { useCallback, useLayoutEffect, useMemo, useRef } from "react";
import type { LayoutNode, Sheet, SkeletonKey, Topic } from "../../types/aexus";
import { topicIndex } from "./MapLayoutResources";

export interface GraphKeyboardNavigationOptions {
  sheet:Sheet;
  nodes:readonly LayoutNode[];
  selectedIds:ReadonlySet<string>;
  selectedId:string|null;
  topics?:ReadonlyMap<string,Topic>;
}

export interface GraphKeyboardDestination {
  id:string;
  ids:string[];
}

const keys=["ArrowLeft","ArrowRight","ArrowUp","ArrowDown"] as const;
export type ArrowKey=typeof keys[number];
type Row=Record<ArrowKey,string>;
export type NavigationEdgeTable=ReadonlyMap<string,Readonly<Row>>;
export interface NavigationGraph {
  entryId:string|null;
  edges:NavigationEdgeTable;
  order:readonly string[];
  parentOf:ReadonlyMap<string,string|null>;
  childKeys:ReadonlyMap<string,ReadonlySet<ArrowKey>>;
}
type GraphInput=Pick<GraphKeyboardNavigationOptions,"sheet"|"nodes"|"topics">;
const [left,right,up,down]=keys;
const horizontal=(key:ArrowKey)=>key===left||key===right;
const sign=(key:ArrowKey)=>key===left||key===up?-1:1;
const midX=(n:LayoutNode)=>n.x+n.width/2;
const midY=(n:LayoutNode)=>n.y+n.height/2;
const visual=(a:LayoutNode,b:LayoutNode)=>midY(a)-midY(b)||midX(a)-midX(b)||a.id.localeCompare(b.id);
const fish=(s:SkeletonKey)=>s==="fishboneLeft"||s==="fishboneRight";
const grid=(s:SkeletonKey)=>s==="matrix"||s==="matrixColumn";
const radial=(s:SkeletonKey)=>s==="mindmap"||s==="clockwise"||s==="counterclockwise";
const across=(s:SkeletonKey)=>s==="organization"||s==="organizationUp"||s==="treeTableVertical"||s.startsWith("timelineHorizontal");
function forward(a:LayoutNode,b:LayoutNode,key:ArrowKey){
  return sign(key)*(horizontal(key)?midX(b)-midX(a):midY(b)-midY(a));
}

// Cluster the actual cells: matrix rows can have different label heights.
// Overlap on the cross axis works for both centre- and top-aligned cells.
function bands(nodes:LayoutNode[],row:boolean){
  const coord=row?midY:midX;
  const size=(n:LayoutNode)=>row?n.height:n.width;
  const groups:LayoutNode[][]=[];
  let end=-Infinity;
  for(const n of [...nodes].sort((a,b)=>coord(a)-coord(b))){
    if(coord(n)-size(n)/2>=end-.5)groups.push([]);
    groups[groups.length-1].push(n);
    end=Math.max(end,coord(n)+size(n)/2);
  }
  return groups;
}

type Neighbors=Partial<Record<ArrowKey,LayoutNode>>;
function siblingLinks(parent:LayoutNode,children:LayoutNode[],links:Map<string,Neighbors>){
  function chain(list:LayoutNode[],row:boolean){
    const coord=row?midX:midY;
    list.sort((a,b)=>coord(a)-coord(b)||visual(a,b));
    list.forEach((n,i)=>{
      const link=links.get(n.id)!;
      link[row?left:up]=list[i-1];
      link[row?right:down]=list[i+1];
    });
  }
  const s=parent.resolvedSkeleton;
  if(grid(s)){
    for(const row of [true,false])for(const group of bands(children,row))chain(group,row);
  }else if(fish(s)){
    for(let i=0;i<children.length;i+=2)chain(children.slice(i,i+2),false);
    for(const parity of [0,1])chain(children.filter((_,i)=>i%2===parity),true);
  }else if(radial(s)){
    for(const side of [-1,0,1])chain(children.filter(n=>Math.sign(midX(n)-midX(parent))===side),false);
  }else chain([...children],across(s));
}

function parentKey(n:LayoutNode,p:LayoutNode,ordinal:number,peers:Neighbors):ArrowKey|undefined{
  const dx=midX(p)-midX(n),dy=midY(p)-midY(n);
  const x=dx<0?left:right,y=dy<0?up:down;
  const s=p.resolvedSkeleton;
  if(s==="matrix")return peers.ArrowUp?undefined:up;
  if(s==="matrixColumn")return peers.ArrowLeft?undefined:left;
  if(s==="tree")return left;
  if(s==="treeLeft")return right;
  if(s==="timelineHorizontal"||s==="timelineHorizontalUp"||s==="timelineHorizontalDown"){
    return Math.abs(dy)>1?y:ordinal===0?x:undefined;
  }
  if(s==="timelineVertical")return Math.abs(dx)>1?x:ordinal===0?up:undefined;
  if(fish(s)){
    if(ordinal<2)return s==="fishboneLeft"?left:right;
    return Math.abs(dy)>1&&!peers[y]?y:undefined;
  }
  // Along a band, keep its traversal axis free for the adjacent sibling.
  const dominant=Math.abs(dx)>Math.abs(dy)?x:y;
  if(!peers[dominant])return dominant;
  if(across(s)&&Math.abs(dy)>1)return y;
  if(!across(s)&&Math.abs(dx)>1)return x;
  return dominant;
}

function childDirections(s:SkeletonKey):ArrowKey[]{
  switch(s){
    case "organizationUp":return [up];
    case "timelineHorizontalUp":return [up,right,left];
    case "organization":case "matrix":case "treeTableVertical":return [down];
    case "timelineHorizontalDown":return [down,right,left];
    case "timelineHorizontal":return [right,left,up,down];
    case "timelineVertical":return [down,left,right];
    case "fishboneLeft":return [right,up,down];
    case "fishboneRight":return [left,up,down];
    case "tree":return [right,down];
    case "treeLeft":return [left,down];
    default:return [left,right];
  }
}

interface SpatialLookup {
  cellSize:number;
  minCx:number;maxCx:number;minCy:number;maxCy:number;
  buckets:Map<string,LayoutNode[]>;
}

function buildSpatialLookup(nodes:readonly LayoutNode[]):SpatialLookup|null {
  if(nodes.length<=64)return null;
  let minX=Infinity,maxX=-Infinity,minY=Infinity,maxY=-Infinity;
  for(const n of nodes){
    const cx=midX(n),cy=midY(n);
    if(cx<minX)minX=cx;if(cx>maxX)maxX=cx;
    if(cy<minY)minY=cy;if(cy>maxY)maxY=cy;
  }
  const area=Math.max(1,(maxX-minX)*(maxY-minY));
  const cellSize=Math.max(120,Math.sqrt(area/Math.max(1,nodes.length))*2);
  const buckets=new Map<string,LayoutNode[]>();
  for(const n of nodes){
    const gx=Math.floor(midX(n)/cellSize),gy=Math.floor(midY(n)/cellSize);
    const key=gx+","+gy;
    const list=buckets.get(key);
    if(list)list.push(n);else buckets.set(key,[n]);
  }
  return {
    cellSize,buckets,
    minCx:Math.floor(minX/cellSize),maxCx:Math.floor(maxX/cellSize),
    minCy:Math.floor(minY/cellSize),maxCy:Math.floor(maxY/cellSize),
  };
}

function nearest(n:LayoutNode,key:ArrowKey,nodes:readonly LayoutNode[],spatial:SpatialLookup|null){
  let best:LayoutNode|undefined,score=Infinity,distance=Infinity;
  const consider=(v:LayoutNode)=>{
    const major=forward(n,v,key);
    if(major<=.5)return;
    const minor=Math.abs(horizontal(key)?midY(v)-midY(n):midX(v)-midX(n));
    const cost=major+minor*1.35;
    if(cost>score)return;
    const d=major*major+minor*minor;
    if(cost<score||d<distance||d===distance&&best&&v.id<best.id){
      best=v;score=cost;distance=d;
    }
  };
  if(spatial){
    const {cellSize,buckets,minCx,maxCx,minCy,maxCy}=spatial;
    const cx=Math.floor(midX(n)/cellSize),cy=Math.floor(midY(n)/cellSize);
    const maxRing=Math.max(cx-minCx,maxCx-cx,cy-minCy,maxCy-cy);
    const h=horizontal(key),dir=sign(key);
    for(let ring=0;ring<=maxRing;ring++){
      if(best&&(ring-1)*cellSize>score)break;
      const x0=h?(dir>0?cx:Math.max(minCx,cx-ring)):Math.max(minCx,cx-ring);
      const x1=h?(dir>0?Math.min(maxCx,cx+ring):cx):Math.min(maxCx,cx+ring);
      const y0=!h?(dir>0?cy:Math.max(minCy,cy-ring)):Math.max(minCy,cy-ring);
      const y1=!h?(dir>0?Math.min(maxCy,cy+ring):cy):Math.min(maxCy,cy+ring);
      for(let gy=y0;gy<=y1;gy++){
        for(let gx=x0;gx<=x1;gx++){
          if(Math.max(Math.abs(gx-cx),Math.abs(gy-cy))!==ring)continue;
          const bucket=buckets.get(gx+","+gy);
          if(bucket)for(const v of bucket)consider(v);
        }
      }
    }
    return best;
  }
  for(const v of nodes)consider(v);
  return best;
}

// Iterative Tarjan: large maps must not depend on the JS call stack depth.
function components(edges:NavigationEdgeTable){
  const index=new Map<string,number>(),low=new Map<string,number>();
  const active=new Set<string>(),stack:string[]=[],groups:string[][]=[];
  const frames:{id:string;next:number}[]=[];
  function enter(id:string){
    low.set(id,index.size);index.set(id,index.size);
    stack.push(id);active.add(id);frames.push({id,next:0});
  }
  for(const start of edges.keys()){
    if(index.has(start))continue;
    enter(start);
    while(frames.length){
      const frame=frames[frames.length-1],id=frame.id;
      if(frame.next<keys.length){
        const to=edges.get(id)![keys[frame.next++]];
        if(!index.has(to))enter(to);
        else if(active.has(to))low.set(id,Math.min(low.get(id)!,index.get(to)!));
        continue;
      }
      frames.pop();
      const parent=frames[frames.length-1];
      if(parent)low.set(parent.id,Math.min(low.get(parent.id)!,low.get(id)!));
      if(low.get(id)!==index.get(id))continue;
      const group:string[]=[];
      do{
        const item=stack.pop()!;
        active.delete(item);group.push(item);
      }while(group[group.length-1]!==id);
      groups.push(group);
    }
  }
  return groups;
}

// A sink has no outgoing edges. An alternate path to the old endpoint
// proves that removing this slot preserves every route within the sink.
function replaceable(edges:NavigationEdgeTable,from:string,key:ArrowKey){
  const target=edges.get(from)![key],seen=new Set([from]),queue=[from];
  for(const id of queue){
    for(const k of keys){
      if(id===from&&k===key)continue;
      const to=edges.get(id)![k];
      if(to===target)return true;
      if(!seen.has(to)){seen.add(to);queue.push(to);}
    }
  }
  return target===from;
}

function connectIslands(edges:Map<string,Row>,byId:Map<string,LayoutNode>,
  locked:Map<string,Set<ArrowKey>>,childKeys:Map<string,Set<ArrowKey>>,parentOf:Map<string,string|null>){
  const repaired=new Set<string>();
  for(;;){
    const groups=components(edges);
    if(groups.length<=1)return;
    const sink=groups[0],owner=new Map<string,string[]>(),incoming=new Set<string[]>();
    for(const group of groups)for(const id of group)owner.set(id,group);
    for(const [id,row] of edges)for(const k of keys){
      const dest=owner.get(row[k])!;
      if(dest!==owner.get(id))incoming.add(dest);
    }
    const source=groups.find(group=>group!==sink&&!incoming.has(group))!;
    // Prefer spatial slots, then sibling links, then hierarchy links.
    let bridge:{id:string;key:ArrowKey}|undefined;
    search:for(const priority of [0,1,2]){
      for(const id of sink)for(const key of keys){
        if(repaired.has(id+"|"+key))continue;
        const hierarchy=childKeys.get(id)!.has(key)||parentOf.get(id)===edges.get(id)![key];
        const rank=!locked.get(id)!.has(key)?0:hierarchy?2:1;
        if(rank===priority&&replaceable(edges,id,key)){bridge={id,key};break search;}
      }
    }
    // A sink needs at most two spanning trees (2n-2 edges). Each prior
    // bridge consumed a distinct source component before it merged, so
    // at most 2n-2 of its 4n slots can already be repaired.
    if(!bridge)throw new Error("No redundant navigation edge in sink");
    const {id,key}=bridge,n=byId.get(id)!;
    let best=Infinity;
    for(const candidate of source){
      const v=byId.get(candidate)!;
      const d=(midX(v)-midX(n))**2+(midY(v)-midY(n))**2;
      if(d<best){edges.get(id)![key]=candidate;best=d;}
    }
    repaired.add(id+"|"+key);
    childKeys.get(id)!.delete(key);
  }
}

export function buildKeyboardNavigationGraph({sheet,nodes,topics=topicIndex(sheet)}:GraphInput):NavigationGraph {
  const byId=new Map(nodes.map(n=>[n.id,n]));
  const entryId=byId.has(sheet.root.id)?sheet.root.id:nodes[0]?.id??null;
  const parentOf=new Map<string,string|null>(),children=new Map<string,LayoutNode[]>();
  const links=new Map<string,Neighbors>(),ordinal=new Map<string,number>();
  const roots:LayoutNode[]=[];
  for(const n of nodes){
    links.set(n.id,{});
    const parent=n.parentId&&byId.has(n.parentId)?n.parentId:null;
    parentOf.set(n.id,parent);
    if(!parent||topics.get(parent)?.collapsed){roots.push(n);continue;}
    const list=children.get(parent)??[];
    list.push(n);children.set(parent,list);
  }
  for(const [id,list] of children){
    const rank=new Map(topics.get(id)?.children.map((c,i)=>[c.id,i]));
    list.sort((a,b)=>(rank.get(a.id)??0)-(rank.get(b.id)??0));
    list.forEach((n,i)=>ordinal.set(n.id,i));
    siblingLinks(byId.get(id)!,list,links);
  }
  const order:string[]=[],pending=roots.sort(visual).reverse();
  while(pending.length){
    const n=pending.pop()!;
    order.push(n.id);
    const list=children.get(n.id);
    if(list)pending.push(...[...list].sort(visual).reverse());
  }
  const spatial=buildSpatialLookup(nodes);
  const edges=new Map<string,Row>(),childKeys=new Map<string,Set<ArrowKey>>(),locked=new Map<string,Set<ArrowKey>>();
  order.forEach((id,i)=>{
    const node=byId.get(id)!,s=node.resolvedSkeleton;
    const row={} as Row,used=new Set<string>(),primary=new Set<ArrowKey>(),entry=new Set<ArrowKey>();
    const peers=links.get(id)!,parent=node.parentId?byId.get(node.parentId):undefined;
    const lock=(key:ArrowKey|undefined,v:LayoutNode|undefined)=>{
      if(!key||!v||row[key]||used.has(v.id))return;
      row[key]=v.id;used.add(v.id);primary.add(key);
    };
    if(parent)lock(parentKey(node,parent,ordinal.get(id)!,peers),parent);
    if(parent&&(grid(parent.resolvedSkeleton)||fish(parent.resolvedSkeleton))){
      for(const k of keys)lock(k,peers[k]);
    }
    const list=children.get(id)??[];
    for(const key of childDirections(s)){
      const spine=fish(s)&&horizontal(key)||s.startsWith("timelineHorizontal")&&horizontal(key)||s==="timelineVertical"&&key===down;
      if(spine||(s==="tree"||s==="treeLeft")&&key===down)lock(key,peers[key]);
      if(row[key])continue;
      const cross=horizontal(key)?midY:midX;
      let best:LayoutNode|undefined;
      for(const c of list){
        if(used.has(c.id)||forward(node,c,key)<=1)continue;
        if(!best||Math.abs(cross(c)-cross(node))<Math.abs(cross(best)-cross(node)))best=c;
        if(spine)break;
      }
      if(best){lock(key,best);entry.add(key);}
    }
    for(const k of keys)lock(k,peers[k]);
    for(const k of keys)if(!row[k]){
      row[k]=nearest(node,k,nodes,spatial)?.id??order[(i+sign(k)+order.length)%order.length];
    }
    edges.set(id,row);childKeys.set(id,entry);locked.set(id,primary);
  });
  connectIslands(edges,byId,locked,childKeys,parentOf);
  return {entryId,edges,order,parentOf,childKeys};
}

function isArrowKey(key:string):key is ArrowKey {
  return key==="ArrowLeft"||key==="ArrowRight"||key==="ArrowUp"||key==="ArrowDown";
}

function sameSelection(left:ReadonlySet<string>,right:ReadonlySet<string>){
  if(left.size!==right.size)return false;
  for(const id of left)if(!right.has(id))return false;
  return true;
}

export function useGraphKeyboardNavigation(options:GraphKeyboardNavigationOptions) {
  const {sheet,nodes,selectedIds,selectedId}=options;
  const topics=useMemo(()=>options.topics??topicIndex(sheet),[sheet,options.topics]);
  const memory=useMemo(()=>({
    lead:null as string|null,selection:new Set<string>(),lastVisitedChild:new Map<string,string>(),
  }),[sheet.id]);
  // Defer the spatial search until the first arrow. Panning, hovering and
  // selection changes reuse the same table for the lifetime of this layout.
  const navigation=useMemo(()=>{
    let graph:NavigationGraph|undefined;
    const byId=new Map(nodes.map(n=>[n.id,n]));
    return {byId,read:()=>graph??=buildKeyboardNavigationGraph({sheet,nodes,topics})};
  },[sheet,nodes,topics]);
  const current=useRef({navigation,memory,selectedIds,selectedId});
  current.current={navigation,memory,selectedIds,selectedId};

  useLayoutEffect(()=>{
    for(const [parent,child] of memory.lastVisitedChild){
      if(!topics.get(parent)?.children.some(topic=>topic.id===child))memory.lastVisitedChild.delete(parent);
    }
  },[memory,topics]);

  const reset=useCallback(()=>{
    const {memory}=current.current;
    memory.lead=null;memory.selection.clear();
  },[]);

  const destination=useCallback((key:string,extend:boolean):GraphKeyboardDestination|null=>{
    if(!isArrowKey(key))return null;
    const {navigation,memory,selectedIds,selectedId}=current.current;
    const {entryId,edges,parentOf,childKeys}=navigation.read();
    const remembered=sameSelection(memory.selection,selectedIds)?memory.lead:null;
    const lead=remembered&&selectedIds.has(remembered)&&edges.has(remembered)?remembered:selectedId;
    if(!lead||!edges.has(lead))return entryId?{id:entryId,ids:[entryId]}:null;
    let target=edges.get(lead)![key];
    const last=memory.lastVisitedChild.get(lead);
    if(last&&childKeys.get(lead)?.has(key)&&parentOf.get(last)===lead&&
       forward(navigation.byId.get(lead)!,navigation.byId.get(last)!,key)>1)target=last;
    if(parentOf.get(lead)===target)memory.lastVisitedChild.set(target,lead);
    memory.lead=target;
    memory.selection=extend?new Set([...selectedIds,target]):new Set([target]);
    return {id:target,ids:[...memory.selection]};
  },[]);
  return {destination,reset};
}
