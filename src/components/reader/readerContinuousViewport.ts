type ViewportOwner = {
  range: (first:number,end:number)=>void;
  focus: (index:number)=>void;
  prepare: (range:{first:number;end:number}|null)=>void;
  record: (index:number,el:Element)=>void;
};
type Jump = { index:number; edge:"start"|"end"|"sheet"|"source"; interrupted:boolean; local?:boolean; fragment?:string };

// Keep the current sheet under the viewport while React mounts the destination.
// The active sheet loads in the foreground even before scrolling. An error or a
// completely folded page is real content too and must remain reachable.
export function destinationReady(sheet:Element) {
  if(sheet.closest('[data-reader-format="epub"]'))return !!sheet.querySelector(".ar-reader-article");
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

function createViewport(port:HTMLElement, stack:HTMLElement, owner:ViewportOwner) {
  let start=0, limit=0, focused:number|null=null, scheduled=false, disposed=false;
  let target:Jump|null=null, settling=false;
  let settledFragment:{index:number;frag:string;top:number}|null=null;
  function setTarget(next:Jump|null) {
    target=next;
    port.dispatchEvent(new Event("aexus-reader-jump"));
  }
  let centered:{page:number;top:number}|undefined;
  let zoomHold:symbol|undefined;
  let anchor:{index:number;fraction:number;scrollTop:number}|undefined;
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
  let prepared:{first:number;end:number}|null=null;
  function clearPrepared(){
    if(!prepared)return;
    for(let i=prepared.first;i<prepared.end;i++)owner.record(i,stack.children[i]);
    prepared=null;owner.prepare(null);
  }
  function destination(jump:Jump){
    const sheet=stack.children.item(jump.index),h=port.clientHeight;
    if(!sheet||!h||!port.clientWidth)return null;
    const cols=columnCount(),row=jump.index-jump.index%cols;
    const top=port.getBoundingClientRect().top+port.clientTop,max=maxScroll();
    let frag=jump.fragment;
    if(frag){try{frag=decodeURIComponent(frag);}catch{}frag=frag.replace(/^#/,"");}
    const fragment=frag&&sheet.querySelector("#"+CSS.escape("reader-anchor-"+frag));
    const y=jump.edge==="end"?max:jump.edge==="start"?0:Math.max(0,Math.min(max,port.scrollTop+(fragment||sheet).getBoundingClientRect().top-top));
    const start=top+y-port.scrollTop;
    const source=jump.edge==="source";
    const low=source?start-h/2:start;
    const high=source?Math.max(start+h,sheet.getBoundingClientRect().bottom+h/2):start+h;
    const first=Math.max(0,Math.min(jump.fragment?row:row-cols,rowAt(low-h,cols)*cols));
    const end=Math.min(stack.children.length,Math.max(row+2*cols,(rowAt(high+.2*h,cols)+1)*cols));
    if(!prepared||first<prepared.first||end>prepared.end){
      prepared={first:Math.min(first,prepared?.first??first),end:Math.max(end,prepared?.end??end)};
      owner.prepare(prepared);
    }
    for(let i=first;i<end;i++){
      const item=stack.children[i],rect=item.getBoundingClientRect();
      if((i<=jump.index || rect.top<high)&&!destinationReady(item))return null;
    }
    return y;
  }
  function align(jump:Jump) {
    const y=destination(jump);
    if(y===null)return false;
    if(jump.edge==="source"&&!stack.children[jump.index].querySelector("[data-tile-error]"))return false;
    if(columnCount()===2)revealSpreadPage(port,jump.index);
    if(Math.abs(y-port.scrollTop)>.5)port.scrollTo({top:y,behavior:"instant"});
    return true;
  }
  function refresh() {
    scheduled=false;
    if(disposed||!port.isConnected||!port.clientHeight||!stack.children.length)return;
    if(target&&!align(target))return;
    if(target?.local)settling=true;
    const top=port.getBoundingClientRect().top+port.clientTop, h=port.clientHeight, cols=columnCount();
    // A page above the viewport can grow when an EPUB chapter mounts or a
    // PDF decodes. Keep the same point on the current sheet through reflow.
    // A real scroll, interactive zoom or explicit jump owns its own position.
    if(centered&&Math.abs(port.scrollTop-Math.min(maxScroll(),centered.top))>1)centered=undefined;
    let fragmentHeld=false;
    if(settledFragment&&!target&&!zoomHold){
      if(Math.abs(port.scrollTop-Math.min(maxScroll(),settledFragment.top))>1){
        settledFragment=null;
      }else{
        const sheet=stack.children.item(settledFragment.index);
        const el=sheet?.querySelector("#"+CSS.escape("reader-anchor-"+settledFragment.frag));
        if(el){
          fragmentHeld=true;
          const delta=el.getBoundingClientRect().top-top;
          if(Math.abs(delta)>1)port.scrollTo({top:Math.max(0,Math.min(maxScroll(),port.scrollTop+delta)),behavior:"instant"});
          settledFragment.top=port.scrollTop;
        }
      }
    }
    if(!fragmentHeld&&anchor&&!target&&!zoomHold&&Math.abs(port.scrollTop-Math.min(maxScroll(),anchor.scrollTop))<1){
      const rect=stack.children.item(anchor.index)?.getBoundingClientRect();
      if(rect?.height){
        const delta=rect.top-top+rect.height*anchor.fraction;
        if(Math.abs(delta)>.5)port.scrollTop+=delta;
      }
    }
    const first=rowAt(top-h,cols)*cols, end=Math.min(stack.children.length,(rowAt(top+2*h,cols)+1)*cols);
    const rangeChanged=first!==start||end!==limit;
    if(rangeChanged){
      start=first;limit=end;
      owner.range(first,end);
    }
    // A changing paper width can move the focus line across pages. Keep loading
    // neighbors, but only publish the settled page to the paired reader.
    if(zoomHold && !target)return;
    const max=maxScroll(), lastRow=Math.floor((stack.children.length-1)/cols);
    const row=max>1 && port.scrollTop>=max-1?lastRow:rowAt(top+h*.12,cols);
    // Centering a source near the top can leave the normal 12% focus line
    // on the previous sheet. Keep the source active until the reader moves.
    if(centered)centered.top=port.scrollTop;
    const current=target?.index??centered?.page??row*cols;
    const rect=stack.children[current].getBoundingClientRect();
    anchor=rect.height?{index:current,fraction:(top-rect.top)/rect.height,scrollTop:port.scrollTop}:undefined;
    if(current!==focused){focused=current;owner.focus(current);}
    if(settling){
      let frag=target?.fragment;
      if(frag){try{frag=decodeURIComponent(frag);}catch{}frag=frag.replace(/^#/,"");}
      settledFragment=frag&&target?{index:target.index,frag,top:port.scrollTop}:null;
      setTarget(null);settling=false;destinationChanges.disconnect();clearPrepared();
    }
  }
  function schedule() {if(!scheduled){scheduled=true;queueMicrotask(refresh);}}
  const destinationChanges=new MutationObserver(schedule);
  function interrupt() {settledFragment=null;if(target){target.interrupted=true;setTarget(null);settling=false;destinationChanges.disconnect();clearPrepared();focused=null;schedule();}}
  function wheel(e:WheelEvent){
    // A modified wheel only interrupts navigation when the zoom owner accepts it.
    if(!e.defaultPrevented && !e.metaKey && !e.ctrlKey)interrupt();
  }
  function key(e:KeyboardEvent){
    // The reader handles these keys by replacing a local destination. Publishing
    // the old visible row first would discard repeats while the new tile decodes.
    if(target?.local&&e.target===port&&!e.altKey&&!e.ctrlKey&&!e.metaKey&&!e.shiftKey)return;
    if(["ArrowDown","ArrowUp","ArrowLeft","ArrowRight","PageUp","PageDown","Home","End"," "].includes(e.key))interrupt();
  }
  const resize=new ResizeObserver(schedule);
  resize.observe(port);resize.observe(stack);
  port.addEventListener("scroll",schedule,{passive:true});
  port.addEventListener("wheel",wheel,{passive:true});
  port.addEventListener("touchstart",interrupt,{passive:true});
  port.addEventListener("pointerdown",interrupt,{passive:true});
  port.addEventListener("keydown",key);
  schedule();
  return {
    dispose(){
      disposed=true;
      if(prepared)owner.prepare(null);
      resize.disconnect();destinationChanges.disconnect();
      port.removeEventListener("scroll",schedule);
      port.removeEventListener("wheel",wheel);port.removeEventListener("touchstart",interrupt);
      port.removeEventListener("pointerdown",interrupt);port.removeEventListener("keydown",key);
      if(target)target.interrupted=true;
      viewports.delete(port);
    },
    interrupt,
    get jumpPending(){return target!==null;},
    holdZoom(){
      const owner=Symbol();
      centered=undefined;anchor=undefined;settledFragment=null;
      zoomHold=owner;
      interrupt();
      return ()=>{
        if(zoomHold!==owner)return;
        zoomHold=undefined;
        schedule();
      };
    },
    releaseSettling(page?:number,center=false){
      settledFragment=null;
      centered=center&&page!==undefined?{page,top:port.scrollTop}:undefined;
      if(centered){anchor=undefined;schedule();}
      if((page===undefined || target?.index===page) && (settling||target?.local))interrupt();
    },
    sourceReady(index:number){
      return target?.edge!=="source" || (target.index===index&&destination(target)!==null);
    },
    deferContinuousScroll(index:number,edge:"sheet"|"source",fragment?:string){
      if(!stack.children.item(index))return false;
      if(!target||target.local||target.index!==index){
        interrupt();
        setTarget({index,edge,interrupted:false,local:true,fragment});
      }
      destinationChanges.observe(stack,{subtree:true,childList:true,attributes:true,
        attributeFilter:["data-pdf-decoded","data-pdf-paint-ready","data-tile-error","data-crop-state"]});
      schedule();
      return true;
    },
    begin(index:number,edge:Jump["edge"]){
      settling=false;destinationChanges.disconnect();clearPrepared();
      if(target)target.interrupted=true;
      const jump:Jump={index,edge,interrupted:false};
      setTarget(jump);
      return {align(){if(jump.interrupted)throw new Error("Reader navigation was interrupted");align(jump);},
        finish(success:boolean){
          if(target!==jump)return;
          settling=success;
          if(success)destinationChanges.observe(stack,{subtree:true,childList:true,attributes:true,attributeFilter:["data-paper-width","data-tile-error"]});
          else {setTarget(null);clearPrepared();}
          schedule();
        }};
    }
  };
}
type Viewport=ReturnType<typeof createViewport>;
const viewports=new WeakMap<HTMLElement,Viewport>();

export function observeContinuousStack(port:HTMLElement,stack:HTMLElement,owner:ViewportOwner){
  const viewport=createViewport(port,stack,owner);
  viewports.set(port,viewport);
  return viewport.dispose;
}
export function isContinuousJumpPending(port:HTMLElement){
  return viewports.get(port)?.jumpPending??false;
}
export function beginContinuousJump(port:HTMLElement,index:number,edge:Jump["edge"]){
  return viewports.get(port)?.begin(index,edge);
}
export function beginZoomHold(port:HTMLElement):()=>void {
  return viewports.get(port)?.holdZoom() ?? (()=>{});
}
export function interruptContinuousJump(port:HTMLElement){viewports.get(port)?.interrupt();}
export function releaseContinuousAnchor(port:HTMLElement,page?:number,center=false){viewports.get(port)?.releaseSettling(page,center);}
export function revealSpreadPage(port:HTMLElement,index:number){
  if(port.scrollWidth<=port.clientWidth)return;
  const sheet=port.querySelector<HTMLElement>('[data-reader-sheet="'+index+'"]');
  if(!sheet)return;
  const page=sheet.getBoundingClientRect(),left=port.getBoundingClientRect().left+port.clientLeft;
  const delta=page.left-left;
  // Fit as much of the requested leaf as possible, starting at its reading edge.
  port.scrollLeft+=Math.min(delta,Math.max(0,delta+page.width-port.clientWidth));
}
export function sourceWindowReady(port:HTMLElement,index:number){
  return viewports.get(port)?.sourceReady(index)??true;
}
export function scrollToReaderSheet(port:HTMLElement,index:number,edge:"sheet"|"source"="sheet",fragment?:string){
  releaseContinuousAnchor(port);
  if(viewports.get(port)?.deferContinuousScroll(index,edge,fragment))return;
  if(port.querySelector(".ar-pdf-continuous-spread"))revealSpreadPage(port,index);
  let frag=fragment;
  if(frag){try{frag=decodeURIComponent(frag);}catch{}frag=frag.replace(/^#/,"");}
  const sheet=port.querySelector<HTMLElement>('[data-reader-sheet="'+index+'"]');
  const target=(frag&&sheet?.querySelector("#"+CSS.escape("reader-anchor-"+frag)))||sheet;
  if(target)port.scrollTo({top:port.scrollTop+target.getBoundingClientRect().top-port.getBoundingClientRect().top-port.clientTop,behavior:"instant"});
}
