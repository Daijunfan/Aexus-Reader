import { useId } from "react";
import { ReaderGlyph, type ReaderGlyphKind } from "../common/ReaderGlyph";
import { readerIconLineWidth } from "../common/readerIconMetrics";

export type StudyCardGlyphKind=ReaderGlyphKind|"chevronDown"|"ellipsis"|"refresh"|"play"|"addReview"|"setTitle";

/** ReaderIcons.swift paths used by the rich card's native controls. */
export function StudyCardGlyph({kind,size=12,lineWidth}:{kind:StudyCardGlyphKind;size?:number;lineWidth?:number}) {
  const id=useId(),width=readerIconLineWidth(size,lineWidth),stroke=width*100/size;
  const base={viewBox:"0 0 100 100",width:size,height:size,fill:"none",stroke:"currentColor",
    strokeWidth:stroke,strokeLinecap:"round" as const,strokeLinejoin:"round" as const,
    style:{width:size,height:size,flex:"none"},"aria-hidden":true as const,focusable:false};
  switch(kind) {
    case "chevronDown": return <svg {...base}><path d="M20 36L50 68L80 36"/></svg>;
    case "close": return <svg {...base}><path d="M23 23L77 77M77 23L23 77"/></svg>;
    case "ellipsis": return <svg {...base}>{[23,50,77].map(x=><circle key={x} cx={x} cy="50" r={Math.max(125/size,8.2)} fill="currentColor" stroke="none"/>)}</svg>;
    case "setTitle": return <svg {...base}><path d="M22 22H78M50 22V80"/></svg>;
    case "play": return <svg {...base}><path d="M28 18L80 50L28 82Z"/></svg>;
    case "refresh": {
      const end=320*Math.PI/180,tip={x:50+Math.cos(end)*34,y:50+Math.sin(end)*34};
      const tx=-Math.sin(end),ty=Math.cos(end),nx=Math.cos(end),ny=Math.sin(end),wing=Math.max(240/size,18);
      const arc=Array.from({length:29},(_,i)=>{
        const angle=(45+275*i/28)*Math.PI/180;
        return (i?"L":"M")+(50+Math.cos(angle)*34)+" "+(50+Math.sin(angle)*34);
      }).join("");
      const arrow="M"+(tip.x-wing*(.78*tx-.62*nx))+" "+(tip.y-wing*(.78*ty-.62*ny))+
        "L"+tip.x+" "+tip.y+"L"+(tip.x-wing*(.78*tx+.62*nx))+" "+(tip.y-wing*(.78*ty+.62*ny));
      return <svg {...base}><path d={arc}/><path d={arrow}/></svg>;
    }
    case "addReview": {
      const radius=Math.max(180/size,12),halo=20.5+stroke*.9,inset=stroke*.58,badgeStroke=Math.max(1.12,width*.88)*100/size;
      return <svg {...base}>
        <defs>
          <mask id={id+"-cards"} maskUnits="userSpaceOnUse" x="-40" y="-40" width="180" height="180">
            <rect x="-40" y="-40" width="180" height="180" fill="white" stroke="none"/>
            <circle cx="73.5" cy="72.5" r={halo} fill="black" stroke="none"/>
          </mask>
          <mask id={id+"-back"} maskUnits="userSpaceOnUse" x="-40" y="-40" width="180" height="180">
            <rect x="-40" y="-40" width="180" height="180" fill="white" stroke="none"/>
            <rect x={8-inset} y={23-inset} width={65+inset*2} height={52+inset*2} rx={radius+40/size} fill="black" stroke="none"/>
          </mask>
        </defs>
        <g mask={"url(#"+id+"-cards)"}>
          <rect x="22" y="10" width="63" height="47" rx={radius} strokeWidth={stroke*.9} mask={"url(#"+id+"-back)"}/>
          <rect x="8" y="23" width="65" height="52" rx={radius}/>
          <path d="M21.65 40.68H58.7" strokeWidth={Math.max(1,width*.8)*100/size}/>
        </g>
        <circle cx="73.5" cy="72.5" r="20.5" strokeWidth={badgeStroke}/>
        <path d="M63.66 72.5H83.34M73.5 62.66V82.34" strokeWidth={badgeStroke}/>
      </svg>;
    }
    default: return <ReaderGlyph kind={kind} size={size}/>;
  }
}
