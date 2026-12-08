import { useLayoutEffect, useRef, useState, type CSSProperties } from "react";
import { ArrowLeftRight, ArrowRight, Check, PanelRight, Tag } from "lucide-react";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { HIGHLIGHT_PALETTE, type Boundary, type Relationship, type Sheet, type ThemePreset, type Workbook } from "../../types/aexus";
import { bodyOf, colorOf, locateCard, rawDetail, writeDetails } from "../study/StudyCardModel";
import { api } from "../../api/tauri";
import { sourcesFor } from "./SourceMerge";
import { entries } from "./workbookEditing";
import type { Box } from "./GraphSurfaceGeometry";
import "./StudyMapRecordEditor.css";

export type StudyRecordScene="mindmap-node-editor"|"mindmap-cross-link-editor"|"mindmap-frame-editor";
export interface StudyMapRecord {scene:StudyRecordScene;id:string;sheetID:string}
type LinkStyle="dashed"|"curvedArrow"|"bidirectional";
interface Props {
  study:string;book:Workbook;target:StudyMapRecord;anchor:()=>Box|null;
  save:(before:Workbook,after:Workbook)=>Promise<boolean>;close:()=>void;showCard:(id:string)=>void;
}
// Dedicated header-band pigments from AexusTokens.highlightPalette. Card-header colors are the saturated border pigments.
const lightBands=["#FCEEB0","#C5F8C2","#C2DFFD","#FCD4E0","#FFEE8A","#BEF4C2","#B8E9FD","#FCCFD1","#FBD8B5","#C2E9D3","#C8D8FA","#F7CCC8","#F3F4F7","#E3E6EC","#D6DAE2","#DFDAF4"];
const darkBands=["#423B1C","#224028","#233550","#452531","#483D15","#1F4226","#1D394D","#492226","#48301C","#1D3C2B","#222F4F","#462220","#303540","#2D323B","#272C35","#362848"];
const englishColors=["Light Yellow","Light Green","Light Blue","Light Pink","Bright Yellow","Bright Green","Bright Cyan","Coral Red","Amber Orange","Forest Green","Royal Blue","Crimson Red","Ivory White","Light Gray","Slate Gray","Light Purple"];
type Edge="left"|"right"|"above"|"below"|"center";
interface Bubble extends Box {edge:Edge;tip:number}
const arrow=7,gap=8;
const clamp=(v:number,lo:number,hi:number)=>Math.max(lo,Math.min(Math.max(lo,hi),v));

function cardInk(index:number,theme:ThemePreset) {
  const swatch=HIGHLIGHT_PALETTE[index],neutral=index>=12&&index<=14;
  const mix=(ink:string,background:string,weight:number)=>"color-mix(in srgb,"+ink+" "+weight+"%,"+background+")";
  if(theme==="softGray")return {fill:mix(swatch.base,"var(--card-elevated)",neutral?14:23),
    line:mix(neutral?mix(swatch.base,"var(--card-border)",48):swatch.base,"transparent",36)};
  if(theme==="darkBlack")return {fill:neutral?mix(darkBands[index],"var(--card-elevated)",65):darkBands[index],
    line:mix(swatch.base,"transparent",36)};
  return {fill:theme==="lightWhite"?lightBands[index]:mix(lightBands[index],neutral?"var(--card-elevated)":"var(--card-bg)",neutral?58:88),
    line:mix(swatch.cardHeader,"transparent",28)};
}

function placement(area:DOMRect,body:DOMRect,anchor:Box|null):Bubble {
  if(!anchor)return {x:(area.width-body.width)/2,y:(area.height-body.height)/2,width:body.width,height:body.height,edge:"center",tip:0};
  const x=anchor.x-area.x,y=anchor.y-area.y,right=x+anchor.width,bottom=y+anchor.height;
  const cx=(x+right)/2,cy=(y+bottom)/2,w=body.width+arrow,h=body.height+arrow;
  const safeX=clamp((area.width-w)/2,0,12),safeY=clamp((area.height-h)/2,0,12);
  const hiX=Math.max(safeX,area.width-safeX-w),hiY=Math.max(safeY,area.height-safeY-h);
  const preferLeft=cx<area.width/2;
  const edges:Edge[]=preferLeft?["left","right","below","above"]:["right","left","below","above"];
  let best:Bubble|null=null,score=-Infinity;
  for(const edge of edges){
    const vertical=edge==="above"||edge==="below";
    const available=edge==="left"?x-gap-safeX:edge==="right"?area.width-safeX-right-gap:edge==="above"?y-gap-safeY:area.height-safeY-bottom-gap;
    const px=clamp(edge==="left"?x-gap-w:edge==="right"?right+gap:cx-w/2,safeX,hiX);
    const py=clamp(edge==="above"?y-gap-h:edge==="below"?bottom+gap:cy-h/2,safeY,hiY);
    const clear=px+w<=x-gap/2||px>=right+gap/2||py+h<=y-gap/2||py>=bottom+gap/2;
    const overlap=Math.max(0,Math.min(px+w,right)-Math.max(px,x))*Math.max(0,Math.min(py+h,bottom)-Math.max(py,y));
    const room=available-(vertical?h:w);
    const width=vertical?body.width:w,height=vertical?h:body.height;
    const ox=px+(vertical?(w-width)/2:0),oy=py+(vertical?0:(h-height)/2);
    const span=vertical?width:height,margin=Math.min(22,span*.45);
    const candidate={edge,width,height,x:ox,y:oy,tip:clamp(vertical?cx-ox:cy-oy,margin,span-margin)};
    if(clear&&room>=-.5)return candidate;
    const rank=(clear?1000000:-overlap)+room;
    if(rank>score){score=rank;best=candidate;}
  }
  return best!;
}

// One silhouette includes both the rounded body and its directional 14×7 pointer.
function bubblePath({width:w,height:h,edge,tip}:Bubble) {
  const l=edge==="right"?arrow:0,t=edge==="below"?arrow:0,r=w-(edge==="left"?arrow:0),b=h-(edge==="above"?arrow:0);
  const radius=Math.min(10,(r-l)*.45,(b-t)*.45);
  const tx=clamp(tip,l+radius+arrow,r-radius-arrow),ty=clamp(tip,t+radius+arrow,b-radius-arrow);
  let path="M "+(l+radius)+" "+t;
  if(edge==="below")path+=" H "+(tx-arrow)+" L "+tx+" 0 L "+(tx+arrow)+" "+t;
  path+=" H "+(r-radius)+" Q "+r+" "+t+" "+r+" "+(t+radius);
  if(edge==="left")path+=" V "+(ty-arrow)+" L "+w+" "+ty+" L "+r+" "+(ty+arrow);
  path+=" V "+(b-radius)+" Q "+r+" "+b+" "+(r-radius)+" "+b;
  if(edge==="above")path+=" H "+(tx+arrow)+" L "+tx+" "+h+" L "+(tx-arrow)+" "+b;
  path+=" H "+(l+radius)+" Q "+l+" "+b+" "+l+" "+(b-radius);
  if(edge==="right")path+=" V "+(ty+arrow)+" L 0 "+ty+" L "+l+" "+(ty-arrow);
  return path+" V "+(t+radius)+" Q "+l+" "+t+" "+(l+radius)+" "+t+" Z";
}
function savedColor(item:Relationship|Boundary|undefined,fallback:number){
  if(!item)return fallback;
  const value=Reflect.get(item,"aexus.margin.colorIndex");
  if(Number.isInteger(value)&&value>=0&&value<16)return Number(value);
  const css=("source" in item?item.lineColor:item.borderColor)?.toLowerCase();
  return HIGHLIGHT_PALETTE.find(s=>s.base.toLowerCase()===css)?.index??fallback;
}
function getRecord(sheet:Sheet,target:StudyMapRecord){
  if(target.scene==="mindmap-node-editor")return entries(sheet).find(r=>r.topic.id===target.id)?.topic;
  if(target.scene==="mindmap-frame-editor")return sheet.boundaries.find(item=>item.id===target.id);
  return sheet.relationships.find(item=>item.id===target.id);
}
function values(sheet:Sheet,target:StudyMapRecord){
  const item=getRecord(sheet,target);
  if(!item)throw new Error("This map record is no longer in the active sheet");
  const node="children" in item?item:undefined,rel="source" in item?item:undefined;
  const style:LinkStyle=rel?.lineStyle==="dashed"?"dashed":rel?.startArrow&&rel.startArrow!=="none"?"bidirectional":"curvedArrow";
  return {item,title:item.title,body:node?bodyOf(node):"",tags:node?.labels.join(" ")??"",style,
    color:node?colorOf(node):savedColor("children" in item?undefined:item,rel?8:7)};
}
export function StudyMapRecordEditor({study,book,target,anchor,save,close,showCard}:Props){
  const sheet=book.sheets.find(row=>row.id===target.sheetID);
  if(!sheet||!getRecord(sheet,target))return null;
  return <RecordForm {...{study,book,target,anchor,save,close,showCard}} sheet={sheet}/>;
}
function RecordForm({study,book,target,anchor,save,close,showCard,sheet}:Props & {sheet:Sheet}){
  const tr=useText();
  const [original]=useState(()=>values(sheet,target)),[title,setTitle]=useState(original.title),[body,setBody]=useState(original.body);
  const [tags,setTags]=useState(original.tags),[color,setColor]=useState(original.color),[style,setStyle]=useState(original.style);
  const [issue,setIssue]=useState(""),[saving,setSaving]=useState(false),busy=useRef(false);
  const ref=useRef<HTMLFormElement>(null),content=useRef<HTMLDivElement>(null),layer=useRef<HTMLDivElement>(null);
  const titleField=useRef<HTMLInputElement>(null),bodyField=useRef<HTMLTextAreaElement>(null);
  const [bubble,setBubble]=useState<Bubble|null>(null),[clozePending,setClozePending]=useState(false),clozeBusy=useRef(false),alive=useRef(false);
  const theme=useAexusStore(s=>s.theme),dark=theme==="darkBlack"||theme==="softGray",headless=useAexusStore(s=>s.headlessHost);
  const ink=cardInk(color,theme);
  const node=target.scene==="mindmap-node-editor",link=target.scene==="mindmap-cross-link-editor",frame=!node&&!link;
  const dirty=original.title!==title||original.body!==body||original.tags!==tags||original.color!==color||original.style!==style;
  useLayoutEffect(()=>{alive.current=true;return ()=>{alive.current=false;};},[]);
  useLayoutEffect(()=>{
    const outer=layer.current,bodyElement=content.current;
    if(!outer||!bodyElement)return;
    let timer=0,animation=0;
    function measure(){
      if(!outer||!bodyElement)return;
      let point:Box|null=null;
      if(!frame){
        try{point=anchor();}catch{/* Active layout or image paint is still settling. */}
        if(!point){
          setBubble(null);window.clearTimeout(timer);timer=window.setTimeout(measure,75);return;
        }
      }
      const bounds=outer.getBoundingClientRect();
      outer.style.setProperty("--smr-max-height",Math.max(1,bounds.height-24-(frame?0:arrow))+"px");
      const result=placement(bounds,bodyElement.getBoundingClientRect(),point);
      setBubble(old=>old&&old.edge===result.edge&&old.tip===result.tip&&old.x===result.x&&old.y===result.y&&old.width===result.width&&old.height===result.height?old:result);
    }
    const track=()=>{
      cancelAnimationFrame(animation);
      const until=performance.now()+350;
      const next=()=>{measure();if(performance.now()<until)animation=requestAnimationFrame(next);};
      next();
    };
    track();
    const observer=new ResizeObserver(measure);observer.observe(bodyElement);observer.observe(outer);
    window.addEventListener("resize",track);window.addEventListener("scroll",track,true);
    return ()=>{clearTimeout(timer);cancelAnimationFrame(animation);observer.disconnect();window.removeEventListener("resize",track);window.removeEventListener("scroll",track,true);};
  },[anchor,frame]);
  const hasPlacement=!!bubble;
  useLayoutEffect(()=>{if(hasPlacement&&node&&!headless)titleField.current?.focus({preventScroll:true});},[hasPlacement,node,headless]);
  async function finish(remove=false,inspect=false){
    if(busy.current||clozeBusy.current)return;
    busy.current=true;setSaving(true);setIssue("");
    try{
      if(remove||dirty){
        const current=getRecord(sheet,target);
        if(!current||JSON.stringify(current)!==JSON.stringify(original.item))throw new Error(tr("记录已在别处修改，请重新打开。","This record changed. Reopen it before editing."));
        const next=structuredClone(book),s=next.sheets.find(row=>row.id===sheet.id)!;
        const item=getRecord(s,target);
        if(!item)throw new Error(tr("记录不存在。","The record is unavailable."));
        if(remove){
          if(frame)s.boundaries=s.boundaries.filter(r=>r.id!==target.id);
          else if(link)s.relationships=s.relationships.filter(r=>r.id!==target.id);
        }else if("children" in item){
          const card=locateCard(next,item.id);
          if(!card||card.sheet.id!==s.id)throw new Error(tr("卡片不存在。","The card is unavailable."));
          writeDetails(card,study,{...(title!==original.title?{title:title.trim()}:{}),...(body!==original.body?{body}:{}),
            ...(tags!==original.tags?{tags:tags.split(/[ ,，;；\t\r\n]+/).map(v=>v.replace(/^#+|#+$/g,"")).filter(Boolean)}:{}),...(color!==original.color?{color}:{})});
        }else{
          item.title=title.trim();
          if(color!==original.color){
            Object.assign(item,{"aexus.margin.colorIndex":color});
            if("source" in item)item.lineColor=HIGHLIGHT_PALETTE[color].base;
            else{item.borderColor=HIGHLIGHT_PALETTE[color].base;item.fillColor=HIGHLIGHT_PALETTE[color].base+"18";}
          }
          if("source" in item&&style!==original.style){
            item.lineStyle=style==="dashed"?"dashed":"solid";item.startArrow=style==="bidirectional"?"arrow":"none";item.endArrow="arrow";
          }
        }
        if(!await save(book,next))throw new Error(tr("无法保存这次更改，草稿已保留。","Could not save this edit. Your draft is retained."));
      }
      close();if(inspect)showCard(target.id);
    }catch(error){setIssue(String(error));}finally{busy.current=false;setSaving(false);}
  }
  async function addCloze(){
    if(clozeBusy.current||busy.current)return;
    clozeBusy.current=true;setClozePending(true);setIssue("");
    try{
      const item=original.item;
      if(!("children" in item))return;
      const id=item.extras.aexusExcerptID??item.extras.excerptID??rawDetail(item).excerptID??sourcesFor(item)[0]?.extras.aexusExcerptID;
      let maximum=0;
      const include=(value:number)=>{if(Number.isSafeInteger(value)&&value>maximum)maximum=value;};
      if(typeof id==="string"&&id){
        const list=await api.listExcerpts(study),source=list.find(row=>row.id===id)??list.find(row=>row.id.toLowerCase()===id.toLowerCase());
        for(const span of source?.clozeSpans??[])include(span.clozeIndex);
      }
      if(!alive.current)return;
      // Read the current inputs after I/O so concurrent typing cannot reuse an index.
      const text=bodyField.current?.value??body,heading=titleField.current?.value??title;
      for(const mark of (heading+"\n"+text).matchAll(/\{\{[cC](\d+)::/g))include(Number(mark[1]));
      if(maximum>=Number.MAX_SAFE_INTEGER)throw new Error(tr("挖空编号超出可用范围。","The cloze index is out of range."));
      setBody(text+(text?" ":"")+"{{c"+(maximum+1)+"::"+tr("重点","key point")+"}}");
    }catch(error){if(alive.current)setIssue(String(error));}
    finally{clozeBusy.current=false;if(alive.current)setClozePending(false);}
  }
  const swatches=<div className="smr-colors" aria-label={tr("颜色","Color")}>{HIGHLIGHT_PALETTE.map(sw=>{
    const rgb=Number.parseInt(sw.base.slice(1),16),luma=(.2126*(rgb>>16)+.7152*((rgb>>8)&255)+.0722*(rgb&255))/255;
    const name=tr(sw.name,englishColors[sw.index]);
    return <button type="button" key={sw.index} aria-label={name} title={name} aria-pressed={sw.index===color} style={{
      "--smr-swatch":link||dark?sw.base:lightBands[sw.index],"--smr-ring":sw.cardHeader,
      "--smr-check":luma>.62?"#1f1f24":"#fff"
    } as CSSProperties} onClick={()=>setColor(sw.index)}><i aria-hidden="true">{link&&sw.index===color&&<Check size={11} strokeWidth={2.6}/>}</i></button>;
  })}</div>;
  const edge=bubble?.edge??"center";
  const position:CSSProperties=bubble?{left:bubble.x,top:bubble.y}: {visibility:"hidden"};
  return <div ref={layer} className="smr-layer" onPointerDown={e=>{if(e.target===layer.current)void finish();}}>
    <form ref={ref} role="dialog" className={"smr-panel "+(node?"smr-node":link?"smr-link":"smr-frame")} style={position} data-dark={dark}
      data-map-study-scene={target.scene} data-map-record={target.id} data-edge={edge} data-workbook-editing={dirty||saving?"true":undefined}
      aria-label={node?tr("编辑脑图卡片","Edit map card"):link?tr("编辑关联连线","Edit cross-link"):tr("编辑脑图框","Edit frame")}
      onSubmit={e=>{e.preventDefault();void finish();}} onKeyDown={e=>{if(!e.nativeEvent.isComposing&&e.key==="Escape"){e.stopPropagation();e.preventDefault();close();}}}>
      {bubble&&<svg className="smr-silhouette" width={bubble.width} height={bubble.height} aria-hidden="true"><path d={bubblePath(bubble)}/></svg>}
      <div className="smr-content" ref={content}>
      {node?<><header style={{backgroundColor:ink.fill,borderColor:ink.line}}><input ref={titleField} value={title} aria-label={tr("卡片标题","Card title")} placeholder={tr("输入卡片标题…","Enter a card title…")} onChange={e=>setTitle(e.target.value)}/>
        <button type="button" aria-label={tr("在卡片编辑器中打开","Open card editor")} onClick={()=>void finish(false,true)}><PanelRight size={14}/></button></header>
        <section><textarea ref={bodyField} value={body} aria-label={tr("正文","Body")} placeholder={tr("补充摘录或笔记正文（支持 {{c1::挖空}}）…","Add an excerpt or note (supports {{c1::cloze}})…")} onChange={e=>setBody(e.target.value)}/>
        <div className="smr-row"><Tag size={12}/><input value={tags} aria-label={tr("标签","Tags")} placeholder={tr("标签（空格分隔）","Space-separated tags")} onChange={e=>setTags(e.target.value)}/><button type="button" disabled={clozePending||saving} onClick={()=>void addCloze()}>{tr("+挖空","+ Cloze")}</button></div>
        <div className="smr-row">{swatches}<button className="smr-save" disabled={saving||clozePending}>{tr("完成","Done")}</button></div></section></>:
      <><strong>{link?tr("编辑关联连线","Edit cross-link"):tr("编辑脑图框","Edit frame")}</strong>
        <input value={title} aria-label={tr("标题","Title")} placeholder={link?tr("连线说明标签（可选）","Optional link label"):tr("脑图框标题","Frame title")} onChange={e=>setTitle(e.target.value)}/>
        {link&&<div className="smr-styles">{(["dashed","curvedArrow","bidirectional"] as const).map((kind,i)=><button type="button" key={kind} aria-pressed={style===kind} onClick={()=>setStyle(kind)}>
          {kind==="bidirectional"?<ArrowLeftRight size={16}/>:<ArrowRight strokeDasharray={kind==="dashed"?"3 2":undefined} size={16}/>}
          {[tr("虚线箭头","Dashed"),tr("单向箭头","One way"),tr("双向箭头","Both ways")][i]}</button>)}</div>}
        {swatches}<footer><button type="button" className="smr-delete" disabled={saving} onClick={()=>void finish(true)}>{frame?tr("删除外框","Delete frame"):tr("删除","Delete")}</button>
        <button type="button" onClick={close}>{tr("取消","Cancel")}</button><button className="smr-save" disabled={saving}>{tr("完成","Done")}</button></footer></>}
      {issue&&<p role="alert">{issue}</p>}
      </div>
    </form>
  </div>;
}
