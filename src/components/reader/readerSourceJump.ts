import type { AexusDocument, CodableRect, Excerpt } from "../../types/aexus";
import { readerFrame } from "./readerFrame";

export interface Bounds { x:number;y:number;width:number;height:number }
export function readJumpRect(raw:string|undefined, normalized:string|undefined):CodableRect|undefined {
  if(raw===undefined)return undefined;
  const parts=raw.split(",").map(s=>s.trim());
  const [x,y,width,height]=parts.map(Number);
  if(parts.length!==4||parts.some(s=>!s)||![x,y,width,height].every(Number.isFinite)||width<=0||height<=0)
    throw new Error("Expected a rectangle with four finite coordinates and positive width and height");
  if(normalized!==undefined&&!["false","true","0","1"].includes(normalized))throw new Error("Invalid rectNormalized value");
  const isNormalized=normalized===undefined||normalized==="true"||normalized==="1";
  if(isNormalized && (x>=1||y>=1||x+width<=0||y+height<=0))throw new Error("The rectangle is outside the source page");
  if(!isNormalized)return {x,y,width,height,isNormalized:false};
  const left=Math.max(0,x),top=Math.max(0,y);
  return {x:left,y:top,width:Math.min(1,x+width)-left,height:Math.min(1,y+height)-top,isNormalized:true};
}

export function resolveSourcePage(doc:AexusDocument,requested:number|undefined,sourceID:string|undefined,excerpt:Excerpt|undefined,current:number){
  const virtual=doc.virtualPDF?.pages??[];
  if(sourceID && sourceID!==doc.id){
    const candidates=virtual.flatMap((p,i)=>p.documentID===sourceID && (requested===undefined||p.pageIndex===requested)
      && (!excerpt || (excerpt.documentID===doc.id
        ? i===excerpt.pageIndex
        : p.documentID===excerpt.documentID && p.pageIndex===excerpt.pageIndex))?[i]:[]);
    if(!candidates.length)throw new Error("Source page is not included in the mounted virtual PDF");
    return candidates.includes(current)?current:candidates[0];
  }
  if(excerpt && excerpt.documentID!==doc.id){
    const candidates=virtual.flatMap((p,i)=>p.documentID===excerpt.documentID && p.pageIndex===excerpt.pageIndex?[i]:[]);
    if(!candidates.length)throw new Error("Excerpt is outside this document");
    if(requested!==undefined && candidates.includes(requested))return requested;
    return candidates.includes(current)?current:candidates[0];
  }
  return requested??excerpt?.pageIndex??current;
}
export function joinedSourceRects(rects:CodableRect[]){
  const first=rects[0];if(!first)return undefined;
  const same=rects.filter(r=>r.isNormalized===first.isNormalized && [r.x,r.y,r.width,r.height].every(Number.isFinite) && r.width>0 && r.height>0);
  if(!same.length)return undefined;
  let x=Infinity,y=Infinity,right=-Infinity,bottom=-Infinity;
  for(const r of same){x=Math.min(x,r.x);y=Math.min(y,r.y);right=Math.max(right,r.x+r.width);bottom=Math.max(bottom,r.y+r.height);}
  return {x,y,width:right-x,height:bottom-y,isNormalized:first.isNormalized};
}
function intersection(a:DOMRect|Bounds,b:DOMRect|Bounds):Bounds|null{
  const x=Math.max(a.x,b.x),y=Math.max(a.y,b.y),right=Math.min(a.x+a.width,b.x+b.width),bottom=Math.min(a.y+a.height,b.y+b.height);
  return right>x&&bottom>y?{x,y,width:right-x,height:bottom-y}:null;
}
export async function visibleSource(getPort:()=>HTMLElement|null,page:number,nonce:number,wantsPulse:boolean,media:boolean,signal:AbortSignal|undefined,deadline:number){
  for(;;){
    if(signal?.aborted||performance.now()>=deadline)throw new Error("The requested source did not become visible in the reader");
    const port=getPort();if(!port?.isConnected)throw new Error("The destination reader closed");
    const sheet=port.querySelector<HTMLElement>('[data-reader-sheet="'+page+'"]');
    const selector='[data-reader-pulse="'+nonce+'"]';
    const candidates=wantsPulse?(sheet?.dataset.readerFocus===String(nonce)?Array.from(sheet.querySelectorAll<HTMLElement>(selector)):[]):[media?port.querySelector<HTMLElement>("audio,video"):sheet];
    for(const el of candidates){
      if(!el?.isConnected)continue;
      const screen=el.getBoundingClientRect(),clip=el.closest(".ar-page-slice")?.getBoundingClientRect();
      const visible=intersection(screen,port.getBoundingClientRect());
      const bounds=visible&&clip?intersection(visible,clip):visible;
      if(!bounds || bounds.width<.25||bounds.height<.25)continue;
      if(wantsPulse && (getComputedStyle(el).visibility==="hidden" || Number(getComputedStyle(el).opacity)<=.01))continue;
      const parent=el.closest(".ar-reader-page")?.getBoundingClientRect();
      const rect=wantsPulse&&parent?.width&&parent.height?{x:(screen.x-parent.x)/parent.width,y:(screen.y-parent.y)/parent.height,
        width:screen.width/parent.width,height:screen.height/parent.height,isNormalized:true}:null;
      return {applied:wantsPulse,rect,visibleBounds:bounds};
    }
    await readerFrame(signal,deadline);
  }
}
