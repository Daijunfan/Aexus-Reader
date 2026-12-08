import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { CSSProperties, PointerEvent as Pointer, ReactNode } from "react";
import "./EpubPagination.css";
import { useEpubInkGeometry } from "./epubInkGeometry";
import { useEpubColumns } from "./epubPagination";
import { readerHighlight } from "./readerHighlight";
import { usePdfPageContent } from "./usePdfPageContent";
import { pdfPageSource, type PdfSelectionLines } from "./pdfSelectionLines";
import { useText } from "../../store/i18n";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { HIGHLIGHT_PALETTE } from "../../types/aexus";
import type { AexusDocument, CodablePoint, CodableRect, Excerpt, PageAnnotation, PdfExtendedNote, PdfRenderedTile, PdfTextSpan, ReaderToolMode, ThemePreset } from "../../types/aexus";
import { atPointer, bounds, cropPage, pageRect, rasterPoint, pdfHighlightRuns, projectQuotes, selectionIn } from "./pageGeometry";

export interface ExcerptDraft {
  page: number;
  text: string;
  rects: CodableRect[];
  kind: Excerpt["kind"];
  imagePngBase64?: string;
  mediaRange?: { startMs: number; endMs: number };
}
type Point = CodablePoint;
type Gesture = { id: number; tool: ReaderToolMode; points: Point[]; client: Point; scroll: Point };
interface PageProps {
  selectionLines:PdfSelectionLines;
  estimatedPdfAspect?:number;
  activePdfPage?:boolean;
  epubSpread?:boolean;contentGeneration?:number; doc: AexusDocument; index: number; study: string; tool: ReaderToolMode; color: number; penWidth: number;
  annotations: PageAnnotation[]; excerpts: Excerpt[]; activeExcerpt?: string; layerId?: string;
  notes: PdfExtendedNote[]; onEditNote:(note:PdfExtendedNote)=>void;
  onPick: (item: Excerpt) => void; onDraft: (draft: ExcerptDraft) => void;
  onTextbox: (value:PageAnnotation)=>void; onInk: (value: PageAnnotation) => void; onErase: (id: string) => void;
  onNote: (page: number, anchorY: number,anchorX:number) => void;
  onError: (error: unknown) => void;
  onRatio?: (heightOverWidth: number, widthPt:number,heightPt:number,matrix?:readonly number[]) => void; jumpRect?:CodableRect; jumpKey?:number;jumpColor?:number; imageUrl?: string; children?: ReactNode;
}
function tileAffine(tile:PdfRenderedTile|null):readonly number[]|undefined{
  const matrix=tile&&"displayToPage" in tile?tile.displayToPage:null;
  return Array.isArray(matrix)&&matrix.length===6&&matrix.every(n=>typeof n==="number"&&Number.isFinite(n))?matrix:undefined;
}
const palette = (index: number) => HIGHLIGHT_PALETTE[index] ?? HIGHLIGHT_PALETTE[0];
const position = (r: CodableRect): CSSProperties => ({
  left: r.x * 100 + "%", top: r.y * 100 + "%", width: r.width * 100 + "%", height: r.height * 100 + "%"
});
const pointString = (points: Point[]) => points.map(p => p.x * 1000 + "," + p.y * 1000).join(" ");
function Ink({ a, w, h, scale, theme,matrix }: {matrix?:readonly number[]; a: PageAnnotation; w:number; h:number; scale:number; theme:ThemePreset }) {
  const r = pageRect(a.rect, w, h,matrix);
  const points = a.rect.isNormalized === false ?
    a.points.map(p=>rasterPoint(p,w,h,matrix)) : a.points;
  const highlight=a.kind==="highlighterStroke";
  const color=highlight?readerHighlight(a.colorIndex,theme):palette(a.colorIndex).cardHeader;
  const props = { stroke: color, strokeWidth: (a.lineWidth || 2)*scale, opacity: highlight?Math.max(.25,Math.min(1,a.opacity/.36)):a.opacity, fill: "none",
    style:{mixBlendMode:highlight?(theme==="darkBlack"||theme==="softGray"?"screen":"multiply"):"normal"} as CSSProperties,
    strokeLinecap: (highlight?"butt":"round") as "butt"|"round", strokeLinejoin: "round" as const, vectorEffect:"non-scaling-stroke" };
  if (a.kind === "textbox") return <foreignObject x={r.x*1000} y={r.y*1000} width={r.width*1000} height={r.height*1000}><div style={{color}}>{a.textContent}</div></foreignObject>;
  if (a.kind === "rect") return <rect {...props} x={r.x*1000} y={r.y*1000} width={r.width*1000} height={r.height*1000}/>;
  if (a.kind === "ellipse") return <ellipse {...props} cx={(r.x+r.width/2)*1000} cy={(r.y+r.height/2)*1000} rx={r.width*500} ry={r.height*500}/>;
  if(a.kind==="arrow"&&points.length>=2){const key="arrow-"+a.id.replace(/[^\w-]/g,"");return <><defs><marker id={key} viewBox="0 0 10 10" refX="8" refY="5" markerWidth="4" markerHeight="4" orient="auto-start-reverse"><path d="M 0 0 L 10 5 L 0 10 Z" fill={color}/></marker></defs><polyline {...props} points={pointString(points)} markerEnd={"url(#"+key+")"}/></>;}
  return <polyline {...props} points={pointString(points)} />;
}
function nearestInk(items: PageAnnotation[], point: Point, box: DOMRect, w:number, h:number,matrix?:readonly number[]) {
  const dist = (a: Point,b:Point) => {
    const dx=(b.x-a.x)*box.width, dy=(b.y-a.y)*box.height;
    const px=(point.x-a.x)*box.width, py=(point.y-a.y)*box.height;
    const t=Math.max(0,Math.min(1,(dx*px+dy*py)/(dx*dx+dy*dy||1)));
    return Math.hypot(px-t*dx,py-t*dy);
  };
  return [...items].reverse().find(item => {
    const r=pageRect(item.rect,w,h,matrix);
    if (item.kind==="textbox") return point.x>=r.x && point.x<=r.x+r.width && point.y>=r.y && point.y<=r.y+r.height;
    if(item.kind==="rect"){const a={x:r.x,y:r.y},b={x:r.x+r.width,y:r.y},c={x:b.x,y:r.y+r.height},d={x:r.x,y:c.y};return [[a,b],[b,c],[c,d],[d,a]].some(([from,to])=>dist(from,to)<6+item.lineWidth/2);}
    if(item.kind==="ellipse"&&r.width>0&&r.height>0)return Math.abs(Math.hypot((point.x-r.x-r.width/2)/(r.width/2),(point.y-r.y-r.height/2)/(r.height/2))-1)*Math.min(r.width*box.width,r.height*box.height)/2<6+item.lineWidth/2;
    const pts=item.rect.isNormalized===false?item.points.map(p=>rasterPoint(p,w,h,matrix)):item.points;
    return pts.some((p,i)=>dist(p,pts[i+1]??p)<6+item.lineWidth/2);
  });
}
export function ReaderPage(props: PageProps) {
  const { doc,index,tool,onError } = props;
  const t=useText();
  const theme = useAexusStore(s=>s.theme);
  const fillStyle=useAexusStore(s=>s.settings["excerpt.fill-style"]??s.settings["reader.readerExcerptFillStyle"]??"borderAndFill");
  const recall=useAexusStore(s=>s.settings["excerpt.recall-mask"]==="true"),expand=useAexusStore(s=>s.settings["excerpt.auto-horizontal-expand"]==="true");
  const opacity=useAexusStore(s=>Number(s.settings["reader.stroke-opacity"])||.92),autoOcr=useAexusStore(s=>s.studySets.find(st=>st.id===props.study)?.autoOcr??false);
  const [revealed,setRevealed]=useState<Set<string>>(new Set());useEffect(()=>{setRevealed(new Set());},[recall,doc.id,index]);
  const annotationsVisible=useAexusStore(s=>(s.settings["reader.shows-annotations"]??s.settings["reader.shows_annotations"])!=="false");
  const paper = useRef<HTMLDivElement>(null), image = useRef<HTMLImageElement>(null);
  const flow=useEpubColumns(paper,Boolean(props.epubSpread),props.children);
  const gesture = useRef<Gesture | null>(null);
  const [preview,setPreview] = useState<Point[]>([]);
  const generation=props.contentGeneration??0;
  const geometry=useEpubInkGeometry(paper,doc.format==="epub",index,generation);
  const projectedInk=useMemo(()=>props.annotations.map(geometry.project).filter((mark):mark is PageAnnotation=>!!mark),[props.annotations,geometry.revision,doc.format,index]);
  function writeMark(value:PageAnnotation,text=false){try{const mark=geometry.capture(value);if(text)props.onTextbox(mark);else props.onInk(mark);}catch(e){onError(e instanceof Error&&e.message.startsWith("EPUB ")?t("此处尚无可定位的章节文字，请在正文排版完成后重试",e.message):e);}}
  const [decodeError,setDecodeError]=useState<{src:string|null;retry:number;message:string}|null>(null);
  const [retry,setRetry]=useState(0);
  const [size,setSize]=useState({w:0,h:0});
  // Materialized virtual PDFs carry their own durable copy of every page.
  const {sourceId,sourcePage}=pdfPageSource(doc,index);
  const isPdf = doc.format === "pdf", raster = isPdf || doc.format === "image";
  function measurePaper(){
    const el=paper.current;if(!el)return;
    const w=el.clientWidth,h=el.clientHeight;
    setSize(s=>s.w===w&&s.h===h?s:{w,h});
  }
  useLayoutEffect(()=>{
    const el=paper.current;if(!el)return;
    measurePaper();
    const observer=new ResizeObserver(measurePaper);
    observer.observe(el);window.addEventListener("resize",measurePaper);
    return()=>{observer.disconnect();window.removeEventListener("resize",measurePaper);};
  },[]);
  const {tile,tileGeneration,tileError,spans,textStatus,textGeneration,textError}=
    usePdfPageContent(doc,index,generation,retry,theme,Boolean(props.activePdfPage),size.w,paper,image,
      value=>props.onRatio?.(value.pageHeightPt/value.pageWidthPt,value.pageWidthPt,value.pageHeightPt,tileAffine(value)),onError);
  useLayoutEffect(()=>{measurePaper();},[tile,props.children]);
  useLayoutEffect(()=>{if(!isPdf && size.w>0 && size.h>0)props.onRatio?.(size.h/size.w,size.w,size.h);},[isPdf,size.w,size.h]);
  const displayToPage=tileAffine(tile);
  const w=tile?.pageWidthPt || size.w || 1, h=tile?.pageHeightPt || size.h || 1;
  const [quotes,setQuotes]=useState<Map<string,CodableRect[]>>(new Map());
  useLayoutEffect(()=>{
    if(!raster && paper.current)setQuotes(projectQuotes(paper.current,props.excerpts.filter(e=>e.kind==="text" && e.rects.length>0)));
  },[size.w,size.h,props.excerpts,raster,index]);
  function rectangles(ex:Excerpt){
    if(isPdf && ex.kind==="text")return props.selectionLines.byExcerpt?.get(ex.id) ?? pdfHighlightRuns(ex.rects,spans,w,h,displayToPage);
    return quotes.get(ex.id)??ex.rects;
  }
  const interaction:ReaderToolMode = doc.format==="image" && tool==="selectText"?"ocrBox":tool;
  const src=isPdf ? tile && "data:image/png;base64,"+tile.pngBase64 : props.imageUrl;
  const loadError=tileError||(decodeError&&decodeError.retry===retry&&decodeError.src===(src??null)?decodeError.message:"");
  function pickText() {
    if (tool!=="selectText" || !paper.current) return;
    const selected=selectionIn(paper.current);
    if (selected) {
      const rects=isPdf?pdfHighlightRuns(selected.rects,spans,w,h,displayToPage,true):selected.rects;
      props.onDraft({...selected,rects,page:index,kind:"text"});
    }
  }
  function start(e:Pointer<HTMLDivElement>) {
    if (e.button!==0 || !e.isPrimary || interaction==="selectText" || (e.target as HTMLElement).closest("button,a,input,textarea")) return;
    if (raster && !image.current?.naturalWidth) return;
    const box=e.currentTarget.getBoundingClientRect();
    const p=atPointer(e.clientX,e.clientY,box);
    if(tool==="textbox"){const hit=[...projectedInk].reverse().find(a=>{if(a.kind!=="textbox")return false;const r=pageRect(a.rect,w,h,displayToPage);return p.x>=r.x&&p.y>=r.y&&p.x<=r.x+r.width&&p.y<=r.y+r.height;});if(hit){props.onTextbox(props.annotations.find(a=>a.id===hit.id)??hit);return;}}
    if(tool==="extendNote"){props.onNote(index,p.y,p.x);return;}
    if(tool==="eraser"){
      const hit=nearestInk(projectedInk,p,box,w,h,displayToPage);
      if(hit) props.onErase(hit.id);
      return;
    }
    if(!raster && ["rectExcerpt","lassoExcerpt","ocrBox"].includes(tool)) return;
    const scroll=e.currentTarget.closest(".ar-reader-scroll");
    gesture.current={id:e.pointerId,tool:interaction,points:[p],client:{x:e.clientX,y:e.clientY},scroll:{x:scroll?.scrollLeft||0,y:scroll?.scrollTop||0}};
    e.currentTarget.setPointerCapture(e.pointerId); e.preventDefault();
    setPreview([p]);
  }
  function move(e:Pointer<HTMLDivElement>) {
    const g=gesture.current;
    if(!g || g.id!==e.pointerId) return;
    if(g.tool==="hand"){
      e.currentTarget.closest(".ar-reader-scroll")?.scrollTo(g.scroll.x+g.client.x-e.clientX,g.scroll.y+g.client.y-e.clientY);return;
    }
    const el=e.currentTarget.getBoundingClientRect(), point=atPointer(e.clientX,e.clientY,el);
    if(["rectExcerpt","ocrBox","shapeRect","shapeArrow","textbox"].includes(g.tool))g.points=[g.points[0],point];else g.points.push(point);
    setPreview(g.points.slice());
  }
  const life = useRef(true);
  useEffect(()=>{life.current=true;return()=>{life.current=false;};},[]);
  async function end(e:Pointer<HTMLDivElement>) {
    if(interaction==="selectText"){ pickText(); return; }
    const g=gesture.current;
    if(!g || g.id!==e.pointerId) return;
    gesture.current=null; setPreview([]);
    if(g.tool==="hand")return;
    const p=atPointer(e.clientX,e.clientY,e.currentTarget.getBoundingClientRect());
    const points=[...g.points,p];let rect=bounds(points);
    const base={id:crypto.randomUUID(),documentID:doc.id,studySetID:props.study,pageIndex:index,createdAt:Date.now(),colorIndex:props.color,lineWidth:props.penWidth,opacity,inkLayerID:props.layerId??null};
    if(g.tool==="shapeRect"||g.tool==="shapeArrow"){if(Math.hypot(rect.width*size.w,rect.height*size.h)>=8)writeMark({...base,kind:g.tool==="shapeRect"?"rect":"arrow",points:[g.points[0],p],rect});return;}
    if(g.tool==="textbox"){if(rect.width*size.w<24||rect.height*size.h<18)rect={x:g.points[0].x,y:Math.max(0,g.points[0].y-16/size.h),width:Math.min(1,168/size.w),height:Math.min(1,34/size.h),isNormalized:true};rect.x=Math.min(1-rect.width,rect.x);rect.y=Math.min(1-rect.height,rect.y);writeMark({...base,kind:"textbox",points:[],rect,textContent:""},true);return;}
    if(expand&&g.tool==="rectExcerpt"){const lines=spans.filter(s=>s.x<=rect.x+rect.width && s.x+s.width>=rect.x && s.y<=rect.y+rect.height && s.y+s.height>=rect.y);if(lines.length){const left=Math.min(rect.x,...lines.map(s=>s.x)),right=Math.max(rect.x+rect.width,...lines.map(s=>s.x+s.width));rect={...rect,x:left,width:right-left};}}
    if(g.tool==="pen"||g.tool==="highlighter"){
      writeMark({id:crypto.randomUUID(),documentID:doc.id,studySetID:props.study,pageIndex:index,createdAt:Date.now(),
        kind:g.tool==="pen"?"inkPen":"highlighterStroke",points,rect,colorIndex:props.color,lineWidth:props.penWidth,
        opacity:g.tool==="pen"?opacity:0.36,inkLayerID:props.layerId??null});
      return;
    }
    if(rect.width*size.w<3 || rect.height*size.h<3)return;
    try {
      if(g.tool==="ocrBox"||(autoOcr&&g.tool==="rectExcerpt")){
        const result=await api.runOcrOnRegion(sourceId,sourcePage,rect);
        if(!life.current)return;
        if(!result.text.trim())throw new Error(t("所选区域没有识别出文字","No text was found in this region"));
        props.onDraft({kind:"ocrText",rects:[rect],text:result.text,page:index});
      } else if(image.current) {
        const label=g.tool==="lassoExcerpt"?t("套索摘录","Lasso excerpt"):t("区域摘录","Region excerpt");
        const imagePngBase64=cropPage(image.current,rect,g.tool==="lassoExcerpt"?points:undefined);
        let text=label+" · "+doc.title+" · p."+(index+1);
        if(autoOcr&&g.tool==="lassoExcerpt"){const result=await api.runOcrOnRegion(sourceId,sourcePage,rect);if(!life.current)return;text=result.text.trim()||text;}
        props.onDraft({kind:g.tool==="lassoExcerpt"?"lassoImage":"rectImage",rects:[rect],text,page:index,imagePngBase64});
      }
    }catch(error){onError(error);}
  }
  const canvas=useRef<CanvasRenderingContext2D | null>(null);
  function textStyle(s:PdfTextSpan):CSSProperties {
    const rotated=!!displayToPage && Math.abs(displayToPage[1])>Math.abs(displayToPage[0]);
    const vertical=s.writingDirection?s.writingDirection==="vertical":rotated;
    const fontSize=Math.max(1,vertical?s.width*size.w:s.height*size.h);
    const advance=vertical?s.height*size.h:s.width*size.w;
    canvas.current ??= document.createElement("canvas").getContext("2d");
    if(canvas.current)canvas.current.font=fontSize+"px sans-serif";
    const scale=advance/Math.max(1,canvas.current?.measureText(s.text).width||advance);
    // The invisible selection text advances on the same axis as the displayed PDF row.
    const reversed=!!displayToPage && (vertical?(rotated?displayToPage[1]<0:displayToPage[3]>0)
      :(rotated?displayToPage[1]>0:displayToPage[0]<0));
    const angle=vertical?(reversed?-90:90):(reversed?180:0);
    const x=s.x+(angle===90||angle===180?s.width:0),y=s.y+(angle<0||angle===180?s.height:0);
    return {left:x*100+"%",top:y*100+"%",fontSize,height:fontSize,transform:"rotate("+angle+"deg) scaleX("+scale+")"};
  }
  return <div ref={paper} className={"ar-reader-page ar-tool-"+tool+(props.epubSpread?" ar-epub-flow":"")} data-epub-leaves={props.epubSpread?flow.leaves:undefined} data-page-index={index} data-pdf-primary={isPdf?Boolean(props.activePdfPage):undefined} data-selection-lines-state={isPdf?props.selectionLines.status:undefined} data-selection-lines-error={isPdf?props.selectionLines.error:undefined} data-recall-enabled={recall} data-shows-annotations={annotationsVisible} data-text-status={isPdf?textStatus:"ready"} data-text-error={isPdf&&textStatus==="error"?textError:undefined} data-display-to-page={isPdf?displayToPage?.join(","):undefined} data-paper-width={isPdf?tile?.pageWidthPt:undefined} data-tile-generation={tileGeneration} data-text-generation={textGeneration} data-tile-error={loadError||undefined}
    style={{aspectRatio:isPdf?(tile?tile.pageWidthPt+"/"+tile.pageHeightPt:props.estimatedPdfAspect?"1/"+props.estimatedPdfAspect:undefined):undefined}}
    onPointerDown={start} onPointerMove={move} onPointerUp={end}
    onPointerCancel={()=>{gesture.current=null;setPreview([]);}} onKeyUp={e=>{if(e.shiftKey)pickText();}}>
    {src && <img key={retry} ref={image} crossOrigin={doc.format==="image"?"anonymous":undefined} draggable={false} src={src} onLoad={measurePaper} alt={doc.title+" · "+(index+1)} onError={()=>setDecodeError({src,retry,message:t("无法解码此页图像","This image could not be decoded")})} />}
    {isPdf && !src && !loadError && <div role="status" className="ar-reader-message">{t("正在读取第 ","Loading page ")}{index+1}{t(" 页…","…")}</div>}
    {loadError && <div role="alert" className="ar-reader-message">{loadError}<button onClick={()=>setRetry(v=>v+1)}>{t("重新读取","Retry")}</button></div>}
    {props.children}
    {props.epubSpread && flow.width>0 && Array.from({length:Math.ceil(flow.leaves/2)*2},(_,i)=><span aria-hidden="true" key={i} className="ar-epub-leaf"
      data-epub-leaf={i} data-blank={i>=flow.leaves} style={{left:i*flow.width/2,width:flow.width/2,height:flow.height}}/>)}
    {isPdf && tile && <div className="ar-pdf-text" style={{pointerEvents:tool==="selectText"?"auto":"none",userSelect:tool==="selectText"?"text":"none"}}>{spans.map((s,i)=><span key={i} style={textStyle(s)}>{s.text}</span>)}</div>}
    {annotationsVisible && props.excerpts.flatMap(ex=>rectangles(ex).map((r,i)=><button key={ex.id+"-"+i} type="button" tabIndex={i===0?0:-1}
      title={recall&&!revealed.has(ex.id)?t("显示遮挡的摘录","Reveal masked excerpt"):ex.text} data-excerpt-id={ex.id} data-recall-masked={recall&&!revealed.has(ex.id)} aria-label={recall&&!revealed.has(ex.id)?t("显示遮挡的摘录","Reveal masked excerpt"):ex.text} className={"ar-highlight"+(ex.id===props.activeExcerpt?" ar-highlight-current":"")}
      style={{...position(pageRect(r,w,h,displayToPage)),background:recall&&!revealed.has(ex.id)?palette(ex.colorIndex).cardHeader:fillStyle==="borderOnly"?"transparent":readerHighlight(ex.colorIndex,theme,ex.id===props.activeExcerpt||fillStyle==="fillOnly",ex.kind==="text"?1:fillStyle==="fillOnly"?0.24:0.16),opacity:1,
      border:fillStyle==="borderOnly"?"1px solid "+palette(ex.colorIndex).cardHeader:undefined,pointerEvents:tool==="selectText"||recall?"auto":"none",mixBlendMode:recall&&!revealed.has(ex.id)?"normal":undefined}}
      onClick={()=>{if(recall){setRevealed(prev=>{const next=new Set(prev);if(next.has(ex.id))next.delete(ex.id);else next.add(ex.id);return next;});}else props.onPick(ex);}} />))}
    {props.jumpRect && <span key={props.jumpKey} className="ar-jump-marker" data-reader-pulse={props.jumpKey} aria-hidden="true" style={{...position(pageRect(props.jumpRect,w,h,displayToPage)),outlineColor:props.jumpColor===undefined?undefined:palette(props.jumpColor).cardHeader}}/>}
    {props.notes.map((note,i)=><button type="button" key={note.id} className="ar-note-pin"
      title={note.blocks.map(b=>b.content).filter(Boolean).join("\n") || t("页边笔记","Margin note")}
      aria-label={t("打开页边笔记","Open margin note")+" "+(i+1)} style={{top:Math.max(0,Math.min(97,note.anchorY*100))+"%",left:note.anchorX==null?undefined:Math.min(97,Math.max(0,note.anchorX*100))+"%",insetInlineEnd:note.anchorX==null?undefined:"auto"}}
      onClick={()=>props.onEditNote(note)}>✎</button>)}
    <svg className="ar-ink" viewBox="0 0 1000 1000" preserveAspectRatio="none" aria-hidden="true">
      {annotationsVisible && projectedInk.map(a=><g key={a.id} data-ink-id={a.id}><Ink a={a} w={w} h={h} matrix={displayToPage} scale={isPdf&&size.w&&tile?size.w/w:1} theme={theme}/></g>)}
      {preview.length>1 && (["rectExcerpt","ocrBox","shapeRect","textbox"].includes(interaction) ? <rect {...svgRect(bounds(preview))} className="ar-region"/>
        : <polyline points={pointString(preview)} fill={tool==="lassoExcerpt"?"var(--selection-fill)":"none"} stroke={tool==="lassoExcerpt"?"var(--accent)":palette(props.color).cardHeader}
          strokeWidth={props.penWidth*(isPdf&&size.w&&tile?size.w/w:1)} opacity={tool==="highlighter"?0.38:opacity} strokeLinecap={tool==="highlighter"?"butt":"round"} vectorEffect="non-scaling-stroke"/>)}
    </svg>
  </div>;
}
function svgRect(r:CodableRect) { return {x:r.x*1000,y:r.y*1000,width:r.width*1000,height:r.height*1000}; }
