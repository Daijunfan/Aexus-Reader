import { useInspectorText } from "./InspectorStrings";
import { useMemo, useState } from "react";
import { AlignCenter, AlignLeft, AlignRight, Bold, Italic, Strikethrough, Underline } from "lucide-react";
import type { LayoutNode, Sheet, SheetLayout, Topic, TopicStyle } from "../../types/aexus";
import { useAexusStore } from "../../store/useAexusStore";
import { ColorRow, Menu, Row, Section, ShapeGrid, TextField, Toggle, type Options } from "./InspectorControls";
import { fontChoices, MapSettings, StructureSettings, themeFor, useNativeThemeCatalog, type NativeTheme } from "./InspectorMap";
import { entries } from "./workbookEditing";
import "./Inspector.css";

interface Props {
  initialTab?:"style"|"map"|"structure"|"theme";
  sheet: Sheet;
  selectedTopic: Topic | null;
  layout?: SheetLayout | null;
  onUpdateTopic: (topicId: string, patch: Partial<Topic>) => void;
  onUpdateTopicStyle: (topicId: string, patch: Partial<TopicStyle>) => void;
  onUpdateSheet: (patch: Partial<Sheet>) => void;
}

type Tab = "style" | "map" | "structure";
const quickStyles = [
  {id:"veryImportant", label:"紧急", patch:{fill:"#E64733",border:"#C93524",textColor:"#FFFFFF",bold:true,strikethrough:false}},
  {id:"important", label:"重要", patch:{fill:"#F59E0A",border:"#D98600",textColor:"#17171C",bold:true,strikethrough:false}},
  {id:"crossOut", label:"删除线", patch:{fill:"#E5E7EB",border:"#9CA3AF",textColor:"#6B7280",strikethrough:true}},
] as const;
const defaultStyle: TopicStyle = {shape:"rounded", lineWidth:2,lineStyle:"curve",tapered:false,handDrawn:false};
const traits = [
  ["bold","加粗",Bold], ["italic","斜体",Italic], ["underline","下划线",Underline], ["strikethrough","删除线",Strikethrough],
] as const;
const alignments = [["left","左对齐",AlignLeft],["center","居中对齐",AlignCenter],["right","右对齐",AlignRight]] as const;
const cases = [["","Aa","常规大小写"],["uppercase","AA","全部大写"],["lowercase","aa","全部小写"]] as const;
const weights: Options = [["","自动"],["light","细体"],["regular","常规"],["medium","中等"],["semibold","半粗"],["bold","粗体"],["heavy","特粗"]];
const patterns: Options = [["","自动"],["solid","实线"],["dashed","虚线"],["dotted","点线"]];
const lengths = [0.5,1,1.5,2,3,4,6,8];
const numeric = (values: number[], unit = "", auto = true): Options => [
  ...(auto ? [["","自动"] as const] : []),
  ...values.map(v => [String(v),v+unit] as const),
];
const fonts: Options = [["","系统默认"], ...fontChoices.map(font => [font,font] as const)];
const opacity: Options = [["","自动"], ...[0,0.1,0.25,0.5,0.75,0.9,1].map(v=>[String(v),Math.round(v*100)+"%"] as const)];
const optionalNumber = (value: string) => value === "" ? null : Number(value);
const list = (value: string) => [...new Set(value.split(/[,，、\n]/).map(text=>text.trim()).filter(Boolean))];

function TopicSettings({ sheet, topic, styleChange, change, copiedStyle, setCopiedStyle, updateSheet, palette, layoutNode }: {
  sheet: Sheet; topic: Topic; styleChange: (patch: Partial<TopicStyle>)=>void; change: (patch: Partial<Topic>)=>void;
  updateSheet: (patch: Partial<Sheet>) => void;
  palette?: NativeTheme; layoutNode?: LayoutNode;
  copiedStyle: TopicStyle | null; setCopiedStyle: (value: TopicStyle)=>void;
}) {
  const tr = useInspectorText();
  const s = topic.style;
  const root = topic.id === sheet.root.id;
  const rows = useMemo(() => entries(sheet), [sheet]);
  const inherited = useMemo(() => {
    const byId = new Map(rows.map(row => [row.topic.id, row]));
    let row = byId.get(topic.id);
    while (row) {
      if (row.topic.skeleton) return row.topic.skeleton;
      row = row.parent ? byId.get(row.parent.id) : undefined;
    }
    return sheet.skeleton;
  }, [rows, sheet.skeleton, topic.id]);
  const branch = inherited;
  const skeletons = useAexusStore(state=>state.skeletons);
  const supportsTapered = skeletons.find(item=>item.key===branch)?.supportsTapered ?? false;
  const main = layoutNode?.depth === 1 || sheet.root.children.some(child=>child.id===topic.id);
  const automaticFill = layoutNode?.effectiveFill || (root ? palette?.rootFill : main ? palette?.mainFill : palette?.subFill) || "#808080";
  const automaticBorder = layoutNode?.effectiveBorder || (root ? palette?.rootBorder : main ? palette?.mainBorder : palette?.subBorder) || automaticFill;
  const automaticText = layoutNode?.effectiveText || (root ? palette?.rootText : main ? palette?.mainText : palette?.subText) || "#808080";
  const automaticBranch = layoutNode?.branchColor || palette?.rainbow?.[0] || automaticBorder;
  const [dateError, setDateError] = useState("");
  const task = topic.task;
  const progress = useMemo(() => {
    const subtree = entries({...sheet, root:topic, floating:[]});
    const hasTrackedDescendant = new Set<string>();
    let sum = 0, count = 0;
    for (const {topic:item,parent} of subtree.reverse()) {
      const below = hasTrackedDescendant.has(item.id);
      if (item.task && !below) { sum += item.task.progress; count++; }
      if (parent && (below || item.task)) hasTrackedDescendant.add(parent.id);
    }
    return count ? Math.floor(sum/count) : 0;
  }, [sheet, topic]);
  const changeProgress = (value: number) => {
    if (!task) return;
    const subtree = structuredClone(topic);
    for (const {topic:item} of entries({...sheet,root:subtree,floating:[]})) {
      if (item.task) item.task.progress = value;
    }
    change({task:subtree.task,children:subtree.children});
  };
  const setLevelStyle = () => {
    const copy = structuredClone(sheet);
    const all = entries(copy);
    // Floating topics are first-level peers in the format inspector.
    const levels = new Map<string,number>();
    for (const {topic:item,parent} of all) {
      levels.set(item.id, parent ? (levels.get(parent.id) ?? 0) + 1 : Number(item.id !== copy.root.id));
    }
    const level = levels.get(topic.id);
    for (const {topic:item} of all) if (levels.get(item.id) === level) item.style = {...s};
    updateSheet({root:copy.root,floating:copy.floating});
  };
  const updateDate = (field: "start" | "due", value: string) => {
    if (!task) return;
    const next = {...task, [field]:value || null};
    if (next.start && next.due && next.start > next.due) {
      setDateError("截止日期不能早于开始日期。"); return;
    }
    setDateError(""); change({task:next});
  };

  return <>
    <section className="mi-heading"><small>{tr(root ? "中心主题" : "主题")}</small><strong>{topic.title || tr("未命名主题")}</strong></section>
    <Section title="快捷样式"><div className="mi-quick">
      {quickStyles.map(p=><button key={p.id} data-preset={p.id} aria-pressed={s.quickStyle === p.id} onClick={()=>styleChange({...p.patch,quickStyle:p.id})}>{tr(p.label)}</button>)}
      <button aria-pressed={!s.quickStyle} onClick={()=>change({style:{...defaultStyle}})}>{tr("默认")}</button>
    </div></Section>
    <Section title="形状"><ShapeGrid shape={s.shape} onChange={shape=>styleChange({shape})}/>
      <ColorRow title="填充" value={s.fill} fallback={automaticFill} onChange={fill=>styleChange({fill})}/>
      <Row title="不透明度"><Menu label="填充不透明度" value={s.fillOpacity} options={opacity} onChange={v=>styleChange({fillOpacity:optionalNumber(v)})}/></Row>
      <ColorRow title="边框" value={s.border} fallback={automaticBorder} onChange={border=>styleChange({border})}/>
      <Row title="线宽"><Menu label="边框线宽" value={s.borderWidth} options={numeric([0,...lengths]," pt")} onChange={v=>styleChange({borderWidth:optionalNumber(v)})}/></Row>
      <Row title="线型"><Menu label="边框线型" value={s.borderDash} options={patterns} onChange={v=>styleChange({borderDash:v || null})}/></Row>
      <Toggle label="固定宽度" checked={s.fixedWidth != null} onChange={checked=>styleChange({fixedWidth:checked ? 180 : null})}/>
      {s.fixedWidth != null && <Row title="主题宽度"><Menu label="主题宽度" value={s.fixedWidth} options={numeric([80,120,160,180,200,240,320,480]," pt",false)} onChange={v=>styleChange({fixedWidth:Number(v)})}/></Row>}
    </Section>
    <Section title="文字"><div className="mi-font">
      <Menu label="字体" value={s.fontName} options={fonts} onChange={v=>styleChange({fontName:v || null})}/>
      <Menu label="字号" value={s.fontSize} options={numeric([9,10,11,12,13,14,16,18,20,24,28,32,36,48,64])} onChange={v=>styleChange({fontSize:optionalNumber(v)})}/>
    </div>
      <Row title="字重"><Menu label="字重" value={s.fontWeight} options={weights} onChange={v=>styleChange({fontWeight:v || null})}/></Row>
      <div className="mi-traits">{traits.map(([key,label,Icon])=><button key={key} aria-label={tr(label)} title={tr(label)} aria-pressed={Boolean(s[key])} onClick={()=>styleChange({[key]:!s[key]})}><Icon size={16}/></button>)}</div>
      <Row title="对齐"><div className="mi-inline">{alignments.map(([key,label,Icon])=><button key={key} aria-label={tr(label)} title={tr(label)} aria-pressed={(s.textAlignment || "center") === key} onClick={()=>styleChange({textAlignment:key})}><Icon size={15}/></button>)}</div></Row>
      <Row title="大小写"><div className="mi-inline">{cases.map(([key,text,label])=><button key={key} aria-label={tr(label)} title={tr(label)} aria-pressed={(s.textCase || "") === key} onClick={()=>styleChange({textCase:key || null})}>{text}</button>)}</div></Row>
      <ColorRow title="文字颜色" value={s.textColor} fallback={automaticText} onChange={textColor=>styleChange({textColor})}/>
    </Section>
    <Section title="分支"><div className="mi-lines">{[["curve","曲线","M2 18C22 18 18 4 38 4"],["elbow","折线","M2 18h18V4h18"],["straight","直线","M2 18 38 4"]].map(([key,label,d])=>
      <button key={key} aria-pressed={s.lineStyle === key} onClick={()=>styleChange({lineStyle:key})}><svg width="31" height="16" viewBox="0 0 40 22" aria-hidden="true"><path d={d} stroke="currentColor" strokeWidth="2" fill="none"/></svg>{tr(label)}</button>)}</div>
      <ColorRow title="分支颜色" value={s.branchColor} fallback={automaticBranch} onChange={branchColor=>styleChange({branchColor})}/>
      <Row title="线宽"><Menu label="分支线宽" value={s.lineWidth} options={numeric(lengths," pt",false)} onChange={v=>styleChange({lineWidth:Number(v)})}/></Row>
      <Row title="线型"><Menu label="分支线型" value={s.branchDash} options={patterns} onChange={v=>styleChange({branchDash:v || null})}/></Row>
      <Toggle label="渐细分支" checked={s.tapered} disabled={!supportsTapered} onChange={tapered=>styleChange({tapered})}/>
      <Toggle label="手绘风格" checked={s.handDrawn} onChange={handDrawn=>styleChange({handDrawn})}/>
    </Section>
    <details className="mi-group"><summary>{tr("详情")}</summary>
      <TextField label="标题" value={topic.title} onCommit={v=>change({title:v.trim()})} required/>
      <TextField label="标签" value={topic.labels.join("，")} onCommit={v=>change({labels:list(v)})}/>
      <TextField label="标记" value={topic.markers.join("，")} onCommit={v=>change({markers:list(v)})}/>
      <TextField label="链接" value={topic.link ?? ""} onCommit={v=>change({link:v.trim() || null})}/>
      <TextField label="公式" value={topic.equation ?? ""} onCommit={v=>change({equation:v || null})}/>
      <TextField label="批注框" value={topic.callout ?? ""} onCommit={v=>change({callout:v || null})}/>
      <TextField label="备注" multiline value={topic.notes} onCommit={notes=>change({notes})}/>
    </details>
    <Section title="任务"><Toggle label="启用任务" checked={Boolean(task)} onChange={enabled=>change({task:enabled ? {assignee:"",progress:0} : null})}/>
      {task && <><TextField label="负责人" value={task.assignee} onCommit={assignee=>change({task:{...task,assignee}})}/>
        <Row title="进度"><Menu label="任务进度" value={progress} options={numeric(Array.from({length:21},(_,i)=>i*5),"%",false)} onChange={v=>changeProgress(Number(v))}/></Row>
        <Row title="开始日期"><input type="date" aria-label={tr("开始日期")} max={task.due || undefined} value={task.start ?? ""} onChange={e=>updateDate("start",e.currentTarget.value)}/></Row>
        <Row title="截止日期"><input type="date" aria-label={tr("截止日期")} min={task.start || undefined} value={task.due ?? ""} onChange={e=>updateDate("due",e.currentTarget.value)}/></Row>
        {dateError && <p role="alert">{tr(dateError)}</p>}</>}
    </Section>
    <div className="mi-group mi-pair"><button onClick={()=>setCopiedStyle({...s})}>{tr("复制样式")}</button><button disabled={!copiedStyle} onClick={()=>{if(copiedStyle)change({style:{...copiedStyle}});}}>{tr("粘贴样式")}</button><button className="mi-wide" onClick={setLevelStyle}>{tr("更新同级样式")}</button></div>
  </>;
}

export function FormatInspector({initialTab="style",sheet,layout,selectedTopic,onUpdateSheet,onUpdateTopic,onUpdateTopicStyle}: Props) {
  const tr = useInspectorText();
  const catalog = useNativeThemeCatalog();
  const layoutNode = layout?.sheetId === sheet.id ? layout.nodes.find(n=>n.id===selectedTopic?.id) : undefined;
  const [tab,setTab] = useState<Tab>(initialTab==="theme"?"map":initialTab);
  const [themesOnly,setThemesOnly]=useState(initialTab==="theme");
  const [branchScope,setBranchScope] = useState(false);
  const [copied,setCopied] = useState<TopicStyle | null>(null);
  const skeletons = useAexusStore(state=>state.skeletons);
  const choose = (next: Tab) => {
    setThemesOnly(false);
    if (next === "structure" && tab !== "structure") setBranchScope(Boolean(selectedTopic && selectedTopic.id !== sheet.root.id));
    setTab(next);
  };
  return <aside className="mi-panel" data-map-inspector={themesOnly?"theme":tab} aria-label={tr("格式检查器")} onPointerDown={e=>e.stopPropagation()} onDoubleClick={e=>e.stopPropagation()}>
    <div className="mi-header"><div className="mi-tabs" aria-label={tr("检查器页面")}>
      {([["style","样式"],["map","导图"],["structure","结构"]] as const).map(([id,label])=><button key={id} aria-pressed={tab === id} onClick={()=>choose(id)}>{tr(label)}</button>)}
    </div></div>
    <div className="mi-scroll" key={sheet.id+"/"+tab}>
      {tab === "style" && (selectedTopic ? <TopicSettings key={selectedTopic.id} sheet={sheet} topic={selectedTopic} palette={themeFor(catalog.themes,sheet.theme)} layoutNode={layoutNode} copiedStyle={copied} setCopiedStyle={setCopied} updateSheet={onUpdateSheet}
        change={patch=>onUpdateTopic(selectedTopic.id,patch)} styleChange={patch=>onUpdateTopicStyle(selectedTopic.id,patch)}/> : <p className="mi-empty">{tr("选择一个主题以编辑样式")}</p>)}
      {tab === "map" && <MapSettings sheet={sheet} update={onUpdateSheet} catalog={catalog} themesOnly={themesOnly}/>}
      {tab === "structure" && <StructureSettings sheet={sheet} topic={selectedTopic} skeletons={skeletons} branch={branchScope}
        setBranch={setBranchScope} updateSheet={onUpdateSheet} updateTopic={onUpdateTopic}/>}
    </div>
  </aside>;
}
