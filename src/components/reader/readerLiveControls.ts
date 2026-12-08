import { readMountedReaderStatus } from "./readerControlStatus";
import { beginContinuousJump, releaseContinuousAnchor } from "./readerContinuousViewport";
import { epubViewport,scrollEpubView } from "./epubPagination";
import { useLayoutEffect, useRef, useSyncExternalStore } from "react";
import { flushSync } from "react-dom";
import { useLiveCommands, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import type { AexusDocument, ParsedEpub, ReaderToolMode } from "../../types/aexus";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { navigateThen } from "../../store/workspaceNavigation";

export type ReaderDisplay = "single"|"spread"|"continuous";
export interface LiveReader {
  reference?:boolean;
  port:HTMLElement|null;getPort:()=>HTMLElement|null; doc:AexusDocument; study:string; page:number; count:number;
  zoom:number; paperWidth:number; display:ReaderDisplay; tool:ReaderToolMode; supported:ReaderToolMode[];
  epub:ParsedEpub|null; go:(index:number)=>void; setZoom:(zoom:number)=>void; setDisplay:(mode:ReaderDisplay)=>Promise<void>;
  setTool?: (tool:ReaderToolMode)=>void;
}
const actions=new Set(["status","viewport","scroll","page","seek","zoom","mode","tool","history","epub-font","epub-font-size",
  "epub-line-spacing","epub-paragraph-spacing","epub-margin","epub-justified","annotations","brightness","progress"]);
const nativeDisplay={single:"singlePage",spread:"twoPage",continuous:"continuous"} as const;
function number(raw:string|undefined,low:number,high:number) {
  const value=Number(raw);
  if(raw===undefined || raw.trim()==="" || !Number.isFinite(value)||value<low||value>high)throw new Error("Value out of range: "+String(raw));
  return value;
}
// WKWebView may suspend animation frames while its desktop window is in the background.
export function readerFrame(signal?:AbortSignal,deadline=Infinity):Promise<void> {
  return new Promise<void>((resolve,reject)=>{
    if (signal?.aborted || performance.now()>=deadline) {
      reject(new Error("Reader command expired"));
      return;
    }
    let raf:number, timer:number;
    function cleanup() {
      window.cancelAnimationFrame(raf);
      window.clearTimeout(timer);
      signal?.removeEventListener("abort",abort);
    }
    function abort() {
      cleanup();
      reject(new Error("Reader command expired"));
    }
    function wake() {
      if (signal?.aborted || performance.now()>=deadline) { abort(); return; }
      cleanup();
      resolve();
    }
    raf=window.requestAnimationFrame(wake);
    timer=window.setTimeout(wake,Math.min(40,Math.max(0,deadline-performance.now())));
    signal?.addEventListener("abort",abort,{once:true});
  });
}
// Hidden WebViews may throttle animation and timers. Content events wake pending reads. After a valid layout sample,
// a posted task also permits an independent second layout read even when no further DOM change occurs.
function waitForReaderContent(port:HTMLElement,signal:AbortSignal|undefined,deadline:number,afterValidSample=false){
  return new Promise<void>((resolve,reject)=>{
    if(signal?.aborted||performance.now()>=deadline){reject(new Error("Reader content wait expired"));return;}
    const changes=new MutationObserver(wake);
    const channel=afterValidSample?new MessageChannel():null;
    function cleanup(){
      channel?.port1.close();channel?.port2.close();
      changes.disconnect();window.clearTimeout(timer);window.cancelAnimationFrame(raf);
      for(const event of events)port.removeEventListener(event,wake,true);
      signal?.removeEventListener("abort",abort);
    }
    function wake(){cleanup();resolve();}
    function abort(){cleanup();reject(new Error("Reader content wait expired"));}
    const events=["load","error","loadedmetadata","loadeddata","scroll"];
    const timer=window.setTimeout(wake,Math.min(40,Math.max(0,deadline-performance.now())));
    const raf=window.requestAnimationFrame(wake);
    changes.observe(port,{childList:true,subtree:true,attributes:true,attributeFilter:["src","data-paper-width","data-epub-leaves","data-tile-error"]});
    for(const event of events)port.addEventListener(event,wake,true);
    signal?.addEventListener("abort",abort,{once:true});
    if(channel){channel.port1.onmessage=wake;channel.port2.postMessage(null);}
  });
}
function paper(view:LiveReader){
  return view.port?.querySelector<HTMLElement>('[data-reader-sheet="'+view.page+'"]');
}
function available(view:LiveReader) {
  const port=view.port;
  if(!port?.isConnected || port.clientWidth<=0 || port.clientHeight<=0)return false;
  if(view.doc.format==="media")return (port.querySelector("video,audio") as HTMLMediaElement|null)?.readyState;
  const sheet=paper(view);
  if(!sheet) return false;
  if(view.doc.format==="pdf"||view.doc.format==="image"){
    const tile=sheet.querySelector<HTMLImageElement>(".ar-reader-page>img");
    return (tile?.complete && tile.naturalWidth>0 && tile.getBoundingClientRect().width>0) || Boolean(sheet.querySelector(".ar-fold-band") && !sheet.querySelector(".ar-reader-page"));
  }
  const flow=sheet.querySelector<HTMLElement>(".ar-epub-flow");
  return Boolean(sheet.querySelector(".ar-reader-article"))&&(!flow||Number(flow.dataset.epubLeaves)>0);
}
function visiblePdfPage(view:LiveReader){
  const port=view.port, sheet=paper(view), host=port?.closest<HTMLElement>("[data-reader-document-id]");
  if(!port||!sheet||!host||host.dataset.readerDocumentId!==view.doc.id||
    host.dataset.committedPageIndex!==String(view.page))return null;
  const bounds=port.getBoundingClientRect(), page=sheet.getBoundingClientRect();
  return page.width>0&&page.height>0&&page.right>bounds.left&&page.left<bounds.right&&
    page.bottom>bounds.top&&page.top<bounds.bottom?{bounds,page,port}:null;
}
function pageAtRequestedOrigin(view:LiveReader,index:number){
  const visible=visiblePdfPage(view);
  if(view.page!==index||!visible)return false;
  const {port,bounds,page}=visible;
  // Page zero is the physical cover. A requested page farther down can be clamped by the actual scroll range.
  if(index===0||view.display!=="continuous")return Math.abs(port.scrollTop)<=1;
  const maximum=Math.max(0,port.scrollHeight-port.clientHeight);
  const origin=Math.max(0,Math.min(maximum,port.scrollTop+page.top-bounds.top-port.clientTop));
  return Math.abs(port.scrollTop-origin)<=1;
}
function scale(view:LiveReader){
  const surface=paper(view)?.querySelector<HTMLElement>(".ar-reader-page"),width=surface?.getBoundingClientRect().width;
  const physical=Number(surface?.dataset.paperWidth)||view.paperWidth;
  return view.doc.format==="pdf" && width && physical>0 ? width/physical : view.zoom;
}
function textPreview(port:HTMLElement) {
  const box=port.getBoundingClientRect();
  const walker=document.createTreeWalker(port,NodeFilter.SHOW_TEXT);
  const words:string[]=[];let length=0;
  while(walker.nextNode() && length<180){
    const node=walker.currentNode as Text, parent=node.parentElement;
    if(!node.data.trim()||!parent?.closest(".ar-reader-article,.ar-pdf-text"))continue;
    const r=parent.getBoundingClientRect();
    if(r.bottom<box.top||r.top>box.bottom||r.right<box.left||r.left>box.right)continue;
    words.push(node.data.trim());length+=node.data.length;
  }
  return words.join(" ").slice(0,180);
}
function measure(view:LiveReader) {
  const port=view.port!,maximum=Math.max(0,port.scrollHeight-port.clientHeight);
  const y=Math.max(0,Math.min(port.scrollTop,maximum)),fraction=maximum?y/maximum:0;
  const chapter=view.doc.format==="epub"?view.epub?.chapters[view.page]:undefined;
  const epubPage=(chapter||view.doc.format==="markdown")&&view.display!=="continuous"?epubViewport(port):null, offset=epubPage?.axis==="x"?port.scrollLeft:y;
  return {source:"renderer",documentID:view.doc.id,studySetID:view.study||null,format:view.doc.format,
    pageIndex:view.page,pageCount:view.count,chapterIndex:chapter?.index??null,chapterTitle:chapter?.title??null,
    scrollY:y,scrollX:port.scrollLeft,scrollableHeight:maximum,viewportHeight:port.clientHeight,viewportWidth:port.clientWidth,
    scrollFraction:epubPage?.fraction??fraction,visibleTextPreview:textPreview(port),isAtCover:view.page===0&&offset<1,
    viewportPageIndex:epubPage?.index,viewportPageCount:epubPage?.pages,
    canScrollUp:view.page>0||offset>1,canScrollDown:view.page+1<view.count||offset<(epubPage?.maximum??maximum)-1,
    zoomScale:scale(view),displayMode:nativeDisplay[view.display],currentTool:view.tool};
}
function measuredPreference(view:LiveReader, key:string):string|number|boolean|null{
  const port=view.port!,sheet=paper(view);
  if(key==="progress")return Boolean(port.closest(".ar-reader")?.querySelector<HTMLElement>(".ar-reader-footer")?.offsetHeight);
  if(key==="brightness"){
    const filter=getComputedStyle(port).filter;
    return filter==="none"?1:Number(filter.match(/^brightness\(([\d.]+)\)$/)?.[1]);
  }
  if(key==="annotations"){
    const surface=sheet?.querySelector<HTMLElement>("[data-shows-annotations]");
    return surface?surface.dataset.showsAnnotations==="true":null;
  }
  const article=sheet?.querySelector<HTMLElement>(".ar-reader-article");if(!article)return null;
  const style=getComputedStyle(article),points=parseFloat(style.fontSize);
  if(key==="epub-font-size")return points/view.zoom;
  if(key==="epub-line-spacing")return parseFloat(style.lineHeight)/points;
  if(key==="epub-margin")return parseFloat(style.paddingLeft);
  if(key==="epub-justified")return style.textAlign==="justify";
  if(key==="epub-paragraph-spacing")return parseFloat(style.getPropertyValue("--ar-paragraph-spacing"));
  if(key==="epub-font")return style.fontFamily.replace(/["'\s]/g,"").toLowerCase();
  return null;
}
function reflects(cmd:string,saved:string,actual:ReturnType<typeof measuredPreference>){
  if(cmd==="epub-font"){
    const fonts:Record<string,string>={system:"system-ui,sans-serif",sans:"system-ui,sans-serif",serif:"georgia,serif",rounded:"ui-rounded,system-ui,sans-serif",monospaced:"ui-monospace,monospace"};
    return actual===fonts[saved];
  }
  if(typeof actual==="number")return Number.isFinite(actual)&&Math.abs(actual-Number(saved))<.01;
  return actual!==null && String(actual)===saved;
}
type Anchor={documentID:string;page:number;x:number;y:number;zoom:number;mode:ReaderDisplay};
const capture=(v:LiveReader):Anchor=>({documentID:v.doc.id,page:v.page,x:v.port?.scrollLeft??0,y:v.port?.scrollTop??0,zoom:v.zoom,mode:v.display});
const same=(a:Anchor,b:Anchor)=>a.documentID===b.documentID && a.page===b.page&&Math.abs(a.x-b.x)<1&&Math.abs(a.y-b.y)<1&&Math.abs(a.zoom-b.zoom)<.001&&a.mode===b.mode;
type Trail={back:Anchor[];forward:Anchor[];last?:Anchor;restoring:boolean;owner?:()=>LiveReader;listeners:Set<()=>void>};
const trails=new Map<string,Trail>();
function trailFor(study:string){
  const key=study?"study|"+study:"document";
  let trail=trails.get(key);
  if(!trail){trail={back:[],forward:[],restoring:false,listeners:new Set()};trails.set(key,trail);}
  return trail;
}
function pushLocation(stack:Anchor[],value:Anchor){
  if(!stack.length||!same(stack[stack.length-1],value))stack.push(value);
  if(stack.length>120)stack.shift();
}
export function useReaderLiveControls(view:LiveReader) {
  const latest=useRef(view), mounted=useRef(true), running=useRef(false),trail=trailFor(view.reference?"reference|"+view.study+"|"+view.doc.id:view.study);
  const notify=()=>trail.listeners.forEach(fn=>fn());
  const flags=useSyncExternalStore(listener=>{trail.listeners.add(listener);return()=>{trail.listeners.delete(listener);};},
    ()=>trail.restoring?0:(trail.back.length?1:0)+(trail.forward.length?2:0));
  useLayoutEffect(()=>{latest.current={...view,port:view.getPort()};});
  const remember=(a:Anchor)=>{
    if(trail.restoring)return;
    pushLocation(trail.back,a);trail.forward=[];notify();
  };
  useLayoutEffect(()=>{
    mounted.current=true;
    const route=useAexusStore.getState().route,port=latest.current.getPort();
    if((route.kind!=="document" && route.kind!=="study")||!port)return ()=>{mounted.current=false;};
    const owner=()=>({...latest.current,port:latest.current.getPort()});
    if(trail.last && trail.last.documentID!==view.doc.id)remember(trail.last);
    trail.owner=owner;
    const snapshot=()=>{if(trail.owner===owner && port.isConnected)trail.last=capture({...latest.current,port});};
    snapshot();port.addEventListener("scroll",snapshot,{passive:true});
    return ()=>{
      snapshot();port.removeEventListener("scroll",snapshot);if(trail.owner===owner)trail.owner=undefined;mounted.current=false;
      const next=useAexusStore.getState().route;
      if(next.kind!=="study" && next.kind!=="document"){trail.back=[];trail.forward=[];trail.last=undefined;notify();}
    };
  },[view.doc.id,trail]);
  async function apply(request:LiveRequest,cmd:string):Promise<LiveResult>{
    const deadline=performance.now()+4250;
    let stage="initial viewport";
    const operation=request.args.direction??request.args.page??request.args.value??cmd;
    let lastPhase="";
    const goal:{current?:{index:number;edge:"start"|"end"|"sheet";sample?:string;navigation:NonNullable<ReturnType<typeof beginContinuousJump>>}}={};
    function report(view:LiveReader){
      if(cmd!=="scroll"&&cmd!=="viewport"&&cmd!=="page")return;
      const p=view.port, index=goal.current?.index??view.page;
      const sheet=p?.querySelector<HTMLElement>('[data-reader-sheet="'+index+'"]');
      const image=sheet?.querySelector<HTMLImageElement>(".ar-reader-page>img");
      const tile=image?(image.complete && image.naturalWidth>0?"decoded":"decoding"):sheet?.querySelector("[data-tile-error]")?"error":sheet?"placeholder":"missing";
      const area=sheet?.getBoundingClientRect(),bounds=p?.getBoundingClientRect();
      const sheetOffset=area&&bounds?Math.round(area.top-bounds.top)+"/"+Math.round(area.height):"missing";
      const detail=stage+" paperTop/height="+sheetOffset+" naturalWidth="+(image?.naturalWidth??0)+" op="+operation+" mode="+view.display+" actual="+view.page+" target="+index+" tile="+tile+" y="+Math.round(p?.scrollTop??0)+"/"+(p?p.scrollHeight-p.clientHeight:0);
      if(detail!==lastPhase){lastPhase=detail;request.reportPhase?.(detail);}
    }
    const frame=()=>readerFrame(request.signal,deadline).catch(()=>{throw new Error("Reader command expired during "+(lastPhase||stage));});
    let completed=false;
    function check(){
      if(!mounted.current || request.signal?.aborted || performance.now()>=deadline)throw new Error("Reader command expired or its document closed during "+(lastPhase||stage));
      const current={...latest.current,port:latest.current.getPort()};
      if(!current.port?.isConnected || current.port.clientWidth<=0 || current.port.clientHeight<=0)throw new Error("Reader viewport is hidden");
      return current;
    }
    function contentChange(port:HTMLElement,afterValidSample=false){
      return waitForReaderContent(port,request.signal,deadline,afterValidSample).catch(()=>{throw new Error("Reader command expired during "+(lastPhase||stage));});
    }
    async function ready(predicate:(v:LiveReader)=>boolean=()=>true){
      for(;;){
        const current=check();goal.current?.navigation.align();report(current);
        if(available(current)&&predicate(current))return current;
        if(goal.current || stage==="initial viewport"&&(cmd==="viewport"||cmd==="page"))await contentChange(current.port!);
        else await frame();
      }
    }
    if(cmd==="status") {
      const live={...latest.current,port:latest.current.getPort()};
      const host=live.port?.closest<HTMLElement>(".doc-ws,.study-shell");
      if(!mounted.current||request.signal?.aborted||!host)throw new Error("The reader status target is no longer mounted");
      const shown=Boolean(live.port?.clientWidth && live.port?.clientHeight);
      const committed=shown?await ready():live;
      return readMountedReaderStatus(host,committed,shown?measure(committed):null,{back:trail.back.length,forward:trail.forward.length});
    }
    const currentPort=latest.current.getPort();
    if(currentPort && ["scroll","page","seek","history","mode","zoom"].includes(cmd))releaseContinuousAnchor(currentPort);
    const initial=await ready(v=>cmd!=="viewport"||v.doc.format!=="pdf"||Boolean(visiblePdfPage(v))), args=request.args, va=args.value;
    const requested=va==="first"?0:va!==undefined&&/^\d+$/.test(va)?Number(va):undefined;
    if(cmd==="viewport" || (cmd==="page" && initial.doc.format==="pdf" && requested!==undefined && pageAtRequestedOrigin(initial,requested))){
      return {viewport:measure(initial),history:{back:trail.back.length,forward:trail.forward.length}};
    }
    const before=capture(initial);
    let changed=false,control:LiveResult|undefined;
    const set=(fn:()=>void)=>{check();flushSync(fn);};
    function settledTarget(v:LiveReader) {
      const target=goal.current;if(!target)return true;
      const visible=visiblePdfPage(v);
      if(!visible||v.doc.id!==initial.doc.id||v.page!==target.index)return false;
      const {port,bounds,page}=visible, max=Math.max(0,port.scrollHeight-port.clientHeight);
      const expected=target.edge==="end"?max:target.edge==="start"?0:Math.max(0,Math.min(max,port.scrollTop+page.top-bounds.top-port.clientTop));
      if(Math.abs(port.scrollTop-expected)>1)return false;
      const image=paper(v)?.querySelector<HTMLImageElement>(".ar-reader-page>img");
      target.sample=[v.doc.id,v.page,port.scrollHeight,port.clientHeight,port.clientWidth,Math.round(port.scrollTop),
        Math.round(page.top-bounds.top),Math.round(page.height),Math.round(page.width),image?.naturalWidth??0,image?.naturalHeight??0].join("/");
      return true;
    }
    const go=async(index:number,edge:"start"|"end"|"sheet"="sheet")=>{
      const current=check();
      if(!Number.isInteger(index)||index<0||index>=current.count)throw new Error("Invalid page or chapter index");
      if(current.display==="continuous"&&current.doc.format==="pdf"){
        const navigation=beginContinuousJump(current.port!,index,edge);
        if(!navigation)throw new Error("Continuous PDF viewport is not mounted");
        goal.current={index,edge,navigation};
      }
      stage="align requested page";report(current);
      set(()=>latest.current.go(index));
      if(goal.current)goal.current.navigation.align();else await frame();
      stage="wait for requested page and decoded tile";
      return ready(v=>v.page===index&&settledTarget(v));
    };
    async function step(d:number){
      const v=check(),p=v.port!,max=p.scrollHeight-p.clientHeight;
      const paged=(v.doc.format==="epub"||v.doc.format==="markdown")&&v.display!=="continuous"?epubViewport(p):null;
      if(paged&&paged.step+d>=0&&paged.step+d<paged.views){scrollEpubView(p,paged.step+d);await frame();return;}
      if((v.doc.format==="epub"||v.doc.format==="markdown") && !paged && ((d>0 && p.scrollTop<max-1)||(d<0 && p.scrollTop>1))){
        p.scrollBy({top:d*p.clientHeight,behavior:"instant"});await frame();await frame();return;
      }
      const index=Math.max(0,Math.min(v.count-1,v.page+d));
      if(index!==v.page){const next=await go(index);if(d<0 && v.doc.format==="epub"){if(paged)scrollEpubView(next.port!,epubViewport(next.port!).views-1);else next.port!.scrollTop=next.port!.scrollHeight;}}
    }
    async function seek(fraction:number){
      const v=check();
      if(v.doc.format==="epub" && v.epub?.chapters.length){
        const weights=v.epub.chapters.map(c=>Math.max(1,c.plainText.length)), total=weights.reduce((a,b)=>a+b,0);
        let offset=total*fraction,index=0;
        while(index+1<weights.length && offset>=weights[index])offset-=weights[index++];
        const next=await go(index),port=next.port!;
        if(next.display!=="continuous"){const v=epubViewport(port);scrollEpubView(port,Math.round(Math.min(1,offset/weights[index])*(v.views-1)));return;}
        const sheet=paper(next)?.getBoundingClientRect(),continuous=next.display==="continuous"&&sheet;
        const top=continuous?port.scrollTop+continuous.top-port.getBoundingClientRect().top:0;
        const height=continuous?continuous.height:port.scrollHeight;
        port.scrollTop=top+Math.max(0,height-port.clientHeight)*Math.min(1,offset/weights[index]);
      }else if(v.doc.format==="markdown"||v.doc.format==="image"){
        v.port!.scrollTop=Math.max(0,v.port!.scrollHeight-v.port!.clientHeight)*fraction;
      }else if(v.doc.format==="media"){
        const media=v.port!.querySelector("audio,video") as HTMLMediaElement;
        if(!Number.isFinite(media.duration))throw new Error("Media duration unavailable");
        media.currentTime=fraction*media.duration; await ready(()=>!media.seeking && Math.abs(media.currentTime-fraction*media.duration)<.15);
      }else await go(Math.round(fraction*Math.max(0,v.count-1)));
    }
    try {
    if(cmd==="history"){
      const back=va==="back"||va==="previous"||va==="prev";
      if(!back&&va!=="next"&&va!=="forward")throw new Error("Expected back or forward");
      const list=back?trail.back:trail.forward,opposite=back?trail.forward:trail.back;
      const state=useAexusStore.getState(),study=initial.study?state.studySets.find(s=>s.id===initial.study&&!s.isTrashed):undefined;
      function eligible(anchor:Anchor){
        return state.documents.some(d=>d.id===anchor.documentID&&!d.isTrashed)&&(initial.study?Boolean(study?.documentIDs.includes(anchor.documentID)):true);
      }
      while(list.length&&!eligible(list[list.length-1]))list.pop();notify();
      const target=list.at(-1);if(!target)throw new Error("No reading history in this direction");
      if(trail.restoring)throw new Error("A reading history jump is already in progress");
      trail.restoring=true;notify();
      try{
        if(target.documentID!==initial.doc.id){
          const route=initial.study?{kind:"study" as const,studySetId:initial.study,initialDocId:target.documentID,initialPage:target.page}
            :{kind:"document" as const,documentId:target.documentID,initialPage:target.page};
          navigateThen(route,()=>{});
        }
        async function destination(predicate:(v:LiveReader)=>boolean=()=>true){
          for(;;){
            if(request.signal?.aborted||performance.now()>=deadline)throw new Error("The history destination did not become ready");
            const next=trail.owner?.();if(next?.doc.id===target!.documentID&&available(next)&&predicate(next))return next;
            await frame();
          }
        }
        let dest=await destination();
        const index=Math.min(Math.max(0,dest.count-1),target.page);
        if(dest.display!==target.mode)await dest.setDisplay(target.mode);
        flushSync(()=>dest.setZoom(target.zoom));
        await frame();dest=await destination(v=>v.display===target.mode&&Math.abs(v.zoom-target.zoom)<.001);
        flushSync(()=>dest.go(index));await frame();dest=await destination(v=>v.page===index);
        dest.port!.scrollTo({left:target.x,top:target.y,behavior:"instant"});await frame();await frame();
        const restored=await destination();
        list.pop();pushLocation(opposite,before);
        return {viewport:measure(restored),history:{back:trail.back.length,forward:trail.forward.length}};
      }finally{trail.restoring=false;notify();}
    }else if(cmd==="page" && va!==undefined){
      if(["next","prev","previous"].includes(va))await step(va==="next"?1:-1);
      else{
        const index=va==="first"?0:va==="last"?initial.count-1:number(va,0,initial.count-1);
        const dest=await go(index);
        if(va==="last" && (dest.doc.format==="epub" || dest.doc.format==="markdown")){if(dest.display==="continuous")dest.port!.scrollTop=dest.port!.scrollHeight;else scrollEpubView(dest.port!,epubViewport(dest.port!).views-1);}
      }
      changed=true;
    }else if(cmd==="seek"){await seek(number(args.fraction??va,0,1));changed=true;}
    else if(cmd==="scroll"){
      const v=check(),port=v.port!;
      if(args.page!==undefined||args.chapter!==undefined)await go(number(args.chapter??args.page,0,v.count-1));
      else if(args.fraction!==undefined)await seek(number(args.fraction,0,1));
      else if(args.deltaY!==undefined || args.delta!==undefined){
        const delta=number(args.deltaY??args.delta,-1e7,1e7);
        if((v.doc.format==="epub"||v.doc.format==="markdown")&&v.display!=="continuous"&&delta!==0)await step(Math.sign(delta));
        else port.scrollBy({top:delta,behavior:"instant"});
      }else if(args.direction==="top"||args.direction==="first"){
        if(v.doc.format==="pdf")await go(0,"start");else await seek(0);
      }
      else if(args.direction==="bottom"||args.direction==="last"){
        if(v.doc.format==="pdf")await go(v.count-1,"end");else await seek(1);
        if(!goal.current){const p=check().port!;p.scrollTop=p.scrollHeight;}
      }
      else if(["up","down","next","previous","prev"].includes(args.direction)){
        const forward=args.direction==="down"||args.direction==="next";
        if(args.direction==="up"||args.direction==="down")port.scrollBy({top:(forward?1:-1)*port.clientHeight*.9,behavior:"instant"});
        else await step(forward?1:-1);
      }else throw new Error("Missing or invalid scroll operation");
      changed=true;
    }else if(cmd==="zoom" && va!==undefined){
      if(initial.doc.format==="media")throw new Error("Zoom is not supported for media");
      const factor=number(va,.25,5),current=scale(initial);
      set(()=>initial.setZoom(initial.zoom*factor/current));await frame();
      await ready(v=>Math.abs(scale(v)-factor)<.02);changed=true;
    }else if(cmd==="mode" && va!==undefined){
      if(!["pdf","epub","markdown"].includes(initial.doc.format))throw new Error("This format does not support paged reading");
      const m=Object.entries(nativeDisplay).find(([key,value])=>key===va||value===va)?.[0] as ReaderDisplay|undefined;
      if(!m)throw new Error("Unknown page layout");
      if(m==="spread" && initial.doc.format==="markdown")throw new Error("Markdown supports single-viewport or continuous reading");
      if(initial.display!==m)await initial.setDisplay(m);
      await ready(v=>v.display===m);changed=true;
    }else if(cmd==="tool" && va!==undefined){
      const tool=initial.supported.find(t=>t===va);
      if(!tool||!initial.setTool)throw new Error("Requested reader tool unavailable");
      set(()=>initial.setTool?.(tool));await ready(v=>v.tool===tool);
    }else if(cmd.startsWith("epub-")||["annotations","progress","brightness"].includes(cmd)){
      if(cmd.startsWith("epub-") && initial.doc.format!=="epub")throw new Error("Active document is not an EPUB");
      const key=cmd==="annotations"?"reader.shows-annotations":cmd==="progress"?"reader.shows-progress":"reader."+cmd;
      if(cmd==="annotations" && initial.doc.format==="media")throw new Error("Media does not render annotation overlays");
      const beforeValue=measuredPreference(initial,cmd);
      if(beforeValue===null)throw new Error("The requested control is not rendered on this page");
      if(cmd==="progress" && va!==undefined && (["true","1","on"].includes(va)||va==="toggle"&&!beforeValue) && (initial.doc.format==="media"||!initial.port?.closest(".ar-reader")?.querySelector(".ar-reader-header")))
        throw new Error("Progress controls are unavailable for this reader layout");
      let actual=beforeValue,value=useAexusStore.getState().settings[key];
      if(va!==undefined){
        const isSwitch=cmd==="annotations"||cmd==="progress"||cmd==="epub-justified";
        const valueToSave=isSwitch&&va==="toggle"?String(!beforeValue):isSwitch&&["on","1"].includes(va)?"true":isSwitch&&["off","0"].includes(va)?"false":va;
        const saved=await api.setSetting(key,valueToSave);check();value=saved;
        set(()=>useAexusStore.setState(s=>({settings:{...s.settings,[key]:saved}})));
        const verified=await ready(v=>reflects(cmd,saved,measuredPreference(v,cmd)));
        actual=measuredPreference(verified,cmd)!;
      }
      control={command:cmd,value:value??actual,measuredValue:actual};
    }
    stage="confirm committed viewport";
    let last:LiveReader;
    if(goal.current){
      // go() already measured the decoded, visible destination. Reuse that first sample.
      for(;;){
        const previous=goal.current.sample;
        if(previous)await contentChange(check().port!,true);
        last=await ready(settledTarget);
        if(previous!==undefined && goal.current.sample===previous)break;
      }
    }else{await frame();last=await ready();}
    const after=capture(last);
    if(changed&&!same(before,after))remember(before);
    const result={viewport:measure(last),...(control?{control}:{}),history:{back:trail.back.length,forward:trail.forward.length}};
    completed=true;return result;
    }finally{goal.current?.navigation.finish(completed);}
  }
  function perform(req:LiveRequest,name:string){
    if(running.current||trail.restoring)throw new Error("Another reader command is still applying");
    running.current=true;
    return apply(req,name).finally(()=>{running.current=false;});
  }
  useLiveCommands(req=>{
    if(view.reference)return undefined;
    const name=req.command.replace(/^reader\./,"");
    if(!actions.has(name))return undefined;
    const curr={...latest.current,port:latest.current.getPort()};
    const route=useAexusStore.getState().route;
    if(route.kind!=="document" && route.kind!=="study")return undefined;
    if(req.command!==name && !req.command.startsWith("reader."))return undefined;
    const requestedDoc=req.documentID??req.args.documentID,requestedStudy=req.studySetID??req.args.studySetID;
    if(requestedDoc && requestedDoc!==curr.doc.id || requestedStudy && requestedStudy!==curr.study)return undefined;
    if(name!=="status" && (!curr.port?.offsetWidth || !curr.port?.offsetHeight))return undefined;
    return perform(req,name);
  });
  const route=useAexusStore.getState().route,active=route.kind==="study"||route.kind==="document";
  return {recordLocation:()=>{if(active&&!running.current&&latest.current.port)remember(capture(latest.current));},
    canGoBack:active&&Boolean(flags&1),canGoForward:active&&Boolean(flags&2),
    run:async(command:"history"|"page"|"seek",value:string)=>perform({id:crypto.randomUUID(),command:"reader."+command,
      documentID:view.doc.id,studySetID:view.study,args:{value}},command)};
}
