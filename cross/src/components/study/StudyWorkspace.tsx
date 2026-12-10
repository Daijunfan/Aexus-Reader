import { StudyDocumentList } from "./StudyDocumentList";
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { saveStudyAs } from "../../api/studyExport";
import { BookMarked, Check, FileText, Home, List, MoreHorizontal, PanelRight, Plus, Search, X } from "lucide-react";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { DocumentTabPreview, StudyDocumentStrip } from "./StudyDocumentStrip";
import { StudyPageJump } from "./StudyPageJump";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { finishPresentation } from "../../store/presentationAck";
import { dispatchLiveCommand, useLiveCommands } from "../../store/liveCommands";
import { guardLiveDeparture } from "../../store/liveReaderActions";
import { hasInputFocus } from "../../store/desktopCommands";
import { useAexusStore, useAexusFields } from "../../store/useAexusStore";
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

import { chooseStudyReference, StudyComparison } from "./StudyComparison";
import { reloadPersistedLayout } from "./studyLayoutReload";
import { orderedTabs, useStudyControls } from "./studyLiveControls";
import { useStudyQuickActions, type StudyQuickActionReceipt } from "./studyQuickActions";
import { useStudyReaderToc } from "./studyReaderToc";
import { useStudyCardTitleEditing } from "./studyCardTitleEditing";
import { useReaderOrganizer } from "../reader/useReaderOrganizer";
import { useStudyExcerptPicker } from "./useStudyExcerptPicker";
import { StudyExcerptPicker } from "./StudyExcerptPicker";
import { useRecordedStudyHost } from "./useRecordedStudyHost";
import { useReaderResearchCommand } from "../reader/readerResearchCommand";
import { StudyCards } from "./StudyCards";
import { useStudyColorRevision } from "./useStudyColorRevision";
import { Control, modes, orientations, Popup, toolsForReader, updateStudy } from "./StudyControls";
import { StudyReaderGlyph } from "./StudyReaderGlyph";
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
  const route = useAexusStore(state => state.route);
  const { documents, settings, setSetting, setRoute, refreshLibrary, platform, setShowOmniSearch, showToast, setShowShortcuts, theme } = useAexusFields("documents", "settings", "setSetting", "setRoute", "refreshLibrary", "platform", "setShowOmniSearch", "showToast", "setShowShortcuts", "theme");
  const mind = useRef<MindMapWorkspaceHandle>(null);
  const moreTrigger=useRef<HTMLButtonElement>(null);
  const [historyState,setHistoryState]=useState({canUndo:false,canRedo:false});
  const onHistoryChanged=useCallback((canUndo:boolean,canRedo:boolean)=>setHistoryState({canUndo,canRedo}),[]);
  const stage = useRef<HTMLDivElement>(null);
  const importReaderToc=useStudyReaderToc(study.id,stage,mind);
  const beginCardTitleEdit=useStudyCardTitleEditing(study.id,stage,mind);
  const drag = useRef<{ id: number; ratio: number; initial: number } | null>(null);
  const seq = useRef(0);
  const locatingFromDoc = useRef(false);
  const selectingSourceNode = useRef(false);
  const [deferred,setDeferred] = useState<UIRequest|null>(null);
  const libraryDocs = useMemo(() => new Map(documents.filter(d => !d.isTrashed).map(d => [d.id,d])), [documents]);
  const linkedDocs = useMemo(() => study.documentIDs.map(id => libraryDocs.get(id)).filter((d): d is AexusDocument => !!d), [study.documentIDs, libraryDocs]);
  const validDocument = (id: string | null | undefined) => id != null && libraryDocs.has(id);
  const [docId, setDocId] = useState(() => [initialDocId, study.activeDocumentID, linkedDocs[0]?.id].find((id): id is string => typeof id === "string" && validDocument(id)) ?? "");
  const [hidden, setHidden] = useState<string[]>([]);
  const [referenceID, setReferenceID] = useState<string|null>(null);
  const doc = libraryDocs.get(docId);
  const tabs = (doc && !linkedDocs.some(d => d.id === doc.id) ? [...linkedDocs, doc] : linkedDocs).filter(d => !hidden.includes(d.id));
  const [manualPulse,setManualPulse]=useState<Jump|null>(null);
  const [pageJump,setPageJump]=useState<{anchor:DOMRect|null;trigger:HTMLElement|null}|null>(null);
  const [navigatorRequest,setNavigatorRequest]=useState<{documentID:string;isPresented:boolean}|null>(null);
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
  const [minimumMapWidth, setMinimumMapWidth] = useState(0);
  const [hasSelectedTopic, setHasSelectedTopic] = useState(false);
  const [selected, setSelected] = useState<string | null>(null);
  const [sheetIndex, setSheetIndex] = useState(0);
  const [nav, showNav] = useState(settings["reader.library-visible"] === "true");
  const immersive = settings["reader.immersive"] === "true" && !!doc;
  const [researchRequest,setResearchRequest] = useState<{id:string;text:string}|null>(null);
  const [research, showResearch] = useState(settings["reader.inspector-visible"] === "true");
  const hasDoc = immersive || (view !== "mindMapOnly" && view !== "outlineOnly");
  const organizer = useReaderOrganizer({host:stage, source:doc, tabs, study:study.id, available:hasDoc && !immersive});
  const applyRecordedStudy = useCallback((receipt: StudySet) => {
    const id = receipt.activeDocumentID ?? "";
    setDocId(id);
    if (id) setHidden(ids => ids.filter(item => item !== id));
    setReferenceID(old => old === id || old && !receipt.documentIDs.includes(old) ? null : old);
    setJump(null); setManualPulse(null);
    setOrientation(receipt.splitOrientation); setRatio(receipt.splitRatio);
    setView(receipt.viewMode === "reviewMode" ? "splitDocAndMindMap" : receipt.viewMode);
  }, []);
  const { captureRecordedStudyHost, noteIntent, beginPending, studyChangePending } = useRecordedStudyHost(study.id, stage, drag, applyRecordedStudy);
  useLayoutEffect(() => { noteIntent(); }, [noteIntent, organizer.expanded, immersive]);
  async function trackIntent<T,>(work: () => Promise<T>): Promise<T> {
    const finish = beginPending();
    try { return await work(); } finally { finish(); }
  }
  const setImmersive = (on: boolean) => trackIntent(() => setSetting("reader.immersive", String(on)));
  useReaderResearchCommand({studySetID:study.id,documentID:doc?.id??null,
    getHost:()=>organizer.expanded?null:stage.current?.closest<HTMLElement>(".study-shell")??null,onEnabled:()=>showResearch(true)});
  const showTabs = organizer.expanded || (settings["reader.shows-tabs"] ?? settings["reader.shows_tabs"]) !== "false";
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
  const excerptIntent = useRef(0);
  const picker = useStudyExcerptPicker(study.id, stage);
  const { excerpts, exError, exLoading, loadExcerpts, excerptFilter } = picker;
  const [sideTab, setSideTab] = useState<"documents" | "excerpts">("documents");
  const horizontal = orientation.startsWith("left");
  const mapFirst = orientation === "leftMapRightDoc" || orientation === "topMapBottomDoc";
  const hasMap = !immersive && !organizer.expanded && view !== "docOnly";

  const report = (error: unknown) => showToast(String(error));
  const ownsStudy = (documentID?:string) => {
    const route=useAexusStore.getState().route, host=stage.current;
    if (!host?.isConnected || route.kind!=="study" || route.studySetId!==study.id) return false;
    return !documentID || host.querySelector<HTMLElement>('.study-doc .ar-reader[data-reader-role="primary"]')?.dataset.readerDocumentId===documentID;
  };
  const closeMenu = useCallback(() => setMenu(null), []);
  const openMenu = (kind: Menu, element?: HTMLElement | null) => {
    const anchor = element?.getBoundingClientRect() ?? null;
    setMenu(prev => prev?.kind === kind && prev.trigger===element ? null : {kind, anchor,trigger:element});
    setQuery("");
    if (kind === "study") setTitle(study.title);
  };
  const committedExcerpts=useMemo(()=>new Map(excerpts.map(row=>[row.id,row])),[excerpts]);
  const readColors=useCallback(()=>loadExcerpts(true),[loadExcerpts]);
  const colorCommit=useStudyColorRevision(study.id,readColors);
  useLayoutEffect(() => {
    if (route.kind !== "study" || route.studySetId !== study.id || !initialDocId || !validDocument(initialDocId)) return;
    activate(initialDocId, false);
    if (initialPage !== undefined) setJump({ documentId: initialDocId, pageIndex: initialPage, nonce: ++seq.current });
  }, [route, initialDocId, initialPage]);

  const persist = async (patch: Partial<StudySet> | ((current: StudySet) => Partial<StudySet>)) => trackIntent(async () => {
    await updateStudy(study.id, typeof patch === "function" ? patch : () => patch);
    await refreshLibrary();
  });
  const flush = async () => {
    const ok = mind.current ? await mind.current.flush() : await studySession(study.id).flush();
    if (!ok) showToast(t("请先处理脑图中未保存的更改", "Resolve the unsaved map changes first"));
    return ok;
  };
  const routeAway = async (destination: Parameters<typeof setRoute>[0]) => {
    try { if (await flush()) setRoute(destination); } catch (err) { report(err); }
  };
  const activate = (id: string, saveChoice = true) => {
    excerptIntent.current++;
    noteIntent();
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
    noteIntent(); setReferenceID(id);
  };
  const comparisonMode=view==="outlineOnly"?"splitDocAndOutline":view==="mindMapOnly" || view==="reviewMode"?"splitDocAndMindMap":view;
  const toggleComparison=async(ownsAction:()=>boolean=()=>true)=>{
    if(!ownsAction())return undefined;
    closeMenu();
    if (referenceID) { selectReference(null);return null; }
    const ref=doc && study.documentIDs.includes(doc.id) ? chooseStudyReference(study,linkedDocs,doc.id) : null;
    if (!ref) throw new Error(t("请先关联另一篇文档以开启双文对照","Attach a second document to compare"));
    if (comparisonMode!==view && !(await setMode(comparisonMode,ownsAction)))return undefined;
    if(!ownsAction())return undefined;
    const latest=useAexusStore.getState();
    if(!latest.studySets.some(item=>item.id===study.id && !item.isTrashed && item.documentIDs.includes(ref.id)) ||
        !latest.documents.some(item=>item.id===ref.id && !item.isTrashed))throw new Error(t("对照文档已不可用","The reference document is no longer available"));
    selectReference(ref.id);
    return ref.id;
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
    if (!validDocument(id)) { showToast(t("原文已移除", "The source document is unavailable")); return; }
    if (organizer.expanded) organizer.close();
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
  const onSelected = (id: string | null, topic: Topic | null, origin?: "recorded" | "projection") => {
    setSelected(id);
    setTopicTitle(topic?.title ?? "");
    setSheetIndex(mind.current?.selection().sheetIndex ?? 0);
    if (origin === "recorded" || origin === "projection") return;
    if (!locatingFromDoc.current && (link === "both" || link === "mapToDoc") && hasDoc && topic && id) {
      const src = sourcesFor(id,topic)[0];
      if (src) goTo(src.doc,src.page,src.ex);
    }
  };
  const setMode = async (mode: StudyViewMode, ownsAction:()=>boolean=()=>true, split?:Pick<StudySet,"splitOrientation"|"splitRatio">) => trackIntent(async () => {
    if (organizer.expanded || !ownsAction()) return false;
    closeMenu();
    if (mode === "reviewMode") return routeAway({kind:"review",studySetId:study.id});
    if (!(await flush()) || !ownsAction()) return false;
    const outline = mode === "outlineOnly" || mode === "splitDocAndOutline";
    if (mode !== "docOnly") {
      const editor=mind.current;
      if(!editor)throw new Error(t("学习集脑图尚未就绪","The study workbook is not ready"));
      await editor.setMode(outline ? "outline" : "map");
      if (!ownsAction()) return false;
    }
    setView(mode);
    if(split){setOrientation(split.splitOrientation);setRatio(split.splitRatio);}
    await persist(()=>{
      if(!ownsAction())throw new Error("The study layout action expired before it could be saved");
      return {viewMode:mode,...split};
    });
    return ownsAction();
  });
  const quickState:StudyQuickActionReceipt={studySetID:study.id,workspaceMode:view,splitOrientation:orientation,splitRatio:ratio,referenceDocumentID:referenceID};
  useStudyQuickActions({
    stage,state:quickState,primaryDocumentID:doc?.id??null,
    hasPendingEdit:()=>organizer.expanded || !!drag.current || selectingSourceNode.current || locatingFromDoc.current || (menu?.kind==="study" && title!==study.title),
    apply:async(action,ensureOwner)=>{
      const ownsAction=()=>{ensureOwner();return true;};
      if(action==="biDocCompare"){
        const next=await toggleComparison(ownsAction);
        if(next===undefined)throw new Error("The comparison action was not applied");
        return {...quickState,workspaceMode:referenceID ? view : comparisonMode,referenceDocumentID:next};
      }
      const mode=action==="splitDocMap"?"splitDocAndMindMap":"splitDocAndOutline";
      const split=action==="splitDocMap"?{splitOrientation:"leftMapRightDoc" as const,splitRatio:.54}:undefined;
      if(!(await setMode(mode,ownsAction,split)))throw new Error("The study layout was not applied");
      return {...quickState,...split,workspaceMode:mode};
    },
  });
  const toggleResearch = async () => {
    const next=immersive || !research;
    closeMenu();
    if (immersive) await setImmersive(false);
    if (ownsStudy()) showResearch(next);
  };
  const toggleRecallMask = async () => {
    const enabled=useAexusStore.getState().settings["excerpt.recall-mask"]!=="true";
    await setSetting("excerpt.recall-mask",String(enabled));
    showToast(enabled ? t("已开启荧光笔遮挡回忆模式","Recall mask enabled") : t("已关闭荧光笔遮挡回忆模式","Recall mask disabled"));
  };
  const requestNavigator = async () => {
    if (!doc) return;
    const reader=stage.current?.querySelector<HTMLElement>('.study-doc .ar-reader[data-reader-role="primary"]');
    const isPresented=immersive || !hasDoc || reader?.dataset.navigatorEnabled!=="true";
    if (immersive) await setImmersive(false);
    if ((view==="outlineOnly" || view==="mindMapOnly") &&
      !await setMode(view==="outlineOnly"?"splitDocAndOutline":"splitDocAndMindMap")) return;
    if (ownsStudy(doc.id)) setNavigatorRequest({documentID:doc.id,isPresented});
  };
  useEffect(()=>{
    if (!navigatorRequest) return;
    if (navigatorRequest.documentID!==doc?.id || immersive || !hasDoc) {setNavigatorRequest(null);return;}
    let frame:number;
    const present=()=>{
      if (!ownsStudy(navigatorRequest.documentID)) {setNavigatorRequest(null);return;}
      const reader=stage.current?.querySelector<HTMLElement>('.study-doc .ar-reader[data-reader-role="primary"]');
      if (!reader?.offsetWidth || !reader.offsetHeight) {frame=requestAnimationFrame(present);return;}
      window.dispatchEvent(new CustomEvent("aexus-reader-navigator",{detail:navigatorRequest}));
      setNavigatorRequest(null);
    };
    frame=requestAnimationFrame(present);
    return ()=>cancelAnimationFrame(frame);
  },[navigatorRequest,doc?.id,immersive,hasDoc,study.id]);
  useEffect(() => {
    if (study.viewMode === "outlineOnly" || study.viewMode === "splitDocAndOutline") void mind.current?.setMode("outline").catch(report);
  }, []);
  const setSplit = async (o: SplitOrientation) => {
    if (organizer.expanded) return;
    noteIntent();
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
    await saveStudyAs(study,format,theme);
  };
  const attachDocument = async (id: string) => {
    await persist(current => ({ documentIDs: [...new Set([...current.documentIDs, id])], activeDocumentID:id }));
    activate(id, false); closeMenu();
  };
  const focusFromDoc = (id: string) => {
    const previous=locatingFromDoc.current;
    locatingFromDoc.current=true;
    try { mind.current?.selectTopic(id); }
    finally { locatingFromDoc.current=previous; }
  };
  useLiveCommands(req=>{
    if (req.command!=="study.select-source-node") return;
    return (async()=>{
      const nodeID=req.nodeID, ownerStage=stage.current, ownerRoute=useAexusStore.getState().route;
      const map=ownerStage?.querySelector<HTMLElement>(".study-map .mm-workspace");
      if (req.studySetID!==study.id || !nodeID?.trim() || nodeID!==req.args.nodeID || Object.keys(req.args).length!==1 ||
          req.documentID!=null || req.folderID!=null) throw new Error("Source selection requires this study and one canonical node ID");
      const ensureOwner=()=>{
        const state=useAexusStore.getState();
        if (req.signal?.aborted || state.route!==ownerRoute || ownerRoute.kind!=="study" || ownerRoute.studySetId!==study.id ||
            !state.studySets.some(item=>item.id===study.id && !item.isTrashed) || !ownerStage?.isConnected || stage.current!==ownerStage ||
            !map?.isConnected || ownerStage.querySelector(".study-map .mm-workspace")!==map || !map.offsetWidth || !map.offsetHeight)
          throw new Error("Source selection expired or the study changed");
      };
      ensureOwner();guardLiveDeparture(req,ownerRoute);
      if (selectingSourceNode.current || locatingFromDoc.current) throw new Error("A source node selection is already in progress");
      selectingSourceNode.current=true;
      const previous=locatingFromDoc.current;
      try {
        const source=await dispatchLiveCommand({...req,command:"mind.source-locations"});
        ensureOwner();guardLiveDeparture(req,ownerRoute);
        if (source.studySetID!==study.id || source.nodeID!==nodeID) throw new Error("The canonical source node is no longer available");
        // Keep ordinary mind.select linkage intact; explicit source navigation owns the reader jump.
        locatingFromDoc.current=true;
        const result=await dispatchLiveCommand({...req,command:"mind.select"});
        ensureOwner();
        if (result.studySetID!==study.id || !Array.isArray(result.selectedNodeIDs) || result.selectedNodeIDs.length!==1 ||
            result.selectedNodeIDs[0]!==nodeID || result.focusedNodeID!==nodeID) throw new Error("The source node was not selected");
        return {...result,nodeID};
      } finally {
        locatingFromDoc.current=previous;
        selectingSourceNode.current=false;
      }
    })();
  });
  const navigateFromDoc = async (documentID:string,id:string,edit=false,ownsSelection?:()=>boolean) => {
    const ownsReader=()=>(ownsSelection?.()??true) && ownsStudy() && Array.from(stage.current?.querySelectorAll<HTMLElement>(".study-doc .ar-reader")??[])
      .some(reader=>reader.dataset.readerDocumentId===documentID && reader.getClientRects().length>0);
    if (!ownsReader()) return;
    if (immersive) {
      await setImmersive(false);
      if (!ownsReader()) return;
    }
    if (view==="docOnly" && !await setMode("splitDocAndMindMap",ownsReader)) return;
    if (!ownsReader()) return;
    if (!mind.current) throw new Error(t("学习集脑图尚未就绪","The study workbook is not ready"));
    focusFromDoc(id);
    if (edit) window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:{surface:"card-editor",studySetID:study.id,nodeID:id,isPresented:true}}));
  };
  const readerMapBindings = {
    onImportTOC:importReaderToc,autoAddToMindMap:autoAdd,
    beforeCreateExcerpt:async()=>!mind.current && !autoAdd || await flush(),
    getFocusedTopicId:()=>mind.current?.selection()?.topicId??null,
    getInsertionTarget:()=>{const target=mind.current?.selection();return {sheetIndex:target?.sheetIndex??sheetIndex,topicId:asChild?target?.topicId??null:null};},
    targetParentTopicId:asChild?selected:null,sheetIndex,
  };
  const refreshReaderExcerpts = async () => {
    const [,,reloaded]=await Promise.all([loadExcerpts(),refreshLibrary(),mind.current?.reload()]);
    if (reloaded===false) throw new Error(t("未能刷新学习集脑图","The study workbook could not be refreshed"));
  };
  function captureExcerptIntent() {
    const request = ++excerptIntent.current, host = stage.current;
    const graph = host?.querySelector(".study-map .mm-workspace");
    return () => request===excerptIntent.current && picker.ownsPicker() && !!host?.isConnected &&
      host===stage.current && !!graph?.isConnected && host.querySelector(".study-map .mm-workspace")===graph;
  }
  async function revealExcerptMap(owns:()=>boolean) {
    if (!owns() || organizer.expanded) return false;
    if (immersive) await setImmersive(false);
    if (!owns() || view==="docOnly" && !await setMode("splitDocAndMindMap",owns)) return false;
    return owns();
  }
  const selectExcerpt = (ex: Excerpt) => {
    if (ex.studySetID!==study.id || !picker.ownsPicker()) return;
    closeMenu();
    goTo(ex.documentID,ex.pageIndex,ex.id);
    if (!validDocument(ex.documentID) || link==="none" || link==="mapToDoc") return;
    const owns = captureExcerptIntent();
    void revealExcerptMap(owns).then(visible => visible && mind.current?.revealExcerpt(ex,owns))
      .catch(reason => { if (owns()) report(reason); });
  };
  const action = (fn: () => void | Promise<unknown>) => { void Promise.resolve().then(fn).catch(report); };
  useStudyControls({
    reloadLayout:(req,allowMissing)=>trackIntent(async()=>{
      if (organizer.expanded) throw new Error("Close the page organizer before reloading the workspace");
      return reloadPersistedLayout(study.id,req,()=>stage.current,()=>mind.current,()=>drag.current!==null,next=>{
      setOrientation(next.splitOrientation);setRatio(next.splitRatio);setView(next.viewMode);
    },allowMissing,menu?.kind==="study" && title!==study.title);
    }),
    reloadExcerpts:loadExcerpts,
    prepareSource:(id,req)=>trackIntent(async()=>{
      if (organizer.expanded) throw new Error("Close the page organizer before navigating to a source");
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
      const revealedMode: StudyViewMode = view === "outlineOnly" ? "splitDocAndOutline" : "splitDocAndMindMap";
      if (id!==study.activeDocumentID || !hasDoc) {
        await persist(stored=>{
          ensureOwner();
          if (!stored.documentIDs.includes(id)) throw new Error("The study no longer contains this document");
          return {activeDocumentID:id,...(!hasDoc?{viewMode:revealedMode}:{})};
        });
      }
      ensureOwner();
      activate(id,false);
      if (!hasDoc) setView(revealedMode);
    }),
    mountedReader:id=>{
      const el=stage.current?.querySelector<HTMLElement>(".study-doc .ar-reader");
      return !!el?.querySelector<HTMLElement>('.ar-reader-scroll')?.offsetWidth && el.dataset.readerDocumentId===id && el.offsetWidth>0 && el.offsetHeight>0;
    },
    panels:{immersive,library:nav && !immersive,inspector:research && !immersive && !organizer.expanded},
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
      if (organizer.expanded) throw new Error("Close the page organizer before changing reader panels");
      if (key==="immersive") { await setImmersive(enabled);return; }
      if (enabled && immersive) await setImmersive(false);
      await setSetting(key==="library"?"reader.library-visible":"reader.inspector-visible",String(enabled));
      if(key==="library") { showNav(enabled); if(enabled)setSideTab("documents"); } else showResearch(enabled);
    },
    studyID:study.id, currentDoc:doc?.id ?? null,tabIDs:tabs.map(d=>d.id),showsTabs:showTabs,
    hasDocumentPane:hasDoc && !!doc && !organizer.expanded,autoAdd,linkMode:storedLink || "both",
    setAuto:enabled=>persist({autoAddToMindMap:enabled}),
    setLink:value=>setSetting("study.link-mode",value),setTabs:enabled=>setSetting("reader.shows-tabs",String(enabled)),
    browser:req=>runResearchBrowser({...req,studySetID:study.id,documentID:req.documentID ?? doc?.id},async()=>{
      if (immersive) await setImmersive(false);
      showResearch(true);
    }),
    reorder:moveTabs,openResearch:(id,text)=>{if(immersive) void setImmersive(false).catch(report);setResearchRequest({id,text});showResearch(true);},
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
      if (organizer.expanded && d.isPresented && ["reader-pen-box","mindmap-style","mindmap-filter"].includes(d.surface)) {
        event.stopImmediatePropagation(); if (d.id) respond(d.id,false,"Close the page organizer first"); return;
      }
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
      if (immersive) void setImmersive(false).catch(error => { if(d.id)respond(d.id,false,String(error));setDeferred(null); });
      noteIntent(); setView("splitDocAndMindMap");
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
      const state=useAexusStore.getState();
      if(organizer.expanded || event.defaultPrevented || event.repeat || event.isComposing || event.keyCode===229 || event.getModifierState("AltGraph") ||
        menu || themeOpen || exportPanel || pageJump || state.showOmniSearch || state.showShortcuts || !ownsStudy() ||
        hasInputFocus(el) || (el!==document.activeElement && hasInputFocus()) || el?.closest('dialog,[role="dialog"]'))return;
      const mod=platform==="macos" ? event.metaKey && !event.ctrlKey : event.ctrlKey && !event.metaKey;
      const shiftOnly=event.shiftKey && !event.altKey && !event.ctrlKey && !event.metaKey;
      const key=event.key.toLowerCase();
      const mapOwnsFocus=!!(el?.closest(".study-map") || document.activeElement?.closest(".study-map"));
      const consume=()=>{event.preventDefault();event.stopImmediatePropagation();};
      if(event.key==="Escape" && immersive && !event.shiftKey && !event.altKey && !event.ctrlKey && !event.metaKey) {
        consume();action(()=>setImmersive(false));return;
      }
      if(mod && !event.shiftKey && !event.altKey && (key==="0" || event.code==="Digit0")) {
        if (!immersive && view==="mindMapOnly") {
          if (mind.current?.fit()) {consume();showToast(t("已缩放适应全图","Fit the mind map to the workspace"));}
          return;
        }
        if (mapOwnsFocus || !doc) return;
        consume();action(requestNavigator);return;
      }
      if (!mapOwnsFocus && ((shiftOnly && (key==="s" || event.code==="KeyS")) ||
        (mod && event.shiftKey && !event.altKey && (key==="d" || event.code==="KeyD")))) {
        consume();action(toggleResearch);return;
      }
      if(doc && hasDoc && !immersive && doc.format!=="media" && mod && !event.shiftKey && !event.altKey && key==="g"){
        consume();
        const trigger=moreTrigger.current;setPageJump({anchor:trigger?.getBoundingClientRect()??null,trigger});return;
      }
      if (doc && ((!mapOwnsFocus && shiftOnly && (key==="z" || event.code==="KeyZ")) ||
        (mod && event.shiftKey && !event.altKey && (key==="m" || event.code==="KeyM")))) {
        consume();action(toggleRecallMask);return;
      }
      if (mod && event.altKey && !event.shiftKey && (key==="s" || event.code==="KeyS")) {
        consume();action(toggleComparison);return;
      }
      if (event.ctrlKey && !event.metaKey && !event.altKey && !event.shiftKey && /^[1-6]$/.test(event.key)) {
        consume();action(() => setMode(modes[Number(event.key)-1][0]));
      }
    };
    const onNative = (event: Event) => {
      if (organizer.expanded) return;
      const id = (event as CustomEvent<string>).detail;
      if (id === "view.toggle_sidebar") showNav(v => !v);
      else if (id === "study.cycle_split") swap();
      else if (id === "study.toggle_card_inspector" && hasMap) {
        const nodeID = mind.current?.selection().topicId;
        if (nodeID) window.dispatchEvent(new CustomEvent("aexus-presentation", {detail:{surface:"card-editor",studySetID:study.id,nodeID,isPresented:!(cards && cardTarget===nodeID)}}));
      } else if (typeof id === "string" && id.startsWith("study.split.")) {
        const direction = orientations.find(([value]) => id === "study.split."+value);
        if (direction) action(() => setSplit(direction[0]));
      } else if (id === "review.sync_current") action(async () => {
        if (await flush()) showToast(t("已同步卡片数 ","Cards synced: ")+await api.syncStudyFlashcards(study.id));
      });
      else if (id === "export.mind_png") action(() => exportStudy("png"));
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
      if (d.isPresented && immersive && ["study-navigator","card-editor","mindmap-style","mindmap-filter","reader-pen-box"].includes(d.surface)) void setImmersive(false).catch(report);
      if (d.surface === "study-navigator") showNav(d.isPresented);
      if (d.surface === "appearance") setThemeOpen(d.isPresented);
      if (d.surface === "card-editor") { setCardRequest(d.isPresented ? d.id : undefined); setCardTarget(d.nodeID); showCards(d.isPresented); if (d.nodeID) focusFromDoc(d.nodeID); }
      if (d.surface === "study-navigator" && d.documentID && d.isPresented) activate(d.documentID);
    };
    window.addEventListener("keydown", onKey, true);
    window.addEventListener("aexus-menu-action", onNative);
    window.addEventListener("aexus-presentation", presentation);
    return () => { window.removeEventListener("keydown",onKey,true); window.removeEventListener("aexus-menu-action",onNative); window.removeEventListener("aexus-presentation",presentation); };
  });
  const trigger = (kind: Menu, label: string, content: ReactNode, cls = "") =>
    <button {...(kind==="attach" ? organizer.createDrop : {})} ref={kind==="more"?moreTrigger:undefined} className={"study-control study-menu-trigger "+cls} title={label} aria-label={label} aria-expanded={menu?.kind === kind} onClick={e => openMenu(kind,e.currentTarget)}>{content}</button>;
  const pick = (label: string, fn: () => void | Promise<unknown>, active = false) =>
    <button type="button" key={label} className="study-option" onClick={() => action(fn)}>{label}{active && <Check size={14}/>}</button>;
  const listDocs = (list: AexusDocument[], attach = false) => {
    const rows = list.filter(d => d.title.toLocaleLowerCase().includes(query.toLocaleLowerCase()));
    return rows.length ? rows.map(d => <button key={d.id} className="study-option" title={d.title} onClick={() => { if (attach) action(() => attachDocument(d.id)); else { activate(d.id); closeMenu(); } }}><FileText size={14}/><span>{d.title}</span>{!attach && docId === d.id && <Check size={13}/>}</button>)
      : <p>{t("没有符合条件的文档","No matching documents")}</p>;
  };
  async function insertExcerpt(excerpt: Excerpt) {
    const owns = captureExcerptIntent();
    if (excerpt.studySetID!==study.id || !await revealExcerptMap(owns)) return;
    const linked = await mind.current?.attachExcerpt(excerpt,owns);
    if (!owns()) return;
    if (!linked) throw new Error(t("无法添加或定位该摘录，请检查脑图中的提示", "Could not add or reveal this excerpt. Check the message in the map."));
    const loaded = await loadExcerpts();
    if (!owns()) return;
    if (!loaded) showToast(t("摘录操作已完成，未能刷新列表", "Excerpt action completed. The list could not be refreshed."));
    setMenu(previous => previous === menu ? null : previous);
  }
  const listExcerpts = () => {
    if (exLoading) return <p>{t("正在读取摘录…","Loading excerpts…")}</p>;
    if (exError) return <><p role="alert">{exError}</p>{pick(t("重试","Retry"),loadExcerpts)}</>;
    return excerpts.length ? excerpts.map(ex => <div key={ex.id} className="study-excerpt" style={{borderInlineStartColor:HIGHLIGHT_PALETTE[ex.colorIndex]?.base}}>
      <button className="study-excerpt-main" onClick={() => selectExcerpt(ex)}><span>{ex.text || ex.ocrText || t("图像摘录","Image excerpt")}</span>
        <small>{documents.find(d=>d.id===ex.documentID)?.title} · {t("第","p.")} {ex.pageIndex+1}</small></button>
      {!ex.linkedNodeID && <button title={t("插入脑图","Insert into map")} onClick={() => action(() => insertExcerpt(ex))}><Plus size={14}/></button>}
    </div>) : <p>{t("在文档中选中文字或框选区域创建摘录。","Select text or a region in the document to create an excerpt.")}</p>;
  };
  const searchInput = <input autoFocus type="search" aria-label={t("筛选","Filter")} placeholder={t("筛选…","Filter…")} value={query} onChange={e => setQuery(e.target.value)}/>;
  const closeDoc = (id: string) => {
    noteIntent();
    setHidden(prev => [...new Set([...prev,id])]);
    if (id === docId) { const idx = tabs.findIndex(d => d.id === id); const next = tabs[idx+1] ?? tabs[idx-1]; if (next) activate(next.id); else setDocId(""); }
  };
  const docTabs = !showTabs ? <b className="study-current-title">{doc?.title}</b> : <div className="study-doc-tabs" role="tablist">{tabs.map(d => <div className={"study-tab"+(doc?.id===d.id?" selected":"")} key={d.id}>
    <button role="tab" draggable onDragStart={e=>{e.dataTransfer.effectAllowed="move";e.dataTransfer.setData("application/x-aexus-study-tab",d.id);}}
      onDragOver={e=>{if(!organizer.over(e,d.id)&&e.dataTransfer.types.includes("application/x-aexus-study-tab"))e.preventDefault();}}
      onDrop={e=>{if(organizer.drop(e,d.id))return;const id=e.dataTransfer.getData("application/x-aexus-study-tab");if(id && id!==d.id){e.preventDefault();action(()=>moveTabs(orderedTabs(tabs.map(item=>item.id),id,{before:d.id})));}}}
      data-tab-document={d.id} aria-selected={doc?.id===d.id} onClick={() => activate(d.id)} title={d.title}><DocumentTabPreview document={d}/><span>{d.title}</span></button>
    <button className="study-tab-close" aria-label={t("关闭标签","Close tab")+" "+d.title} onClick={() => closeDoc(d.id)}><ReaderGlyph kind="close" size={14}/></button>
  </div>)}</div>;
  const docExtras = <>{trigger("documents",t("切换文档","Switch document"),<ReaderGlyph kind="documentList" size={18}/>)}{trigger("attach",t("关联文档","Attach document"),<ReaderGlyph kind="plus" size={18}/>)}</>;
  const layoutChoice = trigger("layout",t("分栏布局","Split layout"),<PanelRight size={15}/>);
  const mapStyle: CSSProperties = {display:hasMap ? undefined : "none", order:mapFirst?0:2};
  const docStyle: CSSProperties = {display:hasDoc ? undefined : "none", order:mapFirst?2:0};
  const minPane = "min(220px, calc((100% - "+dividerThickness+"px) / 2))";
  const mapMin = horizontal && minimumMapWidth ? "clamp("+minPane+", calc(100% - "+(220+dividerThickness)+"px), "+minimumMapWidth+"px)" : minPane;
  const gridTrack = "minmax("+(mapFirst?mapMin:minPane)+", "+ratio+"fr) "+dividerThickness+"px minmax("+(mapFirst?minPane:mapMin)+", "+(1-ratio)+"fr)";
  const exportOptions = () => ([
    ["pdf","带批注 PDF (.pdf)","Annotated PDF (.pdf)"],["md","Markdown 笔记 (.md)","Markdown notes (.md)"],
    ["opml","OPML 大纲 (.opml)","OPML outline (.opml)"],["apkg","Anki 闪卡包 (.apkg)","Anki deck (.apkg)"],
    ["png","脑图高清长图 (.png)","Full mind map (.png)"],["svg","脑图矢量图 (.svg)","Vector mind map (.svg)"],
    ["xmind","XMind 工作簿 (.xmind)","XMind workbook (.xmind)"],["opkg","开放学习集包 (.opkg)","Study package (.opkg)"],
  ] as const).map(([format,zh,en])=>pick(t(zh,en),()=>exportStudy(format)));
  return <section className="study-shell" data-organizer-expanded={organizer.expanded} data-study-set-id={study.id} data-active-document-id={doc?.id} data-reference-document-id={referenceID??undefined} data-has-selected-topic={hasMap && hasSelectedTopic} data-split-orientation={orientation} data-research-enabled={research}>
    {platform === "macos" && <div className="study-title-rail" data-tauri-drag-region/>}
    {immersive && <button className="study-exit-immersive" onClick={()=>action(()=>setImmersive(false))}>{t("退出沉浸阅读","Exit immersive reading")}</button>}
    <div className="study-toolbar" style={immersive||organizer.expanded?{display:"none"}:undefined} role="toolbar" aria-label={t("学习集工具","Study tools")}>
      <Control label={t("导航","Navigator")} active={nav} onClick={() => showNav(!nav)}><ReaderGlyph kind="sidebar"/></Control>
      <Control label={t("文库","Library")} onClick={() => action(() => routeAway({kind:"library",section:"documents"}))}><Home/></Control>
      <Control label={t("撤销","Undo")} disabled={!historyState.canUndo} onClick={() => action(() => mind.current?.undo())}><ReaderGlyph kind="undo" size={18}/></Control>
      <Control label={t("重做","Redo")} disabled={!historyState.canRedo} onClick={() => action(() => mind.current?.redo())}><ReaderGlyph kind="redo" size={18}/></Control><i/>
      <Control controlId="study.view.document" label={t("显示文档","Show document")} active={hasDoc} onClick={() => action(() => setMode(hasDoc ? (view === "splitDocAndOutline" ? "outlineOnly":"mindMapOnly") : (view === "outlineOnly" ? "splitDocAndOutline":"splitDocAndMindMap")))}>{t("文档","Doc")}</Control>
      <Control label={t("显示脑图","Show mind map")} active={hasMap} onClick={() => action(() => setMode(hasMap ? "docOnly":"splitDocAndMindMap"))}>{t("脑图","Map")}</Control>
      {trigger("link",t("双向联动","Source linking"),<StudyReaderGlyph kind="crossLink"/>,link !== "none" ? "is-active":"")}
      <i/>{trigger("auto",t("摘录选项","Excerpt options"),<StudyReaderGlyph kind="automaticExcerpt"/>)}
      {toolsForReader.filter(([id]) => allowedTools.includes(id)).map(([id,icon,zh,en]) =>
        <Control key={id} label={t(zh,en)} active={currentTool===id} readerTool disabled={!doc} onClick={() => { setTool(id); if (!hasDoc) action(() => setMode("splitDocAndMindMap")); }}>{icon}</Control>)}
      {trigger("study",study.title,<><b>{study.title}</b><StudyReaderGlyph kind="chevronDown"/></>,"study-name")}
      <i/><Control controlId="study.view.outline" label={t("切换大纲","Toggle outline")} active={view==="outlineOnly" || view==="splitDocAndOutline"} onClick={() => action(() => setMode(view==="outlineOnly" ? "mindMapOnly" : view==="splitDocAndOutline" ? "splitDocAndMindMap" : view==="mindMapOnly" ? "outlineOnly" : "splitDocAndOutline"))}><List/></Control>
      <div className="study-space" data-tauri-drag-region/>
      <Control label={t("卡片","Cards")} active={cards} onClick={() => { setCardRequest(undefined); setCardTarget(selected ?? undefined); showCards(!cards); }}>{t("卡片","Cards")}</Control>
      <Control label={t("复习","Review")} onClick={() => action(() => routeAway({kind:"review",studySetId:study.id}))}>{t("复习","Review")}</Control>
      <Control label={t("研究资料","Research resources")} active={research} onClick={() => action(toggleResearch)}><BookMarked/></Control>
      {layoutChoice}
      <Control label={t("搜索","Search")} onClick={() => setShowOmniSearch(true)}><Search/></Control>
      {trigger("more",t("更多","More"),<MoreHorizontal/>)}
    </div>
    <div className="study-body">
      {!immersive && nav && <aside className="study-side"><header><strong>{t("学习集导航","Study navigator")}</strong><button title={t("关闭","Close")} onClick={()=>showNav(false)}><X size={15}/></button></header>
        <div className="study-segments">{(["documents","excerpts"] as const).map(k=><button key={k} aria-pressed={k===sideTab} onClick={()=>setSideTab(k)}>{k==="documents"?t("文档","Documents"):t("摘录","Excerpts")}</button>)}</div>
        {sideTab==="documents" ? <>{linkedDocs.map(d=><button className="study-option" key={d.id} onClick={()=>activate(d.id)}><FileText size={15}/><span>{d.title}</span></button>)}{trigger("attach",t("关联文档","Attach document"),<><Plus size={14}/>{t("关联文档","Attach document")}</>)}</> : listExcerpts()}
      </aside>}
      <div className="study-stage" ref={stage} data-study-mode={organizer.expanded?"docOnly":view} data-split-ratio={ratio} style={horizontal?{gridTemplateColumns:hasDoc && hasMap ? gridTrack : "minmax(0,1fr)",gridTemplateRows:"minmax(0,1fr)"}:{gridTemplateRows:hasDoc && hasMap ? gridTrack : "minmax(0,1fr)",gridTemplateColumns:"minmax(0,1fr)"}}>
        <div className="study-map" style={mapStyle}>
          <MindMapWorkspace ref={mind} captureRecordedStudyHost={captureRecordedStudyHost} studyChangePending={studyChangePending} excerptFilter={excerptFilter} studySetId={study.id} onHistoryChanged={onHistoryChanged} onSidePanelRequiredWidthChanged={setMinimumMapWidth} onHasSelectedTopicChanged={setHasSelectedTopic} onPickExcerpt={() => openMenu("excerpts",document.activeElement instanceof HTMLElement ? document.activeElement : null)} onSwapPanes={hasDoc&&hasMap?swap:undefined} onJumpSource={onJump} onSelectionChange={onSelected}/>
        </div>
        {hasDoc && hasMap && <div role="separator" tabIndex={0} aria-label={t("调整分栏比例","Resize split")} aria-orientation={horizontal?"vertical":"horizontal"} aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(ratio*100)} className={"study-splitter "+(horizontal?"vertical":"horizontal")} style={{order:1}}
          onPointerDown={e => { if (e.button!==0) return; noteIntent(); e.currentTarget.setPointerCapture(e.pointerId); drag.current={id:e.pointerId,ratio,initial:ratio}; e.preventDefault(); }}
          onPointerMove={e => { if (drag.current?.id!==e.pointerId || !stage.current) return; const rect=stage.current.getBoundingClientRect(); const length=(horizontal?rect.width:rect.height)-dividerThickness; if(length<=0)return; const position=(horizontal?e.clientX-rect.left:e.clientY-rect.top)-dividerThickness/2; const v=boundRatio(position/length,true); drag.current.ratio=v; setRatio(v); }}
          onPointerUp={e => { if (drag.current?.id!==e.pointerId) return; const v=drag.current.ratio; drag.current=null; saveRatio(v); }}
          onLostPointerCapture={() => { if (drag.current) { setRatio(drag.current.initial); drag.current=null; } }}
          onKeyDown={e => { const keys = horizontal ? ["ArrowLeft","ArrowRight"] : ["ArrowUp","ArrowDown"]; if (!keys.includes(e.key)) return; e.preventDefault(); saveRatio(boundRatio(ratio+(e.key===keys[0]?-.02:.02),false)); }}
          onDoubleClick={() => saveRatio(.5)}
        />}
        <div className="study-doc" style={docStyle}>
          {doc ? <StudyComparison study={study} documents={linkedDocs} primary={doc} referenceID={referenceID} onReferenceChange={selectReference}
            tool={currentTool} color={color} committedExcerpts={committedExcerpts} onToolChange={setTool} onSelectColor={setColor}
            mapBindings={readerMapBindings} onNavigateTopic={navigateFromDoc} onExcerptChanged={refreshReaderExcerpts}
            onDocumentUpdated={()=>{void refreshLibrary().catch(report);}}>
            <DocumentReaderPane key={doc.id} organizer={organizer} document={doc} studySetId={study.id} committedExcerpts={committedExcerpts} toolMode={currentTool} onToolChange={setTool} immersive={immersive} activeColorIndex={color}
            {...readerMapBindings}
            headerToolbar={actions => organizer.expanded ? <div className="study-docbar">{docTabs}{docExtras}</div> : <StudyDocumentStrip document={doc} study={study} tabs={docTabs} extra={docExtras} actions={actions}
              referenceID={referenceID} toggleComparison={()=>action(toggleComparison)} closeComparison={()=>selectReference(null)}
              onShowNotebook={(source,notebook)=>{activate(source);selectReference(notebook);}}/>} onSelectColor={setColor}
            jumpRequest={jump?.documentId===doc.id ? jump : null}
            onNavigateTopic={(nodeID,edit,ownsSelection)=>navigateFromDoc(doc.id,nodeID,edit,ownsSelection)}
            onExcerptCreated={async (ex,node,ownsSelection) => {
              const ownerStage=stage.current;
              await loadExcerpts();
              const linked=node ?? ex.linkedNodeID;
              if (!linked || !ownerStage?.isConnected || stage.current!==ownerStage || !ownsStudy()) return;
              if (!await mind.current?.reload()) throw new Error(t("未能刷新学习集脑图","The study workbook could not be refreshed"));
              if (ownsSelection?.() && ownerStage.isConnected && stage.current===ownerStage && ownsStudy()) focusFromDoc(linked);
            }}
            onExcerptChanged={refreshReaderExcerpts}
            onDocumentUpdated={() => { void refreshLibrary().catch(report); }}/>
          </StudyComparison> : <><div className="study-docbar">{docTabs}{docExtras}</div><div className="study-empty"><FileText size={28}/><strong>{t("没有打开的文档","No open document")}</strong>{linkedDocs.length?trigger("documents",t("打开文档","Open document"),t("打开文档","Open document")):trigger("attach",t("关联文档","Attach document"),t("关联文档","Attach document"))}</div></>}
        </div>
      </div>
      {!immersive && research && <StudyResearchDrawer study={study} documents={documents} excerpts={excerpts} activeDocumentId={doc?.id ?? null} onJump={goTo} focusedTitle={topicTitle} request={researchRequest} onClose={()=>{showResearch(false);setResearchRequest(null);}}/>}
      {!immersive && cards && <StudyCards studyId={study.id} colorRevision={colorCommit.revision} requestId={cardRequest} target={cardTarget} close={()=>showCards(false)} goTo={goTo} flush={flush} beginCardTitleEdit={beginCardTitleEdit}/>}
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
    {pageJump && doc && <StudyPageJump key={doc.id} document={doc} studyID={study.id} anchor={pageJump.anchor} trigger={pageJump.trigger}
      onClose={()=>setPageJump(null)} onNavigate={(documentId,pageIndex)=>setManualPulse({documentId,pageIndex,nonce:++seq.current})}/>}
    {menu?.kind === "documents" && <StudyDocumentList anchor={menu.anchor} trigger={menu.trigger} study={study} documents={linkedDocs} activeID={docId} closedIDs={hidden}
      onSelect={id=>{activate(id);if(!hasDoc)void setMode(view === "outlineOnly" ? "splitDocAndOutline" : "splitDocAndMindMap").catch(report);}}
      onOpenAll={()=>setHidden([])} onReorder={moveTabs} onSettings={()=>setThemeOpen(true)} close={closeMenu}/>}
    {menu?.kind==="excerpts" && <StudyExcerptPicker studyID={study.id} model={picker} documents={linkedDocs}
      anchor={menu.anchor} trigger={menu.trigger} close={closeMenu} onSelect={selectExcerpt}
      onInsert={insertExcerpt}/>}
    {menu && menu.kind !== "documents" && menu.kind !== "excerpts" && <Popup anchor={menu.anchor} trigger={menu.trigger} label={t("学习集选项","Study options")} close={closeMenu}>
      {menu.kind==="sources" && <><strong>{t("选择原文位置","Choose a source")}</strong>{sourceChoices.map((src,index) => <button className="study-option" key={index} onClick={()=>{goTo(src.doc,src.page,src.ex);closeMenu();}}><span>{documents.find(d=>d.id===src.doc)?.title ?? src.doc} · p.{src.page+1}<br/><small>{excerpts.find(e=>e.id===src.ex)?.text}</small></span></button>)}</>}
      {menu.kind==="link" && ([["both","双向联动","Bidirectional"],["docToMap","文档 → 脑图","Document → map"],["mapToDoc","脑图 → 文档","Map → document"],["none","关闭联动","Off"]] as const).map(([id,zh,en])=>pick(t(zh,en),()=>{setLink(id);closeMenu();},link===id))}
      {menu.kind==="auto" && <>{pick(t("摘录自动加入脑图","Add excerpts to the map"),()=>persist(current=>({autoAddToMindMap:!current.autoAddToMindMap})),autoAdd)}
        {pick(t("插入为选中节点的子主题","Insert under selected topic"),()=>persist(current=>({autoInsertAsChild:!current.autoInsertAsChild})),asChild)}</>}
      {menu.kind==="layout" && <>{orientations.map(([o,zh,en])=>pick(t(zh,en),()=>setSplit(o),orientation===o))}<hr/>{modes.map(([m,zh,en])=>pick(t(zh,en),()=>setMode(m),view===m))}<hr/>{exportOptions()}</>}
      {menu.kind==="attach" && <>{searchInput}{listDocs(documents.filter(d=>!d.isTrashed&&!study.documentIDs.includes(d.id)),true)}</>}
      {menu.kind==="study" && <><form onSubmit={e=>{e.preventDefault();action(async()=>{ if(title.trim()) { await persist({title:title.trim()});closeMenu(); } });}}>
        <label>{t("学习集名称","Study set name")}<input autoFocus value={title} onChange={e=>setTitle(e.target.value)}/></label>
        <button disabled={!title.trim() || title.trim()===study.title}>{t("保存","Save")}</button></form>
        {pick(t("学习集库","Study sets"),()=>routeAway({kind:"library",section:"studySets"}))}
        {pick(t("关联文档","Attach document"),()=>setMenu({...menu,kind:"attach"}))}</>}
      {menu.kind==="more" && <>
        {doc && pick(t("沉浸阅读","Immersive reading"),()=>{closeMenu();return setImmersive(true);})}
        {doc && pick(referenceID?t("关闭双文对照","Close comparison"):t("开启双文对照","Compare documents"),toggleComparison,!!referenceID)}
        {pick(t("显示文档标签页","Show document tabs"),()=>{setShowTabs(!showTabs);closeMenu();},showTabs)}
        {pick(t("外观","Appearance"),()=>{closeMenu();setThemeOpen(true);})}
        {pick(t("研究资料","Research resources"),toggleResearch,research)}
        {pick(t("笔盒","Pen toolbox"),()=>{closeMenu();window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:{surface:"reader-pen-box",isPresented:true,studySetID:study.id,documentID:doc?.id}}));})}
        {pick(t("历史版本","Version history"),()=>routeAway({kind:"library",section:"versions"}))}
        {pick(t("关联文档","Attach documents"),()=>setMenu({...menu,kind:"attach"}))}
        {pick(t("分栏布局","Split layout"),()=>setMenu({...menu,kind:"layout"}))}
        {pick(t("摘录列表","Excerpts"),()=>{setQuery("");setMenu({...menu,kind:"excerpts"});})}
        {pick(t("保存版本","Save version"),async()=>{ if(await flush()){await api.saveVersion(study.id,t("学习集工作区","Study workspace"));closeMenu();showToast(t("版本已保存","Version saved"));} })}
        {doc && doc.format!=="media" && pick(doc.format==="epub"?t("跳转到指定章节…","Go to chapter…"):t("跳转到指定页码…","Go to page number…"),()=>{setPageJump({anchor:menu.anchor,trigger:menu.trigger??null});closeMenu();})}
        {pick(t("键盘快捷键","Keyboard shortcuts"),()=>{closeMenu();setShowShortcuts(true);})}
        <hr/>{exportOptions()}</>}
    </Popup>}
  </section>;
}
