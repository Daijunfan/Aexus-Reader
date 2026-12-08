import { useEffect,useRef,useState } from "react";
import { Bookmark, ChevronRight, FileText, List, Pencil, Trash2 } from "lucide-react";
import type { AexusDocument, Excerpt, PageAnnotation, PdfExtendedNote, TocItem } from "../../types/aexus";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";

export function ReaderNavigator({doc,toc,page,tab,setTab,excerpts,ink,notes,go,pick,toggleBookmark,removeInk,editNote,removeFold,addFold}:
{doc:AexusDocument;tab:number;setTab:(n:number)=>void;toc:TocItem[];page:number;excerpts:Excerpt[];ink:PageAnnotation[];notes:PdfExtendedNote[];
go:(page:number)=>void;pick:(ex:Excerpt)=>void;toggleBookmark:()=>void;removeInk:(id:string)=>void;
editNote:(n:PdfExtendedNote)=>void;removeFold:(id:string)=>void;addFold:()=>void}){
  const t=useText(), [query,setQuery]=useState("");
  const tabs=[t("目录","Contents"),t("书签","Bookmarks"),t("摘录","Excerpts"),t("批注","Notes"),t("折叠","Folds"),t("缩略图","Thumbnails")];
  const items=toc.flatMap(function flatten(item):TocItem[]{return [item,...(item.children??[]).flatMap(flatten)];});
  const match=(s:string)=>s.toLowerCase().includes(query.trim().toLowerCase());
  return <aside className="ar-reader-nav">
    <select aria-label={t("导航类别","Navigation category")} value={tab} onChange={e=>{setTab(Number(e.target.value));setQuery("");}}>
      {tabs.map((name,i)=><option key={i} value={i}>{name}</option>)}
    </select>
    <input type="search" aria-label={t("筛选条目","Filter items")} placeholder={t("筛选条目","Filter items")} value={query} onChange={e=>setQuery(e.target.value)}/>
    <div className="ar-nav-list">
      {tab===0 && items.filter(x=>match(x.title)).map(x=><button key={x.id} style={{paddingLeft:8+Math.min(6,Math.max(0,x.level))*8}} onClick={()=>go(x.pageIndex)}><List size={14}/>{x.title}<small>{x.pageIndex+1}</small></button>)}
      {tab===0 && !items.length && <p>{t("这份文档没有目录","This document has no table of contents")}</p>}
      {tab===1 && <><button onClick={toggleBookmark}><Bookmark size={14}/>{doc.bookmarks.includes(page)?t("取消本页书签","Remove current bookmark"):t("添加本页书签","Bookmark current page")}</button>
        {doc.bookmarks.filter(p=>match(String(p+1))).map(p=><button key={p} onClick={()=>go(p)}><Bookmark size={14}/>{t("第","Page ")}{p+1}{t(" 页","")}</button>)}</>}
      {tab===2 && excerpts.filter(ex=>match(ex.text)).map(ex=><button key={ex.id} onClick={()=>pick(ex)}><FileText size={14}/><span>{ex.text}</span><small>{ex.pageIndex+1}</small></button>)}
      {tab===2 && !excerpts.length && <p>{t("尚无摘录","No excerpts yet")}</p>}
      {tab===3 && <>{notes.filter(n=>match(n.blocks.map(b=>b.content).join(" "))).map(n=><button key={n.id} onClick={()=>editNote(n)}><FileText size={14}/><span>{n.blocks.map(b=>b.content).join(" ")}</span><small>{n.pageIndex+1}</small></button>)}
        {ink.filter(a=>match(a.kind)).map(a=><div key={a.id} className="ar-nav-line"><button onClick={()=>go(a.pageIndex)}><Pencil size={14}/>{a.kind==="highlighterStroke"?t("荧光笔","Highlighter"):t("批注","Annotation")} · {a.pageIndex+1}</button><button title={t("删除批注","Delete annotation")} onClick={()=>removeInk(a.id)}><Trash2 size={13}/></button></div>)}
        {!ink.length && !notes.length && <p>{t("尚无批注","No annotations yet")}</p>}</>}
      {tab===4 && <>{doc.format==="pdf" && <button onClick={addFold}>{t("按页面范围创建折叠","Fold a page range")}</button>}
        {(doc.pdfReadingFolds??[]).filter(f=>match(f.title)).map(f=><div className="ar-nav-line" key={f.id}><button onClick={()=>go(f.bands[0]?.pageIndex??0)}><ChevronRight size={14}/>{f.title}</button><button title={t("删除折叠","Remove fold")} onClick={()=>removeFold(f.id)}><Trash2 size={13}/></button></div>)}</>}
      {tab===5 && Array.from({length:doc.virtualPDF?.pages.length??doc.pageCount},(_,i)=>i).filter(p=>match(String(p+1))).map(p=><Thumb key={p} doc={doc} page={p} go={go}/>)}
    </div>
  </aside>;
}

function Thumb({doc,page,go}:{doc:AexusDocument;page:number;go:(i:number)=>void}){
  return <button type="button" className="ar-nav-thumb" draggable={doc.format==="pdf"} onDragStart={e=>{e.dataTransfer.effectAllowed="copy";e.dataTransfer.setData("application/x-aexus-pdf-page",JSON.stringify({documentID:doc.id,pageIndex:page}));}} onClick={()=>go(page)} aria-label={doc.title+" · "+(page+1)}>
    <ReaderThumbnailImage doc={doc} page={page}/><small>{page+1}</small>
  </button>;
}

const thumbnails=new Map<string,string>();
export function ReaderThumbnailImage({doc,page}:{doc:AexusDocument;page:number}){
  const host=useRef<HTMLSpanElement>(null),[src,setSrc]=useState(""),[error,setError]=useState("");
  const theme=useAexusStore(s=>s.theme);
  useEffect(()=>{
    setSrc("");setError("");if(!host.current || doc.format!=="pdf")return;
    const source=doc.filePath?undefined:doc.virtualPDF?.pages[page];
    const id=source?.documentID??doc.id,index=source?.pageIndex??page,key=[id,index,theme,doc.filePath,doc.fileSize,source?.id??doc.virtualPDF?.pages[page]?.id??""].join("|");
    const previous=thumbnails.get(key);if(previous){setSrc(previous);return;}
    let alive=true,started=false;
    const scope=host.current.closest(".ar-nav-list");
    const load=()=>{
      if(started)return;started=true;observer.disconnect();
      api.renderPdfPage(id,index,.35,theme).then(tile=>{
        const image="data:image/png;base64,"+tile.pngBase64;
        thumbnails.set(key,image);if(thumbnails.size>48){const first=thumbnails.keys().next();if(!first.done)thumbnails.delete(first.value);}
        if(alive)setSrc(image);
      }).catch(e=>{if(alive)setError(String(e));});
    };
    const observer=new IntersectionObserver(entries=>{if(entries.some(e=>e.isIntersecting))load();},{root:scope,rootMargin:"120px"});
    const rect=host.current.getBoundingClientRect(),viewport=scope?.getBoundingClientRect();
    if(rect.width>0 && rect.height>0 && rect.bottom>=(viewport?.top??0)-120 && rect.top<=(viewport?.bottom??window.innerHeight)+120)load();
    else observer.observe(host.current);
    return()=>{alive=false;observer.disconnect();};
  },[doc.id,doc.filePath,doc.fileSize,page,theme]);
  return <span ref={host} className="ar-thumb-image" title={error||undefined}>{src?<img alt="" src={src}/>:<FileText size={18}/>}</span>;
}
