import { useReaderPopover } from "./useReaderPopover";
import { useCoalescedRange } from "../reader/readerRangeDrag";
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { Check, ChevronDown, Minus, Plus } from "lucide-react";
import { ReaderGlyph } from "./ReaderGlyph";
import { splitGlyphFor } from "../study/StudyPopoverPanels";
import { dispatchLiveCommand, type LiveResult } from "../../store/liveCommands";
import { canLeaveReader } from "../../store/useNotebookSession";
import { useAexusFields } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { HIGHLIGHT_PALETTE, type SplitOrientation, type StudySet } from "../../types/aexus";
import { THEME_OPTIONS } from "../../types/themePresets";
import { AxSelect } from "./AxSelect";
import { CommonDialog } from "./CommonDialog";
import { GLOBAL_EXCERPT_INSERTION_MODE_KEY, resolveGlobalInsertionMode } from "../study/excerptInsertionModes";
import { ExcerptInsertionModeControl } from "../study/ExcerptInsertionModeControl";
import "./readingAppearance.css";

export type StudyReadingOption = "autoAddToMindMap" | "autoOcr";
export interface ReadingAppearanceBindings {
  documentId?: string | null;
  colorIndex?: number;
  onColor?: (index: number) => void | Promise<void>;
  onSplit?: (orientation: SplitOrientation) => void | Promise<void>;
  onStudyOption?: <K extends StudyReadingOption>(key: K, value: StudySet[K]) => void | Promise<void>;
  onMapLayout?: (style: string) => void | Promise<void>;
  continuousPdfSpread?: boolean;
  markdownPaging?: boolean;
}
const fonts = [["system","系统字体","System"],["serif","衬线字体","Serif"],["sans","无衬线字体","Sans serif"],["rounded","圆体","Rounded"],["monospaced","等宽字体","Monospace"]] as const;
const splitModes = [["leftMapRightDoc","左脑图 · 右文档","Map left · Document right"],["leftDocRightMap","左文档 · 右脑图","Document left · Map right"],["topDocBottomMap","上文档 · 下脑图","Document above map"],["topMapBottomDoc","上脑图 · 下文档","Map above document"]] as const;
const mapStyles = [["treeRight","经典树图","Classic tree"],["framework","框架","Framework"],["treeDown","向下均衡","Balanced tree"],["radial","放射","Radial"],["freeform","自由布局","Freeform"]] as const;
const studyFlags = [["autoAddToMindMap","自动添加新摘录到脑图","Add new excerpts to the map"],["autoOcr","自动识别截图中的文字","Recognize text in captures"]] as const;
const swatches = ["Pale lemon","Pale mint","Sky blue","Cherry blossom","Lemon yellow","Bright green","Glacier cyan","Crimson","Amber","Teal","Royal blue","Carmine","White","Silver","Slate","Lilac"];
const defaults: Record<string,string> = {"reader.epub-font":"system","reader.epub-font-size":"16","reader.epub-line-spacing":"1.5","reader.epub-paragraph-spacing":"0.6","reader.epub-margin":"52","reader.epub-justified":"true"};
type View = {doc: string; mode: string; zoom: number};

function readView(report: LiveResult, id: string): View | null {
  const viewport = report.viewport as Partial<{documentID:string;displayMode:string;zoomScale:number}> | undefined;
  if (!viewport || viewport.documentID !== id || !viewport.displayMode || typeof viewport.zoomScale !== "number" || !Number.isFinite(viewport.zoomScale)) return null;
  return {doc:id,mode:viewport.displayMode,zoom:viewport.zoomScale};
}
function currentReader(id: string | undefined) {
  return Array.from(document.querySelectorAll<HTMLElement>(".ar-reader[data-reader-role='primary']")).find(el => el.dataset.readerDocumentId === id && el.offsetWidth && el.offsetHeight);
}

function SettingSwitch({label, hint, on, disabled, change}:{label:string;hint?:string;on:boolean;disabled?:boolean;change:(on:boolean)=>void}) {
  return <label className="ax-read-switch"><span>{label}{hint && <small>{hint}</small>}</span>
    <input type="checkbox" role="switch" aria-label={label} checked={on} disabled={disabled} onChange={e=>change(e.currentTarget.checked)}/></label>;
}
function Metric({label,value,min,max,step,format,disabled,commit,reset}:{label:string;value:number;min:number;max:number;step:number;format:(n:number)=>string;disabled?:boolean;commit:(n:number)=>Promise<void>;reset?:number}) {
  const {draft,change}=useCoalescedRange(value,commit);
  return <div className="ax-read-metric"><span>{label}</span><input aria-label={label} type="range" min={min} max={max} step={step}
    value={draft} aria-valuetext={format(draft)} disabled={disabled} onChange={e=>void change(e.currentTarget.valueAsNumber)}/>
    {reset!==undefined?<button disabled={disabled} type="button" title={label+" 100%"} onClick={()=>void change(reset)}>{format(draft)}</button>:<output>{format(draft)}</output>}</div>;
}

export function ReadingAppearancePanel({reading,onClose}:{reading?:ReadingAppearanceBindings;onClose:()=>void}) {
  const t=useText();
  const { route, dbPath, documents, studySets, theme, settings, setTheme, setSetting } = useAexusFields("route", "dbPath", "documents", "studySets", "theme", "settings", "setTheme", "setSetting");
  const study=route.kind==="study"?studySets.find(item=>item.id===route.studySetId&&!item.isTrashed):undefined;
  const id=reading?.documentId ?? (route.kind==="document"?route.documentId:study?.activeDocumentID ?? study?.documentIDs[0]);
  const doc=documents.find(item=>item.id===id&&!item.isTrashed);
  const [layoutChanged,setLayoutChanged]=useState(false);
  function dismiss(){
    onClose();
    if(layoutChanged)queueMicrotask(()=>currentReader(id)?.querySelector<HTMLElement>(".ar-reader-scroll")?.focus({preventScroll:true}));
  }
  useReaderPopover(true,dismiss);
  const [expanded,setExpanded]=useState(false),[busy,setBusy]=useState(false),[error,setError]=useState("");
  const [view,setView]=useState<View|null>(null),[nav,setNav]=useState(false),[research,setResearch]=useState(false);
  const [hasReader,setHasReader]=useState(false),[hasMapCanvas,setHasMapCanvas]=useState(false);
  const [position,setPosition] = useState<{left:number;top:number;maxHeight?:number}>();
  useLayoutEffect(()=>{
    if (route.kind !== "document" && route.kind !== "study") return;
    const anchor = route.kind === "document"
      ? document.querySelector("[data-doc-popover-toggle]")
      : document.querySelector(".study-toolbar");
    if (!anchor) return;
    function place() {
      const rect = anchor!.getBoundingClientRect();
      if (!(rect.width > 0 && rect.height > 0)) {
        setPosition(undefined);
        return;
      }
      const gap = route.kind === "document" ? 15 : 4;
      const desiredTop = rect.bottom + gap;
      const desiredHeight = expanded ? Math.min(680, innerHeight - 24) : 348;
      const top = Math.max(8, Math.min(desiredTop, Math.max(8, innerHeight - desiredHeight - 8)));
      const maxHeight = Math.min(680, Math.max(240, innerHeight - top - 12));
      const panelWidth = 352;
      const left = route.kind === "document"
        ? Math.max(12, Math.min(innerWidth - panelWidth - 12, rect.left + rect.width / 2 - panelWidth / 2))
        : Math.max(12, innerWidth - panelWidth - 16);
      setPosition({ left, top, maxHeight });
    }
    place();
    window.addEventListener("resize",place);
    return ()=>window.removeEventListener("resize",place);
  },[route, expanded]);
  const [cropped,setCropped]=useState(doc?.smartCropEnabled??false);
  const life=useRef<AbortController|null>(null),locked=useRef(false);
  const setting=(key:string,fallback:string)=>settings[key]??fallback;
  const numeric=(key:string,fallback:number)=>{const n=Number(settings[key]);return Number.isFinite(n)?n:fallback;};
  const pdf=doc?.format==="pdf",epub=doc?.format==="epub",reflowable=epub||doc?.format==="markdown",paged=pdf||reflowable&&reading?.markdownPaging===true;
  const mode=view&&view.doc===id?view.mode:null,zoom=view?.doc===id?view?.zoom:undefined;
  const immersive=settings["reader.immersive"]==="true",studyID=study?.id;
  useLayoutEffect(()=>{
    const signal=new AbortController(); life.current=signal;locked.current=false;setBusy(false);setView(null);setError("");setCropped(doc?.smartCropEnabled??false);
    let retryTimer: number | undefined;
    const probe=(attempt:number)=>{
      if(signal.signal.aborted)return;
      const reader=currentReader(id);
      setHasReader(Boolean(doc&&reader));
      setHasMapCanvas(Boolean(document.querySelector(".study-shell .gs-canvas")?.getClientRects().length));
      setNav(!!reader?.querySelector(".ar-reader-nav"));
      setResearch(!!reader?.closest(".study-shell,.doc-ws")?.querySelector(".study-research"));
      if(id&&reader){
        void dispatchLiveCommand({id:crypto.randomUUID(),command:"reader.viewport",args:{},documentID:id,studySetID:studyID,signal:signal.signal})
          .then(r=>{if(!signal.signal.aborted)setView(readView(r,id));})
          .catch(()=>{if(!signal.signal.aborted&&attempt<4)retryTimer=window.setTimeout(()=>probe(attempt+1),200);});
      }else if(id&&attempt<4){
        retryTimer=window.setTimeout(()=>probe(attempt+1),200);
      }
    };
    probe(0);
    return ()=>{window.clearTimeout(retryTimer);signal.abort();};
  },[id,studyID,dbPath,route,expanded,study?.viewMode,study?.splitOrientation]);
  useEffect(()=>{setCropped(doc?.smartCropEnabled??false);},[id,doc?.smartCropEnabled]);
  function run(action:()=>Promise<unknown>|void) {
    if(locked.current) return;locked.current=true;setError("");setBusy(true);
    const signal=life.current?.signal;
    void Promise.resolve().then(action).catch(cause=>{if(!signal?.aborted)setError(String(cause));})
      .finally(()=>{if(life.current?.signal===signal&&!signal?.aborted){locked.current=false;setBusy(false);}});
  }
  async function owner(command:string,value?:string) {
    const signal=life.current?.signal;
    if(signal?.aborted) throw new Error(t("阅读器已关闭","The reader has closed"));
    const report=await dispatchLiveCommand({id:crypto.randomUUID(),command,args:value===undefined?{}:{value},documentID:command==="mind.fit"?null:id,studySetID:studyID,signal});
    if(!signal?.aborted && id && report.viewport){const next=readView(report,id);if(next)setView(next);}
    if(command==="reader.mode")setLayoutChanged(true);
    return report;
  }
  async function writeMetric(key:string,value:number) {
    const signal=life.current?.signal;
    const ok=await setSetting(key,String(value));
    if(!ok){
      const msg=t("设置保存失败","Could not save the setting");
      if(!signal?.aborted)setError(msg);
      throw new Error(msg);
    }
    if(!signal?.aborted)setError("");
  }
  const save=(key:string,value:string)=>run(async()=>{
    const ok=await setSetting(key,value);
    if(!ok)throw new Error(t("设置保存失败","Could not save the setting"));
    if(key==="reader.two-page-continuous")setLayoutChanged(true);
  });
  const activeReader=hasReader&&!busy,canPage=activeReader&&paged&&mode!=null;
  const metric=(key:string,zh:string,en:string,min:number,max:number,step:number,digits:number)=> <Metric key={key} label={t(zh,en)}
    value={numeric(key,Number(defaults[key]))} min={min} max={max} step={step} format={v=>v.toFixed(digits)}
    disabled={busy} commit={v=>writeMetric(key,v)}/>;
  const toggleSetting=(key:string,zh:string,en:string,fallback:boolean,disabled=false,hint?:string)=>
    <SettingSwitch label={t(zh,en)} hint={hint} on={setting(key,String(fallback))==="true"} disabled={disabled||busy} change={v=>{
      if(key==="reader.immersive" && !canLeaveReader())return;
      save(key,String(v));
    }}/>;
  return <CommonDialog title={study?t("学习集阅读设置","Study reading settings"):t("文档阅读设置","Document reading settings")} variant="theme-right" position={position} appearanceExpanded={expanded} onDismiss={dismiss} restoreFocus={!layoutChanged}>
    <section className="ax-reading-panel" data-appearance-expanded={expanded} aria-busy={busy}>
      <Metric label={t("文档亮度","Document brightness")} value={numeric("reader.brightness",1)} min={.25} max={1} step={.01}
        format={v=>Math.round(v*100)+"%"} disabled={!activeReader} commit={v=>writeMetric("reader.brightness",v)} reset={1}/>
      {doc&&doc.format!=="media"&&<div className="ax-read-inline"><span>{t("缩放","Zoom")}</span><div className="ax-read-zoom">
            <button disabled={!activeReader||zoom===undefined||zoom<=.25} aria-label={t("缩小文档","Zoom out")} onClick={()=>run(()=>owner("reader.zoom",String(Math.max(.25,Number(((zoom??1)-.15).toFixed(2))))))}><Minus size={14}/></button>
            <button disabled={!activeReader||zoom===undefined} aria-label={t("恢复文档缩放为 100%","Reset zoom to 100%")} onClick={()=>run(()=>owner("reader.zoom","1"))}>{zoom===undefined?"—":Math.round(zoom*100)+"%"}</button>
            <button disabled={!activeReader||zoom===undefined||zoom>=5} aria-label={t("放大文档","Zoom in")} onClick={()=>run(()=>owner("reader.zoom",String(Math.min(5,Number(((zoom??1)+.15).toFixed(2))))))}><Plus size={14}/></button></div></div>}
      <div className="ax-read-section"><h3>{t("翻页模式","Reading direction")}</h3>
        <div className="ax-read-segments" role="group" aria-label={t("翻页模式","Reading direction")}>{[["singlePage","翻页阅读","Paged"],["continuous","竖向阅读","Vertical"]] .map(([key,zh,en])=>
          <button type="button" key={key} disabled={!canPage} aria-pressed={key==="continuous"?mode==="continuous":mode==="singlePage"||mode==="twoPage"}
            onClick={()=>{if(!(key==="singlePage"&&mode==="twoPage"))run(()=>owner("reader.mode",key));}}>{t(zh,en)}</button>)}</div>
        {(pdf||epub)&&<SettingSwitch label={t("双页模式","Two-page spread")} disabled={!canPage||mode==="continuous"&&(!pdf||!reading?.continuousPdfSpread)}
          on={mode==="twoPage"||mode==="continuous"&&pdf&&settings["reader.two-page-continuous"]==="true"}
          change={value=>mode==="continuous"?save("reader.two-page-continuous",String(value)):run(()=>owner("reader.mode",value?"twoPage":"singlePage"))}/>}
        {doc?.format==="image"&&<small>{t("图片可缩放与拖动查看","Zoom or drag to view the image")}</small>}</div>
      <div className="ax-read-section"><h3>{t("主题","Theme")}</h3><div className="ax-read-segments" role="group" aria-label={t("主题","Theme")}>
        {THEME_OPTIONS.map(({preset,label,englishLabel})=><button type="button" disabled={busy} key={preset} aria-pressed={theme===preset} onClick={()=>run(async()=>{const ok=await setTheme(preset);if(ok===false)throw new Error(t("主题保存失败","Could not save theme"));})}>{t(label,englishLabel)}</button>)}</div></div>
      {reflowable&&<div className="ax-read-section ax-type-settings">
        <label className="ax-read-inline"><strong>{t("字体","Font")}</strong><AxSelect aria-label={t("排版字体","Typography font")} disabled={busy}
          value={setting("reader.epub-font","system")} options={fonts.map(([key,zh,en])=>({value:key,label:t(zh,en)}))} onChange={v=>save("reader.epub-font",v)}/></label>
        {metric("reader.epub-font-size","字号","Type size",10,40,1,0)}{metric("reader.epub-line-spacing","行距","Line spacing",1,2.4,.05,2)}</div>}
      <button type="button" data-ax-control="appearance-more" aria-expanded={expanded} aria-controls="ax-reading-more" className="ax-read-more"
        onClick={()=>setExpanded(v=>!v)}>{expanded?t("收起设置","Fewer settings"):t("更多设置","More settings")}<ChevronDown size={11}/></button>
      {expanded&&<div id="ax-reading-more" className={"ax-reading-more-content"+(reflowable?" is-epub":"")}>
        {reflowable&&<div className="ax-read-section">{metric("reader.epub-margin","页边距","Page margin",16,100,2,0)}
          {metric("reader.epub-paragraph-spacing","段间距","Paragraph spacing",0,2,.1,1)}
          {toggleSetting("reader.epub-justified","两端对齐","Justify text",true)}
          <button className="ax-read-plain" disabled={busy} onClick={()=>run(async()=>{for(const [key,value] of Object.entries(defaults)){const ok=await setSetting(key,value);if(ok===false)throw new Error(t("恢复默认排版失败","Could not restore default typography"));}})}>{t("恢复默认排版","Restore default typography")}</button></div>}
        {study&&reading?.onStudyOption&&<div className="ax-read-section ax-reading-divider">
          {studyFlags.map(([key,zh,en])=><SettingSwitch key={key} label={t(zh,en)} on={study[key]} disabled={busy} change={value=>run(()=>reading.onStudyOption?.(key,value))}/>)}
          <ExcerptInsertionModeControl label={t("全局摘录归位","Global excerpt placement")}
            value={resolveGlobalInsertionMode(settings)} disabled={busy} onChange={mode=>save(GLOBAL_EXCERPT_INSERTION_MODE_KEY,mode)}/>
        </div>}
        <div className="ax-read-section ax-reading-divider">
          {toggleSetting("reader.shows-progress","显示滚动条","Show reading progress",true,!hasReader||immersive||doc?.format==="media",t("阅读进度与前后视图跳转","Reading progress and back/forward navigation"))}
          {toggleSetting("reader.shows-annotations","显示标注","Show annotations",true,!hasReader||doc?.format==="media",t("摘录与手写标注","Excerpts and handwritten annotations"))}
          <SettingSwitch label={t("显示书页查找器","Show page navigator")} hint={t("目录、缩略图、书签、手写与卡片","Contents, thumbnails, bookmarks, handwriting and cards")}
            on={nav} disabled={!activeReader||immersive} change={value=>run(async()=>{const response=await owner("reader.sidebar",String(value));setNav(response.navigatorVisible===true);})}/>
          <SettingSwitch label={t("显示研究侧栏","Show research sidebar")} on={study?research:settings["reader.inspector-visible"]==="true"} disabled={!activeReader||immersive}
            change={value=>run(async()=>{if(study){const result=await owner("reader.inspector",String(value));setResearch(result.inspector===true);}else{const ok=await setSetting("reader.inspector-visible",String(value));if(ok===false)throw new Error(t("设置保存失败","Could not save the setting"));}})}/>
          {toggleSetting("reader.immersive","沉浸阅读","Immersive reading",false,!hasReader,t("收起工具栏与侧栏，专注文档","Hide toolbars and sidebars while reading"))}
        </div>
        <div className="ax-read-section ax-reading-divider">
          {toggleSetting("reader.preserve-image-colors","暗黑模式下图片颜色校正","Keep original image colors in dark mode",true)}
          {toggleSetting("excerpt.recall-mask","回忆模式","Recall mode",false,false,t("遮挡荧光标记与重点挖空","Mask highlights and cloze prompts"))}
          {pdf&&<SettingSwitch label={t("智能裁边切除页边多余留白","Smart crop margins")} on={cropped} disabled={!activeReader}
            change={value=>run(async()=>{const result=await owner("reader.crop",String(value));setCropped(result.smartCropEnabled===true);})}/>}
        </div>
        {study&&reading?.onSplit&&<div className="ax-read-section ax-reading-divider"><div className="ax-read-inline"><h3>{t("分屏与脑图","Split view and mind map")}</h3>
          <button className="ax-read-plain" disabled={busy||!hasMapCanvas} onClick={()=>run(()=>owner("mind.fit"))}>{t("适应屏幕","Fit to screen")}</button></div>
          <div className="ax-read-splits">{splitModes.map(([key,zh,en])=><button key={key} type="button" aria-pressed={study.splitOrientation===key&&study.viewMode.startsWith("split")} disabled={busy} onClick={()=>run(()=>reading.onSplit?.(key))}><ReaderGlyph kind={splitGlyphFor(key)} size={14}/><span>{t(zh,en)}</span></button>)}</div>
          {reading.onMapLayout&&<div className="ax-read-maps">{mapStyles.map(([key,zh,en])=><button key={key} type="button" disabled={busy} aria-pressed={study.layoutStyle===key} onClick={()=>run(()=>reading.onMapLayout?.(key))}><ReaderGlyph kind="mindMapTree" size={13}/><span>{t(zh,en)}</span></button>)}</div>}
        </div>}
        {reading?.onColor&&<div className="ax-read-section ax-reading-divider"><div className="ax-read-inline"><h3>{study?t("摘录与分支颜色","Excerpt and branch color"):t("摘录颜色","Excerpt color")}</h3>
          {reading.colorIndex!==undefined&&HIGHLIGHT_PALETTE[reading.colorIndex]&&<small>{t(HIGHLIGHT_PALETTE[reading.colorIndex].name,swatches[reading.colorIndex])}</small>}</div>
          <div className="ax-read-colors">{HIGHLIGHT_PALETTE.map((sw,i)=><button type="button" key={sw.index} title={t(sw.name,swatches[i])} aria-label={t(sw.name,swatches[i])} aria-pressed={reading.colorIndex===sw.index}
            disabled={busy} onClick={()=>run(()=>reading.onColor?.(sw.index))}><i style={{backgroundColor:sw.base}}>{reading.colorIndex===sw.index&&<Check size={13}/>}</i></button>)}</div></div>}
      </div>}
      {error&&<div role="alert" className="ax-error">{error}</div>}
    </section>
  </CommonDialog>;
}
