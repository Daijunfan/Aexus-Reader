import { flushSync } from "react-dom";
import { clampZoom, intersects, world, type Box, type Camera, type Point } from "./GraphSurfaceGeometry";
import type { LayoutRelationship, Sheet, SheetLayout } from "../../types/aexus";
import { denseBenchmarkAnchor } from "./MapDenseViewport";
import { frameOpacity } from "./GraphSurfaceMotion";
import { placedImage } from "./GraphSurfaceImages";
import { boundaryLabelRect,labelRect,relationPoint,relationshipAnchor } from "./GraphSurfaceLabels";

export type CanvasLiveAction = "minimap" | "details" | "gesture";
export interface CanvasLiveState {
  showMinimap:boolean;
  detailsTopicID:string|null;
  editingID:string|null;
  selectedNodeIDs:string[];
}
export type CanvasKeys = {key:string; metaKey:boolean; ctrlKey:boolean; shiftKey:boolean; altKey:boolean};
interface Target { id:string; point:Point }
export interface CanvasLiveOwner {
  canvas:HTMLCanvasElement;
  editor:HTMLTextAreaElement|null;
  active():boolean;
  busy():boolean;
  state():CanvasLiveState;
  minimap():void;
  details():string;
  topic(selector:string):Target;
  floatingTarget():Point;
  checkDrop(from:string,to:string,point:Point):()=>boolean;
  checkDouble(point:Point):()=>boolean;
  key(input:CanvasKeys):boolean;
  insert(text:string):void;
}

function flags(value="",allowDouble=false) {
  const keys={metaKey:false,ctrlKey:false,shiftKey:false,altKey:false};
  for(const name of value.toLowerCase().split(",").map(v=>v.trim()).filter(Boolean)){
    if(name==="cmd"||name==="command")keys.metaKey=true;
    else if(name==="ctrl"||name==="control")keys.ctrlKey=true;
    else if(name==="shift")keys.shiftKey=true;
    else if(name==="option"||name==="opt"||name==="alt")keys.altKey=true;
    else if(!(allowDouble&&name==="double"))throw new Error("Unknown gesture modifier: "+name);
  }
  return keys;
}

const keyAliases:Record<string,string>={
  tab:"Tab",return:"Enter",enter:"Enter",space:" ",delete:"Backspace",backspace:"Backspace",
  "forward-delete":"Delete",escape:"Escape",left:"ArrowLeft",right:"ArrowRight",up:"ArrowUp",down:"ArrowDown",
  home:"Home",end:"End",f2:"F2","keypad-plus":"+","keypad-minus":"-","keypad-equals":"=","keypad-0":"0"
};
const shifted:Record<string,string>={"1":"!","2":"@","3":"#","4":"$","5":"%","6":"^","7":"&","8":"*","9":"(","0":")","-":"_","=":"+","[":"{","]":"}","\\":"|",";":":","'":'"',",":"<",".":">","/":"?"};
function keyValue(raw:string,shift:boolean) {
  const lower=raw.toLowerCase();
  if(Object.prototype.hasOwnProperty.call(keyAliases,lower))return keyAliases[lower];
  if(raw.length!==1 || !(/^[a-z0-9]$/i.test(raw)||"+=-[]\\;',./".includes(raw)||raw.charCodeAt(0)===96))throw new Error("Unknown canvas key: "+raw);
  if(!shift)return raw==="+"?"+":lower;
  return raw.charCodeAt(0)===96?"~":shifted[raw]??raw.toUpperCase();
}

export interface CanvasSceneGeometry {
  topics:Record<string,Box>;
  images:Record<string,Box>;
  annotations:Record<string,Box>;
}
export interface CanvasPaintRecord {
  layout:SheetLayout; sheet:Sheet; view:Camera; selected:ReadonlySet<string>;
  searchMatches?:ReadonlySet<string>|null;
  images:ReadonlyMap<string,HTMLImageElement>; usable:number; width:number; height:number;
  pixelWidth:number; pixelHeight:number; dpr:number;
  totalTopicCount:number;imagePreview?:{id:string;rect:Box}|null;
  draw(ctx:CanvasRenderingContext2D,view:Camera,width?:number,height?:number):void;
}
export interface CanvasBenchmarkOptions {width?:number;height?:number;zoom?:number;motion?:boolean;offset?:number;preferDenseViewport?:boolean}
export interface CanvasBenchmark {
  samples:number; milliseconds:number[]; panningMilliseconds:number[]; framesPerScenario:number; totalMeasuredFrames:number;
  warmupFramesPerScenario:number; firstWarmupFrameMilliseconds:number; backingScale:number;
  pixelWidth:number; pixelHeight:number; framebufferBytes:number; viewportWidthPoints:number; viewportHeightPoints:number;
  stationaryP50Milliseconds?:number; stationaryP95Milliseconds?:number; stationaryMinMilliseconds?:number; stationaryMaxMilliseconds?:number;
  panningP50Milliseconds?:number; panningP95Milliseconds?:number; panningMinMilliseconds?:number; panningMaxMilliseconds?:number;
  motionEnabled:boolean; visibleNodeCount:number; totalTopicCount:number; layoutNodeCount:number;finalZoom:number;
  viewportOrigin:Point; viewportWorldRect:Box; preferDenseViewport:boolean;
  panAmplitudeXPoints:number; panAmplitudeYPoints:number; zoom:number; includesLayout:0; includesSubviewDrawing:0; includesCompositor:0;
}
function yieldFrame(signal?:AbortSignal) {
  return new Promise<void>((resolve,reject)=>{
    if(signal?.aborted){reject(new Error("Canvas command expired"));return;}
    let frame=0,timer=0;
    const cleanup=()=>{cancelAnimationFrame(frame);clearTimeout(timer);signal?.removeEventListener("abort",abort);};
    const done=()=>{cleanup();resolve();};
    const abort=()=>{cleanup();reject(new Error("Canvas command expired"));};
    signal?.addEventListener("abort",abort,{once:true});
    frame=requestAnimationFrame(done);timer=window.setTimeout(done,50);
  });
}
export function applyCanvasWheel(camera:Camera,dx:number,dy:number,anchor:Point,zoom:boolean,limit=clampZoom):Camera {
  if(!zoom)return {...camera,x:camera.x-dx,y:camera.y-dy};
  const scale=limit(camera.scale*Math.exp(Math.max(-4,Math.min(4,-dy*.008)))),p=world(anchor,camera);
  return {scale,x:anchor.x-p.x*scale,y:anchor.y-p.y*scale};
}

const studyZoom=(scale:number)=>Math.min(4,Math.max(.15,scale));
function readerMotion(camera:Camera,frame:number,anchor:Point,zoomForward:number){
  if(frame%60<30){
    const pan=applyCanvasWheel(camera,-8,-4,anchor,false);
    return applyCanvasWheel(pan,0,-zoomForward,anchor,true,studyZoom);
  }
  const zoom=applyCanvasWheel(camera,0,zoomForward,anchor,true,studyZoom);
  return applyCanvasWheel(zoom,8,4,anchor,false);
}

export async function benchmarkCanvasFrames(record:CanvasPaintRecord,samples:number,active:()=>boolean,signal?:AbortSignal,options?:CanvasBenchmarkOptions):Promise<CanvasBenchmark>{
  if(!Number.isInteger(samples)||samples<1||samples>240)throw new Error("Render samples must be an integer from 1 to 240");
  const {dpr}=record,reader=options!==undefined;
  const width=reader?(options.width??1320):record.width,height=reader?(options.height??840):record.height;
  const requestedZoom=reader?(options.zoom??.75):record.view.scale,offset=options?.offset??0,motion=options?.motion??false;
  if(![width,height,requestedZoom].every(n=>Number.isFinite(n)&&n>0)||!Number.isSafeInteger(offset)||offset<0||typeof motion!=="boolean")throw new Error("Invalid offscreen benchmark viewport, zoom or motion options");
  const pixelWidth=reader?Math.ceil(width*dpr):record.pixelWidth,pixelHeight=reader?Math.ceil(height*dpr):record.pixelHeight;
  const first=record.layout.nodes[0];
  if(!first||!pixelWidth||!pixelHeight||pixelWidth>16384||pixelHeight>16384||pixelWidth*pixelHeight>60000000)throw new Error("Unsupported benchmark framebuffer size or empty map");
  const scale=studyZoom(requestedZoom),center={x:width/2,y:height/2};
  const anchor=options?.preferDenseViewport?denseBenchmarkAnchor(record.layout,width/scale,height/scale):{x:first.x+first.width/2,y:first.y+first.height/2};
  const view=reader?{x:center.x-anchor.x*scale,y:center.y-anchor.y*scale,scale}:record.view;
  const viewport={x:-view.x/view.scale,y:-view.y/view.scale,width:width/view.scale,height:height/view.scale};
  const visibleNodeCount=record.layout.nodes.filter(n=>intersects(n,viewport)).length;
  const forward=view.scale<=1?1:-1;
  let movingView=view;
  if(motion)for(let step=0;step<offset%60;step++)movingView=readerMotion(movingView,step,center,forward);
  if(signal?.aborted||!active())throw new Error("The map canvas is no longer active");
  const target=document.createElement("canvas");
  target.width=pixelWidth;target.height=pixelHeight;
  const ctx=target.getContext("2d");
  if(!ctx)throw new Error("Cannot allocate the benchmark drawing context");
  const warmups=reader?0:3,stationary:number[]=[],panning:number[]=[];
  let firstWarmup=0,frameBudgetStart=performance.now();
  try{
    for(const pan of reader?[false]:[false,true]){
      for(let sample=-warmups;sample<samples;sample++){
        if(performance.now()-frameBudgetStart>=8){await yieldFrame(signal);frameBudgetStart=performance.now();}
        if(signal?.aborted||!active())throw new Error("The benchmark canvas changed or the command expired");
        const phase=(((sample<0?sample+warmups:sample)%32)+1)*2*Math.PI/32;
        const start=performance.now();
        if(motion)movingView=readerMotion(movingView,(offset%60+sample)%60,center,forward);
        const frameView=motion?movingView:pan?{...view,x:view.x+Math.sin(phase)*12,y:view.y+Math.sin(phase*2)*8}:view;
        record.draw(ctx,frameView,width,height);
        // Reading the bitmap synchronizes deferred Canvas2D work before stopping the timer.
        ctx.getImageData(0,0,1,1);
        const elapsed=performance.now()-start;
        if(warmups&&!pan&&sample===-warmups)firstWarmup=elapsed;
        if(sample>=0)(pan?panning:stationary).push(elapsed);
      }
    }
  }finally{target.width=target.height=0;}
  function stats(values:number[]){
    const sorted=[...values].sort((a,b)=>a-b),last=sorted.length-1;
    return [sorted[Math.floor(last*.5)],sorted[Math.floor(last*.95)],sorted[0],sorted[last]];
  }
  const [stationaryP50Milliseconds,stationaryP95Milliseconds,stationaryMinMilliseconds,stationaryMaxMilliseconds]=stats(stationary);
  const [panningP50Milliseconds,panningP95Milliseconds,panningMinMilliseconds,panningMaxMilliseconds]=stats(panning);
  return {samples,milliseconds:stationary,panningMilliseconds:panning,framesPerScenario:samples,totalMeasuredFrames:samples*(reader?1:2),
    warmupFramesPerScenario:warmups,firstWarmupFrameMilliseconds:firstWarmup,backingScale:dpr,
    pixelWidth,pixelHeight,framebufferBytes:pixelWidth*pixelHeight*4,viewportWidthPoints:width,viewportHeightPoints:height,
    ...(!motion?{stationaryP50Milliseconds,stationaryP95Milliseconds,stationaryMinMilliseconds,stationaryMaxMilliseconds}:{}),
    ...(!reader?{panningP50Milliseconds,panningP95Milliseconds,panningMinMilliseconds,panningMaxMilliseconds}:{}),
    panAmplitudeXPoints:reader?0:12,panAmplitudeYPoints:reader?0:8,zoom:view.scale,finalZoom:movingView.scale,motionEnabled:motion,
    viewportOrigin:{x:viewport.x,y:viewport.y},viewportWorldRect:viewport,preferDenseViewport:options?.preferDenseViewport??false,
    visibleNodeCount,layoutNodeCount:record.layout.nodes.length,totalTopicCount:record.totalTopicCount,includesLayout:0,includesSubviewDrawing:0,includesCompositor:0};
}
function envelope(a:Box,b:Box):Box {
  const x=Math.min(a.x,b.x),y=Math.min(a.y,b.y);
  return {x,y,width:Math.max(a.x+a.width,b.x+b.width)-x,height:Math.max(a.y+a.height,b.y+b.height)-y};
}
function range(points:Point[],pad=0):Box {
  let x=Infinity,y=Infinity,right=-Infinity,bottom=-Infinity;
  for(const p of points){x=Math.min(x,p.x);y=Math.min(y,p.y);right=Math.max(right,p.x);bottom=Math.max(bottom,p.y);}
  return {x:x-pad,y:y-pad,width:right-x+2*pad,height:bottom-y+2*pad};
}
function relationBounds(ctx:CanvasRenderingContext2D,r:LayoutRelationship,straight:boolean):Box {
  const tValues=new Set([0,1]);
  // Extrema of the cubic lie at endpoints or zeros of its derivative.
  for(const axis of ["x","y"] as const){
    const a=-r.p0[axis]+3*r.c1[axis]-3*r.c2[axis]+r.p3[axis],b=2*(r.p0[axis]-2*r.c1[axis]+r.c2[axis]),c=r.c1[axis]-r.p0[axis];
    if(Math.abs(a)<1e-10){if(Math.abs(b)>1e-10)tValues.add(-c/b);}
    else{const disc=b*b-4*a*c;if(disc>=0){const d=Math.sqrt(disc);tValues.add((-b+d)/(2*a));tValues.add((-b-d)/(2*a));}}
  }
  const at=(t:number)=>relationPoint(r,straight,t);
  let box=range([...tValues].filter(t=>t>=0&&t<=1).map(at),r.lineWidth/2);
  for(const [end,from,arrow] of [[r.p0,straight?r.p3:r.c1,r.startArrow],[r.p3,straight?r.p0:r.c2,r.endArrow]] as const){
    if(!arrow||arrow==="none")continue;
    const angle=Math.atan2(end.y-from.y,end.x-from.x),cs=Math.cos(angle),sn=Math.sin(angle),length=Math.max(7,r.lineWidth*4.5);
    const transform=(x:number,y:number)=>({x:end.x+x*cs-y*sn,y:end.y+x*sn+y*cs});
    if(arrow.includes("circle")||arrow==="dot")box=envelope(box,range([transform(-length/2,0)],length/2));
    else if(arrow.includes("diamond"))box=envelope(box,range([end,transform(-length,0),transform(-length/2,length/3),transform(-length/2,-length/3)]));
    else box=envelope(box,range([end,transform(-length,-length*.46),transform(-length,length*.46)],arrow==="open"||arrow==="vee"?r.lineWidth/2:0));
  }
  if(r.title)box=envelope(box,relationshipAnchor(ctx,r,straight));
  return box;
}

export function inspectCanvasGeometry(canvas:HTMLCanvasElement,paint:CanvasPaintRecord,clip=true):CanvasSceneGeometry {
  const result:CanvasSceneGeometry={topics:Object.create(null),images:Object.create(null),annotations:Object.create(null)};
  const bounds=canvas.getBoundingClientRect(),ctx=canvas.getContext("2d");
  if(!ctx||!bounds.width||!bounds.height)throw new Error("Canvas drawing surface is not available");
  const {view,layout}=paint;
  const put=(dest:Record<string,Box>,id:string,world:Box)=>{
    const x=bounds.x+view.x+world.x*view.scale,y=bounds.y+view.y+world.y*view.scale;
    if(!clip){dest[id]={x,y,width:world.width*view.scale,height:world.height*view.scale};return;}
    const left=Math.max(0,bounds.x,x),top=Math.max(0,bounds.y,y);
    const right=Math.min(window.innerWidth,bounds.x+paint.usable,x+world.width*view.scale),bottom=Math.min(window.innerHeight,bounds.y+paint.height,y+world.height*view.scale);
    if(right>left&&bottom>top)dest[id]={x:left,y:top,width:right-left,height:bottom-top};
  };
  for(const n of layout.nodes){
    if(frameOpacity(n)<=0)continue;
    put(result.topics,n.id,n);
    const image=paint.imagePreview?.id===n.id?paint.imagePreview.rect:placedImage(n,paint.images.get(n.id));
    if(image&&(view.scale>.2||n.depth===0||paint.selected.has(n.id)))put(result.images,n.id,image);
  }
  ctx.save();
  for(const b of layout.boundaries){
    if(frameOpacity(b)<=0)continue;
    const header=b.title.trim()?boundaryLabelRect(ctx,b):null;
    const pad=b.borderWidth>0?Math.max(.85/view.scale,b.borderWidth)/2:0;
    const body={x:b.x-pad,y:b.y-pad,width:b.width+2*pad,height:b.height+2*pad};
    put(result.annotations,b.id,header?envelope(body,header):body);
  }
  for(const s of layout.summaries){
    if(frameOpacity(s)<=0)continue;
    let brace:Box;
    if(s.braceShape.endsWith(":h")){
      const sign=s.labelY<s.braceX?-1:1;
      brace=range([{x:s.braceY1,y:s.braceX},{x:s.braceY2,y:s.braceX+17*sign}],.75);
    }else{
      const sign=s.labelX<s.braceX?-1:1;
      brace=range([{x:s.braceX,y:s.braceY1},{x:s.braceX+17*sign,y:s.braceY2}],.75);
    }
    put(result.annotations,s.id,s.title?envelope(brace,labelRect(ctx,s.title,{x:s.labelX,y:s.labelY})):brace);
  }
  const models=new Map(paint.sheet.relationships.map(r=>[r.id,r]));
  for(const r of layout.relationships)if(frameOpacity(r)>0)put(result.annotations,r.id,relationBounds(ctx,r,models.get(r.id)?.lineShape==="straight"||r.lineStyle==="straight"));
  if(layout.callouts?.length){
    const owners=new Map(layout.nodes.map(node=>[node.id,node]));
    for(const item of layout.callouts){
      const owner=owners.get(item.topicId);
      if(!owner||frameOpacity(owner)<=0||frameOpacity(item)<=0)continue;
      if(view.scale<=.14&&owner.id!==paint.sheet.root.id&&!paint.selected.has(owner.id)&&!paint.searchMatches?.has(owner.id))continue;
      // The body may remain visible while its owner is entirely outside the viewport.
      put(result.annotations,item.topicId,item.bounds);
    }
  }
  ctx.restore();return result;
}

function finite(value:string) {
  if(!value.trim()||!Number.isFinite(Number(value)))throw new Error("Expected a finite window coordinate");
  return Number(value);
}
function windowPoint(x:string,y:string,relative=false):Point {
  const dx=finite(x),dy=finite(y),w=window.innerWidth,h=window.innerHeight;
  if(dx<0||dy<0||dx>(relative?1:w)||dy>(relative?1:h))throw new Error("Point outside window content");
  return {x:relative?dx*w:dx,y:relative?dy*h:dy};
}
function requireExposed(canvas:HTMLCanvasElement,p:Point){
  if(!canvas.isConnected||document.elementFromPoint(p.x,p.y)!==canvas)throw new Error("Point is outside the canvas or covered by another control");
}
function assertArity(argv:readonly string[],min:number,max=min) {
  if(argv.length<min||argv.length>max)throw new Error("Invalid arguments for canvas action");
}

function pointer(canvas:HTMLCanvasElement,kind:string,p:Point,mods:ReturnType<typeof flags>){
  const up=kind==="pointerup"||kind==="pointercancel";
  const event=new PointerEvent(kind,{pointerId:-19,pointerType:"mouse",isPrimary:true,bubbles:true,cancelable:true,
    clientX:p.x,clientY:p.y,button:kind==="pointermove"?-1:0,buttons:up?0:1,...mods});
  flushSync(()=>{canvas.dispatchEvent(event);});
}

export async function performCanvasLive(owner:CanvasLiveOwner,action:CanvasLiveAction,argv:readonly string[],signal?:AbortSignal):Promise<CanvasLiveState>{
  const canvas=owner.canvas;
  function check(){
    if(signal?.aborted)throw new Error("Canvas command expired");
    if(!owner.active()||!canvas.isConnected||!canvas.getClientRects().length)throw new Error("The requested map canvas is not mounted");
  }
  check();
  if(!Array.isArray(argv)||argv.some(v=>typeof v!=="string"))throw new Error("Canvas gesture arguments must be strings");
  if(owner.busy())throw new Error("Finish the active pointer gesture or text composition first");
  if(action==="minimap"||action==="details"){
    assertArity(argv,0);
    const previous=owner.state();
    let topic:string|null=null;
    flushSync(()=>{if(action==="minimap")owner.minimap();else topic=owner.details();});
    check();
    const result=owner.state();
    if(action==="minimap" && result.showMinimap===previous.showMinimap)throw new Error("The minimap visibility did not change");
    if(action==="details" && (!topic||result.detailsTopicID!==topic))throw new Error("The requested topic details did not open");
    return result;
  }
  if(action!=="gesture")throw new Error("Unknown canvas action");
  assertArity(argv,1,5);
  const [kind,a,b,c,d]=argv;
  if(kind==="type"){
    assertArity(argv,2);
    if(!owner.editor||document.activeElement!==owner.editor)throw new Error("No active canvas text editor");
    flushSync(()=>owner.insert(a));check();return owner.state();
  }
  if(kind==="key"){
    assertArity(argv,2,4);
    const phase=c??"both";if(phase!=="both"&&phase!=="down"&&phase!=="up")throw new Error("Unknown key phase");
    if(document.activeElement!==canvas&&(!owner.editor||document.activeElement!==owner.editor))throw new Error("The focused control is outside this canvas");
    const mods=flags(b);
    const key=keyValue(a,mods.shiftKey);
    if(phase!=="up"){
      let handled=false;flushSync(()=>{handled=owner.key({key,...mods});});
      if(!handled)throw new Error("The current canvas control has no binding for this key");
    }
    if(phase!=="down"){
      check();
      const target=document.activeElement,editor=canvas.parentElement?.querySelector<HTMLTextAreaElement>(".gs-editor,.gs-annotation-editor");
      if(target===canvas||target===editor&&target!==null)flushSync(()=>target.dispatchEvent(new KeyboardEvent("keyup",{key,...mods,bubbles:true,cancelable:true})));
      else if(phase==="up")throw new Error("No focused map control for key-up");
    }
    check();return owner.state();
  }
  let start:Point,end:Point|undefined,double=false,mods=flags(),verify:(()=>boolean)|undefined;
  if(kind==="click"){
    assertArity(argv,2,4);
    if(c!==undefined&&c!=="double")throw new Error("The final click argument must be double");
    if(!a)throw new Error("A topic ID, title, or root is required");
    start=owner.topic(a).point;mods=flags(b,true);double=b==="double"||c==="double";
  }else if(kind==="click-point"||kind==="click-relative"){
    assertArity(argv,3,4);
    if(c!==undefined&&c!=="double")throw new Error("The final click argument must be double");
    start=windowPoint(a,b,kind==="click-relative");double=c==="double";
  }else if(kind==="drag"){
    assertArity(argv,3);
    const src=owner.topic(a),target=b==="floating"?null:owner.topic(b);
    start=src.point;end=target?.point??owner.floatingTarget();verify=owner.checkDrop(src.id,target?.id??"floating",end);
  }else if(kind==="drag-point"){
    assertArity(argv,5);
    start=windowPoint(a,b);end=windowPoint(c,d);
  }else throw new Error("Unknown canvas gesture: "+kind);
  const steps:Point[]=[];
  if(end){
    if(Math.hypot(end.x-start.x,end.y-start.y)<=3)throw new Error("Drag is shorter than the canvas drag threshold");
    for(let i=1;i<=12;i++)steps.push({x:start.x+(end.x-start.x)*i/12,y:start.y+(end.y-start.y)*i/12});
  }
  requireExposed(canvas,start);
  for(const p of steps)requireExposed(canvas,p);
  if(double)verify=owner.checkDouble(start);
  pointer(canvas,"pointerdown",start,mods);
  try{
    for(const p of steps){check();requireExposed(canvas,p);pointer(canvas,"pointermove",p,mods);}
    check();pointer(canvas,"pointerup",end??start,mods);
    if(double){
      const event=new MouseEvent("dblclick",{bubbles:true,cancelable:true,button:0,detail:2,clientX:start.x,clientY:start.y,...mods});
      flushSync(()=>{canvas.dispatchEvent(event);});
    }
  }catch(error){pointer(canvas,"pointercancel",end??start,mods);throw error;}
  const deadline=performance.now()+1500;
  while(verify&&!verify()){check();if(performance.now()>=deadline)throw new Error("The requested canvas edit was not applied");await yieldFrame(signal);}
  check();return owner.state();
}
