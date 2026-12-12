import type { ReaderTextGeometryAnchor } from "../../types/aexus";

export interface Span {node:Text;start:number;end:number;from:number}
export interface TextIndex {text:string;spans:Span[];digest:string}

// Resume, ink and selected text share the same chapter-relative UTF-16 positions.
export const sources=new WeakMap<HTMLElement,TextIndex>();

export function captureQuoteStart(surface:HTMLElement,range:Range):ReaderTextGeometryAnchor|undefined {
  const article=surface.querySelector<HTMLElement>(".ar-epub-article");
  const source=article&&sources.get(article);
  if(!source?.digest)return;
  const start=range.startContainer;
  const first=source.spans.findIndex(span=>span.node===start);
  for(let i=Math.max(first,0);i<source.spans.length;i++){
    const span=source.spans[i];
    if(!range.intersectsNode(span.node))continue;
    const from=span.node===start?Math.max(span.from,range.startOffset):span.from;
    const end=span.from+span.end-span.start;
    if(from>=end)continue;
    const leading=span.node.data.slice(from,end).search(/\S/);
    if(leading<0)continue;
    return {schemaVersion:1,sectionIndex:Number(surface.dataset.pageIndex),utf16Length:source.text.length,
      sourceTextDigest:source.digest,rectCorners:[],
      points:[{utf16Offset:span.start+from+leading-span.from,dxInLineHeights:0,dyInLineHeights:0}]};
  }
}

export function quoteStart(article:HTMLElement,anchor?:ReaderTextGeometryAnchor|null){
  const source=sources.get(article);
  if(!source||anchor?.schemaVersion!==1||anchor.utf16Length!==source.text.length||
    anchor.sectionIndex!==Number(article.closest<HTMLElement>("[data-page-index]")?.dataset.pageIndex)||
    (source.digest&&anchor.sourceTextDigest!==source.digest))return;
  const offset=anchor.points?.[0]?.utf16Offset;
  const span=source.spans.find(s=>s.start<=offset&&offset<s.end);
  if(span)return {node:span.node,offset:span.from+offset-span.start};
}
