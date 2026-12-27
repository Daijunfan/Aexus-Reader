import { useReaderPopover } from "./useReaderPopover";
import { useCoalescedRange } from "../reader/readerRangeDrag";
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { Check, ChevronDown, Minus, Plus } from "lucide-react";
import { dispatchLiveCommand, type LiveResult } from "../../store/liveCommands";
import { useAexusFields } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { HIGHLIGHT_PALETTE, type SplitOrientation, type StudySet } from "../../types/aexus";
import { THEME_OPTIONS } from "../../types/themePresets";
import { CommonDialog } from "./CommonDialog";
import { MARKDOWN_WIDTH_DEFAULT, MARKDOWN_WIDTH_FULL, MARKDOWN_WIDTH_KEY, MARKDOWN_WIDTH_MIN } from "../reader/markdownTypography";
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
    {reset!==undefined?<button disabled={disabled} type="button" title={label+" "+format(reset)} onClick={()=>void change(reset)}>{format(draft)}</button>:<output>{format(draft)}</output>}</div>;
}

export function ReadingAppearancePanel({reading,onClose}:{reading?:ReadingAppearanceBindings;onClose:()=>void}) {
  const t=useText();
  const { route, dbPath, documents, studySets, theme, settings, setTheme, setSetting, setShowPreferences } = useAexusFields("route", "dbPath", "documents", "studySets", "theme", "settings", "setTheme", "setSetting", "setShowPreferences");
  const study=route.kind==="study"?studySets.find(item=>item.id===route.studySetId&&!item.isTrashed):undefined;
  const id=reading?.documentId ?? (route.kind==="document"?route.documentId:study?.activeDocumentID ?? study?.documentIDs[0]);
  const doc=documents.find(item=>item.id===id&&!item.isTrashed);
  const [layoutChanged,setLayoutChanged]=useState(false);
  function dismiss(){
    onClose();
    if(layoutChanged)queueMicrotask(()=>currentReader(id)?.querySelector<HTMLElement>(".ar-reader-scroll")?.focus({preventScroll:true}));
  }
  useReaderPopover(true,dismiss);
  const actual=doc?currentReader(doc.id):undefined;
  const [expanded,setExpanded]=useState(false),[busy,setBusy]=useState(false),[error,setError]=useState("");
  const [view,setView]=useState<View|null>(null);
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
      const desiredHeight = expanded ? Math.min(760, innerHeight - 24) : 348;
      const top = Math.max(8, Math.min(desiredTop, Math.max(8, innerHeight - desiredHeight - 8)));
      const maxHeight = Math.max(240, innerHeight - top - 12);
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
  const pdf=doc?.format==="pdf",epub=doc?.format==="epub",markdown=doc?.format==="markdown",reflowable=epub||markdown,paged=pdf||reflowable&&reading?.markdownPaging===true;
  const mode=view&&view.doc===id?view.mode:null,zoom=view?.doc===id?view?.zoom:undefined;
  const immersive=settings["reader.immersive"]==="true",studyID=study?.id;
  useLayoutEffect(()=>{
    const signal=new AbortController(); life.current=signal;locked.current=false;setBusy(false);setView(null);setError("");setCropped(doc?.smartCropEnabled??false);
    const reader=currentReader(id);
    if(id&&reader) void dispatchLiveCommand({id:crypto.randomUUID(),command:"reader.viewport",args:{},documentID:id,studySetID:studyID,signal:signal.signal})
      .then(r=>{if(!signal.signal.aborted)setView(readView(r,id));}).catch(cause=>{if(!signal.signal.aborted)setError(String(cause));});
    return ()=>{signal.abort();};
  },[id,studyID,dbPath,route]);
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
    if(command==="reader.mode")setLayoutChanged(true);
    const report=await dispatchLiveCommand({id:crypto.randomUUID(),command,args:value===undefined?{}:{value},documentID:command==="mind.fit"?null:id,studySetID:studyID,signal});
    if(!signal?.aborted && id && report.viewport){const next=readView(report,id);if(next)setView(next);}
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
  const activeReader=!!actual&&!busy,canPage=activeReader&&paged&&mode!=null;
  const metric=(key:string,zh:string,en:string,min:number,max:number,step:number,digits:number)=> <Metric key={key} label={t(zh,en)}
    value={numeric(key,Number(defaults[key]))} min={min} max={max} step={step} format={v=>v.toFixed(digits)}
    disabled={busy} commit={v=>writeMetric(key,v)}/>;
  const toggleSetting=(key:string,zh:string,en:string,fallback:boolean,disabled=false,hint?:string)=>
    <SettingSwitch label={t(zh,en)} hint={hint} on={setting(key,String(fallback))==="true"} disabled={disabled||busy} change={v=>save(key,String(v))}/>;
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
        <label className="ax-read-inline"><strong>{t("字体","Font")}</strong><select aria-label={t("排版字体","Typography font")} disabled={busy}
          value={setting("reader.epub-font","system")} onChange={e=>save("reader.epub-font",e.currentTarget.value)}>{fonts.map(([key,zh,en])=><option key={key} value={key}>{t(zh,en)}</option>)}</select></label>
        {metric("reader.epub-font-size","字号","Type size",10,40,1,0)}{metric("reader.epub-line-spacing","行距","Line spacing",1,2.4,.05,2)}</div>}
      {markdown&&<div className="ax-read-section ax-type-settings">
        <div className="ax-read-inline"><strong>{t("Markdown 排版","Markdown typography")}</strong>
          <button type="button" className="ax-read-plain" disabled={busy} onClick={()=>{onClose();setShowPreferences(true);}}>{t("字体设置","Fonts")}</button></div>
        {metric("reader.epub-font-size","字号","Type size",10,40,1,0)}
        {metric("reader.epub-line-spacing","行距","Line spacing",1,2.4,.05,2)}
        <Metric label={t("显示宽度","Reading width")} value={numeric(MARKDOWN_WIDTH_KEY,MARKDOWN_WIDTH_DEFAULT)}
          min={MARKDOWN_WIDTH_MIN} max={MARKDOWN_WIDTH_FULL} step={5}
          format={v=>v>=MARKDOWN_WIDTH_FULL?t("全宽","Full"):Math.round(v)+"ch"}
          disabled={busy} commit={v=>writeMetric(MARKDOWN_WIDTH_KEY,Math.round(v))} reset={MARKDOWN_WIDTH_DEFAULT}/>
      </div>}
      <button type="button" data-ax-control="appearance-more" aria-expanded={expanded} aria-controls="ax-reading-more" className="ax-read-more"
        onClick={()=>setExpanded(v=>!v)}>{expanded?t("收起设置","Fewer settings"):t("更多设置","More settings")}<ChevronDown size={11}/></button>
      {expanded&&<div id="ax-reading-more" className={"ax-reading-more-content"+(reflowable?" is-epub":"")}>
        {reflowable&&<div className="ax-read-section">{metric("reader.epub-margin","页边距","Page margin",16,100,2,0)}
          {metric("reader.epub-paragraph-spacing","段间距","Paragraph spacing",0,2,.1,1)}
          {toggleSetting("reader.epub-justified","两端对齐","Justify text",true)}
          <button className="ax-read-plain" disabled={busy} onClick={()=>run(async()=>{for(const [key,value] of Object.entries(defaults)){const ok=await setSetting(key,value);if(ok===false)throw new Error(t("恢复默认排版失败","Could not restore default typography"));}})}>{t("恢复默认排版","Restore default typography")}</button></div>}
        <div className="ax-read-section ax-reading-divider">
          {toggleSetting("reader.shows-progress","显示滚动条","Show reading progress",true,!actual||immersive||doc?.format==="media",t("阅读进度与前后视图跳转","Reading progress and back/forward navigation"))}
          {toggleSetting("reader.shows-annotations","显示标注","Show annotations",true,!actual||doc?.format==="media",t("摘录与手写标注","Excerpts and handwritten annotations"))}
        </div>
        <div className="ax-read-section ax-reading-divider">
          {toggleSetting("excerpt.recall-mask","回忆模式","Recall mode",false,false,t("遮挡荧光标记与重点挖空","Mask highlights and cloze prompts"))}
          {pdf&&<SettingSwitch label={t("智能裁边切除页边多余留白","Smart crop margins")} on={cropped} disabled={!activeReader}
            change={value=>run(async()=>{const result=await owner("reader.crop",String(value));setCropped(result.smartCropEnabled===true);})}/>}
        </div>
        {reading?.onColor&&<div className="ax-read-section ax-reading-divider"><div className="ax-read-inline"><h3>{study?t("摘录与分支颜色","Excerpt and branch color"):t("摘录颜色","Excerpt color")}</h3>
          {reading.colorIndex!==undefined&&HIGHLIGHT_PALETTE[reading.colorIndex]&&<small>{t(HIGHLIGHT_PALETTE[reading.colorIndex].name,swatches[reading.colorIndex])}</small>}</div>
          <div className="ax-read-colors">{HIGHLIGHT_PALETTE.map((sw,i)=><button type="button" key={sw.index} title={t(sw.name,swatches[i])} aria-label={t(sw.name,swatches[i])} aria-pressed={reading.colorIndex===sw.index}
            disabled={busy} onClick={()=>run(()=>reading.onColor?.(sw.index))}><i style={{backgroundColor:sw.base}}>{reading.colorIndex===sw.index&&<Check size={13}/>}</i></button>)}</div></div>}
      </div>}
      {error&&<div role="alert" className="ax-error">{error}</div>}
    </section>
  </CommonDialog>;
}
