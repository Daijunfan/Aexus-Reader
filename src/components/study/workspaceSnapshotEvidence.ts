import { settleSnapshotTransitions } from "../common/settleSnapshotTransitions";
import { dispatchLiveCommand, type LiveRequest } from "../../store/liveCommands";
import { publishSnapshotRegions } from "../../store/liveSnapshotRegions";
import { useAexusStore } from "../../store/useAexusStore";

export function onScreen<T extends Element>(element:T|null|undefined):element is T {
  if (!element?.isConnected || !element.getClientRects().length) return false;
  const rect=element.getBoundingClientRect(), style=getComputedStyle(element);
  if (!rect.width || !rect.height || style.visibility!=="visible" || style.display==="none") return false;
  let left=Math.max(0,rect.left), top=Math.max(0,rect.top);
  let right=Math.min(innerWidth,rect.right), bottom=Math.min(innerHeight,rect.bottom);
  for (let parent=element.parentElement;parent;parent=parent.parentElement) {
    const css=getComputedStyle(parent),clip=parent.getBoundingClientRect();
    if (css.opacity==="0" || css.visibility!=="visible") return false;
    if (/auto|scroll|hidden|clip/.test(css.overflowX)) {left=Math.max(left,clip.left);right=Math.min(right,clip.right);}
    if (/auto|scroll|hidden|clip/.test(css.overflowY)) {top=Math.max(top,clip.top);bottom=Math.min(bottom,clip.bottom);}
  }
  return right-left>1 && bottom-top>1;
}

// Only actual reader page surfaces use the selection-lines IPC. Navigator thumbnails,
// review source previews and EPUB chapters have different content pipelines.
function pendingPdfPage(reader:HTMLElement,page:HTMLElement):string|undefined {
  const {documentId,rowsGeneration,contentGeneration}=reader.dataset;
  const data=page.dataset;
  const label="PDF "+documentId+" page "+(Number(data.pageIndex)+1);
  if(reader.dataset.readerLoadError && reader.dataset.readerLoadErrorGeneration===contentGeneration)
    throw new Error(label+" data: "+reader.dataset.readerLoadError);
  if(contentGeneration===undefined || !/^\d+$/.test(contentGeneration) || rowsGeneration!==contentGeneration)
    return label+" excerpt records for the current content";
  if(data.tileGeneration===contentGeneration && data.tileError)throw new Error(label+" bitmap: "+data.tileError);
  if(data.textGeneration===contentGeneration && data.textStatus==="error")throw new Error(label+" text: "+(data.textError||"PDF text extraction failed"));
  if(data.tileGeneration!==contentGeneration || data.textGeneration!==contentGeneration || data.textStatus!=="ready")
    return label+" bitmap and text for generation "+contentGeneration;
  if(!decoded(page.querySelector<HTMLImageElement>(":scope > img")))return label+" decoded bitmap";
  if(data.showsAnnotations==="false")return;
  if(data.selectionLinesState==="error")throw new Error(label+" selection lines: "+(data.selectionLinesError||"PDF selection lookup failed"));
  if(data.selectionLinesState!=="ready")return label+" resolved selection lines";
}

function pendingVisiblePdf(host:HTMLElement):string|undefined {
  const documents=useAexusStore.getState().documents;
  for(const reader of host.querySelectorAll<HTMLElement>(".ar-reader")) {
    if(!onScreen(reader) || !documents.some(doc=>doc.id===reader.dataset.documentId && doc.format==="pdf"))continue;
    for(const page of reader.querySelectorAll<HTMLElement>(".ar-reader-page")){
      if(!onScreen(page))continue;
      const pending=pendingPdfPage(reader,page);
      if(pending)return pending;
    }
  }
}

export function sceneContext(request:LiveRequest,host:HTMLElement) {
  const route=useAexusStore.getState().route,started=performance.now();
  const upstreamDeadline="deadlineAt" in request ? request.deadlineAt : undefined;
  const deadline=Math.min(started+15000,typeof upstreamDeadline==="number" && Number.isFinite(upstreamDeadline)?upstreamDeadline-250:Infinity);
  const description="Snapshot "+request.args.scene+"/"+request.args.theme;
  let phase="workspace mount";
  function report(label:string) {
    if(!label || label===phase)return;
    phase=label;
    if(!request.signal?.aborted)request.reportPhase?.(description+" during "+phase);
  }
  function failure(reason:unknown) {
    const message=reason instanceof Error?reason.message:String(reason);
    if(reason instanceof Error && message.startsWith(description+" during "))return reason;
    return new Error(description+" during "+phase+" ("+Math.round(performance.now()-started)+" ms): "+message);
  }
  // Use the bridge's request ID and signal for every nested command, and forward its phase to the same host request.
  const req:LiveRequest={...request,reportPhase:report};
  function check(label?:string) {
    if(req.signal?.aborted)throw failure("snapshot request cancelled");
    if(!host.isConnected || useAexusStore.getState().route!==route)throw failure("workspace was replaced");
    if(performance.now()>=deadline)throw failure("workspace deadline expired");
    if(label)report(label);
  }
  async function wait<T>(read:()=>T|undefined|null|false|Promise<T|undefined|null|false>,label:string):Promise<T> {
    check(label);
    while(true) {
      check();
      const value=await read();
      check();
      if(value)return value;
      await new Promise<void>((resolve,reject)=>{
        const signal=req.signal;
        if(signal?.aborted){reject(failure("snapshot request cancelled"));return;}
        const timer=window.setTimeout(()=>{
          signal?.removeEventListener("abort",abort);
          resolve();
        },Math.min(35,Math.max(1,deadline-performance.now())));
        function abort(){window.clearTimeout(timer);reject(failure("snapshot request cancelled"));}
        signal?.addEventListener("abort",abort,{once:true});
      });
    }
  }
  function element(selector:string) {
    return Array.from(host.querySelectorAll<HTMLElement>(selector)).find(onScreen);
  }
  function button(labels:readonly string[],within:ParentNode=host) {
    return Array.from(within.querySelectorAll<HTMLButtonElement>("button")).find(b=>{
      if(b.disabled || ![b.title,b.getAttribute("aria-label"),b.textContent?.trim()].some(label=>label && labels.includes(label))) return false;
      const el: HTMLButtonElement = b;
      if(!onScreen(b)) {
        if(el.closest(".study-popup, .rv-panel")) el.scrollIntoView({block:"nearest"});
      }
      return onScreen(el);
    });
  }
  async function click(labels:readonly string[],within:ParentNode=host) {
    (await wait(()=>button(labels,within),labels.join(" / "))).click();
  }
  async function toggle(labels:readonly string[],value:boolean,attribute:"aria-pressed"|"aria-expanded",within:ParentNode=host) {
    const control=await wait(()=>button(labels,within),labels.join(" / "));
    if(control.getAttribute(attribute)!==String(value)) control.click();
    await wait(()=>button(labels,within)?.getAttribute(attribute)===String(value),labels.join(" / "));
  }
  type RootTarget={studyID:string;sheetID:string;rootID:string};
  type MapPaint={sheetID:string;selectedNodeIDs:string[];visibleSelectedNodeIDs:string[]};
  let rootTarget:RootTarget|undefined;
  let confirmedPaint:MapPaint|undefined;
  function requirePaintedRoot(studyID:string,sheetID:string,rootID:string) {
    rootTarget={studyID,sheetID,rootID};
  }
  async function rootIsPainted(){
    const target=rootTarget;
    if(!target)return true;
    const status=await dispatchLiveCommand({id:req.id,command:"mind.status",args:{sheetID:target.sheetID},signal:req.signal});
    check();
    const {studyID,sheetID,rootID}=target;
    if(status.studySetID!==studyID || status.activeSheetID!==sheetID || !Array.isArray(status.selectedNodeIDs) ||
      status.selectedNodeIDs.length!==1 || status.selectedNodeIDs[0]!==rootID)
      throw failure("The selected worksheet or root changed before its canvas was painted");
    const paint=(status.viewport as {paintedSelection?:MapPaint|null}|undefined)?.paintedSelection;
    if(paint?.sheetID!==sheetID || !Array.isArray(paint.selectedNodeIDs) || paint.selectedNodeIDs.length!==1 ||
      paint.selectedNodeIDs[0]!==rootID || !Array.isArray(paint.visibleSelectedNodeIDs) || !paint.visibleSelectedNodeIDs.includes(rootID))return false;
    confirmedPaint=paint;
    return true;
  }
  function waitForMapPaint() {
    return rootTarget?wait(rootIsPainted,"rendered selection for worksheet root "+rootTarget.rootID):Promise.resolve(true);
  }
  const regions=new Map<string,Element>();
  function register(id:string,node:Element) {regions.set(id,node);}
  async function region(id:string,selector:string) {const node=await wait(()=>element(selector),id);register(id,node);return node;}
  function bounds() {
    return Array.from(regions,([id,node])=>{
      if(!onScreen(node)) return undefined;
      const rect=node.getBoundingClientRect();
      return {id,x:rect.x,y:rect.y,width:rect.width,height:rect.height};
    });
  }
  async function settle() {
    let last="",since=0;
    await wait(async()=>{
      if(rootTarget && !await rootIsPainted()){last="";report("geometry: waiting for selected worksheet root "+rootTarget.rootID+" to be painted");return false;}
      if(document.fonts.status==="loading"){report("geometry: waiting for document fonts");return false;}
      settleSnapshotTransitions();
      const pending=pendingVisiblePdf(host);
      if(pending){last="";report("geometry: "+pending);return false;}
      const current=bounds();
      if(!current.length || current.some(x=>!x)){
        const missing=Array.from(regions.keys()).filter((_,i)=>!current[i]);
        report("geometry: visible regions "+(missing.join(", ")||"workspace"));
        return false;
      }
      const signature=JSON.stringify(current);
      if(signature!==last){last=signature;since=performance.now();report("geometry: stable positions of "+current.length+" rendered regions");return false;}
      return performance.now()-since>=105;
    },"stable rendered geometry");
    check();
    publishSnapshotRegions(req.id,regions);
    return bounds().filter((x):x is NonNullable<typeof x>=>!!x);
  }
  function resetRegions() {regions.clear();register("workspace",host);}
  return {req,host,check,failure,wait,element,button,click,toggle,register,region,resetRegions,settle,
    requirePaintedRoot,waitForMapPaint,paintedSelection:()=>confirmedPaint};
}
export type SceneContext=ReturnType<typeof sceneContext>;

export function decoded(image:HTMLImageElement|null):image is HTMLImageElement {
  return !!image?.complete && image.naturalWidth>0 && image.naturalHeight>0 && onScreen(image);
}

export function waitForVisiblePdf(c:SceneContext) {
  return c.wait(()=>{
    const pending=pendingVisiblePdf(c.host);
    if(pending){c.check(pending);return false;}
    return true;
  },"current visible PDF selection geometry");
}

export async function observePage(c:SceneContext,epub:boolean,spread=false) {
  const rails=await c.region("pdfReader",".ar-reader");
  const selector=".ar-reader-page";
  await c.wait(()=>{
    const pages=Array.from(rails.querySelectorAll<HTMLElement>(selector)).filter(onScreen);
    if(!epub){
      for(const page of pages){
        const pending=pendingPdfPage(rails,page);
        if(pending){c.check(pending);return false;}
      }
    }
    const ready=pages.filter(p=>epub ? Boolean(p.querySelector(".ar-reader-article")?.textContent?.trim()) :
      Number(p.dataset.paperWidth)>0 && decoded(p.querySelector<HTMLImageElement>(":scope > img")));
    if(ready.length<(spread?2:1)) return false;
    ready.slice(0,spread?2:1).forEach((p,i)=>c.register("readerPage"+(i+1),p));
    return true;
  },epub?"rendered EPUB chapter":"decoded PDF page");
}

export async function observeMap(c:SceneContext) {
  await c.waitForMapPaint();
  const canvas=await c.wait(()=>{
    const el=c.element(".gs-canvas");
    if(!(el instanceof HTMLCanvasElement) || el.width<2 || el.height<2) return false;
    const ctx=el.getContext("2d");
    if(!ctx)return false;
    // Check a small downsample of the painted backing store without reading the full HiDPI bitmap.
    const sample=document.createElement("canvas");sample.width=64;sample.height=48;
    const probe=sample.getContext("2d",{willReadFrequently:true});if(!probe)return false;
    probe.drawImage(el,0,0,64,48);
    const bytes=probe.getImageData(0,0,64,48).data;
    for(let i=4;i<bytes.length;i+=4) {
      if(Math.abs(bytes[i]-bytes[0])+Math.abs(bytes[i+1]-bytes[1])+Math.abs(bytes[i+2]-bytes[2])+Math.abs(bytes[i+3]-bytes[3])>24) return el;
    }
    return false;
  },"painted mind-map canvas");
  c.register("mindMapCanvas",canvas);
}
