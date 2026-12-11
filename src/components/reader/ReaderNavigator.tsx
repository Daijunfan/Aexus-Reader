import { useEffect, useId, useState, type ReactNode } from "react";
import { ReaderPageFinderPanels } from "./ReaderPageFinderPanels";
import { ReaderTocEditor } from "./ReaderTocEditor";
import { ChevronRight, Maximize2, Trash2 } from "lucide-react";
import { HIGHLIGHT_PALETTE, type AexusDocument, type Excerpt, type PageAnnotation, type PdfExtendedNote, type ReaderInkLayerState } from "../../types/aexus";
import { api } from "../../api/tauri";
import { canUseNativeContextMenu, showNativeContextMenu } from "../../api/nativeContextMenu";
import { useAexusStore } from "../../store/useAexusStore";
import { ReaderGlyph, type ReaderGlyphKind } from "../common/ReaderGlyph";
import { useText } from "../../store/i18n";
import type { ReaderTocState } from "./readerToc";
import type { ReaderTocEditing } from "./readerTocEditing";
import type { ReaderTocChapterActions } from "./readerTocChapterActions";
import type { ReaderTocImport } from "./readerTocImport";

export function ReaderNavigator({doc,toc,tocBusy,tocScope,tocEditing,tocChapters,tocImport,foldControls,page,tab,setTab,excerpts,ink,inkLayers,notes,go,pick,toggleBookmark,locateInk,reorganize,layers,editNote,removeFold,addFold,onExpandOrganizer,standalone=false}:
{doc:AexusDocument;tab:number;setTab:(n:number)=>void;toc:ReaderTocState;tocBusy:boolean;tocScope:string;tocEditing:ReaderTocEditing;tocChapters:ReaderTocChapterActions;tocImport?:ReaderTocImport;foldControls?:ReactNode;page:number;excerpts:Excerpt[];ink:PageAnnotation[];inkLayers?:ReaderInkLayerState|null;notes:PdfExtendedNote[];
 go:(page:number)=>void;pick:(ex:Excerpt)=>void;toggleBookmark:(page?:number)=>void;locateInk:(annotation:PageAnnotation)=>void;reorganize:(page:number)=>void;layers:ReactNode;standalone?:boolean;onExpandOrganizer?:()=>void;
 editNote:(n:PdfExtendedNote)=>void;removeFold:(id:string)=>void;addFold:()=>void}){
  const t=useText(),identity=useId(),[query,setQuery]=useState(""),[colorFilter,setColorFilter]=useState<number|null>(null);
  const tabs:{id:number;title:string;icon:ReaderGlyphKind}[]=[
    {id:0,title:t("目录","Contents"),icon:"contents"},{id:5,title:t("缩略","Thumbnails"),icon:"grid"},
    {id:1,title:t("书签","Bookmarks"),icon:"bookmark"},{id:3,title:t("标注","Annotations"),icon:"pen"},
    {id:2,title:t("卡片","Cards"),icon:"outline"}
  ];
  const panelID=identity+"-panel-"+tab,labelledBy=tabs.some(item=>item.id===tab)?identity+"-tab-"+tab:undefined;
  const match=(value:string)=>value.toLocaleLowerCase().includes(query.trim().toLocaleLowerCase());
  useEffect(()=>{setQuery("");setColorFilter(null);},[doc.id]);
  const chooseTab=(id:number)=>{setTab(id);setQuery("");setColorFilter(null);};
  const usedColors = [...new Set(excerpts.map(e => e.colorIndex))].sort((a,b) => a - b);
  const filteredExcerpts = excerpts.filter(excerpt => (colorFilter === null || excerpt.colorIndex === colorFilter) && (match(excerpt.text) || match(excerpt.commentText ?? "")));
  return <aside className="ar-reader-nav" data-reader-nav-index={tab} data-toc-status={toc.status} aria-busy={tab===0&&toc.status==="loading"}>
    <div className="ar-nav-header"><div className="ar-nav-tabs" role="tablist" aria-label={t("文档导航","Document navigation")} onKeyDown={event=>{
      if(event.nativeEvent.isComposing||event.nativeEvent.keyCode===229||event.ctrlKey||event.metaKey||event.altKey)return;
      const offset=event.key==="ArrowRight"?1:event.key==="ArrowLeft"?-1:0;
      if(!offset&&event.key!=="Home"&&event.key!=="End")return;
      const focused=(event.target as Element).closest<HTMLElement>("[data-reader-nav-tab]");
      const index=tabs.findIndex(item=>item.id===Number(focused?.dataset.readerNavTab??tab));
      event.preventDefault();const next=tabs[event.key==="Home"?0:event.key==="End"?tabs.length-1:(index+offset+tabs.length)%tabs.length];
      chooseTab(next.id);event.currentTarget.querySelector<HTMLButtonElement>(`[data-reader-nav-tab="${next.id}"]`)?.focus();
    }}>{tabs.map(item=><button key={item.id} id={identity+"-tab-"+item.id} type="button" role="tab" aria-label={item.title} title={item.title} aria-selected={tab===item.id} aria-controls={tab===item.id?panelID:undefined} tabIndex={tab===item.id||tab===4&&item.id===0?0:-1}
      data-reader-nav-tab={item.id} onClick={()=>chooseTab(item.id)}><ReaderGlyph kind={item.icon} size={17}/></button>)}</div>
      {onExpandOrganizer && <button type="button" data-control-id="reader.drawer.organizePages"
        title={t("展开页面查找器并多选重组","Expand page finder to organize multiple pages")} aria-label={t("展开页面查找器并多选重组","Expand page finder to organize multiple pages")}
        onClick={onExpandOrganizer}><Maximize2 size={12} strokeWidth={2.25} style={{transform:"scaleX(-1)"}}/></button>}
    </div>
    {tab===0?<ReaderTocEditor key={tocScope} scopeKey={tocScope} panelID={panelID} labelledBy={labelledBy} doc={doc} toc={toc} page={page} excerpts={excerpts}
      standalone={standalone} busy={tocBusy} error={tocEditing.error} go={go} showFolds={()=>chooseTab(4)} foldControls={foldControls}
      onInsert={tocEditing.insert} onReset={tocEditing.reset} onApply={tocEditing.apply}
      onReorganizeChapter={tocChapters.reorganize} onToggleChapterFold={tocChapters.toggleFold}
      onImportChapter={tocImport?.chapter} onImportAll={tocImport?.all}/>
      :[1,3,5].includes(tab)?<ReaderPageFinderPanels doc={doc} page={page} tab={tab} panelID={panelID} labelledBy={labelledBy} excerpts={excerpts} ink={ink} inkLayers={inkLayers} notes={notes} go={go} toggleBookmark={toggleBookmark} locateInk={locateInk} editNote={editNote} reorganize={reorganize} layers={layers}/>
      :<>
        <div className="ar-nav-search"><label><ReaderGlyph kind="search" size={12}/><input type="search" aria-label={t("筛选条目","Filter items")} placeholder={t("筛选条目","Filter items")} value={query} onChange={event=>setQuery(event.target.value)}/></label></div>
        {tab===2 && usedColors.length > 0 && <div className="ar-nav-colors" role="group" aria-label={t("按颜色筛选摘录","Filter excerpts by color")}>
          <button type="button" className="ar-nav-color-all" aria-pressed={colorFilter === null} onClick={()=>setColorFilter(null)}>{t("全部","All")}</button>
          {usedColors.map(idx => {
            const sw = HIGHLIGHT_PALETTE[idx];
            if (!sw) return null;
            return <button key={idx} type="button" className="ar-nav-color-dot" title={t(sw.name,"Color "+(idx+1))} aria-label={t(sw.name,"Color "+(idx+1))} aria-pressed={colorFilter === idx} onClick={()=>setColorFilter(colorFilter === idx ? null : idx)}><i style={{backgroundColor:sw.base}}/></button>;
          })}
        </div>}
        <div id={panelID} className="ar-nav-list" role="tabpanel" aria-labelledby={labelledBy} aria-label={labelledBy?undefined:t("折叠","Folds")} data-nav-tab={tab}>
          {tab===2&&filteredExcerpts.map(excerpt=>{
            const sw = HIGHLIGHT_PALETTE[excerpt.colorIndex];
            return <button type="button" className="ar-nav-excerpt-row" key={excerpt.id} onClick={()=>pick(excerpt)}
              onContextMenu={e => {
                if (!canUseNativeContextMenu()) return;
                e.preventDefault();
                void showNativeContextMenu([
                  { kind: "item", id: "jump", label: t("跳转到原文位置", "Jump to Source") },
                  { kind: "item", id: "copy", label: t("复制摘录文本", "Copy Excerpt Text"), enabled: !!(excerpt.text || excerpt.ocrText) },
                  ...(doc.format === "pdf" ? [{ kind: "item" as const, id: "reorg", label: t("将摘录原页加入重组清单", "Add Page to Organizer") }] : []),
                  { kind: "separator" },
                  { kind: "item", id: "delete", label: t("删除摘录", "Delete Excerpt") },
                ], null).then(res => {
                  if (!res.handled || !res.selectedId) return;
                  if (res.selectedId === "jump") pick(excerpt);
                  else if (res.selectedId === "copy") void navigator.clipboard.writeText(excerpt.text || excerpt.ocrText || "");
                  else if (res.selectedId === "reorg") reorganize(excerpt.pageIndex);
                  else if (res.selectedId === "delete") {
                    void api.deleteExcerpt(excerpt.id)
                      .then(() => useAexusStore.getState().showToast(t("已删除摘录", "Excerpt deleted")))
                      .catch(err => useAexusStore.getState().showToast(String(err)));
                  }
                });
              }}>
              <i className="ar-nav-excerpt-bar" style={{backgroundColor:sw?.base ?? "var(--accent)"}}/>
              <span className="ar-nav-excerpt-body">
                <b>{excerpt.text || excerpt.ocrText || t("图像摘录","Image excerpt")}</b>
                {excerpt.commentText && <em>{excerpt.commentText}</em>}
              </span>
              <span className="ar-nav-excerpt-meta">
                {excerpt.linkedNodeID && <ReaderGlyph kind="mindMapTree" size={11}/>}
                <small>P.{excerpt.pageIndex+1}</small>
              </span>
            </button>;
          })}
          {tab===2&&!filteredExcerpts.length&&<p className="ar-nav-empty">{excerpts.length ? t("没有匹配的摘录","No matching excerpts") : t("尚无摘录","No excerpts yet")}</p>}
          {tab===4&&<>{doc.format==="pdf"&&<button type="button" onClick={addFold}>{t("按页面范围创建折叠","Fold a page range")}</button>}
            {(doc.pdfReadingFolds??[]).filter(fold=>match(fold.title)).map(fold=><div className="ar-nav-line" key={fold.id}><button type="button" onClick={()=>go(fold.bands[0]?.pageIndex??0)}><ChevronRight size={14}/>{fold.title}</button><button type="button" title={t("删除折叠","Remove fold")} onClick={()=>removeFold(fold.id)}><Trash2 size={13}/></button></div>)}</>}
        </div>
        {tab===4&&<footer className="ar-nav-footer"><button type="button" data-reader-nav-tab="0" onClick={()=>chooseTab(0)}>{t("目录","Contents")}</button></footer>}
      </>}
  </aside>;
}
