import { stepReaderPage } from "./readerPaging";
import { readerFrame } from "./readerFrame";
import { afterPdfPaint } from "./pdfPresentation";
import { readMountedReaderStatus } from "./readerControlStatus";
import { clampReaderZoom, readerPhysicalZoom as scale, readerPhysicalZoomReady } from "./readerZoom";
import { beginContinuousJump, releaseContinuousAnchor } from "./readerContinuousViewport";
import { epubFaces,epubLineHeight } from "./epubTextMetrics";
import { epubViewport,scrollEpubView,stepEpubView } from "./epubPagination";
import { useLayoutEffect, useRef, useSyncExternalStore } from "react";
import { flushSync } from "react-dom";
import { useLiveCommands, type LiveRequest, type LiveResult } from "../../store/liveCommands";
import type { AexusDocument, ParsedEpub, ReaderToolMode } from "../../types/aexus";
import { persistSetting, useAexusStore } from "../../store/useAexusStore";
import { navigateThen } from "../../store/workspaceNavigation";

export type ReaderDisplay = "single"|"spread"|"continuous";
export interface LiveReader {
  reference?:boolean;
  port:HTMLElement|null;getPort:()=>HTMLElement|null; doc:AexusDocument; study:string; page:number; count:number;
  zoom:number; zoomPreference:number; paperWidth:number; display:ReaderDisplay; continuousSpread?:boolean; tool:ReaderToolMode; supported:ReaderToolMode[];
  epub:ParsedEpub|null; go:(index:number)=>void; setZoom:(scale:number,ownsSource?:()=>boolean)=>Promise<void>; setDisplay:(mode:ReaderDisplay)=>Promise<void>;
  setTool?: (tool:ReaderToolMode)=>void;
  cancelWheelZoom?:()=>void;
}
const actions=new Set(["status","viewport","scroll","page","seek","zoom","mode","tool","history","epub-font","epub-font-size",
  "epub-line-spacing","epub-paragraph-spacing","epub-margin","epub-justified","annotations","brightness","progress"]);
const nativeDisplay={single:"singlePage",spread:"twoPage",continuous:"continuous"} as const;
const preferenceControl=(name:string)=>name.startsWith("epub-")||["annotations","progress","brightness"].includes(name);

// A queued setting still belongs to the reader that received the command, even
// if another document has since mounted on the same scroll port.
function preferenceOwner(reader:LiveReader) {
  const {dbPath,route}=useAexusStore.getState(),port=reader.getPort();
  const {doc,study,reference}=reader;
  return (current:LiveReader)=>{
    const state=useAexusStore.getState();
    const active=route.kind==="document" ? !reference && route.documentId===doc.id : route.kind==="study" && route.studySetId===study;
    if(!active || state.route!==route || state.dbPath!==dbPath || current.port!==port || current.reference!==reference ||
      current.study!==study || current.doc.id!==doc.id || current.doc.filePath!==doc.filePath ||
      current.doc.fileSize!==doc.fileSize || current.doc.format!==doc.format)
      throw new DOMException("The reader setting belongs to a different source","AbortError");
  };
}
function number(raw:string|undefined,low:number,high:number) {
  const value=Number(raw);
  if(raw===undefined || raw.trim()==="" || !Number.isFinite(value)||value<low||value>high)throw new Error("Value out of range: "+String(raw));
  return value;
}
// Content notifications wake a pending read; they never prove that a frame was presented.
function waitForReaderContent(port:HTMLElement,signal:AbortSignal|undefined,deadline:number){
  return new Promise<void>((resolve,reject)=>{
    if(signal?.aborted||performance.now()>=deadline){reject(new Error("Reader content wait expired"));return;}
    const changes=new MutationObserver(wake);
    function cleanup(){
      changes.disconnect();window.clearTimeout(timer);window.cancelAnimationFrame(raf);
      for(const event of events)port.removeEventListener(event,wake,true);
      signal?.removeEventListener("abort",abort);
    }
    function wake(){cleanup();resolve();}
    function abort(){cleanup();reject(new Error("Reader content wait expired"));}
    const events=["load","error","loadedmetadata","loadeddata","scroll","aexus-pdf-painted"];
    const timer=window.setTimeout(wake,Math.min(40,Math.max(0,deadline-performance.now())));
    const raf=window.requestAnimationFrame(wake);
    changes.observe(port,{childList:true,subtree:true,attributes:true,attributeFilter:["src","data-paper-width","data-reader-source-width-pt","data-epub-leaves","data-tile-error","data-tile-generation","data-pdf-decoded","data-pdf-paint-ready","data-pdf-transition","data-crop-state"]});
    for(const event of events)port.addEventListener(event,wake,true);
    signal?.addEventListener("abort",abort,{once:true});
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
  if(!sheet || !readerPhysicalZoomReady(view)) return false;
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
type PdfEvidence = { view: HTMLElement; layout: string; media: { element: Element; key: string; source?: string }[] };

function presentedPdf(view: LiveReader, phase: "decoded"|"painted" = "painted"): PdfEvidence | null {
  const visible = visiblePdfPage(view);
  if (!visible) return null;
  const { port, bounds } = visible;
  const host = port.closest<HTMLElement>("[data-reader-document-id]");
  if (!host || host.querySelector("[data-pdf-transition]")) return null;
  const generation = host.dataset.contentGeneration;
  if (!generation) return null;
  const start = view.display === "spread" ? view.page - view.page % 2 : view.page;
  const count = view.display === "spread" ? Math.min(2, view.count - start) : 1;
  const media: PdfEvidence["media"] = [];
  const geometry = [port.scrollTop,port.scrollLeft,port.clientHeight,port.clientWidth,port.scrollHeight];
  const intersects = (r:DOMRect) => Math.min(bounds.right,r.right)>Math.max(bounds.left,r.left) && Math.min(bounds.bottom,r.bottom)>Math.max(bounds.top,r.top);
  for (let index=start; index<start+count; index++) {
    const sheet = port.querySelector<HTMLElement>('[data-reader-sheet="'+index+'"]');
    if (!sheet || sheet.dataset.cropState==="loading") return null;
    const sheetRect = sheet.getBoundingClientRect();
    if (!intersects(sheetRect)) { if (index===view.page) return null; continue; }
    geometry.push(sheetRect.left,sheetRect.top,sheetRect.width,sheetRect.height);
    const previous = media.length;
    for (const page of sheet.querySelectorAll<HTMLElement>(".ar-reader-page")) {
      const clip = (page.closest(".ar-page-slice") ?? page).getBoundingClientRect();
      if (!intersects(clip)) continue;
      const img = page.querySelector<HTMLImageElement>(":scope > img"), key = page.dataset.pdfPaintKey;
      if (page.dataset.pageIndex!==String(index) || page.dataset.tileGeneration!==generation ||
          !key || !img?.isConnected || img.dataset.pdfPaintKey!==key ||
          (phase==="decoded" ? img.dataset.pdfDecoded : img.dataset.pdfPaintReady)!==key ||
          !img.currentSrc || !img.complete || !img.naturalWidth || !img.naturalHeight) return null;
      media.push({element:img,key,source:img.currentSrc});
    }
    // A fully folded page has no bitmap in its visible region. Its visible fold is the real content.
    if (media.length===previous) {
      const fold = Array.from(sheet.querySelectorAll<HTMLElement>(".ar-fold-band")).find(el=>intersects(el.getBoundingClientRect()));
      if (!fold) return null;
      media.push({element:fold,key:generation});
    }
  }
  return media.length ? {view:port,layout:geometry.map(Math.round).join("/"),media} : null;
}
function samePdfEvidence(a: PdfEvidence, b: PdfEvidence | null) {
  return !!b && a.view===b.view && a.layout===b.layout && a.media.length===b.media.length &&
    a.media.every((item,i)=>item.element===b.media[i].element && item.key===b.media[i].key && item.source===b.media[i].source);
}

function pageAtRequestedOrigin(view:LiveReader,index:number){
  const visible=visiblePdfPage(view);
  if(view.page!==index||!visible)return false;
  const {port,bounds,page}=visible;
  if(view.display==="spread"||port.querySelector(".ar-pdf-continuous-spread")){
    const width=Math.min(bounds.right,page.right)-Math.max(bounds.left,page.left);
    if(width+1<Math.min(port.clientWidth,page.width))return false;
  }
  // Page zero is the physical cover. A requested page farther down can be clamped by the actual scroll range.
  if(index===0||view.display!=="continuous")return Math.abs(port.scrollTop)<=1;
  const maximum=Math.max(0,port.scrollHeight-port.clientHeight);
  const origin=Math.max(0,Math.min(maximum,port.scrollTop+page.top-bounds.top-port.clientTop));
  return Math.abs(port.scrollTop-origin)<=1;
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
    zoomScale:scale(view),displayMode:nativeDisplay[view.display],currentTool:view.tool,
    cropState:paper(view)?.dataset.cropState??"off",cropError:paper(view)?.dataset.cropError??null};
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
  if(key==="epub-line-spacing")return parseFloat(style.lineHeight)/(points*epubLineHeight);
  if(key==="epub-margin")return parseFloat(view.display==="spread"?style.getPropertyValue("--ar-inline-inset"):style.paddingLeft);
  if(key==="epub-justified")return style.textAlign==="justify";
  if(key==="epub-paragraph-spacing")return parseFloat(style.getPropertyValue("--ar-paragraph-spacing"));
  if(key==="epub-font")return normalizedFamily(style.fontFamily);
  return null;
}
const normalizedFamily=(value:string)=>value.replace(/["'\s]/g,"").toLowerCase().replace("blinkmacsystemfont","system-ui");
function reflects(cmd:string,saved:string,actual:ReturnType<typeof measuredPreference>){
  if(cmd==="epub-font"){
    return actual===normalizedFamily(epubFaces[saved]);
  }
  if(typeof actual==="number")return Number.isFinite(actual)&&Math.abs(actual-Number(saved))<.01;
  return actual!==null && String(actual)===saved;
}
type Anchor={documentID:string;page:number;x:number;y:number;sheetOffset?:number;zoom:number;mode:ReaderDisplay};
function sheetOffset(port:HTMLElement,index:number){
  const sheet=port.querySelector(".ar-page-stack")?.children.item(index);
  return sheet?port.getBoundingClientRect().top-sheet.getBoundingClientRect().top:undefined;
}
function capture(v:LiveReader):Anchor{
  const offset=v.display==="continuous"&&v.port?sheetOffset(v.port,v.page):undefined;
  return {documentID:v.doc.id,page:v.page,x:v.port?.scrollLeft??0,y:v.port?.scrollTop??0,sheetOffset:offset,zoom:scale(v),mode:v.display};
}
const same=(a:Anchor,b:Anchor)=>a.documentID===b.documentID && a.page===b.page&&Math.abs(a.x-b.x)<1&&Math.abs(a.y-b.y)<1&&Math.abs(a.zoom-b.zoom)<.001&&a.mode===b.mode;
type Trail={back:Anchor[];forward:Anchor[];last?:Anchor;restoring:boolean;owner?:()=>LiveReader;listeners:Set<()=>void>};
const trails=new Map<string,Trail>();
const MAX_TRAILS=24;
useAexusStore.subscribe((state,previous)=>{if(state.dbPath!==previous.dbPath)trails.clear();});
function trailFor(study:string){
  const key=study?"study|"+study:"document";
  let trail=trails.get(key);
  if(trail){trails.delete(key);trails.set(key,trail);}
  else{
    trail={back:[],forward:[],restoring:false,listeners:new Set()};
    trails.set(key,trail);
    if(trails.size>MAX_TRAILS)trails.delete(trails.keys().next().value!);
  }
  return trail;
}
function pushLocation(stack:Anchor[],value:Anchor){
  if(!stack.length||!same(stack[stack.length-1],value))stack.push(value);
  if(stack.length>120)stack.shift();
}
export function useReaderLiveControls(view:LiveReader) {
  const latest=useRef(view), mounted=useRef(true), running=useRef(false),trail=trailFor(view.reference?"reference|"+view.study+"|"+view.doc.id:view.study);
  const activeWriter=useRef<Promise<LiveResult>|null>(null),interactiveQueue=useRef<Promise<void>>(Promise.resolve());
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
    let raf=0;
    const snapshot=()=>{const value={...latest.current,port};if(trail.owner===owner && port.isConnected && readerPhysicalZoomReady(value))trail.last=capture(value);};
    const onScroll=()=>{if(raf)return;raf=requestAnimationFrame(()=>{raf=0;snapshot();});};
    snapshot();port.addEventListener("scroll",onScroll,{passive:true});
    return ()=>{
      if(raf)cancelAnimationFrame(raf);
      snapshot();port.removeEventListener("scroll",onScroll);if(trail.owner===owner)trail.owner=undefined;mounted.current=false;
      const next=useAexusStore.getState().route;
      if(next.kind!=="study" && next.kind!=="document"){trail.back=[];trail.forward=[];trail.last=undefined;notify();}
    };
  },[view.doc.id,trail]);
  async function apply(request:LiveRequest,cmd:string):Promise<LiveResult>{
    const deadline=performance.now()+4250;
    const checkOwner=preferenceControl(cmd) && request.args.value!==undefined ? preferenceOwner(latest.current) : undefined;
    let stage="initial viewport";
    const operation=request.args.direction??request.args.page??request.args.value??cmd;
    let lastPhase="";
    const goal:{current?:{index:number;edge:"start"|"end"|"sheet";navigation?:NonNullable<ReturnType<typeof beginContinuousJump>>}}={};
    function report(view:LiveReader){
      if(cmd!=="scroll"&&cmd!=="viewport"&&cmd!=="page"&&cmd!=="zoom")return;
      const p=view.port, index=goal.current?.index??view.page;
      const sheet=p?.querySelector<HTMLElement>('[data-reader-sheet="'+index+'"]');
      const image=sheet?.querySelector<HTMLImageElement>(".ar-reader-page>img");
      const tile=image?(image.complete && image.naturalWidth>0?"decoded":"decoding"):sheet?.querySelector("[data-tile-error]")?"error":sheet?"placeholder":"missing";
      const area=sheet?.getBoundingClientRect(),bounds=p?.getBoundingClientRect();
      const sheetOffset=area&&bounds?Math.round(area.top-bounds.top)+"/"+Math.round(area.height):"missing";
      const detail=stage+" paperTop/height="+sheetOffset+" naturalWidth="+(image?.naturalWidth??0)+" op="+operation+" mode="+view.display+" actual="+view.page+" target="+index+" tile="+tile+" y="+Math.round(p?.scrollTop??0)+"/"+(p?p.scrollHeight-p.clientHeight:0);
      if(detail!==lastPhase){lastPhase=detail;request.reportPhase?.(detail);}
    }
    function frame(view=check()){
      // Background WebKit can suspend rAF and coalesce short timers into
      // seconds. Use the mounted PDF's actual rendering cycle for each wait.
      const rendered=view.doc.format==="pdf"?afterPdfPaint(view.port!,request.signal,deadline):readerFrame(request.signal,deadline);
      return rendered.catch(()=>{throw new Error("Reader command expired during "+(lastPhase||stage));});
    }
    let completed=false;
    function check(){
      if(!mounted.current || request.signal?.aborted || performance.now()>=deadline)throw new Error("Reader command expired or its document closed during "+(lastPhase||stage));
      const current={...latest.current,port:latest.current.getPort()};
      if(!current.port?.isConnected || current.port.clientWidth<=0 || current.port.clientHeight<=0)throw new Error("Reader viewport is hidden");
      checkOwner?.(current);
      return current;
    }
    function contentChange(port:HTMLElement){
      return waitForReaderContent(port,request.signal,deadline).catch(()=>{throw new Error("Reader command expired during "+(lastPhase||stage));});
    }
    async function ready(predicate:(v:LiveReader)=>boolean=()=>true){
      for(;;){
        const current=check();goal.current?.navigation?.align();report(current);
        if(available(current)&&predicate(current))return current;
        if(current.doc.format==="pdf" || stage==="initial viewport"&&(cmd==="viewport"||cmd==="page"))await contentChange(current.port!);
        else await frame();
      }
    }
    async function confirmedPdf(predicate: (view:LiveReader)=>boolean = ()=>true): Promise<LiveReader> {
      for (;;) {
        // Overlap the viewport stability check with the mounted image's paint.
        // Both must finish with the same visible geometry, key and source.
        const phase=goal.current?.navigation ? "decoded" : "painted";
        const current = await ready(v=>predicate(v) && !!presentedPdf(v,phase));
        const before = presentedPdf(current,phase);
        if (!before) continue;
        try { await afterPdfPaint(before.media[0].element, request.signal, deadline); }
        catch (error) {
          if (!samePdfEvidence(before,presentedPdf(check()))) continue;
          throw error;
        }
        const latest = check();
        if (predicate(latest) && samePdfEvidence(before,presentedPdf(latest))) return latest;
      }
    }
    if(cmd==="status") {
      const live={...latest.current,port:latest.current.getPort()};
      const host=live.port?.closest<HTMLElement>(".doc-ws,.study-shell");
      if(!mounted.current||request.signal?.aborted||!host)throw new Error("The reader status target is no longer mounted");
      const shown=Boolean(live.port?.clientWidth && live.port?.clientHeight);
      const committed=shown?(live.doc.format==="pdf"?await confirmedPdf():await ready()):live;
      return readMountedReaderStatus(host,committed,shown?measure(committed):null,{back:trail.back.length,forward:trail.forward.length});
    }
    const currentPort=latest.current.getPort();
    if(currentPort && ["scroll","page","seek","history","mode","zoom"].includes(cmd))releaseContinuousAnchor(currentPort);
    const initial=await ready(v=>cmd!=="viewport"||v.doc.format!=="pdf"||Boolean(visiblePdfPage(v))), args=request.args, va=args.value;
    const requested=va==="first"?0:va!==undefined&&/^\d+$/.test(va)?Number(va):undefined;
    if(cmd==="viewport" || (cmd==="page" && initial.doc.format==="pdf" && requested!==undefined && pageAtRequestedOrigin(initial,requested))){
      const visible = initial.doc.format==="pdf" ? await confirmedPdf(v=>cmd==="viewport" || requested!==undefined && pageAtRequestedOrigin(v,requested)) : initial;
      return {viewport:measure(visible),history:{back:trail.back.length,forward:trail.forward.length}};
    }
    const before=capture(initial);
    let changed=false,control:LiveResult|undefined;
    let receipt:{key:string;value:string}|undefined;
    const set=(fn:()=>void)=>{check();flushSync(fn);};
    function settledTarget(v:LiveReader) {
      const target=goal.current;if(!target)return true;
      const visible=visiblePdfPage(v);
      if(!visible||v.doc.id!==initial.doc.id||v.page!==target.index)return false;
      const {port,bounds,page}=visible, max=Math.max(0,port.scrollHeight-port.clientHeight);
      const expected=target.edge==="end"?max:target.edge==="start"?0:Math.max(0,Math.min(max,port.scrollTop+page.top-bounds.top-port.clientTop));
      if(target.navigation && Math.abs(port.scrollTop-expected)>1)return false;
      return true;
    }
    const go=async(index:number,edge:"start"|"end"|"sheet"="sheet")=>{
      const current=check();
      if(!Number.isInteger(index)||index<0||index>=current.count)throw new Error("Invalid page or chapter index");
      if(current.doc.format==="pdf"){
        const navigation=current.display==="continuous"?beginContinuousJump(current.port!,index,edge):undefined;
        if(current.display==="continuous" && !navigation)throw new Error("Continuous PDF viewport is not mounted");
        goal.current={index,edge,navigation};
      }
      stage="align requested page";report(current);
      set(()=>latest.current.go(index));
      if(goal.current)goal.current.navigation?.align();else await frame();
      stage="wait for requested page and decoded tile";
      return ready(v=>v.page===index&&settledTarget(v));
    };
    async function step(d:number){
      const v=check(),p=v.port!,max=p.scrollHeight-p.clientHeight;
      const paged=(v.doc.format==="epub"||v.doc.format==="markdown")&&v.display!=="continuous"?epubViewport(p):null;
      if(paged && await stepEpubView(p,d,paged.axis==="x")){await frame();return;}
      if((v.doc.format==="epub"||v.doc.format==="markdown") && !paged && ((d>0 && p.scrollTop<max-1)||(d<0 && p.scrollTop>1))){
        p.scrollBy({top:d*p.clientHeight,behavior:"instant"});await frame();await frame();return;
      }
      const index=stepReaderPage({format:v.doc.format,mode:v.display,continuousSpread:!!v.continuousSpread,page:v.page,count:v.count},d>0);
      if(index!==null){const next=await go(index);if(d<0 && v.doc.format==="epub"){if(paged)await scrollEpubView(next.port!,epubViewport(next.port!).views-1);else next.port!.scrollTop=next.port!.scrollHeight;}}
    }
    async function seek(fraction:number){
      const v=check();
      if(v.doc.format==="epub" && v.epub?.chapters.length){
        const weights=v.epub.chapters.map(c=>Math.max(1,c.plainText.length)), total=weights.reduce((a,b)=>a+b,0);
        let offset=total*fraction,index=0;
        while(index+1<weights.length && offset>=weights[index])offset-=weights[index++];
        const sameSpread=index===v.page&&v.display==="spread",next=sameSpread?v:await go(index),port=next.port!;
        if(next.display!=="continuous"){const v=epubViewport(port);await scrollEpubView(port,Math.round(Math.min(1,offset/weights[index])*(v.views-1)),sameSpread);return;}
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
            const next=trail.owner?.();
            if(next?.doc.id!==target!.documentID || !next.port?.isConnected){
              await readerFrame(request.signal,deadline);continue;
            }
            if(available(next)&&predicate(next))return next;
            await frame(next);
          }
        }
        let dest=await destination();
        const index=Math.min(Math.max(0,dest.count-1),target.page);
        if(dest.display!==target.mode)await dest.setDisplay(target.mode);
        const targetZoom=clampReaderZoom(target.zoom);
        if(dest.doc.format!=="media")await dest.setZoom(targetZoom,()=>!request.signal?.aborted&&performance.now()<deadline&&trail.owner?.().doc.id===target.documentID);
        await frame(dest);dest=await destination(v=>v.display===target.mode&&(v.doc.format==="media"||Math.abs(scale(v)-targetZoom)<.02));
        flushSync(()=>dest.go(index));await frame(dest);
        // Page state may lead the actual scroll while a far-away PDF decodes.
        // Finish that navigation before restoring the finer history offset.
        dest=await destination(v=>v.page===index &&
          (v.display!=="continuous" || v.doc.format!=="pdf" || !!presentedPdf(v)));
        // Pages above a historical location can acquire their real height between jumps.
        const port=dest.port!,offset=sheetOffset(port,index);
        const top=target.sheetOffset!==undefined&&offset!==undefined?port.scrollTop+target.sheetOffset-offset:target.y;
        port.scrollTo({left:target.x,top,behavior:"instant"});
        releaseContinuousAnchor(port,index,true);
        await frame(dest);await frame(dest);
        const restored=await destination();
        list.pop();pushLocation(opposite,before);
        return {viewport:measure(restored),history:{back:trail.back.length,forward:trail.forward.length}};
      }finally{trail.restoring=false;notify();}
    }else if(cmd==="page" && va!==undefined){
      if(["next","prev","previous"].includes(va))await step(va==="next"?1:-1);
      else{
        const index=va==="first"?0:va==="last"?initial.count-1:number(va,0,initial.count-1);
        const sameSpread=initial.doc.format==="epub"&&initial.display==="spread"&&index===initial.page;
        const dest=sameSpread&&(va==="first"||va==="last")?initial:await go(index);
        if(sameSpread&&va==="first")await scrollEpubView(dest.port!,0,true);
        if(va==="last" && (dest.doc.format==="epub" || dest.doc.format==="markdown")){if(dest.display==="continuous")dest.port!.scrollTop=dest.port!.scrollHeight;else await scrollEpubView(dest.port!,epubViewport(dest.port!).views-1,sameSpread);}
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
      const factor=number(va,.25,5);
      await initial.setZoom(factor,()=>{try{const live=check();return live.doc.id===initial.doc.id&&live.study===initial.study;}catch{return false;}});
      await frame();await ready(v=>Math.abs(scale(v)-factor)<.02);changed=true;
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
    }else if(preferenceControl(cmd)){
      if(cmd.startsWith("epub-") && initial.doc.format!=="epub")throw new Error("Active document is not an EPUB");
      const key=cmd==="annotations"?"reader.shows-annotations":cmd==="progress"?"reader.shows-progress":"reader."+cmd;
      if(cmd==="annotations" && initial.doc.format==="media")throw new Error("Media does not render annotation overlays");
      const beforeValue=measuredPreference(initial,cmd);
      if(beforeValue===null)throw new Error("The requested control is not rendered on this page");
      if(cmd==="progress" && va!==undefined && (["true","1","on"].includes(va)||va==="toggle"&&!beforeValue) && (initial.doc.format==="media"||!initial.port?.closest(".ar-reader")?.querySelector(".ar-reader-header,.doc-ws-tools")))
        throw new Error("Progress controls are unavailable for this reader layout");
      if(va!==undefined){
        const isSwitch=cmd==="annotations"||cmd==="progress"||cmd==="epub-justified";
        const valueToSave=isSwitch&&va==="toggle"?String(!beforeValue):isSwitch&&["on","1"].includes(va)?"true":isSwitch&&["off","0"].includes(va)?"false":va;
        check();
        const saved=await persistSetting(key,valueToSave,check);
        check();
        receipt={key,value:saved};
        set(()=>useAexusStore.setState(s=>({settings:{...s.settings,[key]:saved}})));
        await ready(v=>reflects(cmd,saved,measuredPreference(v,cmd)));
      }else{
        control={command:cmd,value:useAexusStore.getState().settings[key]??beforeValue,measuredValue:beforeValue};
      }
    }
    stage="confirm committed viewport";
    let last:LiveReader;
    if(goal.current)last=await confirmedPdf(settledTarget);
    else{await frame();last=await ready();if(last.doc.format==="pdf")last=await confirmedPdf();}
    if(receipt){
      const actual=measuredPreference(check(),cmd);
      if(useAexusStore.getState().settings[receipt.key]!==receipt.value || !reflects(cmd,receipt.value,actual))
        throw new Error("The reader setting changed before the viewport was confirmed");
      control={command:cmd,value:receipt.value,measuredValue:actual};
    }
    const after=capture(last);
    if(changed&&!same(before,after))remember(before);
    const result={viewport:measure(last),...(control?{control}:{}),history:{back:trail.back.length,forward:trail.forward.length}};
    completed=true;return result;
    }finally{goal.current?.navigation?.finish(completed);}
  }
  function perform(req:LiveRequest,name:string){
    // Observing a committed viewport must not take the navigation writer's lock.
    if(name==="status" || name==="viewport" || (preferenceControl(name)&&req.args.value===undefined))return apply(req,name);
    if(running.current||trail.restoring)throw new Error("Another reader command is still applying");
    if(!req.signal?.aborted && (req.args.value!==undefined || ["scroll","seek","history"].includes(name)))
      latest.current.cancelWheelZoom?.();
    running.current=true;
    const operation=apply(req,name).finally(()=>{running.current=false;if(activeWriter.current===operation)activeWriter.current=null;});
    activeWriter.current=operation;
    return operation;
  }
  // An explicit document takes precedence over the owner of a displayed excerpt.
  const matchesTarget=(req:Partial<LiveRequest>,excerptDocumentID?:string)=>{
    const doc=req.documentID??req.args?.documentID??excerptDocumentID,study=req.studySetID??req.args?.studySetID;
    return (doc?doc===view.doc.id:!view.reference) && (!study||study===view.study);
  };
  useLiveCommands(req=>{
    const name=req.command.replace(/^reader\./,"");
    if(!actions.has(name))return undefined;
    const curr={...latest.current,port:latest.current.getPort()};
    const route=useAexusStore.getState().route;
    if(route.kind!=="document" && route.kind!=="study")return undefined;
    if(req.command!==name && !req.command.startsWith("reader."))return undefined;
    if(!matchesTarget(req))return undefined;
    if(name!=="status" && (!curr.port?.offsetWidth || !curr.port?.offsetHeight))return undefined;
    return perform(req,name);
  });
  const route=useAexusStore.getState().route,active=route.kind==="study"||route.kind==="document";
  return {matchesTarget,recordLocation:()=>{if(active&&!running.current&&latest.current.port&&readerPhysicalZoomReady(latest.current))remember(capture(latest.current));},
    isNavigating:()=>running.current||trail.restoring,
    canGoBack:active&&Boolean(flags&1),canGoForward:active&&Boolean(flags&2),
    run:(command:"history"|"page"|"seek"|"zoom",value:string)=>{
      // Key repeat and progress controls are intentional successive actions. Queue
      // them behind a paint confirmation, while remote concurrent writers still
      // receive the explicit busy error in perform(). Never replay into a new tab.
      const documentID=view.doc.id,studySetID=view.study,origin=useAexusStore.getState().route;
      const operation=interactiveQueue.current.then(async()=>{
        while(activeWriter.current)await activeWriter.current.catch(()=>undefined);
        if(!mounted.current||latest.current.doc.id!==documentID||latest.current.study!==studySetID||useAexusStore.getState().route!==origin){
          throw new Error("The queued reader action belongs to a document that is no longer active");
        }
        return perform({id:crypto.randomUUID(),command:"reader."+command,documentID,studySetID,args:{value}},command);
      });
      interactiveQueue.current=operation.then(()=>undefined,()=>undefined);
      return operation;
    }};
}
