import { useInspectorText } from "./InspectorStrings";
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { setAdaptiveDarkCanvas, useAdaptiveDarkCanvas } from "./MapCanvasPreferences";
import { useText } from "../../store/i18n";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { Search } from "lucide-react";
import type { Sheet, SkeletonDescriptor, SkeletonKey, Topic } from "../../types/aexus";
import { ColorRow, Menu, Row, Section, TextField, Toggle } from "./InspectorControls";

export type NativeTheme = Awaited<ReturnType<typeof api.getLiveCodeTemplates>>["themes"][number] &
  Partial<Record<"rootBorder"|"rootText"|"mainFill"|"mainBorder"|"mainText"|"subFill"|"subBorder"|"subText"|"darkCanvasBg"|"lightCanvasBg",string>>;

export function themeFor(themes: NativeTheme[], name: string): NativeTheme | undefined {
  const key = name.trim().toLowerCase();
  return themes.find(item => [item.id,item.nameEn,item.nameZh].some(v=>v.trim().toLowerCase() === key)) ?? themes[0];
}

export function useNativeThemeCatalog() {
  const [attempt, setAttempt] = useState(0);
  const [catalog, setCatalog] = useState<{themes:NativeTheme[]; loading:boolean; error:string}>({themes:[],loading:true,error:""});
  useEffect(() => {
    let active = true;
    setCatalog(previous => ({...previous,loading:true,error:""}));
    api.getLiveCodeTemplates().then(({themes}) => {
      if (active) setCatalog({themes: themes ?? [],loading:false,error:""});
    }).catch(reason => {
      if (active) setCatalog(previous=>({...previous,loading:false,error:String(reason)}));
    });
    return () => { active=false; };
  },[attempt]);
  return {...catalog,retry:()=>setAttempt(n=>n+1)};
}
export const fontChoices = ["Arial", "Georgia", "Helvetica Neue", "PingFang SC", "Microsoft YaHei", "Times New Roman", "Courier New"];
const fonts = [["","系统默认"], ...fontChoices.map(name => [name,name])] as [string,string][];

function previewRGB(color: string | null | undefined): string | null {
  const hex = color?.trim().replace(/^#/, "") ?? "";
  if (/^[a-f\d]{3,4}$/i.test(hex)) return "#" + [...hex.slice(0,3)].map(c => c+c).join("");
  return /^(?:[a-f\d]{6}|[a-f\d]{8})$/i.test(hex) ? "#" + hex.slice(0,6) : null;
}

function canvasDefault(paper: string, adaptive: boolean): string {
  const rgb = Number.parseInt(paper.slice(1),16);
  const brightness = ((rgb >> 16) * .2126 + ((rgb >> 8) & 255) * .7152 + (rgb & 255) * .0722) / 255;
  return adaptive && brightness >= .4 ? "#1A1C21" : paper;
}

export function MapSettings({sheet,update,catalog,themesOnly=false}:{
  themesOnly?:boolean;
  sheet:Sheet; update:(patch:Partial<Sheet>)=>void; catalog:ReturnType<typeof useNativeThemeCatalog>;
}) {
  const t = useText();
  const preset = useAexusStore(state=>state.theme);
  const selected = themeFor(catalog.themes,sheet.theme);
  const adaptive = useAdaptiveDarkCanvas();
  const grid = useRef<HTMLDivElement>(null);
  const [override,setOverride] = useState<string | null>(null);
  useLayoutEffect(() => {
    const workspace = grid.current?.closest<HTMLElement>(".mm-workspace");
    if (!workspace) return;
    const read = () => setOverride(workspace.dataset.theme ?? null);
    read();
    const observer = new MutationObserver(read);
    observer.observe(workspace,{attributes:true,attributeFilter:["data-theme"]});
    return () => observer.disconnect();
  },[]);
  const appearance = override ?? preset;
  const dark = appearance === "darkBlack" || appearance === "softGray";
  const background = sheet.options.background;
  const canvas = canvasDefault(previewRGB(selected?.lightCanvasBg) ?? "#FFFFFF", dark && adaptive && background == null);
  function changeAdaptive(value: boolean) {
    try { setAdaptiveDarkCanvas(value); }
    catch (error) { useAexusStore.getState().showToast(t("画布偏好保存失败","Could not save the canvas preference") + " · " + String(error)); }
  }
  const changeOptions = (patch: Partial<Sheet["options"]>) => update({options:{...sheet.options,...patch}});
  function applyTheme(id: string) {
    if (sheet.theme !== id || sheet.options.background != null) {
      update({theme:id, options:{...sheet.options, background:null}});
    }
  }
  return <>
    <Section title="配色主题">
      {catalog.loading && <p role="status">{t("正在读取配色主题…","Loading color themes…")}</p>}
      {!catalog.loading && (catalog.error || !catalog.themes.length) && <div>
        <p role="status">{catalog.error || t("尚无可用配色主题。","No color themes are available.")}</p>
        <button onClick={catalog.retry}>{t("重新读取","Retry")}</button>
      </div>}
      {dark && adaptive && <small>{t("暗色模式下自动适配浅色主题","Auto-adapts light themes in Dark Mode")}</small>}
      <div className="mi-palettes" ref={grid}>{catalog.themes.map(p => <button aria-pressed={selected?.id===p.id} key={p.id} onClick={()=>applyTheme(p.id)}>
        <span className="mi-chips" aria-hidden="true">{[p.rootFill,...(p.rainbow??[])].map((color,i)=><i key={i} style={{background:color}}/>)}</span>
        {t(p.nameZh,p.nameEn)}
      </button>)}</div>
    </Section>
    {!themesOnly&&<><Section title="背景与主题">
      <ColorRow title="背景颜色" value={background == null ? null : previewRGB(background) ?? canvas} fallback={canvas} onChange={background=>changeOptions({background})}/>
      <Toggle label={t("自适应深色画布","Adaptive dark canvas")} checked={adaptive} onChange={changeAdaptive}/>
      <Toggle label="彩虹分支" checked={sheet.options.rainbow} onChange={rainbow => changeOptions({rainbow})}/>
      <Row title="全局字体"><Menu label="全局字体" value={sheet.globalFont} options={fonts} onChange={v => update({globalFont: v || null})}/></Row>
    </Section>
    <Section title="导图布局与选项">
      <Toggle label="自动平衡" checked={sheet.options.autoBalance} onChange={autoBalance => changeOptions({autoBalance})}/>
      <Toggle label="紧凑导图" checked={sheet.options.compact} onChange={compact => changeOptions({compact})}/>
      <Toggle label="自由布局" checked={sheet.options.freePosition} onChange={freePosition => changeOptions({freePosition})}/>
      <Toggle label="允许主题重叠" checked={sheet.allowOverlap} onChange={allowOverlap => update({allowOverlap})}/>
      <Toggle label="渐细连线" checked={sheet.taperedDefault} onChange={taperedDefault => update({taperedDefault})}/>
      <Toggle label="显示图标图例" checked={sheet.showLegend} onChange={showLegend => update({showLegend})}/>
      <Row title="编号"><Menu label="编号" value={sheet.options.numbering ? sheet.numberingStyle || "1.1" : ""} options={[["","无"],["1.1","1.1"],["A.a","A.a"],["I.i","I.i"]]}
        onChange={style => update({ options: {...sheet.options, numbering: Boolean(style)}, numberingStyle: style || null })}/></Row>
    </Section>
    <Section title="画布"><TextField label="名称" value={sheet.title} required onCommit={title => update({title:title.trim()})}/></Section></>}
  </>;
}

const skeletonEnglish: Record<SkeletonKey,string> = {
  mindmap: "Mind map", clockwise: "Clockwise", counterclockwise: "Counterclockwise",
  left: "Left map", right: "Right map", logic: "Right logic", logicLeft: "Left logic",
  bracket: "Right bracket", bracketLeft: "Left bracket", organization: "Organization",
  organizationUp: "Upward organization", tree: "Right tree", treeLeft: "Left tree",
  timelineHorizontal: "Horizontal timeline", timelineHorizontalUp: "Upper timeline",
  timelineHorizontalDown: "Lower timeline", timelineVertical: "Vertical timeline",
  fishboneLeft: "Left fishbone", fishboneRight: "Right fishbone", matrix: "Row matrix",
  matrixColumn: "Column matrix", treeTable: "Tree table", treeTableVertical: "Vertical tree table",
};

function layoutFamily(key: SkeletonKey): string {
  if (key.startsWith("fishbone")) return "鱼骨图";
  if (key.startsWith("timeline")) return "时间轴";
  if (key.startsWith("matrix") || key.startsWith("treeTable")) return "矩阵与表格";
  if (key.startsWith("organization")) return "组织结构";
  if (key.startsWith("tree") || key.startsWith("logic") || key.startsWith("bracket")) return "树状与逻辑";
  return "思维导图";
}

function LayoutGlyph({ layout }: { layout: SkeletonKey }) {
  let lines: string;
  let transform = "";
  const family = layoutFamily(layout);
  if (family === "鱼骨图") {
    lines = "M4 15h42l-5-4m5 4-5 4M13 15 7 5m15 10 6 9m5-9L27 5";
    if (layout === "fishboneLeft") transform = "translate(50 0) scale(-1 1)";
  } else if (family === "时间轴") {
    lines = layout === "timelineHorizontalDown" ? "M4 13h42M12 13v8h6m7-8v8h6m7-8v8h6" : layout === "timelineHorizontalUp" ? "M4 18h42M12 18V8h6m7 10V8h6m7 10V8h6" : "M4 15h42M12 15V5h6m6 10v9h6m6-9V5h6";
    if (layout === "timelineVertical") {lines="M21 2v26m0-23h12m-12 8H8m13 9h12";}
  } else if (family === "矩阵与表格") {
    lines = "M4 3h42v24H4ZM4 10h42M4 18h42M18 3v24" + (layout === "matrixColumn" || layout === "treeTableVertical" ? "M31 3v24" : "");
    if (layout.startsWith("treeTable")) lines += "M7 12v11h5m-5-9h5";
  } else if (family === "组织结构") {
    lines = "M20 3h10v5H20zM25 8v5M9 13h32M9 13v6m16-6v6m16-6v6M4 19h10v6H4Zm16 0h10v6H20Zm16 0h10v6H36Z";
    if (layout === "organizationUp") transform = "translate(0 30) scale(1 -1)";
  } else if (family === "树状与逻辑" || layout === "left" || layout === "right") {
    lines = layout.startsWith("bracket") ? "M4 12h11v6H4zM17 15q7 0 7-8t8-4m-15 12q7 0 7 8t8 4M32 3h12m-20 12h20m-12 12h12" : "M3 12h12v6H3zM15 15h6V5h10m-10 10h10m-10 0v10h10M31 3h14v4H31zm0 10h14v4H31zm0 10h14v4H31z";
    if (layout.endsWith("Left") || layout === "left") transform = "translate(50 0) scale(-1 1)";
  } else {
    lines = "M18 12h14v6H18zM18 15C12 15 13 5 7 5H2m16 10C12 15 13 25 7 25H2m30-10c6 0 5-10 11-10h5m-16 10c6 0 5 10 11 10h5";
    if (layout === "clockwise") lines += "M33 1l5 2-3 3";
    if (layout === "counterclockwise") lines += "M17 1l-5 2 3 3";
  }
  return <svg viewBox="0 0 50 30" width="49" height="30" aria-hidden="true"><path d={lines} transform={transform} fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinejoin="round"/></svg>;
}

export function StructureSettings({ sheet, topic, skeletons, branch, setBranch, updateSheet, updateTopic }: {
  sheet: Sheet; topic: Topic | null; skeletons: SkeletonDescriptor[]; branch: boolean; setBranch: (branch: boolean) => void;
  updateSheet: (patch: Partial<Sheet>) => void; updateTopic: (id: string, patch: Partial<Topic>) => void;
}) {
  const tr = useInspectorText();
  const t = useText();
  const [query, setQuery] = useState("");
  const scoped = branch && topic !== null && topic.id !== sheet.root.id;
  const requiresBranch = branch && !scoped;
  const chosen = scoped ? topic.skeleton ?? sheet.skeleton : sheet.skeleton;
  const groups = new Map<string, SkeletonDescriptor[]>();
  skeletons.filter(item => (item.title+" "+item.key+" "+tr(layoutFamily(item.key))+" "+skeletonEnglish[item.key]).toLowerCase().includes(query.toLowerCase().trim())).forEach(item => {
    const name = layoutFamily(item.key);
    groups.set(name, [...(groups.get(name) ?? []), item]);
  });
  return <><Section title="布局范围"><div className="mi-pair">
    <button aria-pressed={!branch} onClick={() => setBranch(false)}>{tr("整个导图")}</button>
    <button aria-pressed={branch} disabled={!topic || topic.id === sheet.root.id} onClick={() => setBranch(true)}>{tr("选中分支")}</button>
  </div>{scoped && <button className="mi-full" disabled={!topic.skeleton} onClick={() => updateTopic(topic.id,{skeleton:null})}>{tr("继承导图结构")}</button>}
  <label className="mi-search"><Search size={14}/><input aria-label={tr("搜索结构")} type="search" placeholder={tr("搜索结构…")} value={query} onChange={e=>setQuery(e.currentTarget.value)}/></label>
  </Section>
  {[...groups.entries()].map(([name, items])=><Section key={name} title={name}><div className="mi-layouts">
    {items.map(item=><button key={item.key} disabled={requiresBranch} aria-pressed={!requiresBranch && chosen === item.key} onClick={()=>{
      if (scoped) updateTopic(topic.id,{skeleton:item.key}); else updateSheet({skeleton:item.key});
    }}><LayoutGlyph layout={item.key}/><span>{t(item.title,skeletonEnglish[item.key])}</span></button>)}
  </div></Section>)}
  {groups.size === 0 && <p className="mi-empty">{tr(skeletons.length === 0 ? "尚未载入布局目录" : "没有匹配的布局")}</p>}</>;
}
