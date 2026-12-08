import { useState,type ReactNode } from "react";
import { ChevronDown, ChevronLeft, ChevronRight, Dock, Ellipsis, Eraser, Highlighter, Layers, Palette, Pen, Settings2, SlidersHorizontal, X } from "lucide-react";
import type { ReaderToolMode } from "../../types/aexus";
import { HIGHLIGHT_PALETTE } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import "./ReaderPenBox.css";

type Panel="brush"|"tools"|"rules"|"dock"|"overview"|"penWidth"|"highlighterWidth"|null;
const labels:Partial<Record<ReaderToolMode,[string,string]>>={hand:["抓手","Hand"],selectText:["文本划选","Select text"],extendNote:["扩展笔记","Extended note"],pen:["钢笔","Pen"],
  highlighter:["荧光笔","Highlighter"],eraser:["橡皮","Eraser"],ocrBox:["文字识别摘录","OCR excerpt"],rectExcerpt:["矩形摘录","Rectangle excerpt"],lassoExcerpt:["自由套索摘录","Lasso excerpt"],
  shapeRect:["矩形批注框","Rectangle annotation"],shapeArrow:["指示箭头","Arrow annotation"],textbox:["文本框批注","Text annotation"]};
export function ReaderPenBox({tool,tools,color,onTool,onColor,close,layers,studyRules}:{tool:ReaderToolMode;tools:ReaderToolMode[];color:number;
  onTool?:(tool:ReaderToolMode)=>void;onColor?:(color:number)=>void;close:()=>void;layers:ReactNode;studyRules?:ReactNode}){
  const t=useText(),settings=useAexusStore(s=>s.settings),save=useAexusStore(s=>s.setSetting);
  const [panel,setPanel]=useState<Panel>(null),[mini,setMini]=useState(false);
  const dock=settings["reader.pen-dock"]??"top",isSide=dock==="leading"||dock==="trailing";
  const miniBox=()=>{setPanel(null);setMini(true);};
  const widthKey=panel==="highlighterWidth"?"reader.highlighter-width":"reader.pen-width",widthValue=Number(settings[widthKey]??(panel==="highlighterWidth"?14:2.6));
  const presets=panel==="highlighterWidth"?[10,16,24]:[1.5,3,6],dots=panel==="highlighterWidth"?[4.5,6.8,9.5]:[4.2,6.5,9.2];
  const nearest=presets.reduce((best,n,i)=>Math.abs(n-widthValue)<Math.abs(presets[best]-widthValue)?i:best,0);
  const text=(p:Panel)=>p==="brush"?t("画笔与色板","Brush and colors"):p==="tools"?t("标注与浏览工具","Annotation and navigation tools"):
    p==="rules"?t("摘录与阅读辅助","Excerpt and reading options"):p==="dock"?t("笔盒停靠","Pen box docking"):p==="penWidth"?t("钢笔线宽","Pen width"):p==="highlighterWidth"?t("荧光笔粗细","Highlighter width"):t("笔盒选项","Pen box options");
  const icon=(label:string,item:ReactNode,act:()=>void,selected?:boolean,button?:string)=><button type="button" data-pen-action={button} title={label} aria-label={label}
    aria-pressed={selected} onClick={act}>{item}</button>;
  const change=(key:string,value:string)=>{void save(key,value);};
  function toggle(key:string,zh:string,en:string){
    const enabled=settings[key]==="true";
    return <label><input type="checkbox" checked={enabled} onChange={()=>change(key,String(!enabled))}/>{t(zh,en)}</label>;
  }
  return <section className="ar-reader-pop ar-pen-box" role="dialog" aria-label={t("画笔","Pen box")} data-reader-pen-box="true" data-dock={dock} data-mini={mini}>
    <div className="ar-pen-capsule" role="toolbar" aria-orientation={isSide?"vertical":"horizontal"}>
      {mini?icon(t("展开笔盒","Expand pen box"),<Pen size={17}/>,()=>setMini(false),undefined,"expand"):<>
        {icon(t("收起笔盒","Collapse pen box"),<ChevronLeft size={14}/>,()=>{setPanel(null);setMini(true);},undefined,"collapse")}
        {onTool&&(["pen","highlighter","eraser"] as const).map(k=><button key={k} type="button" data-pen-tool={k} aria-label={t(...labels[k]!)}
          title={t(...labels[k]!)} aria-pressed={tool===k} onClick={()=>{onTool(k);setPanel(null);}}>{k==="pen"?<Pen size={16}/>:k==="highlighter"?<Highlighter size={16}/>:<Eraser size={16}/>}</button>)}
        {onColor&&icon(text("brush"),<Palette size={16}/>,()=>setPanel(panel==="brush"?null:"brush"),panel==="brush","brush")}
        {icon(text(tool==="highlighter"?"highlighterWidth":"penWidth"),<SlidersHorizontal size={16}/>,()=>setPanel(tool==="highlighter"?"highlighterWidth":"penWidth"),undefined,"width")}
        {icon(text("tools"),<Ellipsis size={17}/>,()=>setPanel(panel==="tools"?null:"tools"),panel==="tools","tools")}
        {icon(text("rules"),<Layers size={15}/>,()=>setPanel(panel==="rules"?null:"rules"),panel==="rules","rules")}
        {icon(text("overview"),<Settings2 size={16}/>,()=>setPanel(panel==="overview"?null:"overview"),panel==="overview","overview")}
        {icon(t("关闭笔盒","Close pen box"),<X size={13}/>,close,undefined,"close")}
      </>}
    </div>
    {panel && !mini && <div className="ar-pen-panel" data-pen-panel={panel} data-side={isSide}>
      <header><button type="button" title={t("返回","Back")} onClick={()=>setPanel(panel==="overview"?null:"overview")}><ChevronLeft size={13}/></button><strong>{text(panel)}</strong>
        <button type="button" title={t("收起","Dismiss")} onClick={()=>setPanel(null)}><ChevronDown size={13}/></button></header>
      {panel==="overview"&&<>{(["brush","tools","rules","dock"] as const).map(p=><button type="button" key={p} disabled={p==="brush"&&!onColor} data-pen-link={p} onClick={()=>setPanel(p)}>{text(p)}<ChevronRight size={12}/></button>)}{layers}<button type="button" onClick={miniBox}>{t("收起为迷你笔盒","Collapse to a mini pen box")}</button></>}
      {panel==="brush"&&<><strong>{t("标注颜色","Annotation color")}</strong><div className="ar-swatches">{HIGHLIGHT_PALETTE.map(sw=><button key={sw.index} type="button" title={t(sw.name,"Color "+(sw.index+1))}
        aria-pressed={sw.index===color} style={{background:sw.base}} onClick={()=>onColor?.(sw.index)}/>)}</div>
        <strong>{t("填充样式","Fill style")}</strong><div className="ar-fill-styles">{(["borderAndFill","fillOnly","borderOnly"] as const).map((k,i)=><button type="button" key={k} aria-pressed={(settings["excerpt.fill-style"]??"borderAndFill")===k} onClick={()=>change("excerpt.fill-style",k)}>{t(["边框与填充","仅填充","仅边框"][i],["Border and fill","Fill","Border"][i])}</button>)}</div>
        <label>{t("钢笔线宽","Pen width")}<input type="range" min="1" max="12" step=".5" value={Number(settings["reader.pen-width"])||2.6} onChange={e=>change("reader.pen-width",e.target.value)}/></label>
        <label>{t("荧光笔宽","Highlighter width")}<input type="range" min="8" max="28" step="1" value={Number(settings["reader.highlighter-width"])||14} onChange={e=>change("reader.highlighter-width",e.target.value)}/></label>
        <label>{t("笔迹不透明度","Ink opacity")}<input type="range" min=".25" max="1" step=".05" value={Number(settings["reader.stroke-opacity"]??.92)}
          onChange={e=>change("reader.stroke-opacity",e.target.value)}/></label></>}
      {(panel==="penWidth"||panel==="highlighterWidth")&&<div className="ar-pen-presets">{presets.map((w,i)=>
        <button type="button" key={w} title={w+" pt"} aria-pressed={i===nearest&&Math.abs(w-widthValue)<=(panel==="highlighterWidth"?2.8:.9)} onClick={()=>{change(widthKey,String(w));setPanel(null);}}><span style={{height:dots[i],width:dots[i]}}/>{t((panel==="highlighterWidth"?["细荧光","中荧光","粗荧光"]:["细笔","中笔","粗笔"])[i],["Fine","Medium","Bold"][i])}</button>)}</div>}
      {panel==="tools"&&<>{onTool&&tools.filter(k=>!["pen","highlighter","eraser"].includes(k)).map(k=><button type="button" key={k} data-extra-tool={k} aria-pressed={tool===k} onClick={()=>{onTool(k);setPanel(null);}}>{labels[k]?t(...labels[k]!):k}</button>)}{layers}</>}
      {panel==="rules"&&<>{studyRules}{toggle("excerpt.continuous","连续框选保存摘录","Save region excerpts continuously")}
        {toggle("excerpt.auto-horizontal-expand","框选横向贴合正文","Expand selections to line width")}
        {toggle("excerpt.recall-mask","遮挡摘录以回忆","Mask excerpts for recall")}{onTool&&(["hand","shapeRect","shapeArrow"] as const).filter(k=>tools.includes(k)).map(k=><button type="button" key={k} aria-pressed={tool===k} onClick={()=>onTool(k)}>{t(...labels[k]!)}</button>)}</>}
      {panel==="dock"&&(["top","leading","trailing","bottom"] as const).map((v,i)=><button type="button" key={v} data-dock-edge={v} aria-pressed={dock===v}
        onClick={()=>{change("reader.pen-dock",v);setPanel(null);}}><Dock size={14}/>{t(["顶部","左侧","右侧","底部"][i],["Top","Left","Right","Bottom"][i])}</button>)}
      {panel==="dock"&&!isSide&&<button type="button" onClick={miniBox}>{t("收起为迷你笔盒","Collapse to a mini pen box")}</button>}
    </div>}
  </section>;
}
