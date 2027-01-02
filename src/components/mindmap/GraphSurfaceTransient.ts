import type { LayoutNode, Sheet, Topic } from "../../types/aexus";
import { intersects, type Box, type Point, type buildIndex } from "./GraphSurfaceGeometry";

const mix=(a:number,b:number,t:number)=>a+(b-a)*t;
const unit=(p:number)=>Number.isFinite(p)?Math.min(1,Math.max(0,p)):1;
export function cameraEase(progress:number){return 1-(1-unit(progress))**3;}
export function ghostOpacity(alpha:number, snapped:boolean){return Math.min(alpha,snapped ? .34 : .65);}
export function reflowEase(progress:number){
  const p=unit(progress);return (1-(1+8*p)*Math.exp(-8*p))/(1-9*Math.exp(-8));
}
type Cue={key:string;from:Point;to:Point;slot:Box|null;alpha:number;insertion:number;leading?:boolean;vertical?:boolean};
export type DropMode = "sibling" | "child";
export type DropTarget = {target:string} & (
  {side:"child"} | {side:"before"|"after";horizontal:boolean;leading:boolean;floatingPosition?:Point}
);
export interface DropResolution {
  drop: DropTarget | null;
  inTargetHalo: boolean;
}
type NodeIndex = ReturnType<typeof buildIndex>;
interface DropOptions {
  id: string;
  at: Point;
  scale: number;
  dropMode: DropMode;
  shown: NodeIndex;
  index: NodeIndex;
  sheet: Sheet;
  topics: ReadonlyMap<string,Topic>;
  forbidden: ReadonlySet<string>;
  previous: string|null;
  capabilities: { reparent:boolean; reorder:boolean };
}

export function draggedSubtree(id:string, topics:ReadonlyMap<string,Topic>) {
  const blocked=new Set<string>(), pending=[id];
  while(pending.length){
    const key=pending.pop()!;
    if(blocked.has(key))continue;
    blocked.add(key);
    for(const child of topics.get(key)?.children??[])pending.push(child.id);
  }
  return blocked;
}

function floatingSlot(hit:LayoutNode, leading:boolean, {id,index,forbidden}:DropOptions):Point {
  const moving=index.byId.get(id), w=moving?.width??hit.width, h=moving?.height??hit.height;
  const gap=24, x=hit.x+hit.width/2, step=(leading?-1:1)*(h+gap);
  let y=leading?hit.y-gap-h/2:hit.y+hit.height+gap+h/2;
  for(let i=0;i<index.byId.size+2;i++){
    const occupied=index.inRect({x:x-w/2,y:y-h/2,width:w,height:h},8).filter(n=>!forbidden.has(n.id));
    if(!occupied.length)break;
    // Skip whole slots covered by tall obstacles, always advancing at least one slot.
    let slots=1;
    for(const n of occupied){
      const edge=leading?n.y-8-h/2:n.y+n.height+8+h/2;
      slots=Math.max(slots,Math.floor((edge-y)/step)+1);
    }
    y+=slots*step;
  }
  return {x,y};
}

export function resolveDropTarget(options:DropOptions):DropResolution {
  const {id,at,scale,dropMode,shown,index,sheet,topics,forbidden,previous,capabilities}=options;
  const outside={drop:null,inTargetHalo:false}, suppressed={drop:null,inTargetHalo:true};
  if(id===sheet.root.id)return outside;
  const radius=32/scale;
  let hit:LayoutNode|undefined, prior:LayoutNode|undefined, best=Infinity, bestScore=Infinity, priorDistance=Infinity;
  for(const n of shown.inRect({x:at.x-radius,y:at.y-radius,width:2*radius,height:2*radius})){
    if(!index.byId.has(n.id)||forbidden.has(n.id))continue;
    const distance=Math.hypot(Math.max(0,n.x-at.x,at.x-n.x-n.width),Math.max(0,n.y-at.y,at.y-n.y-n.height));
    if(distance>radius)continue;
    if(n.id===previous){prior=n;priorDistance=distance;}
    const score=distance+.001*Math.hypot(n.x+n.width/2-at.x,n.y+n.height/2-at.y);
    // A direct hit always beats a halo, even on a very wide node.
    if(best===0&&distance>0)continue;
    if(!hit || (distance===0&&best>0) || score<bestScore || (score===bestScore&&n.id<hit.id)){
      hit=n;best=distance;bestScore=score;
    }
  }
  if(!hit)return outside;
  if(prior && (best>0||priorDistance===0) && priorDistance<=best+5/scale)hit=prior;
  const target=hit.id;
  if(dropMode==="child"||target===sheet.root.id){
    if(!capabilities.reparent||topics.get(target)?.children.some(c=>c.id===id))return suppressed;
    return {drop:{target,side:"child"},inTargetHalo:true};
  }
  if(!capabilities.reorder)return suppressed;
  if(!hit.parentId){
    const leading=at.y-hit.y-hit.height/2 < -1e-6;
    return {inTargetHalo:true,drop:{target,side:leading?"before":"after",horizontal:false,leading,
      floatingPosition:floatingSlot(hit,leading,options)}};
  }
  const parent=index.byId.get(hit.parentId);
  const s=parent?.resolvedSkeleton??topics.get(hit.parentId)?.skeleton??sheet.skeleton;
  const siblings=topics.get(hit.parentId)?.children;
  const moving=siblings?.findIndex(c=>c.id===id)??-1, anchor=siblings?.findIndex(c=>c.id===target)??-1;
  if((s==="fishboneLeft"||s==="fishboneRight") && parent && anchor>=0){
    const spineY=parent.y+parent.height/2;
    const hitBelow=hit.y+hit.height/2>=spineY;
    const ptrBelow=at.y>=spineY;
    const reverse=s==="fishboneRight";
    const deltaX=at.x-hit.x-hit.width/2;
    // Pairs are (0: below, 1: above), (2: below, 3: above). Crossing the spine switches pair slot.
    let side:"before"|"after";
    let horizontal=true;
    let leading:boolean;
    if(ptrBelow!==hitBelow){
      side=ptrBelow?"before":"after";
      horizontal=false;
      leading=!ptrBelow;
    }else{
      side=Math.abs(deltaX)>1e-6 && (deltaX<0)!==reverse?"before":"after";
      leading=(side==="before")!==reverse;
    }
    if(moving>=0 && moving===anchor+(side==="before"?-1:1))return suppressed;
    return {inTargetHalo:true,drop:{target,side,horizontal,leading}};
  }
  const horizontal=["organization","organizationUp","timelineHorizontal","timelineHorizontalUp","timelineHorizontalDown",
    "fishboneLeft","fishboneRight","matrix","treeTableVertical"].includes(s);
  const delta=horizontal?at.x-hit.x-hit.width/2:at.y-hit.y-hit.height/2;
  const reverse=s==="fishboneRight"||(s==="counterclockwise"?hit.side>0:
    (s==="clockwise"||s==="mindmap"&&hit.parentId===sheet.root.id)&&hit.side<0);
  const side=Math.abs(delta)>1e-6 && (delta<0)!==reverse?"before":"after";
  if(moving>=0 && anchor>=0 && moving===anchor+(side==="before"?-1:1))return suppressed;
  return {inTargetHalo:true,drop:{target,side,horizontal,leading:(side==="before")!==reverse}};
}

export function dropCue(n:LayoutNode,drop:DropTarget,root:LayoutNode|undefined,at:Point,scale:number,
  children:readonly LayoutNode[]=[],index?:NodeIndex):Cue{
  const left=n.x,right=n.x+n.width,top=n.y,bottom=n.y+n.height,cx=(left+right)/2,cy=(top+bottom)/2,key=n.id+"/"+drop.side;
  if(drop.side!=="child"){
    const gap=5/scale,x=drop.leading?left-gap:right+gap,y=drop.leading?top-gap:bottom+gap;
    const from=drop.horizontal?{x,y:top-gap}:{x:left-gap,y};
    const to=drop.horizontal?{x,y:bottom+gap}:{x:right+gap,y};
    return {key,from,to,slot:null,alpha:1,insertion:1,leading:drop.leading};
  }
  const s=n.resolvedSkeleton;
  const vertical=["organization","matrix","timelineHorizontal","timelineHorizontalDown","treeTableVertical","organizationUp","timelineHorizontalUp","tree","treeLeft","timelineVertical"].includes(s);
  const negative=vertical?["organizationUp","timelineHorizontalUp"].includes(s):
    ["left","logicLeft","fishboneRight","bracketLeft"].includes(s)?true:
    ["right","logic","bracket","fishboneLeft"].includes(s)?false:
    root&&n.id!==root.id?cx<root.x+root.width/2:at.x<cx;
  const sign=negative?-1:1;
  const from=vertical?{x:cx,y:negative?top:bottom}:{x:negative?left:right,y:cy};
  const to={x:from.x+(vertical?0:sign*22),y:from.y+(vertical?sign*22:0)};
  const slot={x:to.x-(vertical?23:negative?46:0),y:to.y-(vertical?(negative?18:0):9),width:46,height:18};
  // Keep the slot on the outward side of its parent. Search both ways
  // along the child row/column and use the nearest unobstructed opening.
  if(children.length||index){
    const axis=vertical?"x":"y",size=vertical?"width":"height";
    const corridor={x:Math.min(slot.x,from.x)-6,y:Math.min(slot.y,from.y)-6,
      width:slot.width+12+(vertical?0:22),height:slot.height+12+(vertical?22:0)};
    const offset=(dir:number)=>{
      let shift=0;
      // Each move clears at least one obstacle for good in this direction.
      const limit=children.length+(index?.byId.size??0);
      for(let i=0;i<limit;i++){
        const box={...corridor,[axis]:corridor[axis]+shift};
        // A nearby sibling can also occupy the slot even on a leaf.
        const hit=children.find(child=>intersects(box,child))??index?.inRect(box).find(other=>other.id!==n.id);
        if(!hit)break;
        shift=hit[axis]-corridor[axis]+(dir>0?hit[size]+1:-box[size]-1);
      }
      return shift;
    };
    const after=offset(1),before=after?offset(-1):0;
    const shift=after<=-before?after:before;
    slot[axis]+=shift;to[axis]+=shift;
  }
  return {key,from,to,slot,vertical,alpha:1,insertion:0};
}
export function paintDropCue(ctx:CanvasRenderingContext2D,cue:Cue|null,scale:number,accent:string,paper?:string){
  if(!cue||cue.alpha<=0)return;
  ctx.save();ctx.globalAlpha=cue.alpha;ctx.strokeStyle=accent;ctx.lineWidth=(1.5+cue.insertion)/scale;ctx.fillStyle=accent;
  const {from,to,slot}=cue;
  ctx.beginPath();ctx.moveTo(from.x,from.y);
  if(slot&&from.x!==to.x&&from.y!==to.y){
    // Turn in the gutter, before reaching any child card.
    const x=from.x+Math.sign(to.x-from.x)*6,y=from.y+Math.sign(to.y-from.y)*6;
    if(cue.vertical){ctx.lineTo(from.x,y);ctx.lineTo(to.x,y);}
    else{ctx.lineTo(x,from.y);ctx.lineTo(x,to.y);}
  }
  ctx.lineTo(to.x,to.y);
  if(paper&&cue.insertion>0){
    ctx.save();ctx.globalAlpha*=.78;ctx.strokeStyle=paper;ctx.lineWidth+=2/scale;ctx.stroke();ctx.restore();
  }
  ctx.stroke();
  if(cue.insertion>0){
    const vertical=Math.abs(to.y-from.y)>Math.abs(to.x-from.x);
    ctx.globalAlpha=cue.alpha*cue.insertion;
    for(const p of [from,to]){
      ctx.beginPath();ctx.arc(p.x,p.y,3/scale,0,Math.PI*2);
      if(paper){
        ctx.save();ctx.globalAlpha*=.78;ctx.strokeStyle=paper;ctx.lineWidth=2/scale;ctx.stroke();ctx.restore();
      }
      ctx.fill();
    }
    // Keep the notch clear of the disclosure badge at the midpoint.
    const offset=(cue.leading?-4:4)/scale;
    const x=from.x+(to.x-from.x)/3+(vertical?offset:0),y=from.y+(to.y-from.y)/3+(vertical?0:offset);
    const dx=vertical?0:5/scale,dy=vertical?5/scale:0;
    ctx.lineWidth=1.5/scale;ctx.beginPath();
    ctx.moveTo(x-dx,y-dy);ctx.lineTo(x+dx,y+dy);ctx.stroke();
  }
  if(slot){const s=slot;
    ctx.beginPath();ctx.roundRect(s.x,s.y,s.width,s.height,5);
    if(paper){ctx.fillStyle=paper;ctx.fill();ctx.fillStyle=accent;}
    ctx.globalAlpha=cue.alpha*.20;ctx.fill();
    ctx.globalAlpha=cue.alpha*.92;ctx.stroke();
    const x=s.x+s.width/2,y=s.y+s.height/2;
    ctx.beginPath();ctx.moveTo(x-4,y);ctx.lineTo(x+4,y);ctx.moveTo(x,y-4);ctx.lineTo(x,y+4);ctx.stroke();
  }
  ctx.restore();
}
export interface HoverProgress {alpha:number;collapse:number;quickAdd:number}
const empty=new Map<string,number>();
export class GraphSurfaceTransient{
  private hoverTime=0;
  private hover=new Map<string,HoverProgress>();
  fading=false;
  sampleHover(now:number,reduced:boolean,id:string|null,badge:string|null|undefined){
    if(!id&&!this.hover.size)return this.hover;
    const next=new Map<string,HoverProgress>();
    const step=reduced?1:Math.min(.05,Math.max(0,now-this.hoverTime))/.11;
    this.hoverTime=now;
    this.fading=false;
    const advance=(v:number,on:boolean)=>{
      const value=on?Math.min(1,v+step):Math.max(0,v-step);
      if(value!==Number(on))this.fading=true;
      return value;
    };
    const update=(key:string,prior?:HoverProgress)=>{
      const active=key===id,alpha=advance(prior?.alpha??0,active);
      if(active||alpha>0)next.set(key,{alpha,
        collapse:advance(prior?.collapse??0,active&&badge==="collapse"),
        quickAdd:advance(prior?.quickAdd??0,active&&badge==="quickAdd")});
    };
    for(const [key,value] of this.hover)update(key,value);
    if(id&&!this.hover.has(id))update(id);
    return this.hover=next;
  }
  opacity:ReadonlyMap<string,number>=empty;
  private dimmed:ReadonlySet<string>|null=null;
  private destination:ReadonlyMap<string,number>=empty;
  private filter:{start:number;from:ReadonlyMap<string,number>;keys:Set<string>}|null=null;
  private dragID:string|null=null;
  private liftStart:number|null=null;
  private cueKey:string|null=null;
  private cueMotion:{start:number;from:Cue;to:Cue}|null=null;
  ghost=0;cue:Cue|null=null;
  get running(){return !!this.filter||this.liftStart!==null||!!this.cueMotion;}
  targets(t:number,reduced:boolean,dimmed:ReadonlySet<string>|null,id:string|null,cue:Cue|null){
    if(dimmed!==this.dimmed){
      this.dimensionTarget(t,reduced,dimmed);this.dimmed=dimmed;
    }
    if(id!==this.dragID){
      this.dragID=id;this.liftStart=id&&!reduced?t:null;this.ghost=id?(reduced ? .92 : .45):0;
      if(!id){this.cue=null;this.cueKey=null;this.cueMotion=null;}
    }
    const key=cue?.key??null;
    if(this.cueKey!==key){
      this.cueKey=key;
      const to=cue??(this.cue?{...this.cue,alpha:0}:null);
      if(to&&!reduced){
        const from=cue?{...cue,alpha:.55}:this.cue!;
        this.cueMotion={start:t,from,to};this.cue=from;
      }else{this.cueMotion=null;this.cue=cue;}
    }else if(cue){if(this.cueMotion)this.cueMotion.to=cue;else this.cue=cue;}
    this.sample(t);
  }
  private dimensionTarget(t:number,reduced:boolean,ids:ReadonlySet<string>|null){
    const next=ids?new Map([...ids].map(id=>[id,.30] as const)):empty;
    if(this.destination.size===next.size&&[...next.keys()].every(id=>this.destination.has(id)))return;
    const keys=new Set([...this.opacity.keys(),...next.keys()]);this.destination=next;
    if(reduced){this.opacity=next;this.filter=null;}else this.filter={start:t,from:this.opacity,keys};
  }
  settle(){
    this.opacity=this.destination;this.filter=null;
    if(this.cueMotion)this.cue=this.cueMotion.to.alpha>0?this.cueMotion.to:null;
    this.cueMotion=null;this.liftStart=null;this.ghost=this.dragID ? .92 : 0;
  }
  sample(t:number){
    const f=this.filter;
    if(f){const k=cameraEase((t-f.start)/.18);
      if(k>=1-1e-9){this.filter=null;this.opacity=this.destination;}
      else {const value=new Map<string,number>();for(const id of f.keys)value.set(id,mix(f.from.get(id)??1,this.destination.get(id)??1,k));this.opacity=value;}
    }
    if(this.liftStart!==null){const k=cameraEase((t-this.liftStart)/.15);this.ghost=.45+.47*k;if(k>=1-1e-9)this.liftStart=null;}
    const m=this.cueMotion;
    if(m){
      // Fade in place: never interpolate a slot through a newly revealed child.
      const k=reflowEase((t-m.start)/.14);
      this.cue={...m.to,alpha:mix(m.from.alpha,m.to.alpha,k)};
      if(k>=1-1e-9){this.cue=m.to.alpha>0?m.to:null;this.cueMotion=null;}
    }
  }
  telemetry(){
    let minimum=1;for(const alpha of this.opacity.values())minimum=Math.min(minimum,alpha);
    return {filterAnimating:Number(!!this.filter),filterMinimumOpacity:minimum,dragCueAnimating:Number(!!this.cueMotion||this.liftStart!==null),
      dragCueOpacity:this.cue?.alpha??0,dragGhostOpacity:ghostOpacity(this.ghost,this.cueKey!==null),dragInsertionFraction:this.cue?.insertion??0};
  }
}
