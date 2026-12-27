import { useReaderPopover } from "../common/useReaderPopover";
import { ChevronDown, Code2 } from "lucide-react";
import { useCallback, useLayoutEffect, useRef, useState } from "react";
import { ActionMenu } from "../common/ActionMenu";
import { ReaderGlyph, type ReaderGlyphKind } from "../common/ReaderGlyph";
import { Popup, toolsForReader, readerMenuTools } from "../study/StudyControls";
import { StudyReaderGlyph } from "../study/StudyReaderGlyph";
import { ReaderPopoverMenu } from "../study/StudyPopoverPanels";
import { useText } from "../../store/i18n";
import { useAexusFields } from "../../store/useAexusStore";
import type { AexusDocument, ReaderToolMode } from "../../types/aexus";
import { supportedReaderTools, type DirectReaderActions } from "./DocumentReaderPane";

interface Props {
  format:AexusDocument["format"]; actions:DirectReaderActions; tool:ReaderToolMode;
  onTool:(tool:ReaderToolMode)=>void; appearance:boolean; onAppearance:()=>void;
  onImmersive:()=>void; research:boolean; captureSelection:()=>void; onResearch:()=>void;
}

export function DocumentToolbar({format,actions,tool,onTool,appearance,onAppearance,onImmersive,research,captureSelection,onResearch}:Props) {
  const t=useText();
  const [searchMenu,setSearchMenu]=useState<DOMRect|null>(null);
  const [pop,setPop]=useState<{kind:"tools"|"finder"|"lasso";anchor:DOMRect;trigger:HTMLElement}|null>(null);
  const closeSearchMenu=useCallback(()=>setSearchMenu(null),[]);
  const closePop=useCallback(()=>setPop(null),[]);
  const restoreTrigger=useRef(true);
  useLayoutEffect(()=>{
    if(!pop && !restoreTrigger.current){
      restoreTrigger.current=true;
      actions.focusViewport();
    }
  },[pop,actions]);
  useReaderPopover(!!pop,closePop);
  useReaderPopover(!!searchMenu,closeSearchMenu);
  const openPop=(kind:"tools"|"finder"|"lasso",el:HTMLElement)=>setPop(p=>p?.kind===kind?null:{kind,anchor:el.getBoundingClientRect(),trigger:el});
  const { settings, setSetting, setShowOmniSearch, showToast } = useAexusFields("settings", "setSetting", "setShowOmniSearch", "showToast");
  const supported=supportedReaderTools(format);
  const handNote=(settings["reader.hand-double-click-note"]??settings["reader.hand_double_click_note"])==="true";
  return <div className="doc-ws-tools" data-tauri-drag-region role="toolbar" aria-label={t("阅读工具","Reading tools")}>
    {supported.length>0 && <>
      <button type="button" className="doc-tool-menu doc-icon" title={t("阅读工具","Reading tools")} aria-label={t("阅读工具","Reading tools")} aria-haspopup="dialog" aria-expanded={pop?.kind==="tools"} onClick={e=>openPop("tools",e.currentTarget)}>
        <ReaderGlyph kind="gear" size={18}/><ChevronDown size={10}/>
      </button>
      <div className="doc-primary-tools">
        {toolsForReader.slice(0,4).filter(([id])=>id!=="rectExcerpt"&&supported.includes(id)).map(([id,icon,zh,en])=>id==="lassoExcerpt"
          ?<button key={id} type="button" className="doc-icon doc-tool doc-lasso-trigger study-menu-trigger"
            aria-pressed={tool==="lassoExcerpt"||tool==="rectExcerpt"} aria-haspopup="dialog" aria-expanded={pop?.kind==="lasso"}
            aria-label={tool==="rectExcerpt"?t("矩形套索摘录","Rectangle lasso"):t(zh,en)}
            title={t("套索摘录（点击切换自由套索 / 矩形套索）","Lasso excerpt (click to switch freehand / rectangle)")}
            onClick={e=>{if(tool!=="lassoExcerpt"&&tool!=="rectExcerpt")onTool("lassoExcerpt");openPop("lasso",e.currentTarget);}}>{tool==="rectExcerpt"?<StudyReaderGlyph kind="marqueeSelect"/>:icon}<ChevronDown size={9}/></button>
          :<button key={id} type="button"
            className="doc-icon doc-tool" aria-pressed={id===tool} aria-label={t(zh,en)} title={t(zh,en)} onClick={()=>onTool(id)}>{icon}</button>)}
      </div>
      <button className="doc-icon ar-menu-trigger" title={t("笔盒","Pen box")} aria-label={t("笔盒","Pen box")} aria-pressed={actions.penOpen} aria-expanded={actions.penOpen} onClick={actions.togglePen}><ReaderGlyph kind="pen" size={18}/></button>
    </>}
    <span className="doc-flex-space" data-tauri-drag-region/>
    {format==="markdown" && <button type="button" className="doc-icon" aria-pressed={actions.markdownSource} title={actions.markdownSource?t("切换为渲染预览","Switch to rendered preview"):t("切换为 Markdown 源代码","Switch to Markdown source")} aria-label={t("切换 Markdown 源代码","Toggle Markdown source")} onClick={actions.toggleMarkdownSource}><Code2 size={17}/></button>}
    <button className="doc-icon" data-doc-popover-toggle title={t("阅读外观","Reading appearance")} aria-label={t("阅读外观","Reading appearance")} aria-expanded={appearance} onClick={onAppearance}><ReaderGlyph kind="appearance" size={18}/></button>
    <button className="doc-icon doc-immersive-button" title={t("沉浸阅读","Immersive reading")} aria-label={t("沉浸阅读","Immersive reading")} onClick={onImmersive}><ReaderGlyph kind="immersive" size={18}/></button>
    <button className="doc-icon" disabled={format==="media"} title={t("文档内查找；右键搜索全部文档与摘录","Find in document; right-click to search the library")} aria-label={t("文档内查找","Find in document")} onClick={()=>{if(appearance)onAppearance();actions.openFind();}} onContextMenu={event=>{event.preventDefault();event.currentTarget.focus();setSearchMenu(new DOMRect(event.clientX,event.clientY,0,0));}}><ReaderGlyph kind="documentSearch" size={18}/></button>
    <div className="doc-page-finder"><button className="doc-icon" title={t("文档导航","Document navigator")} aria-label={t("文档导航","Document navigator")} aria-expanded={actions.navigatorOpen} onClick={actions.toggleNavigator}><ReaderGlyph kind="pageFinder" size={18}/></button>
      <button type="button" className="doc-icon" style={{width:16,minWidth:16,padding:0}} title={t("选择书页查找分栏","Page Finder category")} aria-label={t("选择书页查找分栏","Page Finder category")} aria-haspopup="dialog" aria-expanded={pop?.kind==="finder"} onClick={e=>openPop("finder",e.currentTarget)}><ChevronDown size={10}/></button>
    </div>
    <button className="doc-icon doc-research-button" title={t("研究","Research")} aria-label={t("研究","Research")} aria-pressed={research} onPointerDown={captureSelection} onClick={onResearch}><ReaderGlyph kind="research" size={18}/></button>
    <button className="doc-icon ar-menu-trigger" title={t("文档操作","Document actions")} aria-label={t("文档操作","Document actions")} aria-expanded={actions.displayOpen} onClick={actions.toggleDisplay}><ReaderGlyph kind="ellipsis" size={18}/></button>
    {pop && <Popup className="sp-popover" anchor={pop.anchor} trigger={pop.trigger} restoreFocus={restoreTrigger} close={closePop} label={pop.kind==="tools"?t("阅读工具","Reading tools"):pop.kind==="lasso"?t("套索摘录模式","Lasso excerpt mode"):t("书页查找","Page finder")}>
      {pop.kind==="lasso" && <ReaderPopoverMenu minWidth={256} onClose={closePop} sections={[{
        id: "lasso-mode",
        title: t("套索摘录模式", "Lasso Excerpt Mode"),
        items: [
          {
            id: "lassoExcerpt",
            title: t("自由套索摘录", "Freehand Lasso"),
            subtitle: t("自由勾画轮廓，保留真实形状生成图形卡片", "Draw any freehand contour to create a graphic card"),
            icon: "lasso",
            selected: tool === "lassoExcerpt",
            onClick: () => onTool("lassoExcerpt"),
          },
          {
            id: "rectExcerpt",
            title: t("矩形套索摘录", "Rectangle Lasso"),
            subtitle: t("拖拽矩形框选，直接生成矩形图形卡片", "Drag a rectangle to create a rectangular image card"),
            icon: <StudyReaderGlyph kind="marqueeSelect"/>,
            selected: tool === "rectExcerpt",
            onClick: () => onTool("rectExcerpt"),
          },
        ],
      }]}/>}
      {pop.kind==="tools" && <ReaderPopoverMenu minWidth={204} onClose={closePop} sections={[{
        id: "tools",
        items: [
          ...readerMenuTools.filter(([id])=>supported.includes(id)).map(([id,icon,zh,en])=>({
            id,icon,title:t(zh,en),selected:tool===id,onClick:()=>onTool(id),
          })),
          ...(format==="pdf"?[{id:"hand-double-click-note",title:t("手形双击插入扩展笔记","Double-click with hand to add a note"),toggle:true,selected:handNote,
            onClick:()=>void setSetting("reader.hand-double-click-note",String(!handNote)).catch(error=>showToast(String(error)))}]:[]),
        ],
      }]}/>}
      {pop.kind==="finder" && <ReaderPopoverMenu minWidth={172} onClose={()=>setPop(null)} sections={[{
        id: "finder",
        title: t("书页查找", "Page Finder"),
        items: ([
          ["目录", "Contents", 0, "contents"],
          ["书签", "Bookmarks", 1, "bookmark"],
          ["摘录卡片", "Cards", 2, "outline"],
          ["标注", "Annotations", 3, "pen"],
          ...(format === "pdf" ? [["折叠", "Folds", 4, "sidebar"] as [string, string, number, ReaderGlyphKind]] : []),
          ["缩略图", "Thumbnails", 5, "grid"],
        ] as Array<[string, string, number, ReaderGlyphKind]>).map(([zh, en, idx, icon]) => ({
          id: "tab-" + idx,
          title: t(zh, en),
          icon,
          selected: actions.navigatorOpen && actions.navigatorTab === idx,
          onClick: () => actions.selectNavigatorTab(idx),
        })),
      }]}/>}
    </Popup>}
    {searchMenu&&<ActionMenu anchor={searchMenu} close={closeSearchMenu} items={[{title:t("搜索全部文档与摘录","Search all documents and excerpts"),run:()=>setShowOmniSearch(true)}]}/>}
  </div>;
}
