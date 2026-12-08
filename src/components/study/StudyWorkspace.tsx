import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { save } from "@tauri-apps/plugin-dialog";
import { ArrowLeftRight, BookMarked, Check, ChevronDown, ChevronsUpDown, FileText, Home, Link2, List, MoreHorizontal, Network, PanelLeft, PanelRight, Plus, Redo2, Search, Target, Undo2, X } from "lucide-react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { finishPresentation } from "../../store/presentationAck";
import { hasInputFocus } from "../../store/desktopCommands";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, Excerpt, ReaderToolMode, SplitOrientation, StudySet, StudyViewMode, Topic } from "../../types/aexus";
import { HIGHLIGHT_PALETTE } from "../../types/aexus";
import { ThemePopover } from "../common/ThemePopover";
import { MindMapWorkspace, type MindMapWorkspaceHandle } from "../mindmap/MindMapWorkspace";
import { studySession } from "../mindmap/WorkbookSession";
import { LibraryPackageExport } from "../library/LibraryPackageExport";
import { pngMap, saveOutput } from "../mindmap/LiveCodeExport";
import { DocumentPdfExport } from "../reader/DocumentPdfExport";
import { DocumentReaderPane, supportedReaderTools } from "../reader/DocumentReaderPane";
import { StudyResearchDrawer, runResearchBrowser } from "./StudyResearchDrawer";
import { StudyPageJump } from "./StudyPageJump";
import { chooseStudyReference, StudyComparison } from "./StudyComparison";
import { reloadPersistedLayout } from "./studyLayoutReload";
import { orderedTabs, useStudyControls } from "./studyLiveControls";
import { StudyCards } from "./StudyCards";
import { useStudyColorRevision } from "./useStudyColorRevision";
import { Control, modes, orientations, Popup, toolsForReader, updateStudy } from "./StudyControls";
import "./StudyWorkspace.css";

const dividerThickness = 1;

interface Props { studySetId: string; initialDocId?: string; initialPage?: number }
type Menu = "link" | "layout" | "more" | "documents" | "attach" | "excerpts" | "study" | "auto" | "sources";
interface SourceLocation { doc:string; page:number; ex?:string }
type LinkMode = "both" | "docToMap" | "mapToDoc" | "none";
type UIRequest = { id?:string; surface:string; isPresented:boolean; studySetID?:string; documentID?:string; nodeID?:string; folderID?:string };
type Jump = { pageIndex: number; excerptId?: string; nonce: number; documentId: string };

export function StudyWorkspace(props: Props) {
  const t = useText();
  const study = useAexusStore(s => s.studySets.find(item => item.id === props.studySetId));
  if (!study) return <div className="study-empty">{t("找不到该学习集", "Study set unavailable")}</div>;
  return <Study key={study.id} {...props} study={study}/>;
}

function Study({ study, initialDocId, initialPage }: Props & { study: StudySet }) {
  const t = useText();
  const { documents, settings, setSetting, setRoute, refreshLibrary, platform, setShowOmniSearch, showToast, setShowShortcuts, theme } = useAexusStore();
  const mind = useRef<MindMapWorkspaceHandle>(null);
  const stage = useRef<HTMLDivElement>(null);
  const drag = useRef<{ id: number; ratio: number; initial: number } | null>(null);
  const seq = useRef(0);
  const locatingFromDoc = useRef(false);
  const [deferred,setDeferred] = useState<UIRequest|null>(null);
  const linkedDocs = study.documentIDs.map(id => documents.find(d => d.id === id && !d.isTrashed)).filter((d): d is AexusDocument => !!d);
  const validDocument = (id: string | null | undefined) => documents.some(d => d.id === id && !d.isTrashed);
  const [docId, setDocId] = useState(() => [initialDocId, study.activeDocumentID, linkedDocs[0]?.id].find((id): id is string => typeof id === "string" && validDocument(id)) ?? "");
  const [hidden, setHidden] = useState<string[]>([]);
  const [referenceID, setReferenceID] = useState<string|null>(null);
  const doc = documents.find(d => d.id === docId && !d.isTrashed);
  const tabs = (doc && !linkedDocs.some(d => d.id === doc.id) ? [...linkedDocs, doc] : linkedDocs).filter(d => !hidden.includes(d.id));
  const [manualPulse,setManualPulse]=useState<Jump|null>(null);
  const [jump, setJump] = useState<Jump | null>(initialPage === undefined ? null : { documentId: docId, pageIndex: initialPage, nonce: 0 });
  const [orientation, setOrientation] = useState<SplitOrientation>(study.splitOrientation || "leftMapRightDoc");
  const [ratio, setRatio] = useState(study.splitRatio > 0 && study.splitRatio < 1 ? study.splitRatio : .54);
  const [view, setView] = useState<StudyViewMode>(study.viewMode === "reviewMode" ? "splitDocAndMindMap" : study.viewMode);
  const tool = (settings["reader.tool-mode"] ?? settings["reader.tool_mode"] ?? "selectText") as ReaderToolMode;
  const setTool = (mode: ReaderToolMode) => setSetting("reader.tool-mode",mode).catch(reason => showToast(String(reason)));
  const allowedTools = doc ? supportedReaderTools(doc.format) : [];
  const currentTool = allowedTools.includes(tool) ? tool : (allowedTools.includes("selectText") ? "selectText" : "hand");
  const [color, setColor] = useState(1);
  const storedLink = settings["study.link-mode"] ?? settings["study.link_mode"];
  const link: LinkMode = storedLink === "documentToMap" ? "docToMap" : storedLink === "mapToDocument" ? "mapToDoc" : storedLink === "none" ? "none" : "both";
  const setLink = (mode: LinkMode) => setSetting("study.link-mode",mode === "docToMap" ? "documentToMap" : mode === "mapToDoc" ? "mapToDocument" : mode).catch(reason => showToast(String(reason)));
  const autoAdd = study.autoAddToMindMap;
  const asChild = study.autoInsertAsChild;
  const [topicTitle,setTopicTitle] = useState("");
  const [selected, setSelected] = useState<string | null>(null);
  const [sheetIndex, setSheetIndex] = useState(0);
  const [nav, showNav] = useState(settings["reader.library-visible"] === "true");
  const immersive = settings["reader.immersive"] === "true" && !!doc;
  const [researchRequest,setResearchRequest] = useState<{id:string;text:string}|null>(null);
  const [research, showResearch] = useState(settings["reader.inspector-visible"] === "true");
  const showTabs = (settings["reader.shows-tabs"] ?? settings["reader.shows_tabs"]) !== "false";
  const setShowTabs = (visible: boolean) => setSetting("reader.shows-tabs",String(visible)).catch(reason => showToast(String(reason)));
  const [cards, showCards] = useState(false);
  const [cardTarget, setCardTarget] = useState<string>();
  const [cardRequest,setCardRequest] = useState<string>();
  const [feedback,setFeedback] = useState<{ id:string; surface:string; open:boolean } | null>(null);
  const feedbackRef = useRef<typeof feedback>(null);
  const [exportPanel, setExportPanel] = useState<"pdf"|"package"|null>(null);
  const [themeOpen, setThemeOpen] = useState(false);
  const [menu, setMenu] = useState<{kind:Menu; anchor:DOMRect|null;trigger?:HTMLElement|null} | null>(null);
  const [sourceChoices, setSourceChoices] = useState<SourceLocation[]>([]);
  const [query, setQuery] = useState("");
  const [title, setTitle] = useState(study.title);
  const [excerpts, setExcerpts] = useState<Excerpt[]>([]);
  const [exError, setExError] = useState("");
  const [exLoading, setExLoading] = useState(true);
  const loadSeq = useRef(0);
  const [sideTab, setSideTab] = useState<"documents" | "excerpts">("documents");
  const horizontal = orientation.startsWith("left");
  const mapFirst = orientation === "leftMapRightDoc" || orientation === "topMapBottomDoc";
  const hasMap = !immersive && view !== "docOnly";
  const hasDoc = immersive || (view !== "mindMapOnly" && view !== "outlineOnly");

  const report = (error: unknown) => showToast(String(error));
  const closeMenu = useCallback(() => setMenu(null), []);
  const openMenu = (kind: Menu, element?: HTMLElement | null) => {
    const anchor = element?.getBoundingClientRect() ?? null;
    setMenu(prev => prev?.kind === kind && prev.trigger===element ? null : {kind, anchor,trigger:element});
    setQuery("");
    if (kind === "study") setTitle(study.title);
  };
  const committedExcerpts=useMemo(()=>new Map(excerpts.map(row=>[row.id,row])),[excerpts]);
  const loadExcerpts = useCallback(async (quiet=false) => {
    const id = ++loadSeq.current;
    if(!quiet)setExLoading(true);
    try {
      const rows = await api.listExcerpts(study.id, null);
      if (id !== loadSeq.current) return false;
      setExcerpts(rows);setExError("");return true;
    } catch (err) { if (id === loadSeq.current) setExError(String(err));return false; }
    finally { if (id === loadSeq.current) setExLoading(false); }
  }, [study.id]);
  const readColors=useCallback(()=>loadExcerpts(true),[loadExcerpts]);
  const colorCommit=useStudyColorRevision(study.id,readColors);
  useEffect(() => { void loadExcerpts(); return () => { loadSeq.current++; }; }, [loadExcerpts]);
  useEffect(() => {
    if (initialDocId && validDocument(initialDocId)) setDocId(initialDocId);
    if (initialDocId && initialPage !== undefined) setJump({ documentId: initialDocId, pageIndex: initialPage, nonce: ++seq.current });
  }, [initialDocId, initialPage]);

  const persist = async (patch: Partial<StudySet> | ((current: StudySet) => Partial<StudySet>)) => {
    await updateStudy(study.id, typeof patch === "function" ? patch : () => patch);
    await refreshLibrary();
  };
  const flush = async () => {
    const ok = mind.current ? await mind.current.flush() : await studySession(study.id).flush();
    if (!ok) showToast(t("请先处理脑图中未保存的更改", "Resolve the unsaved map changes first"));
    return ok;
  };
  const routeAway = async (destination: Parameters<typeof setRoute>[0]) => {
    try { if (await flush()) setRoute(destination); } catch (err) { report(err); }
  };
  const activate = (id: string, saveChoice = true) => {
    if (id===referenceID && id!==docId) setReferenceID(study.documentIDs.includes(docId)?docId:null);
    setHidden(ids => ids.filter(item => item !== id));
    setDocId(id);
    if (saveChoice && study.documentIDs.includes(id) && id !== study.activeDocumentID) void persist({ activeDocumentID: id }).catch(report);
  };
  const selectReference=(id:string|null)=>{
    if (id===referenceID) return;
    if (stage.current?.querySelector('.study-reference [data-reader-pending-edit="true"]')) {
      showToast(t("请先保存或关闭对照文档中的编辑","Finish the edit in the reference document first"));return;
    }
    setReferenceID(id);
  };
  const toggleComparison=async()=>{
    closeMenu();
    if (referenceID) { selectReference(null);return; }
    const ref=doc && study.documentIDs.includes(doc.id) ? chooseStudyReference(study,linkedDocs,doc.id) : null;
    if (!ref) throw new Error(t("请先关联另一篇文档以开启双文对照","Attach a second document to compare"));
    if (!hasDoc) await setMode(view==="outlineOnly"?"splitDocAndOutline":"splitDocAndMindMap");
    selectReference(ref.id);
  };
  const moveTabs = async (order: string[]) => {
    await persist(current => {
      if (!order.every(id => current.documentIDs.includes(id))) throw new Error(t("只能重排当前学习集的标签","Only this study set's open tabs can be reordered"));
      const visible = new Set(order);
      let index=0;
      return {documentIDs:current.documentIDs.map(id => visible.has(id) ? order[index++] : id)};
    });
  };
  const goTo = (id: string, pageIndex: number, excerptId?: string) => {
    if (!documents.some(d => d.id === id && !d.isTrashed)) { showToast(t("原文已移除", "The source document is unavailable")); return; }
    activate(id);
    if (!hasDoc) { const mode = view === "outlineOnly" ? "splitDocAndOutline" : "splitDocAndMindMap"; setView(mode); void persist({viewMode: mode}).catch(report); }
    setJump({documentId: id, pageIndex: Math.max(0, pageIndex), excerptId, nonce: ++seq.current});
  };
  const sourcesFor = (id: string, topic: Topic): SourceLocation[] => {
    const result: SourceLocation[] = [];
    const add = (documentID: unknown, pageIndex: unknown, excerptID: unknown) => {
      const ex = typeof excerptID === "string" ? excerpts.find(item => item.id === excerptID) : undefined;
      const doc = ex?.documentID ?? documentID;
      const storedPage = typeof pageIndex === "number" ? pageIndex : typeof pageIndex === "string" && /^\d+$/.test(pageIndex.trim()) ? Number(pageIndex) : NaN;
      const page = ex?.pageIndex ?? storedPage;
      if (typeof doc !== "string" || !doc || !Number.isInteger(page) || page < 0) return;
      const exId = ex?.id ?? (typeof excerptID === "string" ? excerptID : undefined);
      if (!result.some(item => item.doc === doc && item.page === page && item.ex === exId)) result.push({doc,page,ex:exId});
    };
    const extra = topic.extras ?? {};
    if (Array.isArray(extra.aexusSources)) {
      for (const raw of extra.aexusSources) {
        if (raw && typeof raw === "object") add(raw.documentID,raw.pageIndex,raw.excerptID);
      }
    }
    add(extra.aexusDocumentID,extra.aexusPageIndex,extra.aexusExcerptID);
    for (const ex of excerpts.filter(item => item.linkedNodeID === id)) add(ex.documentID,ex.pageIndex,ex.id);
    return result;
  };
  const onJump = (id: string, topic: Topic) => {
    const list = sourcesFor(id,topic);
    if (list.length > 1) { setSourceChoices(list); setMenu({kind:"sources",anchor:document.activeElement?.getBoundingClientRect() ?? null}); }
    else if (list[0]) goTo(list[0].doc,list[0].page,list[0].ex);
    else showToast(t("该主题没有原文位置", "This topic has no source location"));
  };
  const onSelected = (id: string | null, topic: Topic | null) => {
    setSelected(id);
    setTopicTitle(topic?.title ?? "");
    setSheetIndex(mind.current?.selection().sheetIndex ?? 0);
    if (!locatingFromDoc.current && (link === "both" || link === "mapToDoc") && hasDoc && topic && id) {
      const src = sourcesFor(id,topic)[0];
      if (src) goTo(src.doc,src.page,src.ex);
    }
  };
  const setMode = async (mode: StudyViewMode) => {
    closeMenu();
    if (mode === "reviewMode") return routeAway({kind:"review",studySetId:study.id});
    if (!(await flush())) return;
    const outline = mode === "outlineOnly" || mode === "splitDocAndOutline";
    if (mode !== "docOnly") await mind.current?.setMode(outline ? "outline" : "map");
    setView(mode);
    await persist({viewMode: mode});
  };
  useEffect(() => {
    if (study.viewMode === "outlineOnly" || study.viewMode === "splitDocAndOutline") void mind.current?.setMode("outline").catch(report);
  }, []);
  const setSplit = async (o: SplitOrientation) => {
    const nextRatio = orientations.find(item => item[0] === o)![3];
    const mode = view === "outlineOnly" || view === "splitDocAndOutline" ? "splitDocAndOutline" : "splitDocAndMindMap";
    setView(mode); setOrientation(o); setRatio(nextRatio); closeMenu();
    await persist({viewMode:mode, splitOrientation:o, splitRatio:nextRatio});
  };
  const swap = () => void setSplit(orientation === "leftMapRightDoc" ? "leftDocRightMap" : orientation === "leftDocRightMap" ? "leftMapRightDoc" : orientation === "topMapBottomDoc" ? "topDocBottomMap" : "topMapBottomDoc").catch(report);
  const boundRatio = (value: number, snap: boolean) => {
    const rect = stage.current?.getBoundingClientRect();
    const span = rect ? (horizontal ? rect.width : rect.height) - dividerThickness : 0;
    if (span <= 440) return .5;
    const nearest = [.382, .46, .5, .54, .618].find(n => Math.abs(n-value) <= .011);
    return Math.min(1-220/span, Math.max(220/span, snap && nearest !== undefined ? nearest : value));
  };
  const saveRatio = (value: number) => { setRatio(value); void persist({splitRatio:value}).catch(report); };
  const exportStudy = async (format: string) => {
    closeMenu();
    if (!(await flush())) return;
    if (format === "pdf" || format === "opkg") {
      setExportPanel(format === "pdf" ? "pdf" : "package");
      return;
    }
    if (format === "png" || format === "svg") {
      const host = stage.current;
      const { workbook } = await api.getStudyWorkbook(study.id);
      const active = workbook.metadata.activeSheetId;
      const selectedSheet = mind.current?.selection().sheetIndex;
      const sheet = (selectedSheet !== undefined ? workbook.sheets[selectedSheet] : undefined)
        ?? workbook.sheets.find(item => item.id === active || (item.foreignID && item.foreignID === active))
        ?? workbook.sheets[0];
      if (!sheet || !host?.isConnected) throw new Error(t("没有可导出的工作表","No sheet is available to export"));
      await saveOutput(sheet.title || study.title,format,() => format === "png"
        ? pngMap(sheet,host,false,workbook.resources)
        : api.encodeMindmapFile(workbook,sheet.id,"svg",false));
      return;
    }
    const name = study.title.replace(/[\\/:*?"<>|]/g,"_");
    const out = await save({defaultPath:name+"."+format, filters:[{name:format.toUpperCase(),extensions:[format]}]});
    if (out) await api.exportStudyFile(study.id, format, out, theme === "darkBlack" || theme === "softGray");
  };
  const attachDocument = async (id: string) => {
    await persist(current => ({ documentIDs: [...new Set([...current.documentIDs, id])], activeDocumentID:id }));
    activate(id, false); closeMenu();
  };
  const focusFromDoc = (id: string) => {
    locatingFromDoc.current=true;
    try { mind.current?.selectTopic(id); }
    finally { locatingFromDoc.current=false; }
  };
  const selectExcerpt = (ex: Excerpt) => { goTo(ex.documentID,ex.pageIndex,ex.id); if (ex.linkedNodeID && link !== "none" && link !== "mapToDoc") focusFromDoc(ex.linkedNodeID); closeMenu(); };
  const action = (fn: () => void | Promise<unknown>) => { void Promise.resolve().then(fn).catch(report); };
  useStudyControls({
    reloadLayout:(req,allowMissing)=>reloadPersistedLayout(study.id,req,()=>stage.current,()=>mind.current,()=>drag.current!==null,next=>{
      setOrientation(next.splitOrientation);setRatio(next.splitRatio);setView(next.viewMode);
    },allowMissing,menu?.kind==="study" && title!==study.title),
    reloadExcerpts:loadExcerpts,
    prepareSource:async(id,req)=>{
      const currentStage=stage.current;
      const owner=()=>useAexusStore.getState().route;
      const ensureOwner=()=>{
        const active=owner();
        if (req.signal?.aborted || !currentStage?.isConnected || stage.current!==currentStage ||
            active.kind!=="study" || active.studySetId!==study.id) throw new Error("Source request expired or the study closed");
        if (id!==doc?.id && currentStage.querySelector('[data-reader-pending-edit="true"]'))
          throw new Error("Finish the pending reader edit before opening another document");
      };
      ensureOwner();
      if (!linkedDocs.some(item=>item.id===id)) throw new Error("The document is not mounted in this study");
      if (id!==study.activeDocumentID || !hasDoc) {
        await persist(stored=>{
          ensureOwner();
          if (!stored.documentIDs.includes(id)) throw new Error("The study no longer contains this document");
          return {activeDocumentID:id,...(!hasDoc?{viewMode:"splitDocAndMindMap" as const}:{})};
        });
      }
      ensureOwner();
      activate(id,false);
      if (!hasDoc) setView("splitDocAndMindMap");
    },
    mountedReader:id=>{
      const el=stage.current?.querySelector<HTMLElement>(".study-doc .ar-reader");
      return !!el && el.dataset.readerDocumentId===id && el.offsetWidth>0 && el.offsetHeight>0;
    },
    panels:{immersive,library:nav && !immersive,inspector:research && !immersive},
    readChrome:()=>{
      const shell=stage.current?.closest(".study-shell");
      if (!shell?.isConnected) return null;
      const visible=(selector:string)=>Array.from(shell.querySelectorAll<HTMLElement>(selector)).find(el=>el.getClientRects().length>0);
      const tabList=visible(".study-doc-tabs");
      return {
        tabs:tabList ? Array.from(tabList.querySelectorAll<HTMLElement>("[data-tab-document]"),el=>el.dataset.tabDocument ?? "") : null,
        immersive:!!visible(".study-exit-immersive"),library:!!visible(".study-side"),inspector:!!visible(".study-research"),
      };
    },
    setPanel:async (key,enabled)=>{
      if (key==="immersive") { await setSetting("reader.immersive",String(enabled));return; }
      if (enabled && immersive) await setSetting("reader.immersive","false");
      await setSetting(key==="library"?"reader.library-visible":"reader.inspector-visible",String(enabled));
      if(key==="library") { showNav(enabled); if(enabled)setSideTab("documents"); } else showResearch(enabled);
    },
    studyID:study.id, currentDoc:doc?.id ?? null,tabIDs:tabs.map(d=>d.id),showsTabs:showTabs,
    hasDocumentPane:hasDoc && !!doc,autoAdd,linkMode:storedLink || "both",
    setAuto:enabled=>persist({autoAddToMindMap:enabled}),
    setLink:value=>setSetting("study.link-mode",value),setTabs:enabled=>setSetting("reader.shows-tabs",String(enabled)),
    browser:req=>runResearchBrowser({...req,studySetID:study.id,documentID:req.documentID ?? doc?.id},async()=>{
      if (immersive) await setSetting("reader.immersive","false");
      showResearch(true);
    }),
    reorder:moveTabs,openResearch:(id,text)=>{if(immersive) void setSetting("reader.immersive","false").catch(report);setResearchRequest({id,text});showResearch(true);},
    readResearch:()=>{
      const drawer=stage.current?.parentElement?.querySelector<HTMLElement>(".study-research");
      const field=drawer?.querySelector<HTMLInputElement|HTMLTextAreaElement>(".study-research-query");
      return drawer?.offsetWidth && drawer.dataset.researchRequest && field ? {id:drawer.dataset.researchRequest,text:field.value}:null;
    },
    linkage:()=>{
      const map=mind.current?.inspect() ?? {};
      const primary=stage.current?.querySelector<HTMLElement>('.study-doc [data-reader-role="primary"]');
      const page=primary?.dataset.committedPageIndex;
      const pulse=manualPulse && (!jump || manualPulse.nonce>jump.nonce)?manualPulse:jump;
      const ex=pulse?.excerptId ? excerpts.find(x=>x.id===pulse.excerptId):null;
      return {...map,studySetID:study.id,autoAddToMindMap:autoAdd,studyLinkMode:storedLink || "both",
        activeDocumentID:doc?.id ?? null,activePageIndex:page!==undefined?Number(page):doc?.currentPage ?? null,
        excerptCount:excerpts.length,linkedExcerptCount:excerpts.filter(e=>e.linkedNodeID).length,
        lastPulseJumpDocumentID:pulse?.documentId ?? null,lastPulseJumpPageIndex:pulse?.pageIndex ?? null,
        lastPulseJumpExcerptID:pulse?.excerptId ?? null,lastPulseJumpNodeID:ex?.linkedNodeID ?? null,lastPulseJumpRect:ex?.rects[0] ?? null};
    }
  });
  const respond = (id: string, applied: boolean, error?: string) => {
    finishPresentation({id},applied,error);
  };
  useLayoutEffect(() => {
    if (!feedback) return;
    const shown = feedback.surface === "appearance" ? themeOpen : !immersive && (feedback.surface === "study-navigator" ? nav : cards);
    if (shown === feedback.open) {
      respond(feedback.id,true);
      feedbackRef.current=null;
      setFeedback(null);
    }
  }, [feedback,themeOpen,nav,cards,immersive]);
  useEffect(() => () => {
    if (feedbackRef.current) respond(feedbackRef.current.id,false,"Workspace closed");
  }, []);
  // Deliver contextual requests after the target document or hidden split is visible.
  useEffect(() => {
    const prepare = (event: Event) => {
      const d = (event as CustomEvent<UIRequest>).detail;
      if (!d || (d.studySetID && d.studySetID !== study.id)) return;
      if (d.surface === "reader-pen-box") {
        const target = d.documentID || doc?.id || linkedDocs[0]?.id;
        if (!d.isPresented && (!hasDoc || !doc || (d.documentID && d.documentID !== doc.id))) {
          event.stopImmediatePropagation(); if (d.id) respond(d.id,true); return;
        }
        if (d.isPresented && (!target || !validDocument(target))) {
          event.stopImmediatePropagation(); if (d.id) respond(d.id,false,"Source document unavailable"); return;
        }
        if (!d.isPresented || (hasDoc && doc?.id===target)) return;
        if (target) activate(target);
      } else if (!d.isPresented || hasMap || (d.surface !== "mindmap-style" && d.surface !== "mindmap-filter")) return;
      event.stopImmediatePropagation();
      if (immersive) void setSetting("reader.immersive","false").catch(error => { if(d.id)respond(d.id,false,String(error));setDeferred(null); });
      setView("splitDocAndMindMap");
      setDeferred(d);
    };
    window.addEventListener("aexus-presentation",prepare,true);
    return () => window.removeEventListener("aexus-presentation",prepare,true);
  });
  useEffect(() => {
    if (!deferred) return;
    const matches = deferred.surface === "reader-pen-box" ? hasDoc && doc && (!deferred.documentID || deferred.documentID === doc.id) : hasMap;
    if (matches && !immersive) {
      setDeferred(null);
      window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:deferred}));
    }
  }, [deferred,hasDoc,hasMap,doc?.id,immersive]);
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      const el=event.target instanceof Element?event.target:document.activeElement;
      if(event.defaultPrevented || event.repeat || event.isComposing || event.keyCode===229 || menu || themeOpen ||
        hasInputFocus(el) || (el!==document.activeElement && hasInputFocus()) || el?.closest('dialog,[role="dialog"]'))return;
      if(event.key==="Escape" && immersive && !event.shiftKey && !event.altKey && !event.ctrlKey && !event.metaKey) {
        action(()=>setSetting("reader.immersive","false"));
        return;
      }
      if (doc && (event.metaKey || event.ctrlKey) && event.shiftKey && !event.altKey && (event.code === "KeyM" || event.key.toLowerCase() === "m")) {
        event.preventDefault();
        event.stopImmediatePropagation();
        action(async () => {
          const enabled = useAexusStore.getState().settings["excerpt.recall-mask"] !== "true";
          await setSetting("excerpt.recall-mask", String(enabled));
          showToast(enabled ? t("已开启荧光笔遮挡回忆模式", "Recall mask enabled") : t("已关闭荧光笔遮挡回忆模式", "Recall mask disabled"));
        });
        return;
      }
      if ((event.metaKey || event.ctrlKey) && event.altKey && !event.shiftKey && event.code==="KeyS") {
        event.preventDefault();event.stopImmediatePropagation();action(toggleComparison);return;
      }
      if (event.ctrlKey && !event.metaKey && !event.altKey && !event.shiftKey && /^[1-6]$/.test(event.key)) {
        event.preventDefault(); event.stopImmediatePropagation();
        action(() => setMode(modes[Number(event.key)-1][0]));
      }
    };
    const onNative = (event: Event) => {
      const id = (event as CustomEvent<string>).detail;
      if (id === "view.toggle_sidebar") showNav(v => !v);
      else if (id === "study.cycle_split") swap();
      else if (typeof id === "string" && /^study\.mode\.[1-6]$/.test(id)) action(() => setMode(modes[Number(id.slice(-1))-1][0]));
      else if (typeof id === "string" && id.startsWith("export.")) action(() => exportStudy(id.slice(7)));
    };
    const presentation = (event: Event) => {
      const d = (event as CustomEvent<{id?:string;surface:string;isPresented:boolean;studySetID?:string;documentID?:string;nodeID?:string}>).detail;
      if (!d || (d.studySetID && d.studySetID !== study.id)) return;
      if (d.id && (d.surface === "appearance" || d.surface === "study-navigator" || (d.surface === "card-editor" && !d.isPresented))) {
        const pending=feedbackRef.current;
        if (pending && pending.id !== d.id) respond(pending.id,false,"Request superseded");
        const request = {id:d.id,surface:d.surface,open:d.isPresented};
        feedbackRef.current=request;
        setFeedback(request);
      }
      if (d.isPresented && immersive && ["study-navigator","card-editor","mindmap-style","mindmap-filter","reader-pen-box"].includes(d.surface)) void setSetting("reader.immersive","false").catch(report);
      if (d.surface === "study-navigator") showNav(d.isPresented);
      if (d.surface === "appearance") setThemeOpen(d.isPresented);
      if (d.surface === "card-editor") { setCardRequest(d.isPresented ? d.id : undefined); setCardTarget(d.nodeID); showCards(d.isPresented); if (d.nodeID) mind.current?.selectTopic(d.nodeID); }
      if (d.surface === "study-navigator" && d.documentID && d.isPresented) activate(d.documentID);
    };
    window.addEventListener("keydown", onKey, true);
    window.addEventListener("aexus-menu-action", onNative);
    window.addEventListener("aexus-presentation", presentation);
    return () => { window.removeEventListener("keydown",onKey,true); window.removeEventListener("aexus-menu-action",onNative); window.removeEventListener("aexus-presentation",presentation); };
  });
  const trigger = (kind: Menu, label: string, content: ReactNode, cls = "") =>
    <button className={"study-control study-menu-trigger "+cls} title={label} aria-label={label} aria-expanded={menu?.kind === kind} onClick={e => openMenu(kind,e.currentTarget)}>{content}</button>;
  const pick = (label: string, fn: () => void | Promise<unknown>, active = false) =>
    <button type="button" key={label} className="study-option" onClick={() => action(fn)}>{label}{active && <Check size={14}/>}</button>;
  const listDocs = (list: AexusDocument[], attach = false) => {
    const rows = list.filter(d => d.title.toLocaleLowerCase().includes(query.toLocaleLowerCase()));
    return rows.length ? rows.map(d => <button key={d.id} className="study-option" title={d.title} onClick={() => { if (attach) action(() => attachDocument(d.id)); else { activate(d.id); closeMenu(); } }}><FileText size={14}/><span>{d.title}</span>{!attach && docId === d.id && <Check size={13}/>}</button>)
      : <p>{t("没有符合条件的文档","No matching documents")}</p>;
  };
  const listExcerpts = (filter: string) => {
    if (exLoading) return <p>{t("正在读取摘录…","Loading excerpts…")}</p>;
    if (exError) return <><p role="alert">{exError}</p>{pick(t("重试","Retry"),loadExcerpts)}</>;
    const matches = excerpts.filter(e => (e.text+" "+(e.ocrText ?? "")+" "+e.tags.join(" ")).toLocaleLowerCase().includes(filter.toLocaleLowerCase()));
    return matches.length ? matches.map(ex => <div key={ex.id} className="study-excerpt" style={{borderInlineStartColor:HIGHLIGHT_PALETTE[ex.colorIndex]?.base}}>
      <button className="study-excerpt-main" onClick={() => selectExcerpt(ex)}><span>{ex.text || ex.ocrText || t("图像摘录","Image excerpt")}</span>
        <small>{documents.find(d=>d.id===ex.documentID)?.title} · {t("第","p.")} {ex.pageIndex+1}</small></button>
      {!ex.linkedNodeID && <button title={t("插入脑图","Insert into map")} onClick={() => action(async () => {
        if (await mind.current?.attachExcerpt?.(ex)) { await loadExcerpts(); closeMenu(); }
      })}><Plus size={14}/></button>}
    </div>) : <p>{excerpts.length ? t("没有匹配的摘录","No matching excerpts") : t("在文档中选中文字或框选区域创建摘录。","Select text or a region in the document to create an excerpt.")}</p>;
  };
  const searchInput = <input autoFocus type="search" aria-label={t("筛选","Filter")} placeholder={t("筛选…","Filter…")} value={query} onChange={e => setQuery(e.target.value)}/>;
  const closeDoc = (id: string) => {
    setHidden(prev => [...new Set([...prev,id])]);
    if (id === docId) { const idx = tabs.findIndex(d => d.id === id); const next = tabs[idx+1] ?? tabs[idx-1]; if (next) activate(next.id); else setDocId(""); }
  };
  const docTabs = !showTabs ? <b className="study-current-title">{doc?.title}</b> : <div className="study-doc-tabs" role="tablist">{tabs.map(d => <div className={"study-tab"+(doc?.id===d.id?" selected":"")} key={d.id}>
    <button role="tab" draggable onDragStart={e=>{e.dataTransfer.effectAllowed="move";e.dataTransfer.setData("application/x-aexus-study-tab",d.id);}}
      onDragOver={e=>{if(e.dataTransfer.types.includes("application/x-aexus-study-tab"))e.preventDefault();}}
      onDrop={e=>{const id=e.dataTransfer.getData("application/x-aexus-study-tab");if(id && id!==d.id){e.preventDefault();action(()=>moveTabs(orderedTabs(tabs.map(item=>item.id),id,{before:d.id})));}}}
      data-tab-document={d.id} aria-selected={doc?.id===d.id} onClick={() => activate(d.id)} title={d.title}><FileText size={13}/><span>{d.title}</span></button>
    {doc?.id===d.id && <button aria-label={t("关闭标签","Close tab")+" "+d.title} onClick={() => closeDoc(d.id)}><X size={12}/></button>}
  </div>)}</div>;
  const docExtras = <>{doc && doc.format!=="media" && <StudyPageJump key={doc.id} document={doc} studyID={study.id} onOpen={closeMenu} onNavigate={(documentId,pageIndex)=>setManualPulse({documentId,pageIndex,nonce:++seq.current})}/>}<Control label={referenceID?t("关闭双文对照","Close comparison"):t("开启双文对照","Compare documents")} active={!!referenceID} onClick={()=>action(toggleComparison)}><PanelRight size={14}/></Control>{trigger("documents",t("切换文档","Switch document"),<ChevronsUpDown size={14}/>)}{trigger("attach",t("关联文档","Attach document"),<Plus size={16}/>)}</>;
  const layoutChoice = trigger("layout",t("分栏布局","Split layout"),<PanelRight size={15}/>);
  const mapStyle: CSSProperties = {display:hasMap ? undefined : "none", order:mapFirst?0:2};
  const docStyle: CSSProperties = {display:hasDoc ? undefined : "none", order:mapFirst?2:0};
  const minPane = "min(220px, calc((100% - "+dividerThickness+"px) / 2))";
  const gridTrack = "minmax("+minPane+", "+ratio+"fr) "+dividerThickness+"px minmax("+minPane+", "+(1-ratio)+"fr)";
  const exportOptions = () => ([
    ["pdf","带批注 PDF (.pdf)","Annotated PDF (.pdf)"],["md","Markdown 笔记 (.md)","Markdown notes (.md)"],
    ["opml","OPML 大纲 (.opml)","OPML outline (.opml)"],["apkg","Anki 闪卡包 (.apkg)","Anki deck (.apkg)"],
    ["png","脑图高清长图 (.png)","Full mind map (.png)"],["svg","脑图矢量图 (.svg)","Vector mind map (.svg)"],
    ["xmind","XMind 工作簿 (.xmind)","XMind workbook (.xmind)"],["opkg","开放学习集包 (.opkg)","Study package (.opkg)"],
  ] as const).map(([format,zh,en])=>pick(t(zh,en),()=>exportStudy(format)));
  return <section className="study-shell" data-study-set-id={study.id} data-research-enabled={research}>
    {platform === "macos" && <div className="study-title-rail" data-tauri-drag-region/>}
    {immersive && <button className="study-exit-immersive" onClick={()=>action(()=>setSetting("reader.immersive","false"))}>{t("退出沉浸阅读","Exit immersive reading")}</button>}
    <div className="study-toolbar" style={immersive?{display:"none"}:undefined} role="toolbar" aria-label={t("学习集工具","Study tools")}>
      <Control label={t("导航","Navigator")} active={nav} onClick={() => showNav(!nav)}><PanelLeft/></Control>
      <Control label={t("文库","Library")} onClick={() => action(() => routeAway({kind:"library",section:"documents"}))}><Home/></Control>
      <Control label={t("撤销","Undo")} onClick={() => action(() => mind.current?.undo())}><Undo2/></Control>
      <Control label={t("重做","Redo")} onClick={() => action(() => mind.current?.redo())}><Redo2/></Control><i/>
      <Control label={t("显示文档","Show document")} active={hasDoc} onClick={() => action(() => setMode(hasDoc ? (view === "splitDocAndOutline" ? "outlineOnly":"mindMapOnly") : (view === "outlineOnly" ? "splitDocAndOutline":"splitDocAndMindMap")))}>{t("文档","Doc")}</Control>
      <Control label={t("显示脑图","Show mind map")} active={hasMap} onClick={() => action(() => setMode(hasMap ? "docOnly":"splitDocAndMindMap"))}>{t("脑图","Map")}</Control>
      {trigger("link",t("双向联动","Source linking"),<Link2/>,link !== "none" ? "is-active":"")}
      <i/>{trigger("auto",t("摘录选项","Excerpt options"),<Target/>)}
      {toolsForReader.filter(([id]) => allowedTools.includes(id)).map(([id,Icon,zh,en]) =>
        <Control key={id} label={t(zh,en)} active={currentTool===id} readerTool disabled={!doc} onClick={() => { setTool(id); if (!hasDoc) action(() => setMode("splitDocAndMindMap")); }}><Icon/></Control>)}
      {trigger("study",study.title,<><b>{study.title}</b><ChevronDown size={12}/></>,"study-name")}
      <i/><Control label={t("切换大纲","Toggle outline")} active={view==="outlineOnly" || view==="splitDocAndOutline"} onClick={() => action(() => setMode(view==="outlineOnly" ? "mindMapOnly" : view==="splitDocAndOutline" ? "splitDocAndMindMap" : view==="mindMapOnly" ? "outlineOnly" : "splitDocAndOutline"))}><List/></Control>
      <div className="study-space" data-tauri-drag-region/>
      <Control label={t("卡片","Cards")} active={cards} onClick={() => { setCardRequest(undefined); setCardTarget(selected ?? undefined); showCards(!cards); }}>{t("卡片","Cards")}</Control>
      <Control label={t("复习","Review")} onClick={() => action(() => routeAway({kind:"review",studySetId:study.id}))}>{t("复习","Review")}</Control>
      <Control label={t("研究资料","Research resources")} active={research} onClick={() => showResearch(!research)}><BookMarked/></Control>
      {layoutChoice}
      <Control label={t("搜索","Search")} onClick={() => setShowOmniSearch(true)}><Search/></Control>
      {trigger("more",t("更多","More"),<MoreHorizontal/>)}
    </div>
    <div className="study-body">
      {!immersive && nav && <aside className="study-side"><header><strong>{t("学习集导航","Study navigator")}</strong><button title={t("关闭","Close")} onClick={()=>showNav(false)}><X size={15}/></button></header>
        <div className="study-segments">{(["documents","excerpts"] as const).map(k=><button key={k} aria-pressed={k===sideTab} onClick={()=>setSideTab(k)}>{k==="documents"?t("文档","Documents"):t("摘录","Excerpts")}</button>)}</div>
        {sideTab==="documents" ? <>{linkedDocs.map(d=><button className="study-option" key={d.id} onClick={()=>activate(d.id)}><FileText size={15}/><span>{d.title}</span></button>)}{trigger("attach",t("关联文档","Attach document"),<><Plus size={14}/>{t("关联文档","Attach document")}</>)}</> : listExcerpts("")}
      </aside>}
      <div className="study-stage" ref={stage} data-study-mode={view} style={horizontal?{gridTemplateColumns:hasDoc && hasMap ? gridTrack : "minmax(0,1fr)",gridTemplateRows:"minmax(0,1fr)"}:{gridTemplateRows:hasDoc && hasMap ? gridTrack : "minmax(0,1fr)",gridTemplateColumns:"minmax(0,1fr)"}}>
        <div className="study-map" style={mapStyle}>
          <MindMapWorkspace ref={mind} studySetId={study.id} onPickExcerpt={() => openMenu("excerpts",document.activeElement instanceof HTMLElement ? document.activeElement : null)} onSwapPanes={swap} onJumpSource={onJump} onSelectionChange={onSelected}/>
        </div>
        {hasDoc && hasMap && <div role="separator" tabIndex={0} aria-label={t("调整分栏比例","Resize split")} aria-orientation={horizontal?"vertical":"horizontal"} aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(ratio*100)} className={"study-splitter "+(horizontal?"vertical":"horizontal")} style={{order:1}}
          onPointerDown={e => { if (e.button!==0) return; e.currentTarget.setPointerCapture(e.pointerId); drag.current={id:e.pointerId,ratio,initial:ratio}; e.preventDefault(); }}
          onPointerMove={e => { if (drag.current?.id!==e.pointerId || !stage.current) return; const rect=stage.current.getBoundingClientRect(); const length=(horizontal?rect.width:rect.height)-dividerThickness; if(length<=0)return; const position=(horizontal?e.clientX-rect.left:e.clientY-rect.top)-dividerThickness/2; const v=boundRatio(position/length,true); drag.current.ratio=v; setRatio(v); }}
          onPointerUp={e => { if (drag.current?.id!==e.pointerId) return; const v=drag.current.ratio; drag.current=null; saveRatio(v); }}
          onLostPointerCapture={() => { if (drag.current) { setRatio(drag.current.initial); drag.current=null; } }}
          onKeyDown={e => { const keys = horizontal ? ["ArrowLeft","ArrowRight"] : ["ArrowUp","ArrowDown"]; if (!keys.includes(e.key)) return; e.preventDefault(); saveRatio(boundRatio(ratio+(e.key===keys[0]?-.02:.02),false)); }}
          onDoubleClick={() => saveRatio(.5)}
        />}
        <div className="study-doc" style={docStyle}>
          {doc ? <StudyComparison study={study} documents={linkedDocs} primary={doc} referenceID={referenceID} onReferenceChange={selectReference}
            tool={currentTool} color={color} committedExcerpts={committedExcerpts} onToolChange={setTool} onSelectColor={setColor}
            onExcerptChanged={async()=>{await Promise.all([loadExcerpts(),refreshLibrary(),mind.current?.reload()]);}}
            onDocumentUpdated={()=>{void refreshLibrary().catch(report);}}>
            <DocumentReaderPane key={doc.id} document={doc} studySetId={study.id} committedExcerpts={committedExcerpts} toolMode={currentTool} onToolChange={setTool} immersive={immersive} activeColorIndex={color}
            autoAddToMindMap={autoAdd} beforeCreateExcerpt={async () => !mind.current && !autoAdd || await flush()}
            getFocusedTopicId={()=>mind.current?.selection()?.topicId??null}
             getInsertionTarget={() => {const target=mind.current?.selection(); return {sheetIndex:target?.sheetIndex ?? sheetIndex, topicId:asChild ? target?.topicId ?? null : null};}}
            targetParentTopicId={asChild ? selected : null} sheetIndex={sheetIndex}
            headerCenter={docTabs} headerRightExtra={docExtras} onSelectColor={setColor}
            jumpRequest={jump?.documentId===doc.id ? jump : null}
            onFocusTopic={id => { if (link === "docToMap" || link === "both") { focusFromDoc(id); if (!hasMap) { setView("splitDocAndMindMap"); void persist({viewMode:"splitDocAndMindMap"}).catch(report); } } }}
            onExcerptCreated={(ex,node) => action(async () => { await loadExcerpts(); if (node || ex.linkedNodeID) await mind.current?.reload(node ?? ex.linkedNodeID ?? undefined); })}
            onExcerptChanged={() => action(async () => { await Promise.all([loadExcerpts(),refreshLibrary(),mind.current?.reload()]); })}
            onDocumentUpdated={() => { void refreshLibrary().catch(report); }}/>
          </StudyComparison> : <><div className="study-docbar">{docTabs}{docExtras}</div><div className="study-empty"><FileText size={28}/><strong>{t("没有打开的文档","No open document")}</strong>{linkedDocs.length?trigger("documents",t("打开文档","Open document"),t("打开文档","Open document")):trigger("attach",t("关联文档","Attach document"),t("关联文档","Attach document"))}</div></>}
        </div>
      </div>
      {!immersive && research && <StudyResearchDrawer study={study} documents={documents} excerpts={excerpts} activeDocumentId={doc?.id ?? null} onJump={goTo} focusedTitle={topicTitle} request={researchRequest} onClose={()=>{showResearch(false);setResearchRequest(null);}}/>}
      {!immersive && cards && <StudyCards studyId={study.id} colorRevision={colorCommit.revision} requestId={cardRequest} target={cardTarget} close={()=>showCards(false)} goTo={goTo} flush={flush}/>}
    </div>
    {exportPanel==="pdf" && <DocumentPdfExport documents={linkedDocs} activeDocumentId={doc?.id ?? null} studySetId={study.id} onClose={()=>setExportPanel(null)}/>}
    {exportPanel==="package" && <LibraryPackageExport owner={{kind:"study",id:study.id,title:study.title}} onClose={()=>setExportPanel(null)}/>}
    {themeOpen && <ThemePopover anchor="right" onClose={()=>setThemeOpen(false)} reading={{
      documentId:doc?.id, colorIndex:color, continuousPdfSpread:true, markdownPaging:true,
      onColor:async index=>{
        setColor(index);
        const owner=mind.current;
        if (!owner) {
          if (selected) throw new Error(t("学习集脑图尚未就绪","The study workbook is not ready"));
          return;
        }
        if (!owner.inspect().selectedNodeIDs.length) return;
        const previousRead=colorCommit.lastRead.current;
        await owner.colorSelectedStudyTopics(index);
        const read=colorCommit.lastRead.current;
        if(read && read!==previousRead && !await read && mind.current===owner)
          throw new Error(t("颜色已保存，未能刷新摘录","The color was saved but excerpts could not be refreshed"));
      },
      onMapLayout:async style=>{
        const owner=mind.current;
        if (!owner)
          throw new Error(t("学习集脑图尚未就绪","The study workbook is not ready"));
        await owner.setStudyGraphLayout(style);
      },
      onSplit:setSplit, onStudyOption:(key,enabled)=>persist({[key]:enabled})
    }}/>}
    {menu && <Popup anchor={menu.anchor} trigger={menu.trigger} label={t("学习集选项","Study options")} close={closeMenu}>
      {menu.kind==="sources" && <><strong>{t("选择原文位置","Choose a source")}</strong>{sourceChoices.map((src,index) => <button className="study-option" key={index} onClick={()=>{goTo(src.doc,src.page,src.ex);closeMenu();}}><span>{documents.find(d=>d.id===src.doc)?.title ?? src.doc} · p.{src.page+1}<br/><small>{excerpts.find(e=>e.id===src.ex)?.text}</small></span></button>)}</>}
      {menu.kind==="link" && ([["both","双向联动","Bidirectional"],["docToMap","文档 → 脑图","Document → map"],["mapToDoc","脑图 → 文档","Map → document"],["none","关闭联动","Off"]] as const).map(([id,zh,en])=>pick(t(zh,en),()=>{setLink(id);closeMenu();},link===id))}
      {menu.kind==="auto" && <>{pick(t("摘录自动加入脑图","Add excerpts to the map"),()=>persist(current=>({autoAddToMindMap:!current.autoAddToMindMap})),autoAdd)}
        {pick(t("插入为选中节点的子主题","Insert under selected topic"),()=>persist(current=>({autoInsertAsChild:!current.autoInsertAsChild})),asChild)}</>}
      {menu.kind==="layout" && <>{orientations.map(([o,zh,en])=>pick(t(zh,en),()=>setSplit(o),orientation===o))}<hr/>{modes.map(([m,zh,en])=>pick(t(zh,en),()=>setMode(m),view===m))}<hr/>{exportOptions()}</>}
      {menu.kind==="documents" && <>{searchInput}{listDocs(linkedDocs)}</>}
      {menu.kind==="attach" && <>{searchInput}{listDocs(documents.filter(d=>!d.isTrashed&&!study.documentIDs.includes(d.id)),true)}</>}
      {menu.kind==="excerpts" && <>{searchInput}{listExcerpts(query)}</>}
      {menu.kind==="study" && <><form onSubmit={e=>{e.preventDefault();action(async()=>{ if(title.trim()) { await persist({title:title.trim()});closeMenu(); } });}}>
        <label>{t("学习集名称","Study set name")}<input autoFocus value={title} onChange={e=>setTitle(e.target.value)}/></label>
        <button disabled={!title.trim() || title.trim()===study.title}>{t("保存","Save")}</button></form>
        {pick(t("学习集库","Study sets"),()=>routeAway({kind:"library",section:"studySets"}))}
        {pick(t("关联文档","Attach document"),()=>setMenu({...menu,kind:"attach"}))}</>}
      {menu.kind==="more" && <>
        {doc && pick(t("沉浸阅读","Immersive reading"),()=>{closeMenu();return setSetting("reader.immersive","true");})}
        {doc && pick(referenceID?t("关闭双文对照","Close comparison"):t("开启双文对照","Compare documents"),toggleComparison,!!referenceID)}
        {pick(t("显示文档标签页","Show document tabs"),()=>{setShowTabs(!showTabs);closeMenu();},showTabs)}
        {pick(t("外观","Appearance"),()=>{closeMenu();setThemeOpen(true);})}
        {pick(t("研究资料","Research resources"),()=>{closeMenu();showResearch(!research);},research)}
        {pick(t("笔盒","Pen toolbox"),()=>{closeMenu();window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:{surface:"reader-pen-box",isPresented:true,studySetID:study.id,documentID:doc?.id}}));})}
        {pick(t("历史版本","Version history"),()=>routeAway({kind:"library",section:"versions"}))}
        {pick(t("关联文档","Attach documents"),()=>setMenu({...menu,kind:"attach"}))}
        {pick(t("分栏布局","Split layout"),()=>setMenu({...menu,kind:"layout"}))}
        {pick(t("摘录列表","Excerpts"),()=>{setQuery("");setMenu({...menu,kind:"excerpts"});})}
        {pick(t("保存版本","Save version"),async()=>{ if(await flush()){await api.saveVersion(study.id,t("学习集工作区","Study workspace"));closeMenu();showToast(t("版本已保存","Version saved"));} })}
        {pick(t("键盘快捷键","Keyboard shortcuts"),()=>{closeMenu();setShowShortcuts(true);})}
        <hr/>{exportOptions()}</>}
    </Popup>}
  </section>;
}
