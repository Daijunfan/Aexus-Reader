import { MousePointer2, SquarePen } from "lucide-react";

type Glyph = "mousePointer" | "marqueeSelect" | "pageNote" | "crossLink" | "automaticExcerpt" | "chevronDown" | "visionOCR";

// ReaderIcons.swift uses these 29 points, not a circular SVG arc.
const refresh = Array.from({length:29},(_,i) => {
  const angle=(45+275*i/28)*Math.PI/180;
  return `${i?"L":"M"}${9.25+6.29*Math.cos(angle)} ${9.25+6.29*Math.sin(angle)}`;
}).join(" ");
const end=320*Math.PI/180, nx=Math.cos(end), ny=Math.sin(end);
const tipX=9.25+6.29*nx, tipY=9.25+6.29*ny;
const wing=(side:number) => `${tipX-3.33*(-.78*ny+side*.62*nx)} ${tipY-3.33*(.78*nx+side*.62*ny)}`;
const refreshArrow=`M${wing(-1)} L${tipX} ${tipY} L${wing(1)}`;
const gearProfile=[[.15,2.835],[.29,3.825],[.71,3.825],[.85,2.835]] as const;
const gear=Array.from({length:8},(_,tooth) => gearProfile.map(([fraction,radius]) => {
  const angle=(tooth-.5+fraction)*Math.PI/4;
  return `${4.5+radius*Math.cos(angle)} ${4.5+radius*Math.sin(angle)}`;
})).flat().map((point,i)=>`${i?"L":"M"}${point}`).join(" ")+" Z";

export function StudyReaderGlyph({kind,size:requestedSize}:{kind:Glyph;size?:number}) {
  const nativeSize=kind==="crossLink"?17:kind==="chevronDown"?9.5:18.5;
  const size=requestedSize??nativeSize;
  // The native SF symbol is regular; its outline is unavailable in the source.
  // SquarePen is a portable approximation, never the unrelated extendMargin arrow.
  if(kind==="mousePointer") return <MousePointer2 size={size} data-study-glyph={kind} aria-hidden="true" focusable="false"
    style={{width:size,height:size,strokeWidth:1.5*24/size}}/>;
  if(kind==="pageNote") return <SquarePen size={size} data-study-glyph={kind} aria-hidden="true" focusable="false"
    style={{width:size,height:size,strokeWidth:1.5*24/size}}/>;
  return <svg width={size} height={size} viewBox={`0 0 ${nativeSize} ${nativeSize}`} data-study-glyph={kind}
    aria-hidden="true" focusable="false" fill="none" stroke="currentColor" strokeLinecap="round" strokeLinejoin="round"
    style={{width:size,height:size,strokeWidth:kind==="chevronDown"?1.3375:1.5}}>
    {kind==="marqueeSelect" && <>
      <path d="M4.5325 2.96H13.9675 M4.5325 15.54H13.9675 M2.59 4.9025V13.5975 M15.91 4.9025V13.5975" strokeWidth={1.08} strokeLinecap="butt"/>
      <g fill="currentColor" stroke="none">
        <rect x={1.295} y={1.665} width={2.59} height={2.59}/><rect x={14.615} y={1.665} width={2.59} height={2.59}/>
        <rect x={1.295} y={14.245} width={2.59} height={2.59}/><rect x={14.615} y={14.245} width={2.59} height={2.59}/>
      </g>
    </>}
    {kind==="crossLink" && <>
      <circle cx={3.4} cy={12.92} r={1.955}/><circle cx={13.6} cy={4.08} r={1.955}/>
      <path d="M5.355 12.42C9.86 13.26 7.14 3.74 11.645 4.58"/>
    </>}
    {kind==="automaticExcerpt" && <>
      <path d={refresh}/><path d={refreshArrow}/>
      <g transform="translate(4.75 4.75)" strokeWidth={1.222}>
        <path d={gear}/><circle cx={4.5} cy={4.5} r={1.395}/>
      </g>
    </>}
    {kind==="chevronDown" && <path d="M1.9 3.42L4.75 6.46L7.6 3.42"/>}
    {kind==="visionOCR" && <path d="M2.22 5.92V2.22H5.92 M12.58 2.22H16.28V5.92 M2.22 12.58V16.28H5.92 M12.58 16.28H16.28V12.58 M6.29 12.95L9.25 5.55L12.21 12.95 M7.215 10.36H11.285"/>}
  </svg>;
}
