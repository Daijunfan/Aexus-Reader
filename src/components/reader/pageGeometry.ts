import type { CodablePoint, CodableRect, Excerpt, PdfTextSpan } from "../../types/aexus";
import { captureQuoteStart, quoteStart } from "./epubTextAnchor";

export const unit = (value: number) => Math.max(0, Math.min(1, value));
export function atPointer(x: number, y: number, box: DOMRect): CodablePoint {
  return { x: unit((x - box.left) / box.width), y: unit((y - box.top) / box.height) };
}
export function bounds(points: CodablePoint[]): CodableRect {
  let left = 1, right = 0, top = 1, bottom = 0;
  for (const p of points) {
    left = Math.min(left, p.x); right = Math.max(right, p.x);
    top = Math.min(top, p.y); bottom = Math.max(bottom, p.y);
  }
  return { x: left, y: top, width: Math.max(0, right - left), height: Math.max(0, bottom - top), isNormalized: true };
}

// Inverse of PDFium's displayed-bitmap-to-PDF transform, including the CropBox origin and page rotation.
export function rasterPoint(p:CodablePoint,w:number,h:number,matrix?:readonly number[]):CodablePoint{
  if(matrix?.length===6){const [a,b,c,d,e,f]=matrix,det=a*d-b*c;
    if(Number.isFinite(det)&&Math.abs(det)>1e-9){const x=p.x-e,y=p.y-f;return {x:(d*x-c*y)/det,y:(a*y-b*x)/det};}}
  return {x:p.x/w,y:1-p.y/h};
}
export function pageRect(r: CodableRect, w: number, h: number,matrix?:readonly number[]): CodableRect {
  if (r.isNormalized || (r.isNormalized === undefined && Math.max(r.x, r.y, r.width, r.height) <= 1)) return r;
  const pts=[{x:r.x,y:r.y},{x:r.x+r.width,y:r.y},{x:r.x+r.width,y:r.y+r.height},{x:r.x,y:r.y+r.height}].map(p=>rasterPoint(p,w,h,matrix));
  const xs=pts.map(p=>p.x),ys=pts.map(p=>p.y),x=Math.min(...xs),y=Math.min(...ys);return {x,y,width:Math.max(...xs)-x,height:Math.max(...ys)-y,isNormalized:true};
}
export function selectionIn(surface: HTMLElement) {
  const selection = window.getSelection();
  if (!selection?.rangeCount || selection.isCollapsed) return null;
  const range = selection.getRangeAt(0);
  if (!surface.contains(range.startContainer) || !surface.contains(range.endContainer)) return null;
  const rects = rangeGeometry(surface,range);
  const text = selection.toString().trim();
  return text && rects.length ? { text, rects, textGeometryAnchor:captureQuoteStart(surface,range) } : null;
}
export function cropPage(img: HTMLImageElement, rect: CodableRect, outline?: CodablePoint[]) {
  const width = rect.width * img.naturalWidth, height = rect.height * img.naturalHeight;
  const scale = Math.min(1, 2048 / Math.max(width, height));
  const canvas = document.createElement("canvas");
  canvas.width = Math.max(1, Math.round(width * scale));
  canvas.height = Math.max(1, Math.round(height * scale));
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("图像画布不可用");
  if (outline?.length) {
    ctx.beginPath();
    outline.forEach((p,i) => {
      const x = (p.x - rect.x) / rect.width * canvas.width, y = (p.y - rect.y) / rect.height * canvas.height;
      if (i === 0) ctx.moveTo(x,y); else ctx.lineTo(x,y);
    });
    ctx.closePath(); ctx.clip();
  }
  ctx.drawImage(img, rect.x * img.naturalWidth, rect.y * img.naturalHeight, width, height, 0, 0, canvas.width, canvas.height);
  return canvas.toDataURL("image/png").split(",")[1];
}

function rangeGeometry(surface:HTMLElement,range:Range){
  const box=surface.getBoundingClientRect(),rects:CodableRect[]=[];
  if(!box.width||!box.height)return rects;
  const walker=document.createTreeWalker(surface,NodeFilter.SHOW_TEXT);
  while(walker.nextNode()){
    const node=walker.currentNode as Text;
    if(!node.data.trim() || !range.intersectsNode(node) || node.parentElement?.closest("button,svg,annotation"))continue;
    const fragment=document.createRange();fragment.selectNodeContents(node);
    if(node===range.startContainer)fragment.setStart(node,range.startOffset);
    if(node===range.endContainer)fragment.setEnd(node,range.endOffset);
    for(const r of Array.from(fragment.getClientRects())){
      if(r.width<.25 || r.height<.25)continue;
      const p=bounds([atPointer(r.left,r.top,box),atPointer(r.right,r.bottom,box)]);
      const last=rects.at(-1);
      if(last && Math.abs(p.y-last.y)*box.height<1.2 && Math.abs(p.height-last.height)*box.height<1.5 &&
        p.x>=last.x && Math.abs(p.x-last.x-last.width)*box.width<2){
        last.width=p.x+p.width-last.x;
      }else rects.push(p);
    }
  }
  return rects;
}

// Remember the matched text offset while this excerpt is mounted. A later reflow
// can place another occurrence closer to its original coordinates.
const quoteOffsets=new WeakMap<object,number>();
export function projectQuotes(surface:HTMLElement, quotes:Pick<Excerpt,"id"|"text"|"rects"|"textGeometryAnchor">[]){
  const article=surface.querySelector<HTMLElement>("article,.ar-pdf-text");
  const result=new Map<string,CodableRect[]>();
  if(!article || !quotes.length)return result;
  const walker=document.createTreeWalker(article,NodeFilter.SHOW_TEXT);
  const segments:{node:Text;start:number;end:number;offsets:number[]}[]=[];
  let text="";
  while(walker.nextNode()){
    const node=walker.currentNode as Text;
    if(node.parentElement?.closest("annotation,svg"))continue;
    const start=text.length,offsets:number[]=[];
    for(let i=0;i<node.length;i++)if(!/\s/.test(node.data[i])){text+=node.data[i];offsets.push(i);}
    if(offsets.length)segments.push({node,start,end:text.length,offsets});
  }
  const box=surface.getBoundingClientRect();
  if(!box.width||!box.height)return result;
  for(const quote of quotes){
    const needle=quote.text.replace(/\s/g,"");
    if(!needle)continue;
    const marker=quoteStart(article,quote.textGeometryAnchor);
    const segment=marker&&segments.find(s=>s.node===marker.node);
    const character=marker&&segment?segment.offsets.indexOf(marker.offset):-1;
    const known=segment&&character>=0?segment.start+character:quoteOffsets.get(quote);
    const pinned=known!==undefined&&text.startsWith(needle,known)?known:undefined;
    const saved=quote.rects[0];
    let closest=Infinity,best:Range|undefined;
    for(let i=pinned??text.indexOf(needle);i>=0;i=text.indexOf(needle,i+needle.length)){
      const first=segments.find(s=>i>=s.start && i<s.end);
      const end=i+needle.length-1,last=segments.find(s=>end>=s.start && end<s.end);
      if(!first||!last)continue;
      const range=document.createRange();range.setStart(first.node,first.offsets[i-first.start]);range.setEnd(last.node,last.offsets[end-last.start]+1);
      const rect=range.getClientRects()[0];if(!rect)continue;
      // Facing pages share baselines. Compare both axes before committing a match.
      const distance=saved?Math.hypot(rect.left-box.left-saved.x*box.width,rect.top-box.top-saved.y*box.height):0;
      if(distance<closest){closest=distance;best=range;quoteOffsets.set(quote,i);}
      if(pinned!==undefined||distance<.5)break;
    }
    if(best){const rects=rangeGeometry(surface,best);if(rects.length)result.set(quote.id,rects);}
  }
  return result;
}

type TextBox=Pick<CodableRect,"x"|"y"|"width"|"height">;
type Slice={start:number;end:number;near:number;far:number};
interface RowFragment extends Slice {center:number;lineHeight:number;hasLineBox:boolean;vertical:boolean}
function axes(rect:TextBox,vertical:boolean):Slice {
  return vertical ? {start:rect.y,end:rect.y+rect.height,near:rect.x,far:rect.x+rect.width}
    : {start:rect.x,end:rect.x+rect.width,near:rect.y,far:rect.y+rect.height};
}
function usableBox(rect:TextBox|null|undefined):rect is TextBox {
  return !!rect && [rect.x,rect.y,rect.width,rect.height].every(Number.isFinite) && rect.width>0 && rect.height>0;
}

/** PDFKit stores both individual selection lines and paragraph envelopes. Word ink locates
 *  the selected characters; font layout sets line height even where adjoining lines overlap. */
export function pdfHighlightRuns(rectangles:CodableRect[],spans:PdfTextSpan[],w:number,h:number,matrix?:readonly number[],newSelection=false) {
  if(!spans.length)return rectangles;
  const output:CodableRect[]=[];
  const rotated=!!matrix && Math.abs(matrix[1])>Math.abs(matrix[0]);
  for(const stored of rectangles) {
    const selection=pageRect(stored,w,h,matrix);
    const pieces:RowFragment[]=[];
    for(const span of spans) {
      if(!usableBox(span))continue;
      const vertical=span.writingDirection ? span.writingDirection==="vertical" : rotated;
      const mask=axes(selection,vertical),ink=axes(span,vertical);
      const start=Math.max(mask.start,ink.start),end=Math.min(mask.end,ink.end);
      const inkHeight=ink.far-ink.near,center=(ink.far+ink.near)/2;
      const intersection=Math.min(mask.far,ink.far)-Math.max(mask.near,ink.near);
      if(end<=start || intersection<=0 || (center<mask.near || center>mask.far) && intersection<inkHeight*.5)continue;
      const lineBox=span.lineBounds,hasLineBox=usableBox(lineBox);
      const layout=hasLineBox ? axes(lineBox,vertical) : ink;
      pieces.push({start,end,near:layout.near,far:layout.far,center:(layout.far+layout.near)/2,lineHeight:layout.far-layout.near,hasLineBox,vertical});
    }
    if(!pieces.length){output.push(selection);continue;}
    // Group by the centres of the line boxes. Intersecting font boxes can belong to different baselines.
    pieces.sort((a,b)=>Number(a.vertical)-Number(b.vertical) || a.center-b.center || a.start-b.start);
    const rows:RowFragment[][]=[];
    for(const piece of pieces) {
      const row=rows.at(-1),first=row?.[0];
      if(row && first && first.vertical===piece.vertical && Math.abs(piece.center-first.center)<Math.min(piece.lineHeight,first.lineHeight)*.55)row.push(piece);
      else rows.push([piece]);
    }
    for(const row of rows) {
      const vertical=row[0].vertical,mask=axes(selection,vertical);
      const tolerance=2/Math.max(1,vertical?w:h); // PDFKit admits line bounds within two page points of a stored selection.
      row.sort((a,b)=>a.start-b.start);
      const gap=Math.max(.006,2/Math.max(1,vertical?h:w));
      let chunk={...row[0]};
      function emit() {
        const keepLine=(!newSelection || !chunk.hasLineBox) && rows.length===1
          && mask.far-mask.near<=chunk.far-chunk.near+2*tolerance;
        const near=keepLine?mask.near:Math.max(0,chunk.near,newSelection?0:mask.near-tolerance);
        const far=keepLine?mask.far:Math.min(1,chunk.far,newSelection?1:mask.far+tolerance);
        if(far<=near)return;
        output.push(vertical ? {x:near,y:chunk.start,width:far-near,height:chunk.end-chunk.start,isNormalized:true}
          : {x:chunk.start,y:near,width:chunk.end-chunk.start,height:far-near,isNormalized:true});
      }
      for(const other of row.slice(1)) {
        if(other.start>chunk.end+gap){emit();chunk={...other};}
        else {
          chunk.end=Math.max(chunk.end,other.end);
          chunk.near=Math.min(chunk.near,other.near);chunk.far=Math.max(chunk.far,other.far);
          chunk.hasLineBox ||= other.hasLineBox;
        }
      }
      emit();
    }
  }
  return output;
}
