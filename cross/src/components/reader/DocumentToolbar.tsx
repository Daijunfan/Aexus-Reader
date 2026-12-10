import {
  ArrowUpDown, BookOpen, ChevronDown, Ellipsis, Eraser, Hand, Highlighter,
  Lasso, MessageSquarePlus, MoveUpRight, Pencil, ScanText,
  Square, SquareDashed, TextCursorInput, Type,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { useCallback, useState } from "react";
import { createPortal } from "react-dom";
import { ActionMenu } from "../common/ActionMenu";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { StudyReaderGlyph } from "../study/StudyReaderGlyph";
import { useText } from "../../store/i18n";
import { useAexusFields } from "../../store/useAexusStore";
import type { AexusDocument, ReaderToolMode } from "../../types/aexus";
import { displayForFormat, persistReaderDisplay } from "./readerDisplay";
import { supportedReaderTools, type DirectReaderActions } from "./DocumentReaderPane";

const tools: ReadonlyArray<[ReaderToolMode,LucideIcon,string,string]> = [
  ["hand",Hand,"抓手浏览","Pan"],["selectText",Type,"划词摘录","Select text"],
  ["rectExcerpt",SquareDashed,"矩形摘录","Rectangle excerpt"],["lassoExcerpt",Lasso,"套索摘录","Lasso excerpt"],
  ["extendNote",MessageSquarePlus,"页边笔记","Margin note"],["pen",Pencil,"钢笔","Pen"],
  ["highlighter",Highlighter,"荧光笔","Highlighter"],["eraser",Eraser,"橡皮擦","Eraser"],
  ["ocrBox",ScanText,"识别选区文字","Recognize text in region"],["shapeRect",Square,"矩形","Rectangle"],
  ["shapeArrow",MoveUpRight,"箭头","Arrow"],["textbox",TextCursorInput,"文本框","Text box"],
];

interface Props {
  format:AexusDocument["format"]; actions:DirectReaderActions; tool:ReaderToolMode;
  onTool:(tool:ReaderToolMode)=>void; appearance:boolean; onAppearance:()=>void;
  onImmersive:()=>void; research:boolean; captureSelection:()=>void; onResearch:()=>void;
}

export function DocumentToolbar({format,actions,tool,onTool,appearance,onAppearance,onImmersive,research,captureSelection,onResearch}:Props) {
  const t=useText();
  const [searchMenu,setSearchMenu]=useState<DOMRect|null>(null);
  const closeSearchMenu=useCallback(()=>setSearchMenu(null),[]);
  const { settings, setSetting, setShowOmniSearch, showToast } = useAexusFields("settings", "setSetting", "setShowOmniSearch", "showToast");
  const supported=supportedReaderTools(format);
  const mode=displayForFormat(format,settings["reader.display-mode"]??settings["reader.display_mode"]);
  const paired=(settings["reader.two-page-continuous"]??settings["reader.two_page_continuous"])==="true";
  const modeName=mode==="continuous"?t("竖向阅读","Continuous"):mode==="spread"?t("双页阅读","Facing pages"):t("翻页阅读","Paged");
  const hasLayout=format==="pdf"||format==="epub"||format==="markdown";
  const navTabs=[t("目录","Contents"),t("书签","Bookmarks"),t("摘录","Excerpts"),t("批注","Annotations"),t("折叠","Folds"),t("缩略图","Thumbnails")];
  function selectMode(value:string) {
    const save=value==="spread" && mode==="continuous" && format==="pdf"
      ? setSetting("reader.two-page-continuous",String(!paired))
      : persistReaderDisplay(value==="spread"?(mode==="spread"?"single":"spread"):value==="continuous"?"continuous":"single");
    void save.catch(error=>showToast(String(error)));
  }
  return <div className="doc-ws-tools" data-tauri-drag-region role="toolbar" aria-label={t("阅读工具","Reading tools")}>
    {supported.length>0 && <>
      <label className="doc-tool-menu doc-control-select" title={t("阅读工具","Reading tools")}>
        <ReaderGlyph kind="gear" size={18}/><ChevronDown size={10}/>
        <select aria-label={t("阅读工具","Reading tools")} value={tool} onChange={ev=>onTool(ev.target.value as ReaderToolMode)}>
          {tools.filter(([id])=>supported.includes(id)).map(([id,,zh,en])=><option key={id} value={id}>{t(zh,en)}</option>)}
        </select>
      </label>
      <div className="doc-primary-tools">
        {tools.slice(0,4).filter(([id])=>supported.includes(id)).map(([id,Icon,zh,en])=><button key={id} type="button"
          className="doc-icon doc-tool" aria-pressed={id===tool} aria-label={t(zh,en)} title={t(zh,en)} onClick={()=>onTool(id)}>{id==="hand"?<ReaderGlyph kind="hand" size={18}/>:id==="selectText"?<StudyReaderGlyph kind="textCursor"/>:id==="rectExcerpt"?<StudyReaderGlyph kind="marqueeSelect"/>:id==="lassoExcerpt"?<ReaderGlyph kind="lasso" size={18}/>:<Icon size={18} strokeWidth={1.5}/>}</button>)}
      </div>
      <button className="doc-icon ar-menu-trigger" title={t("笔盒","Pen box")} aria-label={t("笔盒","Pen box")} aria-expanded={actions.penOpen} onClick={actions.togglePen}><ReaderGlyph kind="pen" size={18}/></button>
    </>}
    <span className="doc-flex-space" data-tauri-drag-region/>
    {hasLayout && <label className="doc-reading-mode doc-control-select" title={t("阅读模式","Reading mode")}>
      {mode==="continuous"?<ArrowUpDown size={15}/>:<BookOpen size={15}/>}<span>{modeName}</span><ChevronDown size={10}/>
      <select aria-label={t("阅读模式","Reading mode")} value="" onChange={event=>selectMode(event.target.value)}>
        <option disabled hidden value="">{modeName}</option>
        <option value="continuous">{mode==="continuous"?"✓ ":""}{t("竖向阅读","Continuous")}</option>
        <option value="single">{mode==="single"?"✓ ":""}{t("翻页阅读","Paged")}</option>
        {format!=="markdown" && <option value="spread">{mode==="spread"||(format==="pdf" && mode==="continuous" && paired)?"✓ ":""}{t("双页模式","Facing pages")}</option>}
      </select>
    </label>}
    <button className="doc-icon" data-doc-popover-toggle title={t("阅读外观","Reading appearance")} aria-label={t("阅读外观","Reading appearance")} aria-expanded={appearance} onClick={onAppearance}><ReaderGlyph kind="appearance" size={18}/></button>
    <button className="doc-icon doc-immersive-button" title={t("沉浸阅读","Immersive reading")} aria-label={t("沉浸阅读","Immersive reading")} onClick={onImmersive}><ReaderGlyph kind="immersive" size={18}/></button>
    <button className="doc-icon" title={t("文档内查找；右键搜索全部文档与摘录","Find in document; right-click to search the library")} aria-label={t("文档内查找","Find in document")} onClick={()=>{if(appearance)onAppearance();actions.openFind();}} onContextMenu={event=>{event.preventDefault();event.currentTarget.focus();setSearchMenu(new DOMRect(event.clientX,event.clientY,0,0));}}><ReaderGlyph kind="documentSearch" size={18}/></button>
    <div className="doc-page-finder"><button className="doc-icon" title={t("文档导航","Document navigator")} aria-label={t("文档导航","Document navigator")} aria-expanded={actions.navigatorOpen} onClick={actions.toggleNavigator}><ReaderGlyph kind="pageFinder" size={18}/></button>
      <label className="doc-control-select" title={t("选择书页查找分栏","Page Finder category")}><ChevronDown size={10}/><select aria-label={t("选择书页查找分栏","Page Finder category")} value="" onChange={ev=>actions.selectNavigatorTab(Number(ev.target.value))}>
        <option disabled hidden value="">{t("选择分栏","Select category")}</option>{navTabs.map((name,i)=><option key={i} value={i}>{actions.navigatorOpen && actions.navigatorTab===i?"✓ ":""}{name}</option>)}
      </select></label>
    </div>
    <button className="doc-icon doc-research-button" title={t("研究","Research")} aria-label={t("研究","Research")} aria-pressed={research} onPointerDown={captureSelection} onClick={onResearch}><ReaderGlyph kind="research" size={18}/></button>
    <button className="doc-icon ar-menu-trigger" title={t("文档更多设置","More document settings")} aria-label={t("阅读显示","Reader display")} aria-expanded={actions.displayOpen} onClick={actions.toggleDisplay}><Ellipsis size={18}/></button>
    {searchMenu&&createPortal(<ActionMenu anchor={searchMenu} close={closeSearchMenu} items={[{title:t("搜索全部文档与摘录","Search all documents and excerpts"),run:()=>setShowOmniSearch(true)}]}/>,document.body)}
  </div>;
}
