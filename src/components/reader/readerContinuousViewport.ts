type SheetOwner = { near: (value:boolean)=>void; focus: ()=>void };
type Jump = { index:number; edge:"start"|"end"|"sheet"; interrupted:boolean; local?:boolean };

// Keep the current sheet under the viewport while React mounts the destination.
// The active sheet loads in the foreground even before scrolling. An error or a
// completely folded page is real content too and must remain reachable.
export function destinationReady(sheet:Element) {
  if(sheet.querySelector("[data-tile-error]"))return true;
  if(sheet.getAttribute("data-crop-state")==="loading")return false;
  const surfaces=sheet.querySelectorAll(".ar-reader-page");
  if(!surfaces.length)return !!sheet.querySelector(".ar-fold-band");
  for(const surface of surfaces){
    const img=surface.querySelector<HTMLImageElement>(":scope > img");
    if(!img?.complete||!img.naturalWidth||!img.naturalHeight)return false;
    const key=img.dataset.pdfPaintKey;
    if(!key || img.dataset.pdfDecoded!==key)return false;
  }
  return true;
}

function createViewport(port:HTMLElement, stack:HTMLElement) {
  const owners=new Map<HTMLElement,SheetOwner>();
  let nearby=new Set<HTMLElement>(), focused:HTMLElement|null=null, scheduled=false;
  let target:Jump|null=null, settling=false;
  let zoomHold:symbol|undefined;
  const columnCount=()=>stack.classList.contains("ar-pdf-continuous-spread")?2:1;
  const maxScroll=()=>Math.max(0,port.scrollHeight-port.clientHeight);
  function rowAt(y:number,cols:number) {
    let low=0, high=Math.ceil(stack.children.length/cols)-1;
    while(low<high){
      const mid=Math.ceil((low+high)/2);
      if(stack.children[mid*cols].getBoundingClientRect().top<=y)low=mid;
      else high=mid-1;
    }
    return low;
  }
  function align(jump:Jump) {
    const sheet=stack.children.item(jump.index);
    if(!sheet||!port.clientHeight||!destinationReady(sheet))return false;
    const max=maxScroll(), top=port.getBoundingClientRect().top+port.clientTop;
    const y=jump.edge==="end"?max:jump.edge==="start"?0:Math.max(0,Math.min(max,port.scrollTop+sheet.getBoundingClientRect().top-top));
    if(Math.abs(y-port.scrollTop)>.5)port.scrollTo({top:y,behavior:"instant"});
    return true;
  }
  function refresh() {
    scheduled=false;
    if(!owners.size||!port.isConnected||!port.clientHeight||!stack.children.length)return;
    if(target&&!align(target))return;
    if(target?.local){target=null;tileChanges.disconnect();}
    const top=port.getBoundingClientRect().top+port.clientTop, h=port.clientHeight, cols=columnCount();
    const first=rowAt(top-h,cols)*cols, end=Math.min(stack.children.length,(rowAt(top+2*h,cols)+1)*cols);
    const next=new Set<HTMLElement>();
    for(let i=first;i<end;i++){
      const sheet=stack.children[i] as HTMLElement;
      next.add(sheet);
      if(!nearby.has(sheet))owners.get(sheet)?.near(true);
    }
    for(const old of nearby)if(!next.has(old))owners.get(old)?.near(false);
    nearby=next;
    // A changing paper width can move the focus line across pages. Keep loading
    // neighbors, but only publish the settled page to the paired reader.
    if(zoomHold && !target)return;
    const max=maxScroll(), lastRow=Math.floor((stack.children.length-1)/cols);
    const row=max>1 && port.scrollTop>=max-1?lastRow:rowAt(top+h*.12,cols);
    const current=stack.children.item(target?.index??row*cols) as HTMLElement|null;
    if(current && current!==focused && owners.has(current)){focused=current;owners.get(current)!.focus();}
    // A neighbor can finish decoding after the requested page. Keep its resize from displacing the anchor.
    if(settling && [...next].every(sheet=>{
      const paper=sheet.querySelector<HTMLElement>(".ar-reader-page");
      return paper?Boolean(paper.dataset.paperWidth||paper.dataset.tileError):Boolean(sheet.querySelector(".ar-fold-band"));
    })){target=null;settling=false;tileChanges.disconnect();}
  }
  function schedule() {if(!scheduled){scheduled=true;queueMicrotask(refresh);}}
  const tileChanges=new MutationObserver(schedule);
  function interrupt() {if(target){target.interrupted=true;target=null;settling=false;tileChanges.disconnect();focused=null;schedule();}}
  function wheel(e:WheelEvent){
    // A modified wheel only interrupts navigation when the zoom owner accepts it.
    if(!e.defaultPrevented && !e.metaKey && !e.ctrlKey)interrupt();
  }
  function key(e:KeyboardEvent){if(["ArrowDown","ArrowUp","ArrowLeft","ArrowRight","PageUp","PageDown","Home","End"," "].includes(e.key))interrupt();}
  const resize=new ResizeObserver(schedule);
  resize.observe(port);resize.observe(stack);
  port.addEventListener("scroll",schedule,{passive:true});
  port.addEventListener("wheel",wheel,{passive:true});
  port.addEventListener("touchstart",interrupt,{passive:true});
  port.addEventListener("pointerdown",interrupt,{passive:true});
  port.addEventListener("keydown",key);
  return {
    observe(sheet:HTMLElement,owner:SheetOwner){
      owners.set(sheet,owner);
      if(nearby.has(sheet))owner.near(true);
      schedule();
      return ()=>{
        owners.delete(sheet);nearby.delete(sheet);
        if(focused===sheet)focused=null;
        if(owners.size)return;
        resize.disconnect();
        port.removeEventListener("scroll",schedule);
        port.removeEventListener("wheel",wheel);port.removeEventListener("touchstart",interrupt);
        port.removeEventListener("pointerdown",interrupt);port.removeEventListener("keydown",key);
        interrupt();viewports.delete(port);
      };
    },
    interrupt,
    holdZoom(){
      const owner=Symbol();
      zoomHold=owner;
      interrupt();
      return ()=>{
        if(zoomHold!==owner)return;
        zoomHold=undefined;
        schedule();
      };
    },
    releaseSettling(page?:number){
      if((page===undefined || target?.index===page) && (settling||target?.local))interrupt();
    },
    deferPdfScroll(index:number){
      if(target?.index===index){align(target);return true;}
      const sheet=stack.children.item(index);
      if(!sheet||destinationReady(sheet)||!port.closest('[data-reader-format="pdf"]'))return false;
      if(target)interrupt();
      target={index,edge:"sheet",interrupted:false,local:true};
      tileChanges.observe(stack,{subtree:true,childList:true,attributes:true,
        attributeFilter:["data-pdf-decoded","data-pdf-paint-ready","data-tile-error","data-crop-state"]});
      return true;
    },
    begin(index:number,edge:Jump["edge"]){
      settling=false;tileChanges.disconnect();
      if(target)target.interrupted=true;
      const jump:Jump={index,edge,interrupted:false};
      target=jump;
      return {align(){if(jump.interrupted)throw new Error("Reader navigation was interrupted");align(jump);},
        finish(success:boolean){
          if(target!==jump)return;
          settling=success;
          if(success)tileChanges.observe(stack,{subtree:true,childList:true,attributes:true,attributeFilter:["data-paper-width","data-tile-error"]});
          else target=null;
          schedule();
        }};
    }
  };
}
type Viewport=ReturnType<typeof createViewport>;
const viewports=new WeakMap<HTMLElement,Viewport>();

export function observeContinuousSheet(port:HTMLElement,sheet:HTMLElement,near:SheetOwner["near"],focus:SheetOwner["focus"]){
  const stack=sheet.parentElement;
  if(!stack)return;
  let viewport=viewports.get(port);
  if(!viewport){viewport=createViewport(port,stack);viewports.set(port,viewport);}
  return viewport.observe(sheet,{near,focus});
}
export function beginContinuousJump(port:HTMLElement,index:number,edge:Jump["edge"]){
  return viewports.get(port)?.begin(index,edge);
}
export function beginZoomHold(port:HTMLElement):()=>void {
  return viewports.get(port)?.holdZoom() ?? (()=>{});
}
export function interruptContinuousJump(port:HTMLElement){viewports.get(port)?.interrupt();}
export function releaseContinuousAnchor(port:HTMLElement,page?:number){viewports.get(port)?.releaseSettling(page);}
export function scrollToReaderSheet(port:HTMLElement,index:number){
  releaseContinuousAnchor(port);
  if(viewports.get(port)?.deferPdfScroll(index))return;
  const sheet=port.querySelector<HTMLElement>('[data-reader-sheet="'+index+'"]');
  if(sheet)port.scrollTo({top:port.scrollTop+sheet.getBoundingClientRect().top-port.getBoundingClientRect().top-port.clientTop,behavior:"instant"});
}
