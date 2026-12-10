import { useEffect, useId, useState, type ReactNode } from "react";
import { ReaderPageFinderPanels } from "./ReaderPageFinderPanels";
import { ReaderTocEditor } from "./ReaderTocEditor";
import { ChevronRight, FileText, Maximize2, Trash2 } from "lucide-react";
import type { AexusDocument, Excerpt, PageAnnotation, PdfExtendedNote } from "../../types/aexus";
import { ReaderGlyph, type ReaderGlyphKind } from "../common/ReaderGlyph";
import { useText } from "../../store/i18n";
import type { ReaderTocState } from "./readerToc";
import type { ReaderTocEditing } from "./readerTocEditing";
import type { ReaderTocChapterActions } from "./readerTocChapterActions";
import type { ReaderTocImport } from "./readerTocImport";

export function ReaderNavigator({doc,toc,tocBusy,tocScope,tocEditing,tocChapters,tocImport,foldControls,page,tab,setTab,excerpts,ink,notes,go,pick,toggleBookmark,locateInk,reorganize,layers,editNote,removeFold,addFold,onExpandOrganizer,standalone=false}:
{doc:AexusDocument;tab:number;setTab:(n:number)=>void;toc:ReaderTocState;tocBusy:boolean;tocScope:string;tocEditing:ReaderTocEditing;tocChapters:ReaderTocChapterActions;tocImport?:ReaderTocImport;foldControls?:ReactNode;page:number;excerpts:Excerpt[];ink:PageAnnotation[];notes:PdfExtendedNote[];
 go:(page:number)=>void;pick:(ex:Excerpt)=>void;toggleBookmark:(page?:number)=>void;locateInk:(annotation:PageAnnotation)=>void;reorganize:(page:number)=>void;layers:ReactNode;standalone?:boolean;onExpandOrganizer?:()=>void;
 editNote:(n:PdfExtendedNote)=>void;removeFold:(id:string)=>void;addFold:()=>void}){
  const t=useText(),identity=useId(),[query,setQuery]=useState("");
  const tabs:{id:number;title:string;icon:ReaderGlyphKind}[]=[
    {id:0,title:t("目录","Contents"),icon:"contents"},{id:5,title:t("缩略","Thumbnails"),icon:"grid"},
    {id:1,title:t("书签","Bookmarks"),icon:"bookmark"},{id:3,title:t("标注","Annotations"),icon:"pen"},
    {id:2,title:t("卡片","Cards"),icon:"outline"}
  ];
  const panelID=identity+"-panel-"+tab,labelledBy=tabs.some(item=>item.id===tab)?identity+"-tab-"+tab:undefined;
  const match=(value:string)=>value.toLocaleLowerCase().includes(query.trim().toLocaleLowerCase());
  useEffect(()=>setQuery(""),[doc.id]);
  const chooseTab=(id:number)=>{setTab(id);setQuery("");};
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
      :[1,3,5].includes(tab)?<ReaderPageFinderPanels doc={doc} page={page} tab={tab} panelID={panelID} labelledBy={labelledBy} excerpts={excerpts} ink={ink} notes={notes} go={go} toggleBookmark={toggleBookmark} locateInk={locateInk} editNote={editNote} reorganize={reorganize} layers={layers}/>
      :<>
        <div className="ar-nav-search"><label><ReaderGlyph kind="search" size={12}/><input type="search" aria-label={t("筛选条目","Filter items")} placeholder={t("筛选条目","Filter items")} value={query} onChange={event=>setQuery(event.target.value)}/></label></div>
        <div id={panelID} className="ar-nav-list" role="tabpanel" aria-labelledby={labelledBy} aria-label={labelledBy?undefined:t("折叠","Folds")} data-nav-tab={tab}>
          {tab===2&&excerpts.filter(excerpt=>match(excerpt.text)).map(excerpt=><button type="button" key={excerpt.id} onClick={()=>pick(excerpt)}><FileText size={14}/><span>{excerpt.text}</span><small>{excerpt.pageIndex+1}</small></button>)}
          {tab===2&&!excerpts.length&&<p>{t("尚无摘录","No excerpts yet")}</p>}
          {tab===4&&<>{doc.format==="pdf"&&<button type="button" onClick={addFold}>{t("按页面范围创建折叠","Fold a page range")}</button>}
            {(doc.pdfReadingFolds??[]).filter(fold=>match(fold.title)).map(fold=><div className="ar-nav-line" key={fold.id}><button type="button" onClick={()=>go(fold.bands[0]?.pageIndex??0)}><ChevronRight size={14}/>{fold.title}</button><button type="button" title={t("删除折叠","Remove fold")} onClick={()=>removeFold(fold.id)}><Trash2 size={13}/></button></div>)}</>}
        </div>
        {tab===4&&<footer className="ar-nav-footer"><button type="button" data-reader-nav-tab="0" onClick={()=>chooseTab(0)}>{t("目录","Contents")}</button></footer>}
      </>}
  </aside>;
}
