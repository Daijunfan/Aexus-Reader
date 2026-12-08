import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { convertFileSrc } from "@tauri-apps/api/core";
import type { ReactNode } from "react";
import { Bookmark, BookOpen, Check, ChevronDown, Copy, FileText, Layers, Link2, List, Minus, Plus, Trash2, X } from "lucide-react";
import { api } from "../../api/tauri";
import { finishPresentation } from "../../store/presentationAck";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { HIGHLIGHT_PALETTE } from "../../types/aexus";
import type { AexusDocument, CodableRect, Excerpt, PageAnnotation, ParsedEpub, PdfExtendedNote, ReaderToolMode } from "../../types/aexus";
import { NotePaper, type PaperNote } from "./NotePaper";
import type { OrganizerMode,SourcePageSelection } from "./virtualPageOrder";
import { VirtualPages } from "./VirtualPages";
import { dispatchLiveCommand, useLiveCommands } from "../../store/liveCommands";
import { joinedSourceRects, readJumpRect, resolveSourcePage, visibleSource } from "./readerSourceJump";
import { projectQuotes } from "./pageGeometry";
import { readerFrame, useReaderLiveControls } from "./readerLiveControls";
import { displayForFormat, moveTextViewport, persistReaderDisplay, useTextPageWheel, type ReaderDisplay as Display } from "./readerDisplay";
import { ReaderSheet } from "./ReaderSheet";
import { PdfScrollbars } from "./PdfScrollbars";
import { scrollToReaderSheet } from "./readerContinuousViewport";
import { updateStudy } from "../study/StudyControls";
import { useExcerptToolbar } from "./excerptToolbar";
import { ReaderPenBox } from "./ReaderPenBox";
import { ReaderProgressRail } from "./ReaderProgressRail";
import { ReaderNavigator } from "./ReaderNavigator";
import { ReaderArticle } from "./ReaderArticle";
import type { ExcerptDraft } from "./ReaderPage";
import { editDocument,savePosition,waitForReaderWrites } from "./readerPersistence";
import "./ReaderPane.css";

export interface DirectReaderActions {
  navigatorOpen:boolean; navigatorTab:number; penOpen:boolean; displayOpen:boolean;
  toggleNavigator:()=>void; selectNavigatorTab:(index:number)=>void;
  togglePen:()=>void; toggleDisplay:()=>void;
}
interface Props {
  role?:"primary"|"reference";
  document:AexusDocument; studySetId:string; toolMode:ReaderToolMode; activeColorIndex:number;
  initialPage?:number; jumpRequest?:{pageIndex:number;excerptId?:string;rects?:CodableRect[];mediaRange?:{startMs:number;endMs:number}|null;sourceDocumentId?:string;nonce:number}|null;
  committedExcerpts?:ReadonlyMap<string,Excerpt>;
  onExcerptChanged?:()=>void | Promise<void>;
  onExcerptCreated?:(item:Excerpt,linkedTopicId?:string|null)=>void;
  onToolChange?:(tool:ReaderToolMode)=>void;
  onSelectColor?:(index:number)=>void; onDocumentUpdated?:(doc:AexusDocument)=>void;
  targetParentTopicId?:string|null; sheetIndex?:number; headerCenter?:ReactNode;headerRightExtra?:ReactNode;
  directToolbar?:(actions:DirectReaderActions)=>ReactNode;
  directMoreItems?:(dismiss:()=>void)=>ReactNode;
  controlsBelowHeader?:ReactNode;immersive?:boolean;onFocusTopic?:(id:string)=>void;
  getInsertionTarget?:()=>{sheetIndex:number;topicId:string|null};
  getFocusedTopicId?:()=>string|null;
  autoAddToMindMap?:boolean;beforeCreateExcerpt?:()=>Promise<boolean>;
}
export function supportedReaderTools(format:AexusDocument["format"]):ReaderToolMode[]{
  if(format==="media")return [];
  const tools:ReaderToolMode[]=["hand","selectText","extendNote","pen","highlighter","eraser","shapeRect","shapeArrow","textbox"];
  return format==="pdf"||format==="image"?[...tools,"rectExcerpt","lassoExcerpt","ocrBox"]:tools;
}
export function DocumentReaderPane(props:Props) {
  return <ReaderSession key={(props.role??"primary")+"|"+props.studySetId+"|"+props.document.id} {...props}/>;
}
// A study recolor transaction increments each affected excerpt's updatedAt. A delayed
// page read must not restore an older color or replace a newer reader-side edit.
function currentExcerpt(row:Excerpt,committed?:ReadonlyMap<string,Excerpt>) {
  const saved=committed?.get(row.id);
  return saved && saved.studySetID===row.studySetID && saved.documentID===row.documentID && saved.updatedAt>row.updatedAt ? saved : row;
}
type Menu="display"|"pen"|"jump"|null;
const bounded=(page:number,count:number)=>Math.max(0,Math.min(Math.max(0,count-1),Math.trunc(page)||0));
function ReaderSession(props:Props){
  const t=useText(), {document:input,studySetId:study,toolMode,activeColorIndex:color}=props;
  const [doc,setDoc]=useState(input);
  useEffect(()=>{setDoc(prev=>prev.updatedAt>input.updatedAt?prev:input);},[input]);
  const [page,setPage]=useState(()=>bounded(props.initialPage??doc.currentPage,doc.virtualPDF?.pages.length??doc.pageCount));
  const [paperWidth,setPaperWidth]=useState<number>(0),[viewportWidth,setViewportWidth]=useState(0);
  const [zoom,setZoom]=useState(1);
  const pendingBox=useRef<{id:string;open:boolean}|null>(null);
  const [boxVersion,refreshBox]=useState(0);
  const [menu,setMenu]=useState<Menu>(null),[nav,setNav]=useState(false);
  const [error,setError]=useState(""),[reload,setReload]=useState(0),[contentReady,setContentReady]=useState(doc.format==="pdf");
  const [navTab,setNavTab]=useState(0);
  const [contentGeneration,setContentGeneration]=useState(-1),[rowsGeneration,setRowsGeneration]=useState(-1);
  const reloadError=useRef<{generation:number;reason:unknown}|null>(null),reloading=useRef(false);
  const persistedNote=useRef<PaperNote|null>(null);
  function openSavedNote(value:PaperNote){persistedNote.current=value;setNote(value);}
  function failRead(generation:number,reason:unknown){reloadError.current={generation,reason};report(reason);}
  const [epub,setEpub]=useState<ParsedEpub|null>(null),[source,setSource]=useState("");
  const [storedExcerpts,setExcerpts]=useState<Excerpt[]>([]),[ink,setInk]=useState<PageAnnotation[]>([]),[notes,setNotes]=useState<PdfExtendedNote[]>([]);
  const [loaded,setLoaded]=useState(false);
  const [draft,setDraft]=useState<ExcerptDraft|null>(null),[storedPick,setPick]=useState<Excerpt|null>(null);
  const excerpts=useMemo(()=>props.committedExcerpts ? storedExcerpts.map(row=>currentExcerpt(row,props.committedExcerpts)) : storedExcerpts,[storedExcerpts,props.committedExcerpts]);
  const pick=storedPick ? currentExcerpt(storedPick,props.committedExcerpts) : null;
  const hud=useRef<HTMLElement>(null),[fullPalette,setFullPalette]=useState(false),[moreExcerpt,setMoreExcerpt]=useState(false);
  const [storedFocus,setFocus]=useState<{page:number;rects:CodableRect[];nonce:number;colorIndex?:number}|null>(null);
  const liveJump=useRef(false);
  const [conflict,setConflict]=useState<{id:string;latest?:PdfExtendedNote}|null>(null);
  const [note,setNote]=useState<PaperNote|null>(null),[fold,setFold]=useState(false);
  const [active,setActive]=useState<string|undefined>(props.jumpRequest?.excerptId);
  const focus=useMemo(()=>{
    const row=storedFocus && active ? excerpts.find(item=>item.id===active) : undefined;
    return storedFocus && row && row.colorIndex!==storedFocus.colorIndex ? {...storedFocus,colorIndex:row.colorIndex} : storedFocus;
  },[active,excerpts,storedFocus]);
  const [clipStart,setClipStart]=useState<number|null>(null);
  const [virtual,setVirtual]=useState<{mode:OrganizerMode;selection?:SourcePageSelection}|null>(null),[virtualDirty,setVirtualDirty]=useState(false);
  const [textbox,setTextbox]=useState<PageAnnotation|null>(null);
  const [busy,setBusy]=useState(false),busyRef=useRef(false),alive=useRef(true);
  const [mediaDuration,setMediaDuration]=useState(0);
  const root=useRef<HTMLElement>(null),port=useRef<HTMLDivElement>(null),media=useRef<HTMLMediaElement>(null);
  const clipPlayback=useRef<{startMs:number;endMs:number}|null>(null), lastMediaCheckpoint=useRef(0);
  const mediaSeek=useRef<number|null>(doc.mediaPositionMilliseconds??null);
  const anchor=useRef<string|undefined>(undefined);
  const settings=useAexusStore(s=>s.settings),setSetting=useAexusStore(s=>s.setSetting);
  const mode=displayForFormat(doc.format,settings["reader.display-mode"]??settings["reader.display_mode"]);
  const continuousSpread=doc.format==="pdf" && mode==="continuous" && (settings["reader.two-page-continuous"]??settings["reader.two_page_continuous"])==="true";
  const penWidth=toolMode==="highlighter"?Number(settings["reader.highlighter-width"])||14:Number(settings["reader.pen-width"])||2.6;
  const currentStudy=useAexusStore(s=>s.studySets.find(st=>st.id===study));
  useEffect(()=>{setFullPalette(false);setMoreExcerpt(false);},[pick?.id,draft]);
  useExcerptToolbar(root,hud,pick?.id,pick?.pageIndex??draft?.page,(pick??draft)?.rects[0],fullPalette||moreExcerpt);
  const toast=useAexusStore(s=>s.showToast);
  const count=doc.format==="epub"&&epub?epub.chapters.length:doc.format==="markdown"||doc.format==="image"||doc.format==="media"?1:doc.virtualPDF?.pages.length??doc.pageCount;
  const textSize=Math.max(10,Math.min(40,Number(settings["reader.epub-font-size"]??settings["reader.epub_font_size"])||16));
  const leading=Math.max(1,Math.min(2.4,Number(settings["reader.epub-line-spacing"]??settings["reader.epub_line_spacing"])||1.5));
  const report=useCallback((reason:unknown)=>{if(alive.current)setError(reason instanceof Error?reason.message:String(reason));},[]);
  useLayoutEffect(()=>{
    const el=port.current;if(!el)return;
    const measure=()=>setViewportWidth(doc.format==="pdf"?el.getBoundingClientRect().width:el.clientWidth);
    measure();
    const observer=new ResizeObserver(measure);observer.observe(el);return()=>observer.disconnect();
  },[doc.format]);
  useLayoutEffect(()=>{
    const viewport=port.current;
    if(!viewport || !contentReady || (doc.format!=="pdf"&&doc.format!=="epub")) return;
    if(mode!=="continuous"){
      viewport.scrollTo({left:0,top:0,behavior:"instant"});
      return;
    }
    scrollToReaderSheet(viewport,page);
  },[mode,continuousSpread,contentReady,doc.id]);
  useEffect(()=>{alive.current=true;return()=>{alive.current=false;};},[]);
  const change=async(fn:(d:AexusDocument)=>AexusDocument)=>{
    try{const updated=await editDocument(doc.id,fn);
      if(alive.current){setDoc(updated);props.onDocumentUpdated?.(updated);}
    }catch(e){report(e);}
  };
  useEffect(()=>{
    let current=true;if(!reload){setError("");setContentReady(doc.format==="pdf");}
    async function load(){
      if(doc.format==="epub"){const value=await api.getEpubContent(doc.id);if(current)setEpub(value);}
      else if(doc.format==="markdown"){const value=await api.getMarkdownContent(doc.id);if(current)setSource(value);}
      else if(doc.format==="media"){if(!doc.filePath)throw new Error(t("媒体没有可读取的文件路径","The media file path is missing"));if(current)setSource(convertFileSrc(doc.filePath));}
      else if(doc.format==="image"){
        if(!doc.filePath)throw new Error(t("图像没有可读取的文件路径","The image file path is missing"));
        const url=new URL(convertFileSrc(doc.filePath));if(reload)url.searchParams.set("readerReload",String(reload));if(current)setSource(url.href);
      }
      if(current){setContentReady(true);setContentGeneration(reload);}
    }
    void load().catch(e=>{if(current)failRead(reload,e);});
    return()=>{current=false;};
  },[doc.id,doc.format,doc.filePath,reload,report]);
  useEffect(()=>{
    let current=true;if(!reload)setLoaded(false);
    const load=async()=>{
      const [items,annotations,pageNotes]=await Promise.all([
        api.listExcerpts(study,doc.id),api.listAnnotations(study,doc.id,null),api.listExtendedNotes(study,doc.id)]);
      if(current){
        setExcerpts(items);setInk(annotations);setNotes(pageNotes);setLoaded(true);
        setPick(old=>old?items.find(e=>e.id===old.id)??null:old);
        const baseline=persistedNote.current;
        if(baseline&&baseline.revision>0){
          const fresh=pageNotes.find(n=>n.id===baseline.id)??null;
          setNote(old=>old===baseline?fresh:old);persistedNote.current=fresh;
        }
        setRowsGeneration(reload);
      }
    };
    void load().catch(e=>{if(current)failRead(reload,e);});return()=>{current=false;};
  },[doc.id,study,reload,report]);
  const position=useRef<{page:number;progress:number;ms?:number}|null>(null);
  const timer=useRef<number|undefined>(undefined);
  const flush=useCallback(()=>{
    window.clearTimeout(timer.current);
    const value=position.current;position.current=null;
    if(value)void savePosition(doc.id,value.page,value.progress,value.ms).catch(e=>toast(String(e)));
  },[doc.id,toast]);
  useEffect(()=>()=>flush(),[flush]);
  function remember(p:number,ms?:number,duration?:number){
    position.current={page:p,progress:duration && ms!==undefined?Math.min(1,ms/duration):count>1?p/(count-1):1,ms};
    window.clearTimeout(timer.current);timer.current=window.setTimeout(flush,360);
  }
  function go(value:number,scroll=true){
    if(!count)return;
    const next=bounded(value,count);
    if(next!==page){if(scroll)readerControls.recordLocation();setFocus(null);setPage(next);remember(next);setDraft(null);setPick(null);}
    if(scroll){
      if(mode==="continuous"){if(port.current)scrollToReaderSheet(port.current,next);}
      else port.current?.scrollTo(0,0);
    }
  }
  const readerControls=useReaderLiveControls({reference:props.role==="reference",port:port.current,getPort:()=>port.current,doc,study,page,count,zoom,paperWidth,display:mode,tool:toolMode,
    supported:supportedReaderTools(doc.format),epub,go,setZoom,setDisplay:persistReaderDisplay,setTool:props.onToolChange});
  const turnMarkdown=useCallback((forward:boolean)=>{if(port.current)moveTextViewport(port.current,forward?1:-1);},[]);
  useTextPageWheel(port,doc.format==="markdown" && mode==="single",turnMarkdown);
  useEffect(()=>{if(page!==bounded(page,count))setPage(bounded(page,count));},[page,count]);
  function showSource(destination:number,rects:CodableRect[],nonce:number,excerptID?:string,range?:Excerpt["mediaRange"],swatch?:number){
    setActive(excerptID);setFocus(rects.length||excerptID?{page:destination,rects,nonce,colorIndex:swatch}:null);
    if(range){
      clipPlayback.current=range;mediaSeek.current=range.startMs;
      if(media.current?.readyState)media.current.currentTime=range.startMs/1000;
    }
  }
  useEffect(()=>{
    const req=props.jumpRequest;
    if(!req)return;
    const occurrences=doc.virtualPDF?.pages??[];
    const explicitId=req.excerptId;
    const candidates=explicitId?occurrences.flatMap((p,i)=>p.sourceExcerptIds?.includes(explicitId)?[i]:[]):[];
    const hit=candidates.includes(req.pageIndex)?req.pageIndex:candidates.includes(page)?page:candidates[0]??-1;
    const physical=req.sourceDocumentId?occurrences.findIndex(p=>p.documentID===req.sourceDocumentId && p.pageIndex===req.pageIndex):-1;
    const local=excerpts.find(ex=>ex.id===explicitId);
    const resolved=local?.pageIndex??(hit>=0?hit:physical>=0?physical:req.pageIndex);
    if(resolved<0 || resolved>=count)return;
    go(resolved);showSource(resolved,local?.rects.length?local.rects:req.rects??[],req.nonce,explicitId,local?.mediaRange??req.mediaRange,local?.colorIndex);
  },[props.jumpRequest?.nonce,loaded,count]);
  useLayoutEffect(()=>{
    if(anchor.current){port.current?.querySelector('[data-reader-sheet="'+page+'"] #'+CSS.escape("reader-anchor-"+anchor.current))?.scrollIntoView({block:"nearest"});anchor.current=undefined;}
  },[page,epub,source]);
  useEffect(()=>{
    if(!active || !loaded)return;
    const ex=excerpts.find(x=>x.id===active);
    if(ex?.mediaRange){clipPlayback.current=ex.mediaRange;mediaSeek.current=ex.mediaRange.startMs;if(media.current?.readyState)media.current.currentTime=ex.mediaRange.startMs/1000;}

  },[active,excerpts,loaded,page]);
  useEffect(()=>{
    if(props.role==="reference")return;
    const handler=(e:Event)=>{
      const detail=(e as CustomEvent<{id?:string;surface:string;isPresented:boolean;documentID?:string;studySetID?:string}>).detail;
      if(detail?.surface==="reader-pen-box" && (!detail.documentID||detail.documentID===doc.id) && (!detail.studySetID||detail.studySetID===study)){
        const previous=pendingBox.current;
        if(previous && previous.id!==detail.id)reportBox(previous.id,false,"Superseded by a newer presentation request");
        pendingBox.current=detail.id?{id:detail.id,open:detail.isPresented}:null;
        setMenu(previous=>detail.isPresented?"pen":previous==="pen"?null:previous);refreshBox(n=>n+1);
      }
    };
    window.addEventListener("aexus-presentation",handler);return()=>{window.removeEventListener("aexus-presentation",handler);if(pendingBox.current){reportBox(pendingBox.current.id,false,"Reader closed");pendingBox.current=null;}};
  },[doc.id,study]);
  useLayoutEffect(()=>{
    const request=pendingBox.current;if(!request)return;
    const element=root.current?.querySelector<HTMLElement>("[data-reader-pen-box]");
    const visible=Boolean(element && element.offsetWidth && element.offsetHeight);
    if(visible===request.open){pendingBox.current=null;reportBox(request.id,true);}
    else if(menu==="pen" || !request.open){pendingBox.current=null;reportBox(request.id,false,"Reader pen box is unavailable");}
  },[boxVersion,menu]);
  useEffect(()=>{
    if(!menu||menu==="pen")return;
    const close=(e:PointerEvent)=>{if(!(e.target as Element).closest(".ar-reader-pop,.ar-menu-trigger"))setMenu(null);};
    window.addEventListener("pointerdown",close);return()=>window.removeEventListener("pointerdown",close);
  },[menu]);
  async function exclusive(action:()=>Promise<void>){
    if(busyRef.current)return;
    busyRef.current=true;setBusy(true);
    try{await action();}catch(e){report(e);}finally{busyRef.current=false;if(alive.current)setBusy(false);}
  }
  async function createFromDraft(d:ExcerptDraft,swatch:number,autoAdd=props.autoAddToMindMap??true,signal?:AbortSignal){
      if(!loaded || !d.text.trim())throw new Error(t("摘录尚未就绪","Excerpt source is not ready"));
      if(props.beforeCreateExcerpt && !await props.beforeCreateExcerpt())throw new Error(t("请先完成脑图编辑","Finish the pending map edit first"));
      if(!alive.current || signal?.aborted)throw new Error("Reader was closed or request expired");
      const target=props.getInsertionTarget?.();
      const input={studySetId:study,documentId:doc.id,pageIndex:d.page,text:d.text.trim(),rects:d.rects,
        kind:d.kind,colorIndex:swatch,mediaRange:d.mediaRange??null,imagePngBase64:d.imagePngBase64,
        autoAddToMindMap:!!study&&autoAdd,targetParentTopicId:target?target.topicId:props.targetParentTopicId??null,sheetIndex:target?.sheetIndex??props.sheetIndex??0};
      const result=await api.createExcerpt(input);
      if(alive.current){
        setExcerpts(prev=>[...prev,result.excerpt]);setDraft(null);setClipStart(null);setActive(result.excerpt.id);
        window.getSelection()?.removeAllRanges();await props.onExcerptCreated?.(result.excerpt,result.linkedTopicId);
      }
      return result.excerpt;
  }
  async function commitDraft(d:ExcerptDraft,swatch:number){await exclusive(async()=>{await createFromDraft(d,swatch);});}


  useLiveCommands(req=>{
    if(props.role==="reference")return undefined;
    if(req.command!=="reader.crop" && req.command!=="reader.sidebar")return undefined;
    const route=useAexusStore.getState().route;
    if(route.kind!=="study" && route.kind!=="document" || !port.current?.offsetWidth || (req.documentID && req.documentID!==doc.id) || (req.studySetID && req.studySetID!==study))return undefined;
    return (async()=>{
      const value=req.args.value??(req.command==="reader.crop"?"toggle":""),deadline=performance.now()+4250;
      const valid=()=>{if(!alive.current||req.signal?.aborted||performance.now()>deadline)throw new Error("Reader controls expired or changed");};
      async function waitFor(test:()=>boolean){for(;;){valid();if(test())return;await readerFrame(req.signal,deadline);}}
      if(req.command==="reader.crop"){
        if(doc.format!=="pdf")throw new Error("Smart crop requires a PDF document");
        if(!["true","on","1","false","off","0","toggle"].includes(value))throw new Error("Invalid crop setting");
        const next=value==="toggle"?!doc.smartCropEnabled:["true","on","1"].includes(value);
        const updated=await editDocument(doc.id,d=>({...d,smartCropEnabled:next}));valid();setDoc(updated);props.onDocumentUpdated?.(updated);
        await waitFor(()=>{
          const sheet=port.current?.querySelector('[data-reader-sheet="'+page+'"]'),image=sheet?.querySelector<HTMLImageElement>(".ar-reader-page>img");
          return sheet?.getAttribute("data-crop-state")===(next?"applied":"off") && Boolean(image?.complete&&image.naturalWidth || sheet.querySelector(".ar-fold-band")&&!image);
        });
        return {documentID:doc.id,pageIndex:page,smartCropEnabled:next};
      }
      if(props.immersive)throw new Error("The reader navigator is unavailable during immersive reading");
      const tabs=["toc","bookmarks","excerpts","annotations","folds","thumbnails"], index=tabs.indexOf(value);
      if(!value)return {documentID:doc.id,navigatorVisible:Boolean(root.current?.querySelector<HTMLElement>(".ar-reader-nav")?.offsetWidth),navigatorTab:tabs[navTab]};
      if(index<0 && !["true","on","1","false","off","0","toggle"].includes(value))throw new Error("Invalid sidebar value");
      const next=index>=0|| (value==="toggle"?!nav:["true","on","1"].includes(value));
      if(index>=0)setNavTab(index);setNav(next);
      await waitFor(()=>{
        const aside=root.current?.querySelector<HTMLElement>(".ar-reader-nav");
        return next?Boolean(aside?.offsetWidth&&(index<0||aside.querySelector("select")?.value===String(index))):!aside;
      });
      return {documentID:doc.id,navigatorVisible:next,navigatorTab:tabs[index>=0?index:navTab]};
    })();
  });
  useLiveCommands(req=>{
    if(props.role==="reference")return undefined;
    const route=useAexusStore.getState().route;
    const workspaceReload=req.command==="workspace.reload"&&route.kind==="document"&&route.documentId===doc.id;
    if(!workspaceReload&&req.command!=="reader.reload-data")return undefined;
    if(route.kind!=="document"&&route.kind!=="study" || req.documentID&&req.documentID!==doc.id || req.studySetID&&req.studySetID!==study)return undefined;
    if(reloading.current||busyRef.current||liveJump.current)throw new Error("Reader is applying another edit");
    return (async()=>{
      reloading.current=true;
      const generation=reload+1,deadline=performance.now()+4400;
      try{
        const record=(await api.listDocuments(true)).find(d=>d.id===doc.id&&!d.isTrashed);
        if(req.signal?.aborted||!alive.current)throw new Error("Reader reload was cancelled");
        if(!record){
          if(root.current?.dataset.readerPendingEdit==="true")throw new Error("The document was removed; the open editor contains an unsaved draft");
          if(workspaceReload)return {scopeUnavailable:true,documentID:doc.id,studySetID:study||null};
          throw new Error("The requested document has been removed");
        }
        reloadError.current=null;setDoc(record);setReload(generation);
        for(;;){
          if(req.signal?.aborted||!alive.current||performance.now()>=deadline)throw new Error("Reader reload did not finish before the request expired");
          const failure=reloadError.current as {generation:number;reason:unknown}|null;
          if(failure?.generation===generation)throw new Error(String(failure.reason));
          const owner=root.current,host=port.current;
          if(owner?.dataset.rowsGeneration===String(generation)&&owner.dataset.contentGeneration===String(generation)&&host){
            const sheet=host.querySelector<HTMLElement>('[data-reader-sheet="'+page+'"]');
            const surfaces=Array.from(sheet?.querySelectorAll<HTMLElement>(".ar-reader-page")??[]);
            let rendered=false,complete=true;
            if(doc.format==="pdf"&&count){
              if(!surfaces.length && sheet?.querySelector(".ar-fold-band")){
                const physical=doc.filePath?undefined:doc.virtualPDF?.pages[page];
                const ownerID=physical?.documentID??doc.id,index=physical?.pageIndex??page;
                const [tile]=await Promise.all([api.renderPdfPage(ownerID,index,.5,useAexusStore.getState().theme),api.getPdfTextSpans(ownerID,index)]);
                const proof=new Image();proof.src="data:image/png;base64,"+tile.pngBase64;await proof.decode();
              }else{
                complete=surfaces.length>0&&surfaces.every(surface=>{
                  if(surface.dataset.tileGeneration===String(generation)&&surface.dataset.tileError)throw new Error(surface.dataset.tileError);
                  if(surface.dataset.textGeneration===String(generation)&&surface.dataset.textStatus==="error")throw new Error("Failed to reload PDF text");
                  const image=surface.querySelector<HTMLImageElement>(":scope > img");
                  return surface.dataset.tileGeneration===String(generation)&&surface.dataset.textGeneration===String(generation)&&surface.dataset.textStatus==="ready"&&Boolean(image?.complete&&image.naturalWidth);
                });
                rendered=complete&&Boolean(sheet?.getBoundingClientRect().width&&host.offsetWidth&&host.offsetHeight);
              }
            }else if(doc.format==="image"){
              const image=sheet?.querySelector<HTMLImageElement>(".ar-reader-page>img");
              if(image?.complete&&!image.naturalWidth)throw new Error("Image could not be decoded");
              complete=Boolean(image?.complete&&image.naturalWidth);rendered=complete&&Boolean(host.offsetWidth&&host.offsetHeight);
            }else rendered=Boolean(host.offsetWidth&&host.offsetHeight&&host.querySelector(".ar-reader-article,audio,video"));
            if(complete){
              if(req.signal?.aborted||!alive.current||performance.now()>=deadline)throw new Error("Reader reload expired");
              return {documentID:doc.id,studySetID:study||null,pageIndex:page,reloadGeneration:generation,rendered,
                excerptCount:Number(owner.dataset.readerExcerptCount),annotationCount:Number(owner.dataset.readerAnnotationCount),noteCount:Number(owner.dataset.readerNoteCount)};
            }
          }
          await readerFrame(req.signal,deadline);
        }
      }finally{reloading.current=false;}
    })();
  });
  useLiveCommands(req=>{
    if(props.role==="reference")return undefined;
    if(!["reader.goto","reader.jump","reader.focus"].includes(req.command))return undefined;
    const args=req.args,documentID=req.documentID??args.documentID,studySetID=req.studySetID??args.studySetID;
    const route=useAexusStore.getState().route;
    if(route.kind!=="document"&&route.kind!=="study" || documentID!==doc.id || studySetID&&studySetID!==study || !port.current?.offsetWidth)return undefined;
    if(liveJump.current)throw new Error("Another reader source jump is still applying");
    const nodeID=req.nodeID??args.nodeID??null;
    if(req.command==="reader.focus"&&!nodeID)throw new Error("A source focus requires its originating node");
    return (async()=>{
      liveJump.current=true;
      const deadline=performance.now()+4250;
      const check=()=>{if(!alive.current||req.signal?.aborted||performance.now()>=deadline)throw new Error("Reader source request expired");};
      try{
        const raw=args.pageIndex??args.page,requested=raw===undefined?undefined:Number(raw);
        if(raw!==undefined&&(!/^\d+$/.test(raw)||!Number.isSafeInteger(requested)))throw new Error("Expected a zero-based page index");
        const explicit=readJumpRect(args.rect??args.highlightRect,args.rectNormalized??args.normalized);
        const excerptID=args.excerptID??args.excerptId,sourceID=args.sourceDocumentID;
        let excerpt=excerptID?excerpts.find(e=>e.id===excerptID):undefined;
        if(excerptID&&!excerpt){
          const occurrence=doc.virtualPDF?.pages.find(p=>p.sourceExcerptIds?.includes(excerptID));
          const owner=sourceID??occurrence?.documentID??doc.id;
          excerpt=(await api.listExcerpts(occurrence?null:study,owner)).find(e=>e.id===excerptID);
          if(!excerpt)throw new Error("Excerpt not found in the requested source context");
        }
        check();
        const destination=resolveSourcePage(doc,requested,sourceID,excerpt,page);
        if(draft&&destination!==page)throw new Error("Save or dismiss the active excerpt draft before leaving its page");
        const result=await dispatchLiveCommand({...req,command:"reader.page",args:{value:String(destination)}});
        if(!result.viewport)throw new Error("Source page did not render");check();
        const sheet=port.current?.querySelector<HTMLElement>('[data-reader-sheet="'+destination+'"]');
        const surface=sheet?.querySelector<HTMLElement>(".ar-reader-page");
        const sameSource=excerpt&&(excerpt.documentID===doc.id?destination===excerpt.pageIndex:doc.virtualPDF?.pages[destination]?.pageIndex===excerpt.pageIndex);
        const rects=sameSource&&excerpt?excerpt.rects:[];
        let rect=explicit??joinedSourceRects(rects);
        if(!explicit&&sameSource&&excerpt&&surface&&["epub","markdown"].includes(doc.format))rect=joinedSourceRects(projectQuotes(surface,[excerpt]).get(excerpt.id)??[])??rect;
        if(doc.format==="media" && explicit)throw new Error("Media source jumps use a time range");
        if(!rect&&(excerptID||nodeID)&&doc.format!=="media"){
          const box=surface?.getBoundingClientRect(),width=Number(surface?.dataset.paperWidth);
          const physicalHeight=box?.width&&width>0?box.height*width/box.width:0;
          const h=physicalHeight>0?Math.min(.2,48/physicalHeight):.08;
          rect={x:.12,y:(1-h)/2,width:.76,height:h,isNormalized:true};
        }
        const range=sameSource?excerpt?.mediaRange:null,nonce=performance.now();
        showSource(destination,rect?[rect]:[],nonce,excerptID,range,excerpt?.colorIndex);
        if(range && media.current){
          while(media.current.seeking || Math.abs(media.current.currentTime-range.startMs/1000)>.15){check();await readerFrame(req.signal,deadline);}
        }
        const pulse=await visibleSource(()=>port.current,destination,nonce,Boolean(rect),doc.format==="media",req.signal,deadline);
        const measured=await dispatchLiveCommand({...req,command:"reader.viewport",args:{}});check();
        const viewport=measured.viewport as {documentID?:string;pageIndex?:number}|undefined;
        if(viewport?.documentID!==doc.id||viewport.pageIndex!==destination)throw new Error("Source document changed before the jump was presented");
        return {documentID:doc.id,studySetID:study||null,pageIndex:destination,excerptID:excerptID??null,nodeID,pulse,viewport,
          ...(range?{mediaPositionMilliseconds:Math.round((media.current?.currentTime??0)*1000)}:{})};
      }finally{liveJump.current=false;}
    })();
  });
  const displayedRows=useRef(excerpts);useLayoutEffect(()=>{displayedRows.current=excerpts;},[excerpts]);
  useLiveCommands(req=>{
    if(props.role==="reference")return undefined;
    const aliases:Record<string,string>={"app.highlight":"create","reader.highlight":"create","highlight":"create","excerpt-create":"create",
      "app.recolor":"recolor","reader.excerpt-recolor":"recolor","excerpt-recolor":"recolor",
      "app.delete-highlight":"delete","reader.excerpt-delete":"delete","excerpt-delete":"delete"};
    const cmd=aliases[req.command];
    if(!cmd || !port.current?.offsetWidth || (req.documentID && req.documentID!==doc.id) || (req.studySetID && req.studySetID!==study))return undefined;
    const route=useAexusStore.getState().route;if(route.kind!=="document" && route.kind!=="study")return undefined;
    if(busyRef.current||!loaded)throw new Error("Reader is busy");
    return (async()=>{
      busyRef.current=true;setBusy(true);
      try{
        const check=()=>{if(req.signal?.aborted||!alive.current)throw new Error("Reader command expired");};
        check();
        const args=req.args,idx=args.color===undefined?color:Number(args.color);
        if(!Number.isInteger(idx)||idx<0||idx>15)throw new Error("Invalid highlight color");
        let changed:Excerpt;
        if(cmd==="create"){
          const quote=args.text?.trim(),p=args.page===undefined?page:Number(args.page);
          if(!quote || !Number.isInteger(p) || p<0||p>=count)throw new Error("Invalid highlight text or page index");
          const viewport=await dispatchLiveCommand({...req,command:"reader.page",args:{value:String(p)}});
          if(!viewport.viewport)throw new Error("Reader has not reached the requested page");
          check();
          let rects:CodableRect[];
          if(args.rect){
            const coords=args.rect.split(",").map(Number),[x,y,width,height]=coords;
            if(coords.length!==4 || !coords.every(Number.isFinite)||width<=0||height<=0||x<0||y<0)throw new Error("Invalid excerpt bounds");
            rects=[{x,y,width,height,isNormalized:x+width<=1.00001&&y+height<=1.00001}];
          }else{
            const selector='[data-reader-sheet="'+p+'"] .ar-reader-page',deadline=performance.now()+3500;
            let surface=port.current?.querySelector<HTMLElement>(selector);
            while(surface?.dataset.textStatus==="loading"){
              check();if(performance.now()>=deadline)throw new Error("PDF text is still loading");
              await readerFrame(req.signal,deadline);surface=port.current?.querySelector<HTMLElement>(selector);
            }
            rects=surface?projectQuotes(surface,[{id:"requested",text:quote,rects:[]}]).get("requested")??[]:[];
            if(!rects.length)throw new Error("The quoted text was not located on the mounted page; supply exact region bounds");
          }
          if(args.autoAdd!==undefined&&!["true","false"].includes(args.autoAdd))throw new Error("Invalid autoAdd value");
          changed=await createFromDraft({page:p,text:quote,rects,kind:"text"},idx,args.autoAdd===undefined?undefined:args.autoAdd==="true",req.signal);
        }else{
          const saved=displayedRows.current.find(x=>x.id===args.excerptID);
          if(!saved)throw new Error("Excerpt not found in the mounted document");
          if(cmd==="delete"){
            if(props.beforeCreateExcerpt&&!await props.beforeCreateExcerpt())throw new Error("Pending map edit prevented deletion");
            check();await api.deleteExcerpt(saved.id);changed=saved;
            if(alive.current){setPick(null);setActive(undefined);setExcerpts(await api.listExcerpts(study,doc.id));}
          }else{
            changed=await api.updateExcerpt({...saved,colorIndex:idx});
            if(alive.current){setExcerpts(xs=>xs.map(x=>x.id===changed.id?changed:x));setPick(changed);setActive(changed.id);}
          }
          await props.onExcerptChanged?.();
        }
        const deadline=performance.now()+1200;
        for(;;){
          check();const found=displayedRows.current.find(x=>x.id===changed.id);
          if(cmd==="delete"?!found:found?.colorIndex===idx)break;
          if(performance.now()>deadline)throw new Error("Reader did not publish the excerpt change");
          await readerFrame(req.signal,deadline);
        }
        return {excerptID:changed.id,linkedNodeID:changed.linkedNodeID??null,documentID:doc.id,pageIndex:changed.pageIndex,deleted:cmd==="delete",colorIndex:changed.colorIndex};
      }finally{busyRef.current=false;if(alive.current)setBusy(false);}
    })();
  });
  function openNote(p:number,y:number,x:number){
    openSavedNote({id:crypto.randomUUID(),documentID:doc.id,studySetID:study,pageIndex:p,anchorY:y,anchorX:x,minimumHeight:96,strokes:[],displayMode:(settings["reader.extended-note-mode"]??settings["reader.extended_note_mode"])==="margin"?"margin":"embedded",sourceExcerptID:null,
      blocks:[{id:crypto.randomUUID(),kind:"markdown",content:"",drawingStrokes:[],createdAt:Date.now()}],revision:0,updatedAt:Date.now()});
  }
  async function saveInk(a:PageAnnotation){
    if(!loaded)return;
    try{if(study&&settings["excerpt.bind-ink-to-card"]==="true"&&props.getFocusedTopicId)a={...a,linkedNodeID:props.getFocusedTopicId()};const saved=await api.saveAnnotation(a);if(alive.current)setInk(prev=>[...prev,saved]);}catch(e){report(e);}
  }
  async function erase(id:string){
    try{await api.deleteAnnotation(id);if(alive.current)setInk(prev=>prev.filter(a=>a.id!==id));}catch(e){report(e);}
  }
  const notePageWidth=paperWidth>0?paperWidth:612;
  const preferredNoteWidth=Number(settings["reader.extended-note-margin-width"]??settings["reader.extended_note_margin_width"])||0;
  const noteEditorWidth=note?.displayMode==="margin"?(preferredNoteWidth>0?preferredNoteWidth:Math.min(320,Math.max(180,notePageWidth*.45))):notePageWidth;
  const bookmark=()=>void change(d=>({...d,bookmarks:d.bookmarks.includes(page)?d.bookmarks.filter(p=>p!==page):[...d.bookmarks,page].sort((a,b)=>a-b)}));
  function select(ex:Excerpt){go(ex.pageIndex);showSource(ex.pageIndex,ex.rects,performance.now(),ex.id,ex.mediaRange,ex.colorIndex);setPick(ex);setDraft(null);}
  const popup=(m:Menu)=>setMenu(old=>old===m?null:m);
  const label=(zh:string,en:string)=>t(zh,en);
  const renderPage=(p:number)=>{
    const state=doc.inkLayers;
    const hidden=new Set(state?.customLayers.filter(l=>!l.visible).map(l=>l.id));
    return <ReaderSheet key={p} doc={doc} index={p} epubSpread={doc.format==="epub"&&mode==="spread"} contentGeneration={reload} rowsGeneration={rowsGeneration} study={study} tool={toolMode} color={color} penWidth={penWidth}
      layerId={state?.activeID} annotations={ink.filter(a=>a.pageIndex===p&&!hidden.has(a.inkLayerID??""))} excerpts={excerpts.filter(a=>a.pageIndex===p)}
      notes={notes.filter(n=>n.pageIndex===p)} onEditNote={n=>{openSavedNote(n);go(n.pageIndex);}}
      onRatio={(_,w)=>{if(p===page)setPaperWidth(w);}} activeExcerpt={active} onPick={select} onDraft={d=>{if(loaded){setPick(null);setDraft(d);if(settings["excerpt.continuous"]==="true"&&["rectImage","lassoImage","ocrText"].includes(d.kind))void commitDraft(d,color);}}} onTextbox={setTextbox} onInk={saveInk} onErase={erase}
      onNote={openNote} onError={report} imageUrl={doc.format==="image"?source:undefined}
      focus={focus?.page===p?focus:undefined} activePage={p===page} continuous={mode==="continuous" && (doc.format==="pdf" || doc.format==="epub")} onView={v=>{if(!continuousSpread)go(v,false);else if(Math.floor(v/2)!==Math.floor(page/2))go(v-v%2,false);}}
      onExpand={id=>void change(d=>({...d,pdfReadingFolds:d.pdfReadingFolds?.map(f=>f.id===id?{...f,collapsed:false}:f)}))}>
      {(doc.format==="markdown"||doc.format==="epub") && <ReaderArticle source={doc.format==="markdown"?source:epub?.chapters[p]?.html||epub?.chapters[p]?.plainText||""}
        markdown={doc.format==="markdown"} fontSize={textSize*zoom} lineHeight={leading}
        family={settings["reader.epub-font"]??settings["reader.epub_font"]??"system"}
        margin={Number(settings["reader.epub-margin"]??settings["reader.epub_margin"]??52)}
        paragraphSpacing={Number(settings["reader.epub-paragraph-spacing"]??settings["reader.epub_paragraph_spacing"]??.6)}
        justified={(settings["reader.epub-justified"]??settings["reader.epub_justified"])!=="false"} chapters={epub?.chapters} index={p} onNavigate={(to,id)=>{
          if(to===p && id){port.current?.querySelector('[data-reader-sheet="'+p+'"] #'+CSS.escape("reader-anchor-"+id))?.scrollIntoView({block:"nearest"});return;}
          anchor.current=id;go(to);
        }}/>}
    </ReaderSheet>;
  };
  const mime=doc.mediaInfo?.mimeType??"";
  const audioOnly=doc.mediaInfo?.hasVideo===false || mime.startsWith("audio/") || /\.(mp3|wav|flac|aac|m4a|oga|opus|aiff?)$/i.test(doc.filePath);
  const MediaTag=audioOnly?"audio":"video";
  const paperPages=mode==="continuous"&&(doc.format==="pdf"||doc.format==="epub")?Array.from({length:count},(_,i)=>i):
    mode==="spread"&&doc.format==="pdf"?[Math.floor(page/2)*2,Math.floor(page/2)*2+1].filter(n=>n<count):[page];
  useEffect(()=>{
    const openJump=(event:Event)=>{if(props.role==="reference")return;const id=(event as CustomEvent<{documentID?:string}>).detail?.documentID;
      if((!id||id===doc.id)&&!props.immersive && doc.format!=="media" && root.current?.offsetWidth)setMenu("jump");};
    window.addEventListener("aexus-reader-jump",openJump);return()=>window.removeEventListener("aexus-reader-jump",openJump);
  },[doc.id,doc.format,props.immersive]);
  const keyDown=(e:React.KeyboardEvent)=>{
    if(e.nativeEvent.isComposing || e.nativeEvent.keyCode===229 || e.altKey||e.defaultPrevented)return;
    if((e.ctrlKey||e.metaKey) && !e.shiftKey && ["[","]"].includes(e.key) && !(e.target as Element).closest("input,textarea,[contenteditable=true]")){
      e.preventDefault();if(e.key==="["?readerControls.canGoBack:readerControls.canGoForward)void readerControls.run("history",e.key==="["?"back":"forward").catch(report);return;
    }
    if((e.ctrlKey||e.metaKey)&&!e.shiftKey && e.key.toLowerCase()==="g" && !props.immersive && doc.format!=="media"){
      const target=e.target as Element;
      if(target.closest(".ar-jump")){e.preventDefault();return;}
      if(e.repeat||target.closest('input,textarea,select,[contenteditable="true"],[role="menu"],[role="dialog"]'))return;
      e.preventDefault();setMenu("jump");return;
    }
    if(e.ctrlKey||e.metaKey)return;
    if(e.key==="Escape"){
      if(!busy){setMenu(null);setDraft(null);setPick(null);setNote(null);setFold(false);setVirtual(null);}
      return;
    }
    if((e.target as Element).closest("input,textarea,button,select,video,[contenteditable=true],[role=dialog],[role=menu]"))return;
    if(doc.format==="markdown"){
      const selected=Boolean(window.getSelection()?.toString());
      const forward=e.key==="PageDown"&&!e.shiftKey || !selected&&(e.key===" "&&!e.shiftKey || mode==="single"&&e.key==="ArrowRight"&&!e.shiftKey);
      const backward=e.key==="PageUp"&&!e.shiftKey || !selected&&(e.key===" "&&e.shiftKey || mode==="single"&&e.key==="ArrowLeft"&&!e.shiftKey);
      if(forward||backward){e.preventDefault();turnMarkdown(forward);}
      return;
    }
    if(doc.format==="epub" && ["ArrowRight","ArrowLeft","PageDown","PageUp"].includes(e.key)){
      e.preventDefault();void readerControls.run("page",e.key==="ArrowRight"||e.key==="PageDown"?"next":"prev").catch(report);return;
    }
    const step=mode==="spread"||continuousSpread?2:1;
    if(e.key==="ArrowRight" || e.key==="PageDown"){e.preventDefault();go(page+step);}
    if(e.key==="ArrowLeft" || e.key==="PageUp"){e.preventDefault();go(page-step);}
  };
  const layerControls=<>
    <label>{t("笔迹图层","Ink layer")}<select value={doc.inkLayers?.activeID??"default"} onChange={e=>{
      const activeID=e.target.value;
      void change(d=>({...d,inkLayers:{customLayers:[],bindsTextboxes:false,...d.inkLayers,activeID}}));
    }}><option value="default">{t("默认","Default")}</option>{(doc.inkLayers?.customLayers??[]).map(l=><option key={l.id} value={l.id}>{l.name}</option>)}</select></label>
    {(doc.inkLayers?.customLayers??[]).map(l=><label key={l.id}><input type="checkbox" checked={l.visible} onChange={()=>void change(d=>({...d,inkLayers:d.inkLayers&&{...d.inkLayers,customLayers:d.inkLayers.customLayers.map(v=>v.id===l.id?{...v,visible:!v.visible}:v)}}))}/>{l.name}</label>)}
    <form onSubmit={e=>{e.preventDefault();const f=e.currentTarget,name=String(new FormData(f).get("layer")??"").trim();if(!name)return;
      const id=crypto.randomUUID();void change(d=>({...d,inkLayers:{bindsTextboxes:false,...d.inkLayers,activeID:id,customLayers:[...(d.inkLayers?.customLayers??[]),{id,name,visible:true}]}}));f.reset();
    }}><input aria-label={t("新图层名称","New layer name")} name="layer" placeholder={t("新图层","New layer")} maxLength={120} required/><button title={t("添加图层","Add layer")}><Plus size={13}/></button></form>
  </>;
  const editedNote=note && ((note.revision===0 && Boolean(note.strokes?.length||note.blocks.some(b=>b.content.trim()||b.imagePath||b.drawingStrokes?.length))) ||
    (note!==persistedNote.current && JSON.stringify(note)!==JSON.stringify(persistedNote.current)));
  const directDocument=useAexusStore(s=>s.route.kind==="document" && s.route.documentId===doc.id) && props.role!=="reference";
  const progressRail=!props.immersive && ((settings["reader.shows-progress"]??settings["reader.shows_progress"])!=="false" || menu==="jump") && doc.format!=="media" && count>0 &&
      <ReaderProgressRail doc={doc} epub={epub} page={page} count={count} display={mode} continuousSpread={continuousSpread} port={port} controls={readerControls}
        open={menu==="jump"} setOpen={yes=>setMenu(yes?"jump":null)} onError={report}/>;
  return <section ref={root} data-reader-role={props.role??"primary"} data-document-id={doc.id} data-reader-document-id={doc.id} data-reader-pending-edit={Boolean(editedNote||draft||busy||virtualDirty||textbox&&(textbox.textContent??"").trim()!==(ink.find(a=>a.id===textbox.id)?.textContent??"").trim()||clipStart!==null)}
    data-committed-page-index={page} data-navigator-enabled={nav} data-navigator-tab={["toc","bookmarks","excerpts","annotations","folds","thumbnails"][navTab]}
    data-reader-load-error={reloadError.current?.generation===reload?String(reloadError.current.reason):undefined}
    data-reader-load-error-generation={reloadError.current?.generation===reload?reload:undefined}
    data-content-generation={contentGeneration} data-rows-generation={rowsGeneration} data-reader-excerpt-count={excerpts.length}
    data-reader-annotation-count={ink.length} data-reader-note-count={notes.length} className={"ar-reader"+(props.role==="reference"?" ar-reader-reference":"")} tabIndex={0} onKeyDown={keyDown} aria-label={t("文档阅读器","Document reader")}>
    {!props.immersive && <><header className="ar-reader-header">
      {!props.directToolbar && <><button type="button" title={t("文档导航","Document navigator")} aria-expanded={nav} onClick={()=>setNav(!nav)}><List size={16}/></button>
      <button className="ar-menu-trigger" title={t("阅读显示","Reader display")} aria-expanded={menu==="display"} onClick={()=>popup("display")}><BookOpen size={15}/></button></>}
      <div className="ar-reader-tabs">{props.headerCenter??<span title={doc.title}><FileText size={13}/>{doc.title}</span>}</div>
      {props.headerRightExtra}
    </header>{props.directToolbar ? props.directToolbar({
      navigatorOpen:nav,navigatorTab:navTab,penOpen:menu==="pen",displayOpen:menu==="display",
      toggleNavigator:()=>{setMenu(null);setNav(value=>!value);},selectNavigatorTab:index=>{setMenu(null);setNavTab(index);setNav(true);},
      togglePen:()=>popup("pen"),toggleDisplay:()=>popup("display"),
    }) : props.controlsBelowHeader}</>}
    {menu==="display" && <div className="ar-reader-pop ar-reader-settings" role="dialog" aria-label={t("阅读设置","Reader settings")}>
      <div className="ar-pop-head"><strong>{t("阅读显示","Reader display")}</strong><button onClick={()=>setMenu(null)} title={t("关闭","Close")}><X size={14}/></button></div>
      {menu==="display" && <>
        {props.directMoreItems?.(()=>setMenu(null))}
        {(doc.format==="pdf" || doc.format==="epub" || doc.format==="markdown") && <label>{t("翻页方式","Page layout")}<select value={mode} onChange={e=>{
          const next=e.target.value as Display;void persistReaderDisplay(next).then(()=>setMenu(null)).catch(report);
        }}>
          <option value="single">{t("单页","Single page")}</option>{doc.format!=="markdown"&&<option value="spread">{t("对开","Facing pages")}</option>}<option value="continuous">{t("连续","Continuous")}</option>
        </select></label>}
        {doc.format!=="media" && <div className="ar-setting-row">{t("缩放","Zoom")}<span/><button title={t("缩小","Zoom out")} disabled={zoom<=.5} onClick={()=>setZoom(v=>Math.max(.5,v-.1))}><Minus size={13}/></button>
          <button title={t("适宽","Fit width")} onClick={()=>setZoom(1)}>{Math.round(zoom*100)}%</button><button disabled={zoom>=3} title={t("放大","Zoom in")} onClick={()=>setZoom(v=>Math.min(3,v+.1))}><Plus size={13}/></button></div>}
        {(doc.format==="epub"||doc.format==="markdown") && <><label>{t("字号","Type size")}<input type="number" min="10" max="40" value={textSize} onChange={e=>void setSetting("reader.epub-font-size",String(Math.min(40,Math.max(10,Number(e.target.value)))))} /></label>
          <label>{t("行距","Line height")}<input type="number" min="1" max="2.4" step=".1" value={leading} onChange={e=>void setSetting("reader.epub-line-spacing",String(Math.min(2.4,Math.max(1,Number(e.target.value)))))} /></label></>}
        {doc.format==="pdf" && <button aria-pressed={doc.smartCropEnabled} onClick={()=>void change(d=>({...d,smartCropEnabled:!d.smartCropEnabled}))}>{t("智能裁边","Smart crop")}</button>}
        {doc.format==="pdf" && <button onClick={()=>{setMenu(null);setVirtual({mode:"create"});}}>{t("组合虚拟 PDF","Assemble virtual PDF")}</button>}
        {doc.format==="pdf" && <button onClick={()=>{setMenu(null);setVirtual({mode:"append"});}}>{t("追加书页","Append pages")}</button>}
        {doc.virtualPDF && <button onClick={()=>{setMenu(null);setVirtual({mode:"edit"});}}>{t("重组书页","Organize pages")}</button>}
        {doc.virtualPDF?.pages[page] && <button onClick={()=>void exclusive(async()=>{
          if(props.beforeCreateExcerpt && !await props.beforeCreateExcerpt())return;
          const ref=doc.virtualPDF!.pages[page];useAexusStore.getState().setRoute({kind:"document",documentId:ref.documentID,initialPage:ref.pageIndex});
        })}>{t("打开来源页","Open source page")}</button>}
        <button onClick={bookmark}><Bookmark size={14}/>{doc.bookmarks.includes(page)?t("移除书签","Remove bookmark"):t("添加书签","Add bookmark")}</button>
        <button onClick={()=>setMenu("pen")}><Layers size={14}/>{t("画笔及图层","Pen and layers")}</button>
      </>}
    </div>}
    {menu==="pen" && <ReaderPenBox tool={toolMode} tools={supportedReaderTools(doc.format)} color={color} onTool={props.onToolChange} onColor={props.onSelectColor} close={()=>setMenu(null)} layers={layerControls} studyRules={currentStudy&&<>{(["autoAddToMindMap","autoInsertAsChild","autoOcr"] as const).map((key,i)=><label key={key}><input type="checkbox" checked={currentStudy[key]} onChange={()=>void updateStudy(study,latest=>({[key]:!latest[key]})).then(()=>useAexusStore.getState().refreshLibrary()).catch(report)}/>{t(["自动加入脑图","插入为子主题","自动识别选区文字"][i],["Add to mind map","Insert as child","Recognize selected text"][i])}</label>)}{props.getFocusedTopicId&&<label><input type="checkbox" checked={settings["excerpt.bind-ink-to-card"]==="true"} onChange={e=>void setSetting("excerpt.bind-ink-to-card",String(e.target.checked))}/>{t("手写笔迹绑定焦点卡片","Link ink to focused card")}</label>}</>}/>}
    {error && <div role="alert" className="ar-reader-error"><span>{error}</span><button onClick={()=>{setError("");setReload(n=>n+1);}}>{t("重试","Retry")}</button><button onClick={()=>setError("")} title={t("关闭","Close")}><X size={12}/></button></div>}
    <div className="ar-reader-body">
      {nav && !props.immersive && <ReaderNavigator doc={doc} tab={navTab} setTab={setNavTab} toc={doc.customToc?.length?doc.customToc:epub?.toc??[]} page={page}
        excerpts={excerpts} ink={ink} notes={notes} go={go} pick={select} toggleBookmark={bookmark} removeInk={erase}
        editNote={n=>{go(n.pageIndex);openSavedNote(n);}} addFold={()=>setFold(true)}
        removeFold={id=>void change(d=>({...d,pdfReadingFolds:d.pdfReadingFolds?.filter(f=>f.id!==id)}))}/>}
      <div className="ar-reader-viewport-column" data-pdf-viewport={doc.format==="pdf"} data-overlays-progress={directDocument}>
      <div className="ar-reader-scroll" ref={port} tabIndex={0} style={{filter:Number(settings["reader.brightness"]??1)<1?"brightness("+Math.max(.25,Number(settings["reader.brightness"]))+")":undefined}}>
        {!contentReady && !error && <div className="ar-reader-message" role="status">{t("正在打开文档…","Opening document…")}</div>}
        {contentReady && count===0 && <div className="ar-reader-message">{t("这份文档没有可阅读的页面","This document contains no pages")}</div>}
        {contentReady && doc.format==="media" && <div className="ar-reader-media">
          <MediaTag ref={(el:HTMLMediaElement|null)=>{media.current=el;}} src={source} controls preload="metadata" onError={()=>report(t("无法解码此媒体","Unable to decode this media"))}
            onLoadedMetadata={e=>{const el=e.currentTarget;setMediaDuration(Number.isFinite(el.duration)?el.duration:0);
              if(mediaSeek.current!==null)el.currentTime=Math.min(el.duration||Infinity,mediaSeek.current/1000);}}
            onTimeUpdate={e=>{const el=e.currentTarget;if(el.paused || !Number.isFinite(el.duration) || el.duration<=0)return;
              const ms=Math.round(el.currentTime*1000),range=clipPlayback.current;
              if(range && ms>=range.endMs){clipPlayback.current=null;el.pause();el.currentTime=range.endMs/1000;}
              position.current={page:0,progress:el.currentTime/el.duration,ms:Math.round(el.currentTime*1000)};
              if(performance.now()-lastMediaCheckpoint.current>=10000){lastMediaCheckpoint.current=performance.now();flush();}
            }}
            onPause={e=>{const el=e.currentTarget;if(el.duration)remember(0,Math.round(el.currentTime*1000),el.duration*1000);}}
            onSeeked={e=>{const el=e.currentTarget,range=clipPlayback.current;if(range && (el.currentTime*1000<range.startMs-50 || el.currentTime*1000>range.endMs+50))clipPlayback.current=null;if(el.duration)remember(0,Math.round(el.currentTime*1000),el.duration*1000);}}/>
          <div><button disabled={!mediaDuration} onClick={()=>setClipStart(Math.round((media.current?.currentTime??0)*1000))}>{t("标记起点","Mark start")} {clipStart!==null?formatTime(clipStart):""}</button>
            <button disabled={clipStart===null||!loaded} onClick={()=>{const end=Math.round((media.current?.currentTime??0)*1000);if(clipStart===null)return;
              if(end<=clipStart){report(t("终点必须晚于起点","The clip must end after its start"));return;}
              setDraft({kind:"mediaClip",page:0,text:doc.title+" · "+formatTime(clipStart)+"–"+formatTime(end),rects:[],mediaRange:{startMs:clipStart,endMs:end}});
            }}>{t("摘录至当前位置","Excerpt to current time")}</button></div>
        </div>}
        {contentReady && count>0 && doc.format!=="media" && <div className={"ar-page-stack ar-mode-"+mode+(continuousSpread?" ar-pdf-continuous-spread":"")+(doc.format==="epub"&&mode==="spread"?" ar-epub-spread":"")} style={{width:doc.format==="pdf" && viewportWidth ? Math.min(viewportWidth-(viewportWidth>=980?32:0),mode!=="spread"&&!continuousSpread&&paperWidth>=420?paperWidth*1.32:Infinity)*zoom : ((doc.format==="epub"||doc.format==="markdown"?1:zoom)*100)+"%"}}>
          {paperPages.map(renderPage)}
        </div>}
      </div>
      {doc.format==="pdf" && <PdfScrollbars port={port} documentId={doc.id}/>}
      {directDocument && progressRail}
      </div>
      {note && <aside className="ar-note-editor" role="dialog" aria-label={t("页边笔记","Margin note")}>
        <div className="ar-pop-head"><strong>{t("页边笔记","Margin note")} · {note.pageIndex+1}</strong><button title={t("关闭","Close")} onClick={()=>setNote(null)}><X size={14}/></button></div>
        <NotePaper key={note.id} note={note} widthPt={noteEditorWidth} disabled={busy} update={edit=>setNote(current=>current && current.id===note.id?edit(current):current)}/>
        {conflict?.id===note.id && <div className="ar-note-conflict" role="status">
          <p>{conflict.latest?t("另一个窗口已修改笔记；此处保留了你的编辑。","The note changed in another window. Your edits are preserved here."):
            t("原笔记已在另一处删除；此处保留了你的编辑。","The original note was deleted. Your edits are preserved here.")}</p>
          {conflict.latest && <button onClick={()=>{openSavedNote(conflict.latest!);setConflict(null);}}>{t("载入最新版本","Load latest revision")}</button>}
          <button onClick={()=>{setNote({...note,id:crypto.randomUUID(),revision:0,sourceExcerptID:null,strokes:note.strokes?.map(s=>({...s,id:crypto.randomUUID()})),blocks:note.blocks.map(b=>({...b,id:crypto.randomUUID()}))});setConflict(null);}}>
            {t("将此草稿另存为新笔记","Keep draft as a new note")}</button>
        </div>}
        <button disabled={busy || conflict?.id===note.id || (!note.strokes?.some(s=>s.points.length) && !note.blocks.some(b=>b.content.trim()||b.imagePath||b.drawingStrokes?.length))} onClick={()=>void exclusive(async()=>{
          try{
            const saved=await api.saveExtendedNote({...note,updatedAt:Date.now()});
            if(alive.current){setNotes(ns=>[...ns.filter(n=>n.id!==saved.id),saved]);setConflict(null);setNote(null);}
          }catch(error){
            if(note.revision>0){
              const snapshots=await api.listExtendedNotes(study,doc.id);
              const latest=snapshots.find(n=>n.id===note.id);
              if(alive.current && (!latest || latest.revision!==note.revision)){setNotes(snapshots);setConflict({id:note.id,latest});}
            }
            throw error;
          }
        })}>{t("保存笔记","Save note")}</button>
        {notes.some(n=>n.id===note.id) && <button disabled={busy || conflict?.id===note.id} onClick={()=>void exclusive(async()=>{await api.deleteExtendedNote(note.id,note.revision);if(alive.current){setNotes(ns=>ns.filter(n=>n.id!==note.id));setNote(null);}})}>{t("删除笔记","Delete note")}</button>}
      </aside>}
    </div>
    {!directDocument && progressRail}
    {(pick||draft) && <section ref={hud} className="ar-reader-pop ar-excerpt-hud" role="dialog" aria-label={t("摘录","Excerpt")} onPointerDown={e=>{if((e.target as HTMLElement).closest("button"))e.preventDefault();}}>
      <div className="ar-pop-head"><strong>{pick?t("摘录详情","Excerpt details"):t("创建摘录","Create excerpt")}</strong><button title={t("关闭","Close")} onClick={()=>{setDraft(null);setPick(null);}}><X size={14}/></button></div>
      {draft?.imagePngBase64 && <img alt={t("摘录选区","Selected region")} src={"data:image/png;base64,"+draft.imagePngBase64}/>}
      <blockquote>{(pick??draft)?.text}</blockquote>
      <div className="ar-swatches" data-excerpt-palette={fullPalette}>{(fullPalette?HIGHLIGHT_PALETTE:HIGHLIGHT_PALETTE.slice(0,4)).map(sw=><button key={sw.index} disabled={busy}
        aria-label={t(sw.name,"Highlight color "+(sw.index+1))} style={{background:sw.base}} aria-pressed={sw.index===(pick?.colorIndex??color)} onClick={()=>{
          props.onSelectColor?.(sw.index);
          if(draft)void commitDraft(draft,sw.index);
          else if(pick)void exclusive(async()=>{const updated=await api.updateExcerpt({...pick,colorIndex:sw.index});if(alive.current){setExcerpts(xs=>xs.map(x=>x.id===updated.id?updated:x));setPick(updated);await props.onExcerptChanged?.();}});
        }}>{sw.index===(pick?.colorIndex??color)&&<Check size={12}/>}</button>)}</div>
      <div className="ar-excerpt-actions"><button type="button" data-excerpt-action="palette" aria-expanded={fullPalette} onClick={()=>{setFullPalette(v=>!v);setMoreExcerpt(false);}}>{t("色板","Colors")}</button>
        <button type="button" data-excerpt-action="overflow" aria-expanded={moreExcerpt} onClick={()=>{setMoreExcerpt(v=>!v);setFullPalette(false);}}>{t("更多","More")}</button>
        {draft && <button disabled={busy} onClick={()=>void commitDraft(draft,color)}><Check size={14}/>{t("摘录","Save excerpt")}</button>}
        </div>{moreExcerpt && <div className="ar-excerpt-actions" data-excerpt-overflow="true"><button onClick={()=>void navigator.clipboard.writeText((pick??draft)?.text??"").catch(report)}><Copy size={13}/>{t("复制","Copy")}</button>
        {pick&&doc.format==="pdf"&&<button onClick={()=>{setVirtual({mode:"create",selection:{documentID:doc.id,firstPage:pick.pageIndex,lastPage:pick.pageIndex,kind:"selection",excerptIDs:[pick.id]}});setPick(null);}}>{t("从摘录重组文档","Create document from excerpt")}</button>}
        {pick?.mediaRange && <button onClick={()=>{const el=media.current,range=pick.mediaRange;if(!el||!range)return;clipPlayback.current=range;el.currentTime=range.startMs/1000;void el.play().catch(report);setPick(null);}}>{t("播放片段","Play clip")}</button>}
        {pick?.linkedNodeID && props.onFocusTopic && <button onClick={()=>{props.onFocusTopic?.(pick.linkedNodeID!);setPick(null);}}><Link2 size={14}/>{t("脑图","Mind map")}</button>}
        {pick && <button disabled={busy} onClick={()=>void exclusive(async()=>{if(props.beforeCreateExcerpt && !await props.beforeCreateExcerpt())return;
          await api.deleteExcerpt(pick.id);
          if(alive.current){setPick(null);setActive(undefined);setExcerpts(xs=>xs.filter(x=>x.id!==pick.id));
            const fresh=await api.listExcerpts(study,doc.id);if(alive.current)setExcerpts(fresh);
            await props.onExcerptChanged?.();}})}><Trash2 size={14}/>{t("删除","Delete")}</button>}
      </div>}
    </section>}
    {textbox && <form className="ar-reader-pop ar-reader-settings" role="dialog" aria-label={t("文本框批注","Text annotation")} onSubmit={e=>{e.preventDefault();if(!textbox.textContent?.trim())return;void exclusive(async()=>{const saved=await api.saveAnnotation(textbox);if(alive.current){setInk(prev=>[...prev.filter(a=>a.id!==saved.id),saved]);setTextbox(null);}});}}>
      <label>{t("文本框批注","Text annotation")}<textarea autoFocus required value={textbox.textContent??""} onChange={e=>setTextbox({...textbox,textContent:e.target.value})}/></label><div><button type="button" disabled={busy} onClick={()=>setTextbox(null)}>{t("取消","Cancel")}</button><button disabled={busy||!textbox.textContent?.trim()}>{t("保存","Save")}</button></div></form>}
    {virtual && <VirtualPages doc={doc} page={page} mode={virtual.mode} study={study} selection={virtual.selection} onPending={setVirtualDirty} close={()=>setVirtual(null)} beforeSave={async()=>{
      if(editedNote||draft||textbox||busyRef.current)throw new Error(t("请先完成当前编辑","Finish the current reader edit first"));
      if(props.beforeCreateExcerpt&&!await props.beforeCreateExcerpt())return false;
      flush();await waitForReaderWrites(doc.id);return alive.current;
    }} onSaved={async(updated,open)=>{
      if(!alive.current)return;
      useAexusStore.setState(state=>({documents:[...state.documents.filter(d=>d.id!==updated.id),updated]}));
      if(updated.id===doc.id){setDoc(updated);setPage(bounded(updated.currentPage,updated.pageCount));setFocus(null);setPick(null);setActive(undefined);setReload(n=>n+1);props.onDocumentUpdated?.(updated);}
      if(study&&open&&updated.id!==doc.id)await updateStudy(study,()=>({activeDocumentID:updated.id}));
      await useAexusStore.getState().refreshLibrary();await props.onExcerptChanged?.();
      if(open&&updated.id!==doc.id&&alive.current)useAexusStore.getState().setRoute(study?{kind:"study",studySetId:study,initialDocId:updated.id,initialPage:updated.currentPage}:{kind:"document",documentId:updated.id,initialPage:updated.currentPage});
    }}/>}
    {fold && <form className="ar-reader-pop ar-fold-editor" role="dialog" aria-label={t("创建页面折叠","Create page fold")} onSubmit={e=>{
      e.preventDefault();const form=new FormData(e.currentTarget);const from=Number(form.get("from"))/100,to=Number(form.get("to"))/100;
      if(to-from<.005){report(t("结束位置必须晚于开始位置","The end must follow the start"));return;}
      const title=String(form.get("title")||"").trim() || t("页面折叠","Page fold");
      void change(d=>({...d,pdfReadingFolds:[...(d.pdfReadingFolds??[]),{id:crypto.randomUUID(),title,bands:[{pageIndex:page,from,to}],collapsed:true}]}));setFold(false);
    }}><div className="ar-pop-head"><strong>{t("创建折叠","Create fold")} · p.{page+1}</strong><button type="button" onClick={()=>setFold(false)}><X size={14}/></button></div>
      <input name="title" autoFocus placeholder={t("折叠名称","Fold title")}/><label>{t("起点 %","Start %")}<input name="from" type="number" min="0" max="99.5" step=".5" required/></label>
      <label>{t("终点 %","End %")}<input name="to" type="number" min=".5" max="100" step=".5" required/></label><button>{t("折叠","Fold")}</button></form>}
  </section>;
}
function formatTime(ms:number){
  const s=Math.floor(Math.max(0,ms)/1000);
  return Math.floor(s/60)+":"+String(s%60).padStart(2,"0")+"."+String(Math.floor(ms%1000)).padStart(3,"0");
}

function reportBox(id:string,applied:boolean,error?:string){
  finishPresentation({id},applied,error);
}
