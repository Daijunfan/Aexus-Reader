import { useCallback, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { KeyboardEvent, MutableRefObject, PointerEvent } from "react";
import { ChevronDown, Crosshair, Maximize, Minus, PanelsTopLeft, Plus } from "lucide-react";
import type { LayoutNode, Sheet, SheetLayout, Topic } from "../../types/aexus";
import { between, buildIndex, clampZoom, collapsePoint, contains, quickAddRect, filterLayout, fitCamera, intersects, sceneBounds, screen, stops, world, type Box, type Camera, type Point } from "./GraphSurfaceGeometry";
import katex from "katex";
import "katex/dist/katex.min.css";
import { detailBadges, paintScene, taskPoint } from "./GraphSurfacePaint";
import { resolveCanvasPaint } from "./GraphSurfacePalette";
import { imageCorners, placedImage, resizedImage, resolveTopicImages, topicAttachment } from "./GraphSurfaceImages";
import { applyCanvasWheel, benchmarkCanvasFrames, inspectCanvasGeometry, performCanvasLive, type CanvasBenchmark, type CanvasBenchmarkOptions, type CanvasKeys, type CanvasLiveAction, type CanvasLiveState, type CanvasPaintRecord, type CanvasSceneGeometry } from "./MapCanvasLive";
import { StandaloneOwnerContext } from "../../store/standaloneOwner";
import { frameOpacity, GraphSurfaceMotion } from "./GraphSurfaceMotion";
import { dropCue } from "./GraphSurfaceTransient";
import type { BranchClipboard, BranchOperation } from "./GraphSurfaceClipboard";
import "./GraphSurface.css";

export interface GraphCameraHandle {
  telemetry():CanvasLiveState & {zoom:number;pan:Point;width:number;height:number;visibleNodeIDs:string[];
    paintedSelection:{sheetID:string;selectedNodeIDs:string[];visibleSelectedNodeIDs:string[]}|null};
  canvasAction(action:CanvasLiveAction,argv:readonly string[],signal?:AbortSignal):Promise<CanvasLiveState>;
  sceneGeometry():CanvasSceneGeometry;
  replayLayoutFrames():{layout:SheetLayout;targetLayout:SheetLayout;images:Record<string,Box>};
  branchClipboard(operation:BranchOperation,clipboard:BranchClipboard):void;
  revokeEditor():void;
  motion:{begin():Record<string,number>;end():Record<string,number>;tick(time:number,draw?:boolean):Record<string,unknown>;state():Record<string,number>;decorations():ReturnType<GraphSurfaceMotion["decorations"]>};
  hoverDamage():{sequence:number;fullView:number;rectCount:number;totalArea:number;canvasArea:number};
  benchmarkRender(samples:number,signal?:AbortSignal,options?:CanvasBenchmarkOptions):Promise<CanvasBenchmark>;
  setMinimap(open:boolean):void;
  fit():void;
  center(id?:string):boolean;
  zoomTo(scale:number):void;
}

export interface GraphSurfaceProps {
  resources?:Record<string,string>;
  cameraRef?:MutableRefObject<GraphCameraHandle|null>;
  sheet:Sheet;
  layout:SheetLayout|null;
  selectedTopicId:string|null;
  selectedTopicIds?:string[];
  isDark:boolean;
  readOnly?:boolean;
  filterIds?:ReadonlySet<string>|null;
  onClearFilter?:()=>void;
  inspectorInset?:number;
  lang?:"zh"|"en";
  showGrid?:boolean;
  searchQuery?:string;
  onSelectTopic:(id:string|null)=>void;
  onSelectionChange?:(ids:string[])=>void;
  onRenameTopic:(id:string,title:string)=>void;
  onToggleCollapse:(id:string)=>void;
  onJumpSource?:(id:string)=>void;
  onReparentTopic?:(id:string,parent:string)=>void;
  onReorderTopic?:(id:string,anchorId:string,placement:"before"|"after")=>void;
  onMoveFloating?:(id:string,position:Point)=>void;
  onMergeSelected?:()=>void;
  onToggleTask?:(id:string,progress:number)=>void;
  onResizeTopic?:(id:string,width:number)=>void;
  onResizeImage?:(id:string,width:number,height:number)=>void;
  onBranchClipboard?:(operation:BranchOperation,clipboard:BranchClipboard)=>void;
  onAddChild?:(parentId?:string)=>void;
  onAddFloatingAt?:(position:Point)=>void;
  onAddSibling?:()=>void;
  onAddSiblingBefore?:()=>void;
  onAddParent?:()=>void;
  onToggleBold?:()=>void;
  onToggleDescendantCollapse?:(id:string)=>void;
  onDeleteTopic?:()=>void;
  onAddBoundary?:()=>void;
  onAddSummary?:()=>void;
  onAddRelationship?:()=>void;
  canvasRefOut?:MutableRefObject<HTMLCanvasElement|null>;
}
type Gesture = {
  mode:"pan"|"topic"|"marquee"|"resize"|"image";
  image?:{rect:Box;corner:number;sheet:Sheet};
  pointer:number; start:Point; at:Point; camera:Camera;
  id?:string; leftEdge?:boolean; moved:boolean;
};
const startCamera:Camera={x:0,y:0,scale:1};
function topicIndex(sheet:Sheet) {
  const map=new Map<string,Topic>(),stack=[sheet.root,...(sheet.floating??[])];
  while(stack.length){const next=stack.pop()!;if(map.has(next.id))continue;map.set(next.id,next);for(const child of next.children)stack.push(child);}
  return map;
}
function formatZoom(n:number){return (n<.01?(n*100).toFixed(1):Math.round(n*100))+"%";}
const emptyNodes:LayoutNode[]=[];
const emptyImages=new Map<string,HTMLImageElement>();
export function GraphSurface(props:GraphSurfaceProps) {
  const scope=useContext(StandaloneOwnerContext);
  const {sheet,selectedTopicId,isDark,inspectorInset=0,readOnly=false}=props;
  const wholeLayout=props.layout?.sheetId===sheet.id?props.layout:null;
  const layout=useMemo(()=>filterLayout(wholeLayout,sheet,props.filterIds),[wholeLayout,sheet,props.filterIds]);
  const nodes=layout?.nodes??emptyNodes;
  const index=useMemo(()=>buildIndex(nodes),[nodes]);
  const topics=useMemo(()=>topicIndex(sheet),[sheet]);
  const dimmed=useMemo(()=>{
    const fold=(s:string)=>s.normalize("NFD").replace(/\p{M}/gu,"").toLocaleLowerCase();
    const q=fold(props.searchQuery??"");if(!q)return null;
    const ids=new Set<string>();for(const n of nodes){const t=topics.get(n.id);if(!t)continue;
      if(![n.title,t.notes,t.callout,t.link,...t.labels,...t.markers].some(v=>typeof v==="string"&&fold(v).includes(q)))ids.add(n.id);
    }return ids;
  },[props.searchQuery,nodes,topics]);
  const [media,setMedia]=useState<{sheet:Sheet;resources?:Record<string,string>;images:Map<string,HTMLImageElement>}|null>(null);
  const mediaReady=!!media&&media.sheet===sheet&&media.resources===props.resources;
  const images=mediaReady?media.images:emptyImages;
  useEffect(()=>{
    let active=true;
    void resolveTopicImages(sheet,props.resources).then(next=>{
      if(active)setMedia({sheet,resources:props.resources,images:next});
    });
    return ()=>{active=false;};
  },[sheet,props.resources]);
  const bounds=useMemo(()=>layout?sceneBounds(layout,sheet):null,[layout,sheet]);
  const canvas=useRef<HTMLCanvasElement>(null),host=useRef<HTMLDivElement>(null);
  const rootInput=useRef<HTMLTextAreaElement>(null),caretAtEnd=useRef(false);
  const spaceKey=useRef({down:false,panned:false});
  const camera=useRef<Camera>(startCamera);
  const [motion]=useState(()=>new GraphSurfaceMotion());
  const animateTo=useRef<{camera:Camera;duration:number}|null>(null),renderNow=useRef<(()=>void)|null>(null);
  const lastPaint=useRef<(CanvasPaintRecord&{sceneKey:object;targetLayout:SheetLayout;targetCamera:Camera;drawAtScale:(ctx:CanvasRenderingContext2D,scale:number)=>void})|null>(null);
  const hitCache=useRef<{frame:SheetLayout;index:ReturnType<typeof buildIndex>}|null>(null);
  const rendered=useRef({sheet,selection:[] as string[]});
  const clipboard=useRef<BranchClipboard>({});
  const [view,setView]=useState<Camera>(startCamera);
  const [size,setSize]=useState({width:0,height:0,dpr:1});
  const [paletteRev,setPaletteRev]=useState(0);
  const [mini,setMini]=useState(false),[zoomMenu,setZoomMenu]=useState(false);
  const [menu,setMenu]=useState<Point|null>(null);
  const [detail,setDetail]=useState<string|null>(null);
  const [edit,setEdit]=useState<{id:string;text:string}|null>(null);
  const editing=useRef<{id:string;text:string}|null>(null),composing=useRef(false);
  const [hover,setHover]=useState<string|null>(null),hoverID=useRef<string|null>(null);
  const damage=useRef({sequence:0,fullView:0,rectCount:0,totalArea:0});
  const hoverRequests=useRef<{full:boolean;rects:Box[]}>({full:false,rects:[]});
  const renderedScene=useRef<object|null>(null);
  const [gesture,setGesture]=useState<Gesture|null>(null);
  const drag=useRef<Gesture|null>(null);
  const [extra,setExtra]=useState<string[]>([]);
  const selected=useMemo(()=>{
    const ids=props.selectedTopicIds??(selectedTopicId&&extra.includes(selectedTopicId)?extra:[]);
    return new Set([...(selectedTopicId?[selectedTopicId]:[]),...ids].filter(id=>index.byId.has(id)));
  },[props.selectedTopicIds,selectedTopicId,extra,index]);
  useLayoutEffect(()=>{rendered.current={sheet,selection:[...selected]};},[sheet,selected]);
  const usable=Math.max(1,size.width-Math.min(inspectorInset,Math.max(0,size.width-120)));
  const zh=props.lang ? props.lang==="zh" : !document.documentElement.lang.toLowerCase().startsWith("en");
  const tr=(cn:string,en:string)=>zh?cn:en;
  const changeCamera=useCallback((next:Camera,animate:boolean|number=false)=>{animateTo.current=animate?{camera:next,duration:typeof animate==="number"?animate:.26}:null;camera.current=next;setView(next);},[]);
  const manual=useRef(false);
  const frame=useRef({key:"",width:0,height:0});
  const zoomTo=useCallback((level:number,anchor:Point)=>{
    const c=camera.current,wp=world(anchor,c),scale=clampZoom(level);
    manual.current=true;changeCamera({scale,x:anchor.x-wp.x*scale,y:anchor.y-wp.y*scale},true);
  },[changeCamera]);
  const commandAnchor=()=>{
    const c=presentedCamera(),n=selectedTopicId?presentedIndex().byId.get(selectedTopicId):undefined;
    if(n){const p=screen({x:n.x+n.width/2,y:n.y+n.height/2},c);if(p.x>=20&&p.x<usable-20&&p.y>=20&&p.y<size.height-20)return p;}
    return {x:usable/2,y:size.height/2};
  };
  const step=(direction:number)=>{
    const scale=camera.current.scale;
    const dst=direction>0?(stops.find(n=>n>scale+.000001)??4):([...stops].reverse().find(n=>n<scale-.000001)??.002);
    zoomTo(dst,commandAnchor());
  };
  const fit=()=>{if(bounds){manual.current=false;changeCamera(fitCamera(bounds,usable,size.height,undefined),true);}};
  function centerOn(node:LayoutNode|undefined){
    if(!node){fit();return;}
    const scale=camera.current.scale;
    manual.current=true;changeCamera({scale,x:usable/2-(node.x+node.width/2)*scale,y:size.height/2-(node.y+node.height/2)*scale},true);
  }
  useLayoutEffect(()=>{
    const element=host.current;if(!element)return;
    function measure(){const box=element!.getBoundingClientRect();const next={width:Math.round(box.width),height:Math.round(box.height),dpr:window.devicePixelRatio||1};
      setSize(prev=>prev.width===next.width&&prev.height===next.height&&prev.dpr===next.dpr?prev:next);}
    measure();const resize=new ResizeObserver(measure);resize.observe(element);
    window.addEventListener("resize",measure);
    const observer=new MutationObserver(()=>setPaletteRev(r=>r+1));
    let ancestor:HTMLElement|null=element;
    while(ancestor){observer.observe(ancestor,{attributes:true,attributeFilter:["style","class","data-theme","lang"]});ancestor=ancestor.parentElement;}
    const invalidateFonts=()=>{lastPaint.current=null;setPaletteRev(r=>r+1);};
    document.fonts.addEventListener("loading",invalidateFonts);
    document.fonts.addEventListener("loadingdone",invalidateFonts);
    document.fonts.addEventListener("loadingerror",invalidateFonts);
    return ()=>{resize.disconnect();observer.disconnect();window.removeEventListener("resize",measure);
      document.fonts.removeEventListener("loading",invalidateFonts);document.fonts.removeEventListener("loadingdone",invalidateFonts);document.fonts.removeEventListener("loadingerror",invalidateFonts);};
  },[]);
  useLayoutEffect(()=>{
    if(props.canvasRefOut)props.canvasRefOut.current=canvas.current;
    return ()=>{if(props.canvasRefOut)props.canvasRefOut.current=null;};
  },[props.canvasRefOut]);
  useLayoutEffect(()=>{
    if(!layout||!bounds||!size.width||!size.height)return;
    const key=sheet.id+"/"+sheet.skeleton,old=frame.current;
    const changedSheet=key!==old.key,changedSize=old.width!==usable||old.height!==size.height;
    if(changedSheet){manual.current=false;drag.current=null;setGesture(null);setMenu(null);setDetail(null);editing.current=null;setEdit(null);setExtra([]);}
    if(changedSheet||changedSize){
      if(!manual.current){const anchor=index.byId.get(selectedTopicId??sheet.root.id)??nodes[0];changeCamera(fitCamera(bounds,usable,size.height,anchor));}
      else {const c=camera.current;changeCamera({...c,x:c.x+(usable-old.width)/2,y:c.y+(size.height-old.height)/2});}
    }
    frame.current={key,width:usable,height:size.height};
  },[layout,bounds,usable,size,sheet.id,sheet.skeleton,sheet.root.id,index,selectedTopicId,nodes,changeCamera]);
  useLayoutEffect(()=>{
    const ref=props.cameraRef;
    if(!ref)return;
    if(!layout||!bounds||size.width<=0||size.height<=0){ref.current=null;return;}
    function matchingPaint() {
      const record=lastPaint.current;
      if(!record||record.sceneKey!==sceneKey||!mediaReady||!canvas.current||record.sheet!==sheet||record.targetLayout!==layout||record.images!==images||
        record.targetCamera!==camera.current||record.selected!==selected||record.usable!==usable||record.height!==size.height||
        record.pixelWidth!==canvas.current.width||record.pixelHeight!==canvas.current.height||document.fonts.status==="loading")
        return null;
      return record;
    }
    function currentPaint() {
      const record=matchingPaint();
      if(!record)throw new Error("The current map, images, fonts or camera have not finished painting");
      return record;
    }
    function motionState():Record<string,number>{
      const state=motion.telemetry(),input=rootInput.current,origin=canvas.current?.getBoundingClientRect();
      const rect=input?.getBoundingClientRect(),mini=host.current?.querySelector(".gs-minimap")?.getBoundingClientRect();
      const anchor=commandAnchor();
      return {...state,darkAppearance:Number(isDark),commandAnchorX:anchor.x,commandAnchorY:anchor.y,ownsCamera:Number(scope?.active()!==false),editorHasMarkedText:Number(!!input&&composing.current),
        editorTextUTF16Count:input?.value.length??0,editorSelectionLocation:input?.selectionStart??0,editorSelectionLength:input?input.selectionEnd-input.selectionStart:0,
        editorFrameX:origin&&rect?rect.x-origin.x:0,editorFrameY:origin&&rect?rect.y-origin.y:0,editorFrameWidth:rect?.width??0,editorFrameHeight:rect?.height??0,
        minimapX:origin&&mini?mini.x-origin.x:0,minimapY:origin&&mini?mini.y-origin.y:0,minimapWidth:mini?.width??0,minimapHeight:mini?.height??0};
    }
    ref.current={
      telemetry(){
        const frame=lastPaint.current,c=frame&&frame.targetCamera===camera.current?frame.view:camera.current,visible={x:-c.x/c.scale,y:-c.y/c.scale,width:usable/c.scale,height:size.height/c.scale};
        const painted=matchingPaint(),visibleNodeIDs:string[]=[],visibleSelectedNodeIDs:string[]=[];
        for(const node of frame&&frame.targetLayout===layout?frame.layout.nodes:nodes){
          if(frameOpacity(node)<=0||!intersects(node,visible))continue;
          visibleNodeIDs.push(node.id);
          if(painted?.selected.has(node.id))visibleSelectedNodeIDs.push(node.id);
        }
        const paintedSelection=painted?{sheetID:painted.sheet.id,selectedNodeIDs:[...painted.selected],visibleSelectedNodeIDs}:null;
        return {...liveState(),zoom:c.scale,pan:{x:c.x,y:c.y},width:usable,height:size.height,visibleNodeIDs,paintedSelection};
      },
      fit,canvasAction,
      motion:{
        begin(){
          if(scope?.active()===false||!renderNow.current)throw new Error("This map canvas is not active");
          currentPaint();motion.begin();renderNow.current();return motionState();
        },
        end(){motion.end();renderNow.current?.();return motionState();},
        state:motionState,decorations:()=>motion.decorations(),
        tick(time,draw){
          if(scope?.active()===false||!renderNow.current)throw new Error("This map canvas is not active");
          const started=performance.now();motion.advance(time);const updateMilliseconds=performance.now()-started;
          renderNow.current();const state=motionState();
          if(!draw)return {time,motion:state,updateMilliseconds};
          const frame=currentPaint(),target=document.createElement("canvas");
          target.width=Math.ceil(frame.width*2);target.height=Math.ceil(frame.height*2);
          if(target.width*target.height>60000000)throw new Error("Motion bitmap exceeds the pixel budget");
          try{
            const ctx=target.getContext("2d");if(!ctx)throw new Error("No current-frame drawing context");
            const start=performance.now();frame.drawAtScale(ctx,2);ctx.getImageData(0,0,1,1);const duration=performance.now()-start;
            const after=motionState();
            if(Object.keys(state).some(key=>!Number.isFinite(state[key])||after[key]!==state[key])||currentPaint()!==frame)throw new Error("The measured draw changed the sampled map presentation");
            return {time,motion:state,motionAfterDraw:after,drawPreservedPresentation:true,updateMilliseconds,drawMilliseconds:duration,updateAndDrawMilliseconds:updateMilliseconds+duration,
              draw:{failureCode:0,backingScale:2,totalMeasuredFrames:1,warmupFramesPerScenario:0,currentFrameOnly:1,panAmplitudeXPoints:0,panAmplitudeYPoints:0,stationaryP50Milliseconds:duration,
                viewportWidthPoints:frame.width,viewportHeightPoints:frame.height,pixelWidth:target.width,pixelHeight:target.height}};
          }finally{target.width=target.height=0;}
        }
      },
      hoverDamage:()=>({...damage.current,canvasArea:size.width*size.height}),
      revokeEditor(){editing.current=null;composing.current=false;setEdit(null);},
      branchClipboard(operation,buffer){if(scope?.active()===false||!props.onBranchClipboard||readOnly||editing.current)throw new Error("No editable branch clipboard responder");props.onBranchClipboard(operation,buffer);},
      replayLayoutFrames(){const record=currentPaint();return {layout:record.layout,targetLayout:record.targetLayout,images:inspectCanvasGeometry(canvas.current!,record,false).images};},
      setMinimap(open){setMini(open);},
      sceneGeometry(){
        const record=currentPaint();
        return inspectCanvasGeometry(canvas.current!,record);
      },
      benchmarkRender(samples,signal,options){
        const record=currentPaint(),element=canvas.current!;
        return benchmarkCanvasFrames(record,samples,()=>element.isConnected&&rendered.current.sheet===record.sheet,signal,options);
      },
      center(id){
        const node=index.byId.get(id??selectedTopicId??sheet.root.id);
        if(!node)return false;
        centerOn(node);return true;
      },
      zoomTo(scale){if(Number.isFinite(scale)&&scale>0)zoomTo(scale,commandAnchor());}
    };
    return ()=>{ref.current=null;};
  });
  const preFilter=useRef<{sheetId:string;camera:Camera;manual:boolean}|null>(null);
  const previousMatches=useRef<ReadonlySet<string>|null>(null);
  useLayoutEffect(()=>{
    const ids=props.filterIds??null;
    const previous=previousMatches.current;
    if(ids===previous)return;
    previousMatches.current=ids;
    if(!ids){
      if(preFilter.current?.sheetId===sheet.id){
        changeCamera(preFilter.current.camera);manual.current=preFilter.current.manual;
      }
      preFilter.current=null;
      return;
    }
    if(!preFilter.current||preFilter.current.sheetId!==sheet.id){
      preFilter.current={sheetId:sheet.id,camera:camera.current,manual:manual.current};
    }
    if(bounds&&nodes.length&&(!previous||ids.size!==previous.size||[...ids].some(id=>!previous.has(id)))){
      manual.current=false;changeCamera(fitCamera(bounds,usable,size.height,undefined));
    }
  },[props.filterIds,sheet.id,bounds,nodes,usable,size.height,changeCamera]);
  const lastFocus=useRef<string|null>(null);
  useLayoutEffect(()=>{
    if(!selectedTopicId){lastFocus.current=null;return;}
    const key=sheet.id+"/"+selectedTopicId,node=index.byId.get(selectedTopicId);
    if(!node || key===lastFocus.current || !size.width || !size.height)return;
    lastFocus.current=key;
    if(drag.current)return;
    const c=camera.current,p=screen(node,c),right=p.x+node.width*c.scale,bottom=p.y+node.height*c.scale;
    const inset=Math.min(30,usable/8,size.height/8);
    if(right<0 || p.x>usable || bottom<0 || p.y>size.height){
      changeCamera({...c,x:usable/2-(node.x+node.width/2)*c.scale,y:size.height/2-(node.y+node.height/2)*c.scale});
      return;
    }
    let dx=0,dy=0;
    if(p.x<inset)dx=inset-p.x;else if(right>usable-inset)dx=usable-inset-right;
    if(p.y<inset)dy=inset-p.y;else if(bottom>size.height-inset)dy=size.height-inset-bottom;
    if(dx||dy)changeCamera({...c,x:c.x+dx,y:c.y+dy});
  },[sheet.id,selectedTopicId,index,usable,size,changeCamera]);
  useEffect(()=>{const input=rootInput.current;if(edit && input){input.focus();if(caretAtEnd.current)input.setSelectionRange(input.value.length,input.value.length);else input.select();}},[edit?.id]);
  function choose(ids:string[],lead?:string){
    const unique=Array.from(new Set(ids));
    setExtra(unique);
    if(props.onSelectionChange)props.onSelectionChange(unique);
    else props.onSelectTopic(lead && unique.includes(lead)?lead:unique[unique.length-1]??null);
  }
  function beginEdit(n:LayoutNode,initial?:string){
    if(readOnly||composing.current)return;
    caretAtEnd.current=initial!==undefined;
    const value={id:n.id,text:initial??topics.get(n.id)?.title??n.title};editing.current=value;setEdit(value);setMenu(null);
  }
  function finishEdit(save:boolean){
    const current=editing.current;if(!current||composing.current)return;
    editing.current=null;setEdit(null);composing.current=false;
    const title=current.text.trim();if(save && title && title!==topics.get(current.id)?.title)props.onRenameTopic(current.id,title);
  }
  function local(client:Point){
    const r=canvas.current!.getBoundingClientRect();return {x:client.x-r.left,y:client.y-r.top};
  }
  function presentedCamera(){return lastPaint.current?.view??camera.current;}
  function presentedIndex(){
    const frame=lastPaint.current?.layout;
    if(!frame||frame===layout||frame.sheetId!==sheet.id)return index;
    const cached=hitCache.current;if(cached?.frame===frame)return cached.index;
    const next=buildIndex(frame.nodes.filter(n=>topics.has(n.id)&&frameOpacity(n)>0));hitCache.current={frame,index:next};return next;
  }
  function nodeAt(at:Point):LayoutNode|undefined {
    const bucket=presentedIndex().near(at);
    for(let i=bucket.length-1;i>=0;i--)if(contains(bucket[i],at))return bucket[i];
  }
  function validDrop(id:string,at:Point):{target:string;side:"child"|"before"|"after"}|null{
    const hit=nodeAt(at);if(!hit||(!props.onReparentTopic&&!props.onReorderTopic))return null;
    let p:LayoutNode|undefined=hit;
    const seen=new Set<string>();
    while(p){if(p.id===id||seen.has(p.id))return null;seen.add(p.id);p=p.parentId?index.byId.get(p.parentId):undefined;}
    const fraction=(at.y-hit.y)/Math.max(1,hit.height);
    if(hit.parentId && props.onReorderTopic && (fraction<.2||fraction>.8)){
      const side:"before"|"after"=fraction<.2?"before":"after";
      return {target:hit.id,side};
    }
    return props.onReparentTopic?{target:hit.id,side:"child" as const}:null;
  }
  const dragged=gesture?.mode==="topic"&&gesture.moved&&gesture.id?{id:gesture.id,at:world(gesture.at,view)}:null;
  const drop=dragged?validDrop(dragged.id,dragged.at):null;
  function requestHover(id:string|null){
    if(id===hoverID.current)return;
    const previous=hoverID.current;hoverID.current=id;
    const c=camera.current,dpr=size.dpr,full=motion.running||!!drag.current||!!pinch.current||!lastPaint.current||lastPaint.current.view!==c;
    const rects:Box[]=[];
    if(full)rects.push({x:0,y:0,width:size.width,height:size.height});
    else for(const affected of [previous,id]){
      const n=affected?index.byId.get(affected):undefined;if(!n)continue;
      const p=screen(n,c),pad=48*c.scale+5;
      const x=Math.max(0,Math.floor((p.x-pad)*dpr)/dpr),y=Math.max(0,Math.floor((p.y-pad)*dpr)/dpr);
      const right=Math.min(size.width,Math.ceil((p.x+n.width*c.scale+pad)*dpr)/dpr),bottom=Math.min(size.height,Math.ceil((p.y+n.height*c.scale+pad)*dpr)/dpr);
      if(right>x&&bottom>y)rects.push({x,y,width:right-x,height:bottom-y});
    }
    damage.current={sequence:damage.current.sequence+1,fullView:Number(full),rectCount:rects.length,totalArea:rects.reduce((sum,b)=>sum+b.width*b.height,0)};
    hoverRequests.current.full||=full;hoverRequests.current.rects.push(...rects);setHover(id);
  }
  const imagePreview=gesture?.mode==="image"&&gesture.image&&gesture.id?{id:gesture.id,rect:resizedImage(gesture.image.rect,gesture.image.corner,(gesture.at.x-gesture.start.x)/gesture.camera.scale,(gesture.at.y-gesture.start.y)/gesture.camera.scale)}:null;
  const marquee=gesture?.mode==="marquee"&&gesture.moved?between(world(gesture.start,view),world(gesture.at,view)):null;
  const sceneKey=useMemo(()=>({}),[size,usable,view,sheet,layout,topics,images,dimmed,mediaReady,props.showGrid,props.onResizeTopic,props.onResizeImage,selected,edit?.id,isDark,gesture,paletteRev,readOnly,index]);
  useLayoutEffect(()=>{
    const el=canvas.current,container=host.current;if(!el||!container||!size.width||!size.height)return;
    const styles=getComputedStyle(container);
    const {paper,ink,dark}=resolveCanvasPaint(sheet,layout,styles,isDark);
    const accent=styles.getPropertyValue("--accent").trim()||"#458ff4";
    let raf=0,timer=0;
    const schedule=()=>{raf=requestAnimationFrame(render);timer=window.setTimeout(render,64);};
    const render=()=>{
      cancelAnimationFrame(raf);clearTimeout(timer);raf=0;timer=0;
      motion.targets(layout,view,animateTo.current?.camera===view?animateTo.current.duration:0);
      const presentation=motion.layout,presentedCamera=motion.camera;
      const target=drop?index.byId.get(drop.target):undefined;
      const cue=target&&drop&&dragged?dropCue(target,drop.side,nodes[0],dragged.at):null;
      motion.feedback.targets(motion.now(),matchMedia("(prefers-reduced-motion: reduce)").matches,dimmed,dragged?.id??null,cue);
      const {opacity:searchOpacity,ghost:ghostAlpha,cue:presentedCue}=motion.feedback;
      const {width,height,dpr}=size,pw=Math.max(1,Math.round(width*dpr)),ph=Math.max(1,Math.round(height*dpr));
      if(el.width!==pw)el.width=pw;if(el.height!==ph)el.height=ph;
      const context=el.getContext("2d");if(!context)return;
      function draw(ctx:CanvasRenderingContext2D,view:Camera,logicalWidth=width,logicalHeight=height,backing=dpr){
        ctx.setTransform(backing,0,0,backing,0,0);
        const viewport={x:(-view.x-48)/view.scale,y:(-view.y-48)/view.scale,width:(logicalWidth+96)/view.scale,height:(logicalHeight+96)/view.scale};
        paintScene(ctx,sheet,presentation,topics,{width:logicalWidth,height:logicalHeight,camera:view,viewport,paper,ink,accent,images,dark,
          grid:!!props.showGrid,quickAdd:!readOnly&&!!props.onAddChild,searchOpacity,ghostAlpha,dropCue:presentedCue,selected,hover,imageHandles:!readOnly&&!!props.onResizeImage,imagePreview,drop:drop?.side==="child"?drop.target:null,editing:edit?.id??null,
          resize:!readOnly&&!!props.onResizeTopic,drag:dragged,marquee});
        if(gesture?.mode==="resize"&&gesture.id&&gesture.moved){
          const n=index.byId.get(gesture.id);
          if(n){
            const width=Math.max(64,n.width+(gesture.at.x-gesture.start.x)/view.scale*(gesture.leftEdge?-1:1));
            const p=screen({x:gesture.leftEdge?n.x+n.width-width:n.x,y:n.y},view);
            ctx.strokeStyle=accent;ctx.lineWidth=1.5;ctx.setLineDash([4,3]);ctx.strokeRect(p.x,p.y,width*view.scale,n.height*view.scale);ctx.setLineDash([]);
          }
        }
      }
      const requested=hoverRequests.current;
      hoverRequests.current={full:false,rects:[]};
      if(!motion.running&&renderedScene.current===sceneKey&&!requested.full&&requested.rects.length){
        context.save();context.setTransform(dpr,0,0,dpr,0,0);context.beginPath();
        for(const b of requested.rects)context.rect(b.x,b.y,b.width,b.height);
        context.clip();draw(context,presentedCamera);context.restore();
      }else draw(context,presentedCamera);
      renderedScene.current=sceneKey;
      const input=rootInput.current;
      if(input&&editing.current){
        const n=presentation?.nodes.find(n=>n.id===editing.current?.id);
        if(n){const p=screen(n,presentedCamera),k=presentedCamera.scale;
          input.style.left=p.x+"px";input.style.top=p.y+"px";input.style.width=Math.max(44,n.width*k)+"px";
          input.style.height=Math.max(25,n.height*k)+"px";input.style.fontSize=Math.min(100,Math.max(10,n.fontSize*k))+"px";}
      }
      lastPaint.current=layout&&presentation&&mediaReady&&document.fonts.status!=="loading"?{sceneKey,layout:presentation,targetLayout:layout,sheet,view:presentedCamera,targetCamera:view,selected,images,imagePreview,usable,height,width,pixelWidth:pw,pixelHeight:ph,dpr,totalTopicCount:topics.size,draw,
        drawAtScale:(ctx,scale)=>draw(ctx,presentedCamera,width,height,scale)}:null;
      if(motion.realtime)schedule();
    };
    renderNow.current=render;if(lastPaint.current)schedule();else render();
    return ()=>{cancelAnimationFrame(raf);clearTimeout(timer);if(renderNow.current===render)renderNow.current=null;};
  },[sceneKey,hover]);
  useEffect(()=>{
    const el=canvas.current;if(!el)return;
    function wheel(e:WheelEvent){
      if(scope?.active()===false||composing.current||!e.cancelable)return;
      e.preventDefault();setMenu(null);setZoomMenu(false);
      const discrete=e.deltaMode===1,zoom=e.ctrlKey||e.metaKey,shift=!zoom&&e.shiftKey&&!e.deltaX;
      const c=discrete?camera.current:presentedCamera(),unit=discrete?(zoom ? .038/.008 : 12):e.deltaMode===2?size.height:1;
      manual.current=true;changeCamera(applyCanvasWheel(c,(shift?e.deltaY:e.deltaX)*unit,(shift?0:e.deltaY)*unit,local({x:e.clientX,y:e.clientY}),zoom),discrete ? .14 : false);
    }
    el.addEventListener("wheel",wheel,{passive:false});return ()=>el.removeEventListener("wheel",wheel);
  },[size.height,changeCamera,scope]);
  useEffect(()=>{
    if(!menu&&!zoomMenu&&!detail)return;
    function close(e:globalThis.PointerEvent){if(scope?.active()===false)return;if(!(e.target instanceof Element)||!host.current?.contains(e.target)||!e.target.closest(".gs-menu,.gs-hud,.gs-detail")){setMenu(null);setZoomMenu(false);setDetail(null);}}
    function escape(e:globalThis.KeyboardEvent){if(scope?.active()===false)return;if(e.key==="Escape"){setMenu(null);setZoomMenu(false);setDetail(null);}}
    window.addEventListener("pointerdown",close,true);window.addEventListener("keydown",escape,true);
    return ()=>{window.removeEventListener("pointerdown",close,true);window.removeEventListener("keydown",escape,true);};
  },[menu,zoomMenu,detail,scope]);
  const pointers=useRef(new Map<number,Point>()),pinch=useRef<{distance:number;center:Point;camera:Camera}|null>(null);
  function updateDrag(next:Gesture|null){drag.current=next;setGesture(next);}
  function down(e:PointerEvent<HTMLCanvasElement>){
    if(scope?.active()===false||composing.current||e.button>1)return;
    finishEdit(true);e.currentTarget.focus({preventScroll:true});setZoomMenu(false);setMenu(null);
    const at=local({x:e.clientX,y:e.clientY}),c=presentedCamera(),p=world(at,c);
    if(e.nativeEvent.isTrusted)e.currentTarget.setPointerCapture(e.pointerId);
    pointers.current.set(e.pointerId,at);
    if(pointers.current.size===2){
      const [a,b]=[...pointers.current.values()];pinch.current={camera:c,center:{x:(a.x+b.x)/2,y:(a.y+b.y)/2},distance:Math.max(1,Math.hypot(b.x-a.x,b.y-a.y))};updateDrag(null);return;
    }
    const make=(mode:Gesture["mode"],id?:string,leftEdge?:boolean)=>updateDrag({mode,pointer:e.pointerId,start:at,at,camera:c,id,leftEdge,moved:false});
    if(e.button===1||e.altKey||spaceKey.current.down){make("pan");return;}
    const showing=presentedIndex(),bucket=showing.near(p);
    const hovered=hover?showing.byId.get(hover):undefined;
    if(!readOnly&&props.onAddChild&&hovered&&c.scale>.35&&contains(quickAddRect(hovered),p)){props.onAddChild(hovered.id);return;}
    if(props.onResizeImage&&!readOnly){
      let best:{id:string;rect:Box;corner:number;distance:number}|undefined;
      for(const id of selected){const n=showing.byId.get(id);if(!n)continue;const rect=placedImage(n,images.get(id));if(!rect)continue;
        for(const [i,corner] of imageCorners(rect).entries()){
          const dx=corner.x-p.x,dy=corner.y-p.y,distance=dx*dx+dy*dy;
          if(Math.abs(dx)<=7/c.scale&&Math.abs(dy)<=7/c.scale&&(!best||distance<best.distance))best={id,rect,corner:i,distance};
        }
      }
      if(best){updateDrag({mode:"image",pointer:e.pointerId,start:at,at,camera:c,id:best.id,image:{rect:best.rect,corner:best.corner,sheet},moved:false});return;}
    }
    for(let i=bucket.length-1;i>=0;i--){
      const n=bucket[i];
      if(!readOnly && n.childCount && (selected.has(n.id)||hover===n.id||n.collapsed)){
        const cp=collapsePoint(n);
        if(Math.abs(p.x-cp.x)<(n.collapsed?12:7)&&Math.abs(p.y-cp.y)<9){props.onToggleCollapse(n.id);return;}
      }
      if(!readOnly && props.onResizeTopic && selected.has(n.id) && Math.abs(p.y-n.y-n.height/2)<10/c.scale){
        const left=Math.abs(p.x-n.x)<5/c.scale,right=Math.abs(p.x-n.x-n.width)<5/c.scale;
        if(left||right){make("resize",n.id,left);return;}
      }
    }
    const node=nodeAt(p),multi=e.metaKey||e.ctrlKey||e.shiftKey;
    if(node){
      if(multi){choose(selected.has(node.id)?[...selected].filter(id=>id!==node.id):[...selected,node.id],node.id);return;}
      const topic=topics.get(node.id),task=taskPoint(node,topic);
      if(!readOnly && node.taskProgress!=null && props.onToggleTask && Math.abs(p.x-task.x)<9 && Math.abs(p.y-task.y)<9){
        choose([node.id],node.id);props.onToggleTask(node.id,node.taskProgress===100?0:100);return;
      }
      const badge=detailBadges(node,topic).find(b=>Math.abs(p.x-b.x)<=8&&Math.abs(p.y-b.y)<=9);
      if(badge){
        const target=badge.kind==="topicLink"&&topic?.link?topic.link.trim().slice(7):"";
        const linked=target&&(index.byId.get(target)??nodes.find(n=>n.id.toLowerCase()===target.toLowerCase()));
        if(linked){choose([linked.id]);centerOn(linked);}
        else{
          choose([node.id],node.id);
          if(badge.kind==="notes"&&node.hasSource&&props.onJumpSource)props.onJumpSource(node.id);
          else setDetail(node.id);
        }
        return;
      }
      choose([node.id],node.id);
      if(!readOnly && node.id!==sheet.root.id && (props.onReparentTopic||props.onReorderTopic||props.onMoveFloating)){make("topic",node.id);return;}
      make("pan");return;
    }
    if(!multi)choose([]);
    if(!readOnly && (multi || e.pointerType!=="touch")){make("marquee");return;}
    make("pan");
  }
  function move(e:PointerEvent<HTMLCanvasElement>){
    if(scope?.active()===false)return;
    const at=local({x:e.clientX,y:e.clientY}),c=presentedCamera();
    if(pointers.current.has(e.pointerId))pointers.current.set(e.pointerId,at);
    if(pinch.current && pointers.current.size>=2){
      const [a,b]=[...pointers.current.values()],start=pinch.current,ratio=Math.hypot(b.x-a.x,b.y-a.y)/start.distance;
      const scale=clampZoom(start.camera.scale*ratio),anchor=world(start.center,start.camera);
      manual.current=true;changeCamera({x:(a.x+b.x)/2-anchor.x*scale,y:(a.y+b.y)/2-anchor.y*scale,scale});return;
    }
    const d=drag.current;
    if(!d||d.pointer!==e.pointerId){
      const p=world(at,c),hit=nodeAt(p),old=hover&&index.byId.get(hover);
      const close=old&&(Math.hypot(p.x-collapsePoint(old).x,p.y-collapsePoint(old).y)<12||(c.scale>.35&&contains(quickAddRect(old),p)));
      requestHover(hit?.id??(close?hover:null));return;
    }
    const dx=at.x-d.start.x,dy=at.y-d.start.y,moved=d.moved||Math.hypot(dx,dy)>3;if(!moved)return;
    if(d.mode==="pan"){if(spaceKey.current.down)spaceKey.current.panned=true;manual.current=true;changeCamera({...d.camera,x:d.camera.x+dx,y:d.camera.y+dy});}
    updateDrag({...d,at,moved});
  }
  function up(e:PointerEvent<HTMLCanvasElement>,cancelled=false){
    pointers.current.delete(e.pointerId);
    if(pinch.current){if(pointers.current.size<2)pinch.current=null;updateDrag(null);return;}
    const d=drag.current;
    if(!d||d.pointer!==e.pointerId)return;
    updateDrag(null);if(scope?.active()===false||cancelled||!d.moved)return;
    const at=local({x:e.clientX,y:e.clientY}),p=world(at,presentedCamera());
    if(d.mode==="marquee"){const rect=between(world(d.start,d.camera),p),ids=nodes.filter(n=>intersects(rect,n)).map(n=>n.id);choose([...selected,...ids]);}
    if(d.mode==="resize"&&d.id){const n=index.byId.get(d.id);if(n)props.onResizeTopic?.(d.id,Math.round(Math.max(64,Math.min(2400,n.width+(at.x-d.start.x)/d.camera.scale*(d.leftEdge?-1:1)))));}
    if(d.mode==="image"&&d.id&&d.image&&sheet===d.image.sheet){
      const rect=resizedImage(d.image.rect,d.image.corner,(at.x-d.start.x)/d.camera.scale,(at.y-d.start.y)/d.camera.scale);
      if(Math.abs(rect.width-d.image.rect.width)>.01||Math.abs(rect.height-d.image.rect.height)>.01)props.onResizeImage?.(d.id,rect.width,rect.height);
    }
    if(d.mode==="topic"&&d.id){
      const target=validDrop(d.id,p);
      if(target?.side==="child")props.onReparentTopic?.(d.id,target.target);
      else if(target)props.onReorderTopic?.(d.id,target.target,target.side);
      else if(!nodeAt(p) && (sheet.options.freePosition||sheet.floating.some(t=>t.id===d.id))){
        const node=index.byId.get(d.id);if(node){const start=world(d.start,d.camera);props.onMoveFloating?.(d.id,{x:node.x+node.width/2+p.x-start.x,y:node.y+node.height/2+p.y-start.y});}
      }
    }
  }
  function performKey(e:CanvasKeys):boolean{
    if(e.key==="Escape"&&drag.current){pointers.current.delete(drag.current.pointer);updateDrag(null);return true;}
    if(edit||menu||zoomMenu)return false;
    const mod=e.ctrlKey||e.metaKey,node=selectedTopicId?index.byId.get(selectedTopicId):undefined;
    let action:(()=>void)|undefined;
    if(mod&&(e.key==="0"||e.key===")")){
      if(e.shiftKey&&!e.altKey)zoomTo(1,commandAnchor());else if(!e.shiftKey)fit();else return false;
      return true;
    }
    if(e.altKey&&!mod&&!readOnly&&node?.parentId&&(e.key==="ArrowUp"||e.key==="ArrowDown")&&props.onReorderTopic){
      const siblings=topics.get(node.parentId)?.children??[],i=siblings.findIndex(t=>t.id===node.id);
      const target=siblings[i+(e.key==="ArrowUp"?-1:1)];
      if(!target)return false;props.onReorderTopic(node.id,target.id,e.key==="ArrowUp"?"before":"after");return true;
    }
    if(e.altKey&&!(e.key==="Enter"&&!mod))return false;
    if(mod){
      const operation=({c:"copy",x:"cut",v:"paste"} as Record<string,BranchOperation>)[e.key.toLowerCase()];
      if(operation&&!e.shiftKey&&!readOnly&&props.onBranchClipboard)action=()=>props.onBranchClipboard?.(operation,clipboard.current);
      if(!readOnly&&!e.shiftKey&&!e.altKey&&selected.size>=2&&e.key.toLowerCase()==="m")action=props.onMergeSelected;
      if(e.key.toLowerCase()==="l"&&!e.shiftKey)action=node?.hasSource&&props.onJumpSource?()=>props.onJumpSource?.(node.id):!readOnly?props.onAddRelationship:undefined;
      if(!readOnly&&node){
        if(e.key.toLowerCase()==="b")action=e.shiftKey?props.onAddBoundary:props.onToggleBold;
        if(e.key==="]"&&!e.shiftKey)action=props.onAddSummary;
        if(e.key==="Enter"&&!e.shiftKey)action=props.onAddParent;
        if(e.key==="/"||e.key==="?")action=e.shiftKey?(props.onToggleDescendantCollapse?()=>props.onToggleDescendantCollapse?.(node.id):undefined):()=>props.onToggleCollapse(node.id);
      }
      if(e.key==="="||e.key==="+")action=()=>step(1);
      if(e.key==="-")action=()=>step(-1);
      if(e.key.toLowerCase()==="a"&&!readOnly)action=()=>choose(nodes.map(n=>n.id),node?.id);
    }else if(e.key.startsWith("Arrow")){
      const source=node??nodes[0];if(!source)return false;
      const axis=e.key==="ArrowLeft"||e.key==="ArrowRight"?"x":"y",cross=axis==="x"?"y":"x",sign=e.key==="ArrowUp"||e.key==="ArrowLeft"?-1:1;
      const center=(n:LayoutNode)=>({x:n.x+n.width/2,y:n.y+n.height/2}),origin=center(source);
      let best:LayoutNode|undefined,score=Infinity;
      for(const n of nodes){const p=center(n),along=(p[axis]-origin[axis])*sign,offset=Math.abs(p[cross]-origin[cross]);
        if(along<=1)continue;const distance=along+offset*2.5;if(distance<score){score=distance;best=n;}}
      if(best){const dest=best;action=()=>{choose(e.shiftKey?[...selected,dest.id]:[dest.id],dest.id);const p=screen(dest,camera.current);if(p.x<20||p.y<20||p.x+dest.width*view.scale>usable-20||p.y+dest.height*view.scale>size.height-20)centerOn(dest);};}
    }else if(node){
      if(e.key.toLowerCase()==="l"&&node.hasSource&&props.onJumpSource)action=()=>props.onJumpSource?.(node.id);
      if(!readOnly){
        if(e.key==="F2")action=()=>beginEdit(node);
        if(e.key===" "&&!e.shiftKey)action=()=>{if(!spaceKey.current.down)spaceKey.current={down:true,panned:false};};
        if(!action&&e.key.length===1&&e.key!==" "&&!e.altKey)action=()=>beginEdit(node,e.key);
        if(e.key==="Enter")action=e.shiftKey||e.altKey?props.onAddSiblingBefore:props.onAddSibling;
        if(e.key==="Tab")action=e.shiftKey?props.onAddParent:props.onAddChild;
        if((e.key==="Delete"||e.key==="Backspace")&&node.id!==sheet.root.id)action=props.onDeleteTopic;
      }
    }
    if(!action)return false;
    action();return true;
  }
  function releaseKey(e:CanvasKeys){
    if(e.key!==" "||!spaceKey.current.down)return false;
    const tap=!spaceKey.current.panned;spaceKey.current={down:false,panned:false};
    const node=selectedTopicId?presentedIndex().byId.get(selectedTopicId):undefined;
    if(tap&&node)beginEdit(node);return true;
  }
  function key(e:KeyboardEvent<HTMLCanvasElement>){
    if(scope?.active()===false)return;
    if(!e.nativeEvent.isComposing&&performKey(e)){e.preventDefault();e.stopPropagation();}
  }
  function liveState():CanvasLiveState {
    const element=host.current;
    return {showMinimap:!!element?.querySelector(".gs-minimap"),
      editingID:rootInput.current?.dataset.topicId??null,
      detailsTopicID:element?.querySelector<HTMLElement>(".gs-detail")?.dataset.topicId??null,
      selectedNodeIDs:[...rendered.current.selection]};
  }
  function insertEditorText(text:string) {
    const element=rootInput.current,value=editing.current;
    if(!element||!value||composing.current||element!==document.activeElement)throw new Error("No unmarked topic title editor is active");
    element.setRangeText(text,element.selectionStart,element.selectionEnd,"end");
    const next={...value,text:element.value};editing.current=next;setEdit(next);
  }
  function editorShortcut(keys:CanvasKeys):boolean {
    if(composing.current)return false;
    const count=Number(keys.metaKey)+Number(keys.ctrlKey)+Number(keys.shiftKey)+Number(keys.altKey);
    if(keys.key==="Enter"&&count===1){insertEditorText("\n");return true;}
    if(keys.key==="Tab"&&(!count||(keys.shiftKey&&count===1))){
      const current=editing.current;
      const add=keys.shiftKey?props.onAddParent:props.onAddChild;
      if(current&&!add)return false;
      const stillSelected=!!current&&current.id===selectedTopicId&&topics.has(current.id);
      finishEdit(true);canvas.current?.focus({preventScroll:true});
      if(stillSelected)add?.();return true;
    }
    if(count===0&&(keys.key==="Escape"||keys.key==="Enter")){
      finishEdit(keys.key==="Enter");canvas.current?.focus({preventScroll:true});return true;
    }
    return false;
  }
  function liveKey(keys:CanvasKeys):boolean {
    const input=rootInput.current;
    if(!input||document.activeElement!==input){
      if(keys.key==="Escape"&&(detail||menu||zoomMenu)){setDetail(null);setMenu(null);setZoomMenu(false);return true;}
      return performKey(keys);
    }
    if(editorShortcut(keys))return true;
    if(composing.current||keys.altKey)return false;
    const mod=keys.metaKey||keys.ctrlKey,start=input.selectionStart,end=input.selectionEnd;
    if(mod&&keys.key.toLowerCase()==="a"){input.select();return true;}
    if(mod)return false;
    if(keys.key==="Backspace"||keys.key==="Delete"){
      if(start===end){
        const before=[...input.value.slice(0,start)].pop()?.length??0,after=[...input.value.slice(start)][0]?.length??0;
        input.setSelectionRange(keys.key==="Backspace"?start-before:start,keys.key==="Delete"?end+after:end);
      }
      insertEditorText("");return true;
    }
    if(keys.key.length===1){insertEditorText(keys.key);return true;}
    return false;
  }
  function canvasAction(action:CanvasLiveAction,argv:readonly string[],signal?:AbortSignal):Promise<CanvasLiveState> {
    const element=canvas.current;
    if(!element||!layout)throw new Error("The map canvas is not ready");
    const origin=element.getBoundingClientRect();
    const pointFor=(p:Point)=>{const v=screen(p,presentedCamera());return {x:v.x+origin.left,y:v.y+origin.top};};
    const worldAt=(p:Point)=>world({x:p.x-origin.left,y:p.y-origin.top},presentedCamera());
    return performCanvasLive({
      canvas:element,editor:rootInput.current,
      active:()=>scope?.active()!==false&&host.current?.contains(element)===true&&rendered.current.sheet.id===sheet.id,
      busy:()=>!!drag.current||!!pinch.current||composing.current,
      state:liveState,minimap:()=>setMini(v=>!v),
      details(){
        const id=selectedTopicId;
        if(!id||!index.byId.has(id))throw new Error("Select a visible topic first");
        setDetail(id);return id;
      },
      topic(selector){
        let id=selector==="root"?sheet.root.id:selector;
        if(!topics.has(id)){
          const matches=[...topics.values()].filter(t=>t.id.toLowerCase()===selector.toLowerCase()||t.foreignID===selector||t.title===selector);
          if(matches.length!==1)throw new Error(matches.length?"Topic title is ambiguous":"Topic not found in the active sheet");
          id=matches[0].id;
        }
        const node=presentedIndex().byId.get(id);
        if(!node)throw new Error("Topic is not in the visible layout");
        const middle={x:node.x+node.width/2,y:node.y+node.height/2};
        if(nodeAt(middle)?.id!==id)throw new Error("This topic is obscured by another topic");
        return {id,point:pointFor(middle)};
      },
      floatingTarget(){
        const candidates=[[usable-24,size.height-24],[24,size.height-24],[usable-24,24],[24,24]];
        for(const [x,y] of candidates){
          const p={x:origin.left+x,y:origin.top+y};
          if(!nodeAt(worldAt(p))&&document.elementFromPoint(p.x,p.y)===element)return p;
        }
        throw new Error("No exposed empty canvas corner for a floating topic");
      },
      checkDrop(id,target,p){
        if(readOnly||id===sheet.root.id)throw new Error("This topic cannot be dragged");
        if(target==="floating"){
          if(!props.onMoveFloating||!(sheet.options.freePosition||sheet.floating.some(t=>t.id===id)))throw new Error("Free positioning is not enabled for this topic");
          const expected=worldAt(p);
          return ()=>{const pos=rendered.current.sheet.floating.find(t=>t.id===id)?.position;return !!pos&&Math.abs(pos.x-expected.x)<1&&Math.abs(pos.y-expected.y)<1;};
        }
        const drop=validDrop(id,worldAt(p));
        if(!drop||drop.target!==target||drop.side!=="child")throw new Error("Invalid or unsupported drop target");
        return ()=>topicIndex(rendered.current.sheet).get(target)?.children.some(t=>t.id===id)===true;
      },
      checkDouble(p){
        const node=nodeAt(worldAt(p));
        if(readOnly||(!node&&!props.onAddFloatingAt))throw new Error("No editable topic or floating insertion target at this point");
        const before=new Set(sheet.floating.map(t=>t.id));
        return ()=>node?liveState().editingID===node.id:rendered.current.sheet.floating.some(t=>!before.has(t.id));
      },
      key:liveKey,insert:insertEditorText
    },action,argv,signal);
  }
  const editingNode=edit?index.byId.get(edit.id):undefined,editAt=editingNode?screen(editingNode,view):null;
  const miniBounds=bounds?{x:bounds.x-20,y:bounds.y-20,width:bounds.width+40,height:bounds.height+40}:null;
  const detailTopic=detail?topics.get(detail):undefined;
  const attachment=detailTopic?topicAttachment(detailTopic,props.resources):undefined;
  const hasDetails=(n:LayoutNode)=>{
    const t=topics.get(n.id);
    return detailBadges(n,t).length>0||Boolean(t?.equation||t?.task||t?.sticker||t?.callout);
  };
  const formula=useMemo(()=>detailTopic?.equation?katex.renderToString(detailTopic.equation,{throwOnError:false,trust:false,strict:"ignore",output:"htmlAndMathml"}):"",[detailTopic?.equation]);
  const menuNode=selectedTopicId?index.byId.get(selectedTopicId):undefined;
  const command=(label:string,action?:()=>void)=>action?<button key={label} type="button" role="menuitem" onClick={()=>{setMenu(null);action();}}>{label}</button>:null;
  const insetStyle={right:Math.max(12,inspectorInset+12)};
  const modifyingWorkbook=!!edit || (!!gesture?.moved && (gesture.mode==="topic"||gesture.mode==="resize"||gesture.mode==="image"));
  return <div ref={host} className="gs-surface" data-graph-surface="" data-workbook-editing={modifyingWorkbook?"true":undefined}>
    <canvas ref={canvas} tabIndex={0} className="gs-canvas" style={{cursor:gesture?.mode==="image"?(gesture.image?.corner===0||gesture.image?.corner===2?"nwse-resize":"nesw-resize"):gesture?.mode==="resize"?"ew-resize":gesture?.mode==="pan"&&gesture.moved?"grabbing":dragged?"grabbing":hover?"pointer":"grab"}}
      aria-label={tr("脑图画布","Mind map canvas")+(menuNode?" · "+menuNode.title:"")}
      onPointerDown={down} onPointerMove={move} onPointerUp={e=>up(e)} onPointerCancel={e=>up(e,true)}
      onLostPointerCapture={e=>{pointers.current.delete(e.pointerId);if(drag.current?.pointer===e.pointerId)updateDrag(null);}}
      onPointerLeave={()=>{if(!drag.current)requestHover(null);}} onKeyDown={key}
      onKeyUp={e=>{if(scope?.active()!==false&&releaseKey(e)){e.preventDefault();e.stopPropagation();}}}
      onBlur={()=>{spaceKey.current={down:false,panned:false};}}
      onDoubleClick={e=>{const p=world(local({x:e.clientX,y:e.clientY}),presentedCamera()),n=nodeAt(p);if(n)beginEdit(n);else if(!readOnly)props.onAddFloatingAt?.(p);}}
      onContextMenu={e=>{e.preventDefault();const at=local({x:e.clientX,y:e.clientY}),n=nodeAt(world(at,camera.current));
        if(n&&!selected.has(n.id))choose([n.id]);else if(!n)choose([]);
        setZoomMenu(false);setMenu({x:Math.min(Math.max(4,at.x),Math.max(4,usable-164)),y:Math.min(Math.max(4,at.y),Math.max(4,size.height-275))});}}>
      {sheet.root.title}
    </canvas>
    {!layout&&<div role="status" className="gs-loading">{tr("正在布局脑图…","Laying out mind map…")}</div>}
    {layout && props.filterIds && !nodes.length && <div role="status" className="gs-filter-empty">
      <strong>{tr("没有符合当前筛选条件的卡片","No cards match these filters")}</strong>
      {props.onClearFilter&&<button type="button" onClick={props.onClearFilter}>{tr("清空筛选","Clear filters")}</button>}
    </div>}
    {edit && editingNode && editAt && <textarea ref={rootInput} data-topic-id={edit.id} className="gs-editor" aria-label={tr("主题名称","Topic title")}
      style={{left:editAt.x,top:editAt.y,width:Math.max(44,editingNode.width*view.scale),height:Math.max(25,editingNode.height*view.scale),fontSize:Math.min(100,Math.max(10,editingNode.fontSize*view.scale))}}
      value={edit.text} onChange={e=>{const next={...edit,text:e.target.value};editing.current=next;setEdit(next);}}
      onCompositionStart={e=>{composing.current=true;e.currentTarget.dataset.composing="true";}} onCompositionEnd={e=>{composing.current=false;e.currentTarget.dataset.composing="false";}}
      onBlur={()=>finishEdit(true)} onKeyDown={e=>{e.stopPropagation();if(!e.nativeEvent.isComposing&&editorShortcut(e))e.preventDefault();}}/>}
    {menu&&<div role="menu" className="gs-menu gs-context" style={{left:menu.x,top:menu.y}}>
      {menuNode&&<>
        {command(tr("定位主题","Center topic"),()=>centerOn(menuNode))}
        {hasDetails(menuNode)&&command(tr("主题详情","Topic details"),()=>setDetail(menuNode.id))}
        {menuNode.hasSource&&command(tr("查看原文","Go to source"),props.onJumpSource?()=>props.onJumpSource?.(menuNode.id):undefined)}
        {!readOnly&&<>
          {selected.size>=2&&command(tr("合并来源卡片","Merge source cards"),props.onMergeSelected)}
          {command(tr("重命名","Rename"),()=>beginEdit(menuNode))}
          {command(tr("添加子主题","Add subtopic"),props.onAddChild)}
          {command(tr("添加同级主题","Add sibling"),props.onAddSibling)}
          {menuNode.childCount>0&&command(menuNode.collapsed?tr("展开分支","Expand branch"):tr("折叠分支","Collapse branch"),()=>props.onToggleCollapse(menuNode.id))}
          {command(tr("添加外框","Add boundary"),props.onAddBoundary)}
          {command(tr("添加总结","Add summary"),props.onAddSummary)}
          {command(tr("添加关系线","Add relationship"),props.onAddRelationship)}
          {menuNode.id!==sheet.root.id&&command(tr("删除主题","Delete topic"),props.onDeleteTopic)}
        </>}
      </>}
      {command(tr("适应窗口","Fit map"),fit)}
    </div>}
    {detailTopic&&<section role="dialog" data-topic-id={detailTopic.id} aria-label={tr("主题详情","Topic details")} className="gs-detail" style={insetStyle}>
      <header><strong>{detailTopic.title}</strong><button type="button" aria-label={tr("关闭","Close")} onClick={()=>{setDetail(null);canvas.current?.focus();}}>×</button></header>
      {detailTopic.notes&&<p>{detailTopic.notes}</p>}
      {formula&&<div className="gs-formula" dangerouslySetInnerHTML={{__html:formula}}/>}
      {detailTopic.callout&&<blockquote>{detailTopic.callout}</blockquote>}
      {detailTopic.link&&<p>{/^https?:\/\//i.test(detailTopic.link)?<a href={detailTopic.link} rel="noopener noreferrer" target="_blank">{detailTopic.link}</a>:detailTopic.link}</p>}
      {attachment&&<p>{attachment.href?<a href={attachment.href} download={attachment.name}>{attachment.name}</a>:attachment.name}</p>}
      {detailTopic.sticker&&<p>{detailTopic.sticker}</p>}
      {detailTopic.task&&<p>{tr("任务进度","Progress")} {detailTopic.task.progress}% · {[detailTopic.task.assignee,detailTopic.task.start,detailTopic.task.due].filter(Boolean).join(" · ")}</p>}
      {!!detailTopic.labels.length&&<p>{detailTopic.labels.map(l=>"#"+l).join(" ")}</p>}
      {props.onJumpSource&&index.byId.get(detailTopic.id)?.hasSource&&<button type="button" onClick={()=>props.onJumpSource?.(detailTopic.id)}>{tr("查看原文","Go to source")}</button>}
    </section>}
    {mini&&miniBounds&&<svg className="gs-minimap" style={insetStyle} role="img" aria-label={tr("脑图导航，点击定位","Map overview, click to navigate")}
      viewBox={[miniBounds.x,miniBounds.y,miniBounds.width,miniBounds.height].join(" ")}
      onPointerDown={e=>{const svg=e.currentTarget,matrix=svg.getScreenCTM();if(!matrix)return;const p=new DOMPoint(e.clientX,e.clientY).matrixTransform(matrix.inverse()),c=camera.current;
        manual.current=true;changeCamera({...c,x:usable/2-p.x*c.scale,y:size.height/2-p.y*c.scale});}}>
      {nodes.map(n=><rect key={n.id} x={n.x} y={n.y} width={n.width} height={n.height} rx={5} fill={n.effectiveFill} stroke={n.effectiveBorder} strokeWidth={1}/>)}
      <rect x={-view.x/view.scale} y={-view.y/view.scale} width={usable/view.scale} height={size.height/view.scale} fill="var(--selection-fill)" stroke="var(--accent)" strokeWidth={1.4} vectorEffect="non-scaling-stroke"/>
    </svg>}
    {layout&&<div className="gs-hud" style={insetStyle} role="toolbar" aria-label={tr("脑图视图","Map view")}>
      <button type="button" aria-label={tr("定位当前主题","Center selected topic")} title={tr("定位当前主题","Center selected topic")} onClick={()=>centerOn(menuNode??index.byId.get(sheet.root.id))}><Crosshair/></button>
      <button type="button" aria-pressed={mini} aria-label={tr("导航图","Map overview")} title={tr("导航图","Map overview")} onClick={()=>setMini(v=>!v)}><PanelsTopLeft/></button>
      <i aria-hidden="true"/>
      <button type="button" aria-label={tr("缩小","Zoom out")} title={tr("缩小","Zoom out")} disabled={view.scale<=.002} onClick={()=>step(-1)}><Minus/></button>
      <button type="button" className="gs-level" aria-expanded={zoomMenu} aria-haspopup="menu" title={tr("缩放比例","Zoom level")} onClick={()=>setZoomMenu(v=>!v)}>{formatZoom(view.scale)}<ChevronDown/></button>
      <button type="button" aria-label={tr("放大","Zoom in")} title={tr("放大","Zoom in")} disabled={view.scale>=4} onClick={()=>step(1)}><Plus/></button>
      <i aria-hidden="true"/><button type="button" aria-label={tr("适应窗口","Fit map")} title={tr("适应窗口","Fit map")} onClick={fit}><Maximize/></button>
      {zoomMenu&&<div className="gs-menu gs-zoom" role="menu">
        {command(tr("适应窗口","Fit map"),()=>{fit();setZoomMenu(false);})}
        {stops.map(n=><button role="menuitemradio" aria-checked={Math.abs(view.scale-n)<.00001} type="button" key={n} onClick={()=>{zoomTo(n,commandAnchor());setZoomMenu(false);}}>{formatZoom(n)}</button>)}
      </div>}
    </div>}
  </div>;
}
