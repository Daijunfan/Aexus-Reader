import type { LayoutNode } from "../../types/aexus";
import type { Box, Point } from "./GraphSurfaceGeometry";

const mix=(a:number,b:number,t:number)=>a+(b-a)*t;
const unit=(p:number)=>Number.isFinite(p)?Math.min(1,Math.max(0,p)):1;
export function cameraEase(progress:number){return 1-(1-unit(progress))**3;}
export function reflowEase(progress:number){
  const p=unit(progress);return (1-(1+8*p)*Math.exp(-8*p))/(1-9*Math.exp(-8));
}
type Cue={key:string;from:Point;to:Point;slot:Box|null;alpha:number;insertion:number};
export type DropTarget = {target:string} & (
  {side:"child"} | {side:"before"|"after";horizontal:boolean;leading:boolean}
);
export function dropCue(n:LayoutNode,drop:DropTarget,root:LayoutNode|undefined,at:Point,scale:number):Cue{
  const left=n.x,right=n.x+n.width,top=n.y,bottom=n.y+n.height,cx=(left+right)/2,cy=(top+bottom)/2,key=n.id+"/"+drop.side;
  if(drop.side!=="child"){
    const gap=5/scale,x=drop.leading?left-gap:right+gap,y=drop.leading?top-gap:bottom+gap;
    const from=drop.horizontal?{x,y:top-gap}:{x:left-gap,y};
    const to=drop.horizontal?{x,y:bottom+gap}:{x:right+gap,y};
    return {key,from,to,slot:null,alpha:1,insertion:1};
  }
  const s=n.resolvedSkeleton;
  const vertical=["organization","matrix","timelineHorizontal","timelineHorizontalDown","treeTableVertical","organizationUp","timelineHorizontalUp"].includes(s);
  const negative=vertical?["organizationUp","timelineHorizontalUp"].includes(s):
    ["left","logicLeft","treeLeft","fishboneRight","bracketLeft"].includes(s)?true:
    ["right","logic","tree","bracket","fishboneLeft"].includes(s)?false:
    root&&n.id!==root.id?cx<root.x+root.width/2:at.x<cx;
  const sign=negative?-1:1;
  const from=vertical?{x:cx,y:negative?top:bottom}:{x:negative?left:right,y:cy};
  const to={x:from.x+(vertical?0:sign*22),y:from.y+(vertical?sign*22:0)};
  const slot={x:to.x-(vertical?23:negative?46:0),y:to.y-(vertical?(negative?18:0):9),width:46,height:18};
  return {key,from,to,slot,alpha:1,insertion:0};
}
const point=(a:Point,b:Point,t:number)=>({x:mix(a.x,b.x,t),y:mix(a.y,b.y,t)});
function cueAt(a:Cue,b:Cue,t:number):Cue{
  const slot=a.slot&&b.slot?{...point(a.slot,b.slot,t),width:mix(a.slot.width,b.slot.width,t),height:mix(a.slot.height,b.slot.height,t)}:b.slot??a.slot;
  return {key:b.key,from:point(a.from,b.from,t),to:point(a.to,b.to,t),slot,alpha:mix(a.alpha,b.alpha,t),insertion:mix(a.insertion,b.insertion,t)};
}
export function paintDropCue(ctx:CanvasRenderingContext2D,cue:Cue|null,scale:number,accent:string){
  if(!cue||cue.alpha<=0)return;
  ctx.save();ctx.globalAlpha=cue.alpha;ctx.strokeStyle=accent;ctx.lineWidth=(1.5+cue.insertion*.5)/scale;
  ctx.beginPath();ctx.moveTo(cue.from.x,cue.from.y);ctx.lineTo(cue.to.x,cue.to.y);ctx.stroke();
  if(cue.slot&&cue.insertion<1){const s=cue.slot;
    ctx.beginPath();ctx.roundRect(s.x,s.y,s.width,s.height,5);ctx.fillStyle=accent;
    ctx.globalAlpha=cue.alpha*(1-cue.insertion)*.14;ctx.fill();
    ctx.globalAlpha=cue.alpha*(1-cue.insertion)*.85;ctx.stroke();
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
        const from=this.cue??{...to,alpha:0};this.cueMotion={start:t,from,to};this.cue=from;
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
    if(m){const k=reflowEase((t-m.start)/.14);this.cue=cueAt(m.from,m.to,k);if(k>=1-1e-9){this.cue=m.to.alpha>0?m.to:null;this.cueMotion=null;}}
  }
  telemetry(){
    let minimum=1;for(const alpha of this.opacity.values())minimum=Math.min(minimum,alpha);
    return {filterAnimating:Number(!!this.filter),filterMinimumOpacity:minimum,dragCueAnimating:Number(!!this.cueMotion||this.liftStart!==null),
      dragCueOpacity:this.cue?.alpha??0,dragGhostOpacity:this.ghost,dragInsertionFraction:this.cue?.insertion??0};
  }
}
