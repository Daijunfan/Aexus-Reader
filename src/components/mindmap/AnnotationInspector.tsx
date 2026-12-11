import type { ReactNode } from "react";
import type { Boundary, Relationship, Sheet, SheetLayout, Summary, Topic } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { ColorRow, Menu, Row, Section, TextField, type Options } from "./InspectorControls";
import type { GraphAnnotationHit } from "./GraphAnnotationHit";
import { canvasHex, resolveCalloutPalette } from "./GraphSurfacePalette";
import "./AnnotationInspector.css";

export type GraphAnnotationPatch =
  | {kind:"boundary";changes:Partial<Pick<Boundary,"title"|"shape"|"fillColor"|"borderColor"|"borderWidth"|"lineStyle">>}
  | {kind:"relationship";changes:Partial<Pick<Relationship,"title"|"lineShape"|"lineStyle"|"lineWidth"|"lineColor"|"startArrow"|"endArrow"|"control1"|"control2">>}
  | {kind:"summary";changes:Partial<Pick<Summary,"title"|"braceShape"|"lineColor">>}
  | {kind:"callout";changes:Partial<Pick<Topic,"callout"|"calloutOffset"|"calloutStyle">>};
type Changes<K extends GraphAnnotationPatch["kind"]>=Extract<GraphAnnotationPatch,{kind:K}>["changes"];
interface Props {
  annotation:GraphAnnotationHit;
  sheet:Sheet;
  topics:ReadonlyMap<string,Topic>;
  layout?:SheetLayout|null;
  paletteSwatches?:string[];
  onChange(annotation:GraphAnnotationHit,patch:GraphAnnotationPatch):void;
  onDelete?(annotation:GraphAnnotationHit):void;
}

/** The annotation branch of the active native MindMapUI format inspector. */
export function AnnotationInspector({annotation,sheet,topics,layout,paletteSwatches,onChange,onDelete}:Props){
  const t=useText();
  const widths:Options=[1,1.5,2,3,4].map(width=>[String(width),width+" pt"] as const);
  const patterns:Options=[["solid",t("实线","Solid")],["dashed",t("虚线","Dashed")],["dotted",t("点线","Dotted")]];
  const palette=layout?.sheetId===sheet.id?layout:undefined;
  const panel=(title:string,group:string,children:ReactNode,deleteTitle:string)=><div className="mi-annotation" data-kind={annotation.kind} data-annotation-id={annotation.id}>
    <section className="mi-heading"><small>{t("批注","Annotation")}</small><strong>{title}</strong></section>
    <Section title={group}>{children}</Section>
    {onDelete&&<div className="mi-annotation-delete"><button type="button" onClick={()=>onDelete(annotation)}>{deleteTitle}</button></div>}
  </div>;
  if(annotation.kind==="boundary"){
    const boundary=sheet.boundaries.find(item=>item.id===annotation.id);if(!boundary)return null;
    const drawn=palette?.boundaries.find(item=>item.id===annotation.id);
    const update=(changes:Changes<"boundary">)=>onChange(annotation,{kind:"boundary",changes});
    const shapes:Options=[["rounded",t("圆角","Rounded")],["rectangle",t("矩形","Rectangle")],["wave",t("波浪","Wave")],
      ["scallop",t("扇贝","Scallop")],["tension",t("张力","Tension")]];
    const shape=boundary.shape==="rect"?"rectangle":boundary.shape==="waves"?"wave":boundary.shape==="cloud"?"scallop":boundary.shape??"rounded";
    return panel(t("外框样式","Boundary Style"),t("外框","Boundary"),<>
      <TextField label={t("标题","Title")} value={boundary.title} onCommit={title=>update({title})}/>
      <div className="mi-annotation-shape"><Row title={t("形状","Shape")}><Menu label={t("外框形状","Boundary shape")} value={shape} options={shapes} onChange={shape=>update({shape})}/></Row></div>
      <ColorRow title={t("填充","Fill")} value={boundary.fillColor} fallback={drawn?.fillColor??drawn?.borderColor??"#808080"} paletteSwatches={paletteSwatches} onChange={fillColor=>update({fillColor})}/>
      <ColorRow title={t("边框","Border")} value={boundary.borderColor} fallback={drawn?.borderColor??"#808080"} paletteSwatches={paletteSwatches} onChange={borderColor=>update({borderColor})}/>
      <Row title={t("线宽","Width")}><Menu label={t("外框线宽","Boundary width")} value={boundary.borderWidth??1.5} options={widths} onChange={value=>update({borderWidth:Number(value)})}/></Row>
      <Row title={t("线型","Pattern")}><Menu label={t("外框线型","Boundary pattern")} value={boundary.lineStyle??"dashed"} options={patterns} onChange={lineStyle=>update({lineStyle})}/></Row>
    </>,t("删除外框","Delete Boundary"));
  }
  if(annotation.kind==="relationship"){
    const relationship=sheet.relationships.find(item=>item.id===annotation.id);if(!relationship)return null;
    const drawn=palette?.relationships.find(item=>item.id===annotation.id);
    const update=(changes:Changes<"relationship">)=>onChange(annotation,{kind:"relationship",changes});
    const shapes:Options=[["curve",t("曲线","Curve")],["straight",t("直线","Straight")]];
    const startArrows=[["none",t("无","None")],["arrow",t("箭头","Arrow")],["dot",t("圆点","Dot")],["diamond",t("菱形","Diamond")]] as const;
    const endArrows:Options=[startArrows[1],startArrows[0],startArrows[2],startArrows[3]];
    return panel(t("联系样式","Relationship Style"),t("联系","Relationship"),<>
      <TextField label={t("标签","Label")} value={relationship.title} onCommit={title=>update({title})}/>
      <Row title={t("形状","Shape")}><Menu label={t("联系形状","Relationship shape")} value={relationship.lineShape??"curve"} options={shapes} onChange={lineShape=>update({lineShape})}/></Row>
      <Row title={t("线型","Pattern")}><Menu label={t("联系线型","Relationship pattern")} value={relationship.lineStyle??"dashed"} options={patterns} onChange={lineStyle=>update({lineStyle})}/></Row>
      <Row title={t("线宽","Width")}><Menu label={t("联系线宽","Relationship width")} value={relationship.lineWidth??2} options={widths} onChange={value=>update({lineWidth:Number(value)})}/></Row>
      <ColorRow title={t("颜色","Color")} value={relationship.lineColor} fallback={drawn?.lineColor??"#808080"} paletteSwatches={paletteSwatches} onChange={lineColor=>update({lineColor})}/>
      <Row title={t("起点箭头","Start Arrow")}><Menu label={t("起点箭头","Start Arrow")} value={relationship.startArrow??"none"} options={startArrows} onChange={startArrow=>update({startArrow})}/></Row>
      <Row title={t("终点箭头","End Arrow")}><Menu label={t("终点箭头","End Arrow")} value={relationship.endArrow??"arrow"} options={endArrows} onChange={endArrow=>update({endArrow})}/></Row>
      <button type="button" className="mi-annotation-reset" onClick={()=>update({control1:null,control2:null})}>{t("重置控制点","Reset Control Points")}</button>
    </>,t("删除联系","Delete Relationship"));
  }
  if(annotation.kind==="summary"){
    const summary=sheet.summaries.find(item=>item.id===annotation.id);if(!summary)return null;
    const drawn=palette?.summaries.find(item=>item.id===annotation.id);
    const update=(changes:Changes<"summary">)=>onChange(annotation,{kind:"summary",changes});
    const braces:Options=[["curly",t("花括号","Curly")],["square",t("方括号","Square")],["round",t("圆括号","Round")],["angled",t("折角括号","Angled")]];
    const shape=summary.braceShape==="bracket"?"square":summary.braceShape==="angle"?"angled":summary.braceShape??"curly";
    return panel(t("概要样式","Summary Style"),t("概要","Summary"),<>
      <TextField label={t("文本","Text")} value={summary.title} onCommit={title=>update({title})}/>
      <Row title={t("括号","Brace")}><Menu label={t("概要括号","Summary brace")} value={shape} options={braces} onChange={braceShape=>update({braceShape})}/></Row>
      <ColorRow title={t("颜色","Color")} value={summary.lineColor} fallback={drawn?.lineColor??"#808080"} paletteSwatches={paletteSwatches} onChange={lineColor=>update({lineColor})}/>
    </>,t("删除概要","Delete Summary"));
  }
  const topic=topics.get(annotation.id);if(!topic?.callout)return null;
  const update=(changes:Changes<"callout">)=>onChange(annotation,{kind:"callout",changes});
  const style=topic.calloutStyle,colors=resolveCalloutPalette(palette??null);
  const updateColor=(key:"fill"|"border",value:string|null)=>update({calloutStyle:{
    shape:"rounded",lineWidth:2,lineStyle:"curve",tapered:false,handDrawn:false,...style,[key]:value,
  }});
  // Inspector.swift uses calloutText for the border well, independently of the canvas branch stroke.
  return panel(t("标注样式","Callout Style"),t("标注","Callout"),<>
    <TextField label={t("文本","Text")} value={topic.callout} onCommit={callout=>update({callout})}/>
    <ColorRow title={t("填充","Fill")} value={canvasHex(style?.fill??"")} fallback={colors.calloutFill}
      canReset={style?.fill!=null} paletteSwatches={paletteSwatches} onChange={value=>updateColor("fill",value)}/>
    <ColorRow title={t("边框","Border")} value={canvasHex(style?.border??"")} fallback={colors.calloutText}
      canReset={style?.border!=null} paletteSwatches={paletteSwatches} onChange={value=>updateColor("border",value)}/>
    <button type="button" className="mi-annotation-reset" onClick={()=>update({calloutOffset:null})}>{t("重置位置","Reset Position")}</button>
  </>,t("删除标注","Delete Callout"));
}
