import type { CSSProperties } from "react";
import { readerIconLineWidth } from "./readerIconMetrics";

export type ReaderGlyphKind = "hand" | "pen" | "highlighter" | "eraser" | "lasso" | "sidebar"
  | "undo" | "redo" | "documentList" | "compare" | "notebook" | "plus" | "close" | "search" | "contents" | "grid" | "bookmark" | "outline"
  | "documentSearch" | "pageFinder" | "appearance" | "immersive" | "research" | "gear" | "home"
  | "jumpSource" | "cloze" | "copy" | "recallMask" | "addChild" | "addSibling" | "childMap" | "focus" | "crossLink" | "trash"
  | "singleDocument" | "mindMapTree" | "comment" | "ocr" | "command"
  | "ellipsis" | "folder" | "importDoc" | "play" | "check" | "filter"
  | "splitLeftMapRightDoc" | "splitLeftDocRightMap" | "splitTopDocBottomMap" | "splitTopMapBottomDoc";

/**
 * ReaderIcons.swift and WorkspaceDesignPrimitives.swift use normalized Canvas
 * coordinates. Keep those coordinates here so tool artwork shares one geometry
 * on WebKit and WebView2; strokes remain in logical points at every icon size.
 */
export function ReaderGlyph({ kind, size = 18.5 }: { kind: ReaderGlyphKind; size?: number }) {
  const line = (width: number) => width * 100 / size;
  const width = readerIconLineWidth(size);
  const style: CSSProperties = { width: size, height: size, strokeWidth: line(width), flex: "none" };
  const bubbleRadius = Math.max(220 / size, 14.5);
  return <svg viewBox="0 0 100 100" width={size} height={size} fill="none" stroke="currentColor"
    strokeLinecap="round" strokeLinejoin="round" style={style} data-reader-glyph={kind}
    aria-hidden="true" focusable="false">
    {kind === "hand" && <path d="M30 56V26 M44 50V16 M58 50V20 M72 56V30V68 Q72 86 50 86 Q28 86 24 66 L18 52"/>}
    {kind === "pen" && <>
      <path d="M14 86L24 50L36 44L56 64L50 76Z M36 44L66 14Q83 17 86 34L56 64 M42 38L62 58"/>
      <circle cx="34" cy="66" r={Math.max(1.15 * 100 / size, 6.2)} fill="currentColor" stroke="none"/>
      <path d="M14 86L34 66" strokeWidth={line(Math.max(1.05, width * .8))}/>
    </>}
    {kind === "highlighter" && <>
      <path d="M32 44L64 12L86 34L54 66Z M39 37L61 59 M35 47L16 68L27 81L51 63"/>
      <path d="M16 88H64" strokeWidth={line(width * 1.06)}/>
    </>}
    {kind === "eraser" && <>
      <g transform="translate(48 47) rotate(45)">
        <rect x="-19" y="-33" width="38" height="34.32" rx={2.2 * 100 / size} fill="currentColor" opacity=".22" stroke="none"/>
        <rect x="-19" y="-33" width="38" height="66" rx={Math.max(2.2 * 100 / size, 13)}/>
        <path d="M-19 1.32H19"/>
      </g>
      <path d="M38 86H86"/>
    </>}
    {kind === "lasso" && <g strokeWidth={line(Math.max(.85, width * .72))}>
      <ellipse cx="50" cy="43" rx="39" ry="20" transform="rotate(-16 50 43)"/>
      <ellipse cx="29.5" cy="66" rx="8.5" ry="7"/>
      <path d="M32 68Q33 78 25 87"/>
    </g>}
    {kind === "sidebar" && <>
      <rect x="10" y="16" width="80" height="68" rx={Math.max(2.2 * 100 / size, 14)}/>
      <path d={`M35.6 ${16 + .4 * 100 / size}V${84 - .4 * 100 / size}`} strokeWidth={line(Math.max(1.15, width * .9))}/>
      <path d="M17.6 33H28 M17.6 43.2H28 M17.6 53.4H28" opacity=".66" strokeWidth={line(Math.max(.85, width * .62))}/>
    </>}
    {kind === "undo" && <path d="M42 20L20 38L42 56 M22 38H58A22 22 0 0 1 58 82H34"/>}
    {kind === "redo" && <path d="M58 20L80 38L58 56 M78 38H42A22 22 0 0 0 42 82H66"/>}
    {kind === "documentList" && <path d="M50 18L78 44.444444H22Z M22 55.555556H78L50 82Z" fill="currentColor" stroke="none"/>}
    {kind === "compare" && <><rect x="8" y="20" width="84" height="60" rx="7"/><path d="M50 20V80"/></>}
    {kind === "notebook" && <><path d="M75 12H29Q20 12 20 22V80Q20 88 29 88H77 M25 73H77V12 M24 73Q16 80 25 88 M29 77H69"/><path d="M77 79V88"/></>}
    {kind === "plus" && <path d="M50 18V82 M18 50H82"/>}
    {kind === "filter" && <path d="M13 17H87L58 50V74L42 84V50Z"/>}
    {kind === "close" && <path d="M24 24L76 76 M76 24L24 76"/>}
    {kind === "search" && <><circle cx="43" cy="43" r="30"/><path d="M64.6 64.6L87 87" strokeWidth={line(width * 1.12)}/></>}
    {kind === "contents" && <path d="M50 23Q30 12 10 20V80Q30 72 50 85Q70 72 90 80V20Q70 12 50 23Z M50 23V85"/>}
    {kind === "grid" && <g strokeWidth={line(Math.max(.85,width*.78))} strokeLinejoin="miter">
      {[0,1,2].flatMap(row=>[0,1,2].map(col=><rect key={row*3+col} x={12.5+col*28} y={12.5+row*28} width="19" height="19"/>))}
    </g>}
    {kind === "bookmark" && <path d={`M24 ${14+200/size}Q24 14 ${24+200/size} 14H${76-200/size}Q76 14 76 ${14+200/size}V86L50 66L24 86Z`}/>}
    {kind === "documentSearch" && <><path d="M65 52V14Q65 8 59 8H20Q14 8 14 14V79Q14 85 20 85H40 M25 25H54 M25 39H54 M25 53H54"/><circle cx="60" cy="73" r="17"/><path d="M73 85L88 98"/></>}
    {kind === "pageFinder" && <><rect x="16" y="11" width="68" height="78" rx={Math.max(200/size,13)}/><path d="M52 11V46L61 38L70 46V11" strokeWidth={line(Math.max(1.05,width*.88))}/><path d="M29 69H70" strokeWidth={line(Math.max(1.05,width*.86))}/></>}
    {kind === "appearance" && <><path d="M14 32H86 M14 68H86"/><circle cx="34" cy="32" r={Math.max(210/size,13)} fill="currentColor" stroke="none"/><circle cx="66" cy="68" r={Math.max(210/size,13)} fill="currentColor" stroke="none"/></>}
    {kind === "immersive" && <path d="M16 16L42 42 M22 42H42V22 M84 84L58 58 M78 58H58V78"/>}
    {kind === "home" && <path d="M12 48L50 16L88 48 M24 42V84H76V42"/>}
    {kind === "research" && <><rect x="10" y="15" width="80" height="70" rx={Math.max(220/size,14)}/><path d={`M50 ${15+40/size}V${85-40/size}`} strokeWidth={line(Math.max(1.18,width*.88))}/><circle cx="64" cy="50" r={Math.max(125/size,7.2)} fill="currentColor" stroke="none"/><path d="M64 50L78.8 37.4 M64 50L78.8 62.6" strokeWidth={line(Math.max(1.12,width*.8))}/><path d="M20.4 39.5H39.6 M20.4 60.5H36.24" strokeWidth={line(Math.max(1.12,width*.8))} opacity=".84"/></>}
    {kind === "gear" && <g strokeWidth={line(width*.94)}><path d={Array.from({length:8},(_,tooth)=>[[.15,31.5],[.29,42.5],[.71,42.5],[.85,31.5]].map(([fraction,radius])=>{const angle=(tooth-.5+fraction)*Math.PI/4;return [50+radius*Math.cos(angle),50+radius*Math.sin(angle)];})).flat().map(([x,y],i)=>(i?"L":"M")+x+" "+y).join(" ")+"Z"}/><circle cx="50" cy="50" r="15.5"/></g>}
    {kind === "jumpSource" && <path d="M50 14H24Q14 14 14 24V78Q14 88 24 88H76Q86 88 86 78V50 M86 16L44 58V36 M44 58H66 M28 73H68"/>}
    {kind === "cloze" && <><path d="M31 20H14V80H31 M69 20H86V80H69"/>{[36,50,64].map(x=><circle key={x} cx={x} cy="50" r={Math.max(120/size,7.2)} fill="currentColor" stroke="none"/>)}</>}
    {kind === "copy" && <><rect x="30" y="30" width="54" height="56" rx={200/size}/><path d="M24 68H16V16H66V24"/></>}
    {kind === "recallMask" && <><path d="M10 50Q50 14 90 50Q50 86 10 50 M18 84L82 16"/><circle cx="50" cy="50" r="13.5"/></>}
    {kind === "addChild" && <><rect x="8" y="14" width="56" height="24" rx={210/size}/><rect x="44" y="56" width="48" height="28" rx={210/size}/><path d="M24 38V70H44 M59 70H77 M68 61V79"/></>}
    {kind === "addSibling" && <><rect x="16" y="12" width="68" height="26" rx={210/size}/><rect x="16" y="60" width="68" height="28" rx={210/size}/><path d="M50 38V60 M40 74H60 M50 64V84"/></>}
    {kind === "childMap" && <path d="M52 16H22Q12 16 12 26V78Q12 88 22 88H74Q84 88 84 78V48 M44 56L86 14H64 M86 14V36"/>}
    {kind === "focus" && <><circle cx="50" cy="50" r="32"/><path d="M50 5V28 M50 72V95 M5 50H28 M72 50H95"/><circle cx="50" cy="50" r={Math.max(120/size,7.5)} fill="currentColor" stroke="none"/></>}
    {kind === "crossLink" && <><circle cx="20" cy="76" r={Math.max(180/size,11.5)}/><circle cx="80" cy="24" r={Math.max(180/size,11.5)}/><path d={`M${20+Math.max(180/size,11.5)} ${76-50/size}C58 78 42 22 ${80-Math.max(180/size,11.5)} ${24+50/size}`}/></>}
    {kind === "trash" && <><path d="M15 24H85 M38 24V15Q38 11.5 43 11.5H57Q62 11.5 62 15V24 M23 25L27.5 80Q28 88 36 88H64Q72 88 72.5 80L77 25"/><path d="M42 39L43 73 M58 39L57 73" strokeWidth={line(Math.max(1.05,width*.85))}/></>}
    {kind === "singleDocument" && <path d="M20 12H58L80 34V88H20Z M58 12V34H80"/>}
    {kind === "mindMapTree" && <>
      <path d="M37 50C50 50 48 22 62 22 M37 50H62 M37 50C50 50 48 78 62 78" strokeWidth={line(width * .92)}/>
      <rect x="8" y="36" width="29" height="28" rx="11.76"/>
      {[12, 40, 68].map(y => <rect key={y} x="62" y={y} width="30" height="20" rx="9"/>)}
    </>}
    {kind === "comment" && <path d={`M${12 + bubbleRadius} 16H${88 - bubbleRadius}Q88 16 88 ${16 + bubbleRadius}V${72 - bubbleRadius}Q88 72 ${88 - bubbleRadius} 72H44L25 88L27 72H${12 + bubbleRadius}Q12 72 12 ${72 - bubbleRadius}V${16 + bubbleRadius}Q12 16 ${12 + bubbleRadius} 16Z M28 37H72 M28 53H58`}/>}
    {kind === "ocr" && <path d="M12 32V12H32 M68 12H88V32 M12 68V88H32 M68 88H88V68 M34 70L50 30L66 70 M39 56H61"/>}
    {kind === "command" && <>
      <rect x="34" y="34" width="32" height="32"/>
      {[23, 77].flatMap(x => [23, 77].map(y => <circle key={x + ":" + y} cx={x} cy={y} r="11"/>))}
    </>}
    {kind === "outline" && <>
      <circle cx="14" cy="23" r={Math.max(130/size,8.6)} fill="currentColor" stroke="none"/>
      <circle cx="30" cy="50" r={Math.max(130/size,7.8)} fill="currentColor" stroke="none"/>
      <circle cx="30" cy="77" r={Math.max(130/size,7.8)} fill="currentColor" stroke="none"/>
      <path d="M30 23H89 M46 50H89 M46 77H89"/>
    </>}
    {kind === "ellipsis" && <>
      <circle cx="22" cy="50" r={Math.max(130/size, 7.6)} fill="currentColor" stroke="none"/>
      <circle cx="50" cy="50" r={Math.max(130/size, 7.6)} fill="currentColor" stroke="none"/>
      <circle cx="78" cy="50" r={Math.max(130/size, 7.6)} fill="currentColor" stroke="none"/>
    </>}
    {kind === "folder" && <path d="M12 28C12 22 16 18 22 18H39L48 28H78C84 28 88 32 88 38V74C88 80 84 84 78 84H22C16 84 12 80 12 74Z"/>}
    {kind === "importDoc" && <path d="M50 18V66 M32 48L50 66L68 48 M18 72V78C18 82 21 85 25 85H75C79 85 82 82 82 78V72"/>}
    {kind === "play" && <path d="M29 21L79 50L29 79Z" fill="currentColor" stroke="currentColor" strokeLinejoin="round"/>}
    {kind === "check" && <path d="M22 52L42 72L78 30"/>}
    {(kind === "splitLeftMapRightDoc" || kind === "splitLeftDocRightMap" || kind === "splitTopDocBottomMap" || kind === "splitTopMapBottomDoc") && (() => {
      const vertical = kind === "splitLeftMapRightDoc" || kind === "splitLeftDocRightMap";
      const mapFirst = kind === "splitLeftMapRightDoc" || kind === "splitTopMapBottomDoc";
      const first = vertical ? { x: 10, y: 15, w: 40, h: 70 } : { x: 10, y: 15, w: 80, h: 35 };
      const second = vertical ? { x: 50, y: 15, w: 40, h: 70 } : { x: 10, y: 50, w: 80, h: 35 };
      const mapR = mapFirst ? first : second;
      const docR = mapFirst ? second : first;
      const mapCx = mapR.x + mapR.w / 2, mapCy = mapR.y + mapR.h / 2;
      const rootX = mapCx - mapR.w * 0.15, rootY = mapCy;
      const docCx = docR.x + docR.w / 2, docCy = docR.y + docR.h / 2;
      const dx = docR.w * 0.24, dy = docR.h * 0.15;
      const dotR = Math.max(125 / size, 7.2);
      const innerSw = line(Math.max(1.12, width * 0.8));
      return <>
        <rect x="10" y="15" width="80" height="70" rx={Math.max(220 / size, 14)}/>
        {vertical
          ? <path d={`M50 ${15 + 40 / size}V${85 - 40 / size}`} strokeWidth={line(Math.max(1.18, width * 0.88))}/>
          : <path d={`M${10 + 40 / size} 50H${90 - 40 / size}`} strokeWidth={line(Math.max(1.18, width * 0.88))}/>}
        <circle cx={rootX} cy={rootY} r={dotR} fill="currentColor" stroke="none"/>
        <path d={`M${rootX} ${rootY}L${mapCx + mapR.w * 0.22} ${mapCy - mapR.h * 0.18} M${rootX} ${rootY}L${mapCx + mapR.w * 0.22} ${mapCy + mapR.h * 0.18}`} strokeWidth={innerSw}/>
        <path d={`M${docCx - dx} ${docCy - dy}H${docCx + dx} M${docCx - dx} ${docCy + dy}H${docCx + dx * 0.65}`} strokeWidth={innerSw} opacity=".84"/>
      </>;
    })()}
  </svg>;
}
