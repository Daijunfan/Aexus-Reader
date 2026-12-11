import { lazy, Suspense, useCallback, useEffect, useMemo, useRef, useState, type MouseEvent } from "react";
import { ChevronDown, ChevronLeft, FolderSearch, Plus, Search, Star, Tag, X } from "lucide-react";
import { open } from "@tauri-apps/plugin-dialog";
import { saveStudyAs } from "../../api/studyExport";
import { getCurrentWebview } from "@tauri-apps/api/webview";
import { api, type LibraryStudyPreview } from "../../api/tauri";
import { useAexusFields, useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { useLiveCommands } from "../../store/liveCommands";
import { librarySelectionKind, prepareLibrarySnapshot, selectLibraryCard } from "./librarySnapshots";
import { finishPresentation } from "../../store/presentationAck";
import type { PresentationRequest } from "../../types/presentation";
import type { AexusDocument, DocumentFormat, Flashcard, LibraryCategory, StudySet } from "../../types/aexus";
import { THEME_OPTIONS } from "../../types/aexus";
import { ThemePopover } from "../common/ThemePopover";
import type { PackageOwner } from "./LibraryPackageExport";
import { ActionMenu, type LibraryAction } from "./LibraryControls";
import { LibrarySidebar, categoryDescendants, libraryCategories, type LibSection } from "./LibrarySidebar";
import { ShelfItem, DocumentShelfItem, FolderCover, formatName, invalidateDocumentCovers } from "./ShelfItem";
import { DeckCover, StudyShelfItem, StudyPreviewBatch } from "./ShelfPreviews";
import { LibrarySheet, type Entry, type SheetRequest } from "./LibrarySheet";
import { BackupLibrary, VersionLibrary } from "./LibraryUtilities";
import { LibraryGlyph } from "./LibraryGlyph";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { ShelfTableCells, ShelfTableHeader } from "./StudyShelfTable";
import { replaceLibrarySelection, updateLibrarySelection, type LibrarySelection } from "./librarySelection";
import { libraryPackageExtensions as packageExtensions, libraryDocumentExtensions as documentExtensions } from "./libraryDocumentImport";
import "./library.css";

const DocumentPdfExport=lazy(()=>import("../common/DocumentPdfExport").then(module=>({default:module.DocumentPdfExport})));
const LibraryPackageExport=lazy(()=>import("./LibraryPackageExport").then(module=>({default:module.LibraryPackageExport})));

const directStudyFormats = ["xmind","md","opml","svg","apkg"] as const;
type StudyExportFormat = typeof directStudyFormats[number] | "png" | "opkg" | "pdf";
type MenuState = { anchor: DOMRect; items: LibraryAction[]; surface?: string };

function sheetSurface(sheet: SheetRequest | null): string | null {
  if (!sheet) return null;
  switch (sheet.type) {
    case "folder": return "library-new-folder";
    case "study": return "library-new-studyset";
    case "move": return "library-move";
    case "rename": return sheet.entry.kind === "folder" ? "library-rename-folder" : null;
    case "info": return sheet.entry.kind === "document" ? "library-document-info" : "library-studyset-info";
    default: return null;
  }
}
function matchesContext(request: PresentationRequest, sheet: SheetRequest | null, folder: string | null): boolean {
  const { surface, folderID, documentID, studySetID } = request;
  if (surface === "library-sort" || surface === "library-filter") return (!folderID || folderID === folder) && !documentID && !studySetID;
  if (surface === "appearance") return !folderID && !documentID && !studySetID;
  if (!sheet || sheetSurface(sheet) !== surface) return !folderID && !documentID && !studySetID;
  if (sheet.type === "folder") return !studySetID && !documentID && (!folderID || folderID === sheet.parent);
  if (sheet.type === "study") return !studySetID && (!folderID || folderID === sheet.parent) && (!documentID || sheet.documents.includes(documentID));
  const entries = "entries" in sheet ? sheet.entries : "entry" in sheet ? [sheet.entry] : [];
  return (!folderID || entries.some(e => e.kind === "folder" && e.id === folderID)) &&
    (!documentID || entries.some(e => e.kind === "document" && e.id === documentID)) &&
    (!studySetID || entries.some(e => e.kind === "study" && e.id === studySetID));
}

type Format = "all" | DocumentFormat;
type Scope = "all" | "pinned" | "recent" | "uncategorized";
type ReadStatus = "all" | "unread" | "reading" | "completed" | "linked" | "bookmarked";

export function LibraryWorkspace() {
  const t = useText();
  const { route, documents, folders, studySets, stats, platform, activeFolderId, activeTag } =
    useAexusFields("route","documents","folders","studySets","stats","platform","activeFolderId","activeTag");
  const { setRoute, setActiveFolderId, setActiveTag, setShowShortcuts, setShowOmniSearch, refreshLibrary, showToast } = useAexusStore.getState();
  const section = route.kind === "library" ? route.section : "documents";
  const [snapshotRequest,setSnapshotRequest] = useState("");
  const libraryRoot = useRef<HTMLDivElement>(null);
  const [sidebar,setSidebar] = useState(true);
  const [showTags,setShowTags] = useState(true);
  const [menu,setMenu] = useState<MenuState | null>(null);
  const closeMenu = useCallback(() => setMenu(null),[]);
  const [sheet,setSheet] = useState<SheetRequest | null>(null);
  const [appearance,setAppearance] = useState(false);
  const [packageOwner, setPackageOwner] = useState<PackageOwner | null>(null);
  const [pdfOwner, setPdfOwner] = useState<PackageOwner | null>(null);
  const [coverRevision, setCoverRevision] = useState(0);
  const [requestedSurface, setRequestedSurface] = useState<PresentationRequest | null>(null);
  const pendingRequest = useRef<PresentationRequest | null>(null);
  const [query,setQuery] = useState("");
  const [find,setFind] = useState(false);
  const [format,setFormat] = useState<Format>("all");
  const [scope,setScope] = useState<Scope>("all");
  const [readStatus,setReadStatus] = useState<ReadStatus>("all");
  const [sort,setSort] = useState<"recent"|"created"|"name"|"updated"|"progress"|"size"|"pages">("recent");
  const [reverse,setReverse] = useState(false);
  const [view,setView] = useState<"grid"|"rows">("grid");
  const [select,setSelect] = useState(false);
  const [selection,setSelection] = useState<LibrarySelection>(() => replaceLibrarySelection([]));
  const selected = selection.ids;
  const [dragging,setDragging] = useState(false);
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState("");
  const [cards,setCards] = useState<Flashcard[] | null>(null);
  const [reviewReload,setReviewReload] = useState(0);
  const busyRef=useRef(false);
  const headMenu=useRef<HTMLButtonElement>(null);
  const filterButton=useRef<HTMLButtonElement>(null);
  const search=useRef<HTMLInputElement>(null);
  const activeDocs=useMemo(() => documents.filter(d => !d.isTrashed),[documents]);
  const activeStudies=useMemo(() => studySets.filter(s => !s.isTrashed),[studySets]);
  const docsById = useMemo(() => new Map(activeDocs.map(doc => [doc.id,doc])), [activeDocs]);
  const folderNames = useMemo(() => new Map(folders.map(f => [f.id,f.name])), [folders]);
  const previewBatch = useMemo(() => new StudyPreviewBatch(view==="grid"), [studySets,stats,view]);
  const decks = useMemo(() => {
    const grouped = new Map<string,{preview:Flashcard[]; total:number; due:number; fresh:number}>();
    const now = Date.now();
    for (const card of cards ?? []) {
      let deck = grouped.get(card.studySetID);
      if (!deck) { deck = {preview:[],total:0,due:0,fresh:0}; grouped.set(card.studySetID,deck); }
      if (deck.preview.length < 3) deck.preview.push(card);
      deck.total++;
      if (card.dueAt <= now) deck.due++;
      if (card.state === 0) deck.fresh++;
    }
    return grouped;
  }, [cards]);
  const [categories,setCategories] = useState<LibraryCategory[]>([]);
  const [catalogStatus,setCatalogStatus] = useState<"loading"|"ready"|"failed">("loading");
  useEffect(()=>{
    let live=true;
    setCatalogStatus("loading");
    void api.listLibraryCategories().then(list=>{if(live){setCategories(list);setCatalogStatus("ready");}}).catch(error=>{if(live){setError(String(error));setCatalogStatus("failed");}});
    return ()=>{live=false;};
  },[stats]);
  const categoryTree=useMemo(()=>libraryCategories(categories,stats?.tagCounts ?? {}),[categories,stats?.tagCounts]);
  const activeCategoryScope=useMemo(()=>activeTag ? categoryDescendants(activeTag,categoryTree.children) : null,[activeTag,categoryTree]);
  const upperQuery=query.trim().toLocaleLowerCase();
  const match = useCallback((value:string) => value.toLocaleLowerCase().includes(upperQuery), [upperQuery]);
  const sections: Record<LibSection,string>={ documents:t("文档","Documents"), studySets:t("学习集","Study sets"), review:t("复习卡片组","Review decks"), versions:t("版本库","Version history"), backup:t("备份与恢复","Backup and restore"), trash:t("回收站","Trash") };
  const folder=folders.find(f => f.id===activeFolderId);
  const title=section==="documents" || section==="studySets" ? folder?.name ?? (activeTag ? "# " + activeTag : sections[section]) : sections[section];
  const scopeNames: Record<Scope,string>={all:t("全部","All"),pinned:t("收藏","Starred"),recent:t("最近阅读","Recently read"),uncategorized:t("无标签","Untagged")};
  const readStatusNames: Record<ReadStatus,string>={all:t("全部状态","All status"),unread:t("未读","Unread"),reading:t("在读","In progress"),completed:t("已读完","Completed"),linked:t("已关联学习集","In a study set"),bookmarked:t("有书签","Bookmarked")};
  const allTrashedEntries=section==="trash" ? [...documents.filter(d=>d.isTrashed).map(d=>({kind:"document" as const,id:d.id,title:d.title})),...studySets.filter(s=>s.isTrashed).map(s=>({kind:"study" as const,id:s.id,title:s.title}))] : [];
  const allEntries=allTrashedEntries.filter(e=>match(e.title));
  const folderScope = useMemo(() => {
    if (!activeFolderId) return null;
    const scope = new Set<string>([activeFolderId]);
    for (const id of scope) for (const f of folders) if (f.parentID === id) scope.add(f.id);
    return scope;
  }, [folders, activeFolderId]);
  const linkedDocs = useMemo(() => new Set(readStatus === "linked" ? activeStudies.flatMap(study => study.documentIDs) : []), [activeStudies, readStatus]);
  const visibleDocs = useMemo(() => activeDocs.filter(doc => {
    if (folderScope && (!doc.folderID || !folderScope.has(doc.folderID))) return false;
    if (activeCategoryScope && !doc.tags.some(tag=>activeCategoryScope.has(tag))) return false;
    if (format !== "all" && doc.format !== format) return false;
    if (![doc.title, doc.filePath, ...doc.tags].some(match)) return false;
    if (scope === "pinned" && !doc.isPinned) return false;
    if (scope === "recent" && (doc.lastOpenedAt ?? doc.updatedAt) < Date.now() - 7 * 86400000) return false;
    if (scope === "uncategorized" && doc.tags.length > 0) return false;
    switch (readStatus) {
      case "unread": return doc.readingProgress <= 0.01;
      case "reading": return doc.readingProgress > 0.01 && doc.readingProgress < 0.98;
      case "completed": return doc.readingProgress >= 0.98;
      case "bookmarked": return doc.bookmarks.length > 0;
      case "linked": return linkedDocs.has(doc.id);
      default: return true;
    }
  }).sort((a, b) => {
    if (a.isPinned !== b.isPinned) return Number(b.isPinned) - Number(a.isPinned);
    let cmp: number;
    switch (sort) {
      case "name": cmp = a.title.localeCompare(b.title, undefined, { numeric:true }); break;
      case "created": cmp = b.createdAt - a.createdAt; break;
      case "updated": cmp = b.updatedAt - a.updatedAt; break;
      case "pages": cmp = b.pageCount - a.pageCount; break;
      case "size": cmp = b.fileSize - a.fileSize; break;
      case "progress": cmp = b.readingProgress - a.readingProgress; break;
      case "recent": cmp = (b.lastOpenedAt ?? b.updatedAt) - (a.lastOpenedAt ?? a.updatedAt); break;
    }
    return (reverse ? -cmp : cmp) || a.id.localeCompare(b.id);
  }), [activeDocs,folderScope,activeCategoryScope,format,match,scope,readStatus,sort,reverse,linkedDocs]);
  const subfolders = useMemo(() => {
    if (activeTag || scope !== "all" || readStatus !== "all" || (section !== "studySets" && (section !== "documents" || format !== "all"))) return [];
    return folders.filter(f=>(f.parentID ?? null)===(activeFolderId ?? null) && match(f.name))
      .sort((a,b)=>a.sortOrder-b.sortOrder || a.name.localeCompare(b.name,undefined,{numeric:true}));
  }, [activeTag,scope,readStatus,section,format,folders,activeFolderId,match]);
  const filteredStudies=useMemo(() => section==="documents" ? [] : activeStudies.filter(s => {
    if (folderScope && (!s.folderID || !folderScope.has(s.folderID))) return false;
    const matchesLinkedDoc = s.documentIDs.some(id => { const d = docsById.get(id); return d ? match(d.title) : false; });
    if (!(match(s.title) || s.tags.some(match) || matchesLinkedDoc) || (activeCategoryScope && !s.tags.some(tag=>activeCategoryScope.has(tag)))) return false;
    if (scope === "pinned") return s.isPinned;
    if (scope === "uncategorized") return !s.tags.length;
    if (scope === "recent") return s.updatedAt >= Date.now() - 7 * 86400000;
    return true;
  }),[activeStudies,match,activeCategoryScope,folderScope,scope,section,docsById]);
  const shelfTable=(section==="studySets" || section==="documents") && view==="rows";
  const folderCounts=useMemo(()=>{
    const counts=new Map<string,number>();
    if(!shelfTable || !subfolders.length) return counts;
    const parents=new Map(folders.map(folder=>[folder.id,folder.parentID]));
    const direct=new Map<string,number>();
    for(const record of section==="documents"?activeDocs:activeStudies) if(record.folderID) direct.set(record.folderID,(direct.get(record.folderID) ?? 0)+1);
    for(const [folder,count] of direct) {
      const seen=new Set<string>();
      for(let id:string|undefined|null=folder;id && !seen.has(id);id=parents.get(id)) {
        seen.add(id);counts.set(id,(counts.get(id) ?? 0)+count);
      }
    }
    return counts;
  },[shelfTable,subfolders,folders,activeStudies,activeDocs,section]);
  const linkedByStudy=useMemo(()=>{
    const result=new Map<string,AexusDocument[]>();
    if(section==="studySets" || section==="review") for(const study of filteredStudies)
      result.set(study.id,study.documentIDs.map(id=>docsById.get(id)).filter((doc):doc is AexusDocument=>doc!==undefined));
    return result;
  },[section,filteredStudies,docsById]);
  const rankByCounts=section==="studySets" && (sort==="pages" || sort==="progress");
  const [ranks,setRanks]=useState<{scope:StudySet[];revision:typeof stats;items:Record<string,LibraryStudyPreview>}>();
  useEffect(()=>{
    if(!rankByCounts || !filteredStudies.length) return;
    let current=true;
    void api.libraryStudyPreviews(filteredStudies.map(study=>study.id),false)
      .then(items=>{if(current)setRanks({scope:filteredStudies,revision:stats,items});})
      .catch(error=>{if(current)setError(String(error));});
    return ()=>{current=false;};
  },[rankByCounts,filteredStudies,stats]);
  const rankItems=ranks?.scope===filteredStudies && ranks.revision===stats ? ranks.items : undefined;
  const visibleStudies=useMemo(()=>{
    const sizes=new Map<string,number>();
    if(sort==="size") for(const [id,docs] of linkedByStudy) sizes.set(id,docs.reduce((sum,doc)=>sum+doc.fileSize,0));
    function value(study:StudySet) {
      if(sort==="size") return sizes.get(study.id) ?? 0;
      if(sort==="pages") return rankItems?.[study.id]?.nodeCount;
      if(sort==="progress") return rankItems?.[study.id]?.dueCount;
      return sort==="created" ? study.createdAt : study.updatedAt;
    }
    return filteredStudies.slice().sort((a,b)=>{
      if(a.isPinned!==b.isPinned) return Number(b.isPinned)-Number(a.isPinned);
      const av=value(a), bv=value(b);
      const cmp=sort==="name" ? a.title.localeCompare(b.title,undefined,{numeric:true}) :
        av===undefined || bv===undefined ? b.updatedAt-a.updatedAt : bv-av;
      return (reverse ? -cmp : cmp) || a.id.localeCompare(b.id);
    });
  },[filteredStudies,linkedByStudy,sort,reverse,rankItems]);
  function navigate(to:LibSection,id:string|null=null,tag?:string) {
    if(tag) setActiveTag(tag); else setActiveFolderId(id);
    setMenu(null); setRoute({kind:"library",section:to}); setQuery(""); setFind(false); setScope("all"); setReadStatus("all"); setFormat("all"); selectOne([]); setSelect(false); setError("");
  }
  useEffect(() => {selectOne([]);setSelect(false);setQuery("");setFind(false);setError("");},[section,activeFolderId,activeTag]);
  useEffect(() => {if(find) search.current?.focus();},[find]);
  useEffect(() => {
    if(section!=="review") return;
    let current=true; setCards(null);
    void api.listFlashcards(null,false).then(list=>{if(current)setCards(list);}).catch(e=>{if(current){setCards([]);setError(String(e));}});
    return ()=>{current=false;};
  },[section,reviewReload]);
  async function perform(job:()=>Promise<void>) {
    if(busyRef.current)return;
    busyRef.current=true;setBusy(true);setError("");
    try {await job();} catch(e) {setError(String(e));}
    finally {busyRef.current=false;setBusy(false);}
  }
  async function importPaths(paths: string[], dest: string | null, forcePackage = false, tagAtImport: string | null = activeTag) {
    const startState = useAexusStore.getState();
    const startRoute = startState.route;
    const startFolder = startState.activeFolderId;
    const startTag = startState.activeTag;
    const failures: string[] = [];
    const changedCovers = new Set<string>();
    let importedCount = 0;
    let openAfter: { kind:"document" | "study"; id:string } | undefined;
    for (const path of paths) {
      const name = path.replace(/[\\\\/]+$/, "").split(/[\\\\/]/).pop() ?? "";
      const extension = name.split(".").pop()?.toLowerCase() ?? "";
      try {
        if (forcePackage || packageExtensions.includes(extension) || !documentExtensions.includes(extension)) {
          const imported = await api.importNotebookFile(path);
          importedCount++;
          if (imported.kind === "document") changedCovers.add(imported.value.id);
          else for (const id of imported.value.documentIDs) changedCovers.add(id);
          if (dest && imported.value.folderID !== dest) {
            try {
              if (imported.kind === "document") await api.updateDocument({ ...imported.value, folderID:dest });
              else await api.updateStudySet({ ...imported.value, folderID:dest });
            } catch (cause) {
              failures.push(name + " · " + t("已导入，但移动到目标文件夹失败：", "Imported, but could not move it to the selected folder: ") + String(cause));
              continue;
            }
          }
          if (tagAtImport) {
            try { await api.applyLibraryCategoryAssignments(imported.kind, [imported.value.id], { [tagAtImport]: true }); }
            catch (cause) { failures.push(name + " · " + String(cause)); }
          }
          if (paths.length === 1) openAfter = { kind:imported.kind, id:imported.value.id };
        } else {
          const importedDoc = await api.importDocument(path, dest);
          importedCount++;
          if (tagAtImport) {
            try { await api.applyLibraryCategoryAssignments("document", [importedDoc.id], { [tagAtImport]: true }); }
            catch (cause) { failures.push(name + " · " + String(cause)); }
          }
        }
      } catch (cause) { failures.push(name + " · " + String(cause)); }
    }
    if (importedCount) {
      if (changedCovers.size) {
        invalidateDocumentCovers(changedCovers);
        setCoverRevision(value => value + 1);
      }
      await refreshLibrary();
      showToast(t("已导入 ", "Imported ") + importedCount);
    }
    if (failures.length) setError(failures.join("\n"));
    else if (openAfter) {
      // Match Swift LibraryDragDropAndExporter.swift:313: only auto-open imported package if still in the same library navigation context.
      const nowState = useAexusStore.getState();
      const sameContext =
        nowState.route.kind === startRoute.kind &&
        (nowState.route.kind !== "library" || startRoute.kind !== "library" || nowState.route.section === startRoute.section) &&
        nowState.activeFolderId === startFolder &&
        nowState.activeTag === startTag;
      if (sameContext) openEntry(openAfter);
    }
  }

  function importFiles(mode: "all" | "packages" | "directory" = "all") {
    const capturedFolder = activeFolderId;
    const capturedTag = activeTag;
    void perform(async () => {
      const picked = mode === "directory"
        ? await open({ title:t("选择笔记包目录", "Choose notebook package folders"), directory:true, multiple:true, canCreateDirectories:false })
        : await open({
            multiple:true,
            title:mode === "packages" ? t("选择笔记包文件","Choose notebook package files") : t("导入文档或笔记包","Import documents or notebook packages"),
            filters:[{ name:t("支持的文件","Supported files"), extensions:mode === "packages" ? packageExtensions : [...documentExtensions, ...packageExtensions] }]
          });
      if (picked) await importPaths(Array.isArray(picked) ? picked : [picked], capturedFolder, mode !== "all", capturedTag);
    });
  }
  function packageImportMenu(anchor: DOMRect) {
    show(anchor, [
      action(t("选择笔记包文件…","Choose notebook package files…"), () => importFiles("packages")),
      action(t("选择笔记包目录…","Choose notebook package folders…"), () => importFiles("directory")),
    ]);
  }
  const dropTag=useRef(activeTag);
  dropTag.current=activeTag;
  const dropHandler=useRef((paths:string[],dest:string|null,tag:string|null)=>{});
  dropHandler.current=(paths,dest,tag)=>{void perform(()=>importPaths(paths,dest,false,tag));};
  const dropFolder=useRef(activeFolderId);
  dropFolder.current=activeFolderId;
  useEffect(()=>{
    let disposed=false;let release:(()=>void)|undefined;
    try {
      void getCurrentWebview().onDragDropEvent(({payload})=>{
        if(disposed)return;
        if(payload.type==="enter" || payload.type==="over")setDragging(true);
        else {setDragging(false);if(payload.type==="drop"){
          const point=payload.position;
          const target=document.elementFromPoint(point.x/window.devicePixelRatio,point.y/window.devicePixelRatio);
          const dest=target?.closest<HTMLElement>("[data-library-folder]")?.dataset.libraryFolder ?? dropFolder.current;
          dropHandler.current(payload.paths,dest,dropTag.current);
        }}
      }).then(fn=>{if(disposed)fn();else release=fn;}).catch(e=>{if(!disposed)setError(String(e));});
    } catch(e){setError(String(e));}
    return ()=>{disposed=true;release?.();};
  },[]);
  function openEntry(entry:Entry) {
    if(entry.kind==="folder")navigate(section==="studySets"?"studySets":"documents",entry.id);
    else if(entry.kind==="document")setRoute({kind:"document",documentId:entry.id});
    else setRoute({kind:"study",studySetId:entry.id});
  }
  function action(title:string, run:()=>void, controlId?:string):LibraryAction { return {title,run,controlId}; }
  function show(anchor: DOMRect, items: LibraryAction[], surface?: string) {
    setMenu({ anchor, items, surface });
  }
  function setSidebarVisible(visible: boolean) {
    if (!visible && menu?.surface === "library-sidebar") closeMenu();
    setSidebar(visible);
  }
  function rect(e:MouseEvent<HTMLElement>){return e.type==="contextmenu"?new DOMRect(e.clientX,e.clientY,0,0):e.currentTarget.getBoundingClientRect();}
  function newStudy(ids:string[]=[]){setSheet({type:"study",documents:ids,parent:activeFolderId});}
  function sortItems():LibraryAction[] {
    const names={recent:t("最近打开","Last opened"),size:t("文件大小","File size"),progress:t("阅读进度","Reading progress"),created:t("导入时间","Import date"),updated:t("修改时间","Modified"),name:t("名称","Name"),pages:t("页数","Pages")};
    return [...(Object.keys(names) as Array<keyof typeof names>).map(s=>({...action(names[s],()=>setSort(s)),checked:sort===s})),{...action(t("反转顺序","Reverse order"),()=>setReverse(!reverse)),separatorBefore:true,checked:reverse,toggle:true}];
  }
  function filterItems():LibraryAction[] {
    const tags = [...new Set((section === "documents" ? activeDocs : activeStudies).flatMap(record => record.tags))].sort((a,b)=>a.localeCompare(b));
    const scopes:Scope[] = ["all","recent","pinned","uncategorized"];
    const statuses:ReadStatus[] = section === "documents" ? ["all","unread","reading","completed","bookmarked","linked"] : [];
    const formats:Format[]=section === "documents" ? ["all","pdf","epub","markdown","image","media"] : [];
    return [
      ...formats.map(f=>({...action(f==="all"?t("所有格式","All formats"):f==="image"?t("图像","Images"):f==="media"?t("媒体","Media"):formatName[f],()=>setFormat(f)),checked:format===f})),
      ...scopes.map((s,i)=>({...action(scopeNames[s],()=>setScope(s)),checked:scope===s,separatorBefore:i===0 && formats.length>0})),
      ...statuses.map((st,i)=>({...action(readStatusNames[st],()=>setReadStatus(st)),checked:readStatus===st,separatorBefore:i===0})),
      ...tags.map((tag,i)=>({...action("# "+tag,()=>setActiveTag(activeTag===tag ? null : tag)),checked:activeTag===tag,separatorBefore:i===0})),
      {...action(t("重置","Reset"),clearFilters),separatorBefore:true},
    ];
  }
  function importQuickstart() {
    void perform(async()=>{
      const folderID = useAexusStore.getState().activeFolderId;
      const result = await api.importQuickstartTutorial(folderID);
      try { await refreshLibrary(); }
      catch(error) { throw new Error(t("入门实验已导入，刷新文库失败。","The tutorial was imported, but the library could not refresh.")+" "+String(error)); }
      const state = useAexusStore.getState();
      const doc = state.documents.find(record=>record.id===result.documentId && !record.isTrashed);
      const set = state.studySets.find(record=>record.id===result.studySetId && !record.isTrashed);
      if (!doc || !set || !set.documentIDs.includes(doc.id) || (doc.folderID ?? null)!==folderID || (set.folderID ?? null)!==folderID) {
        throw new Error(t("入门实验已写入，但文库暂未显示预期的关联文档。","The tutorial was imported, but its linked document is not visible in the library."));
      }
      showToast(t("已导入示例文档与引导学习集：","Imported the tutorial study set and document: ")+doc.title);
    });
  }
  function syncDeck(id:string) {
    void perform(async()=>{
      await api.syncStudyFlashcards(id);
      setReviewReload(value=>value+1);
      await refreshLibrary();
    });
  }
  function primaryMenu(anchor:DOMRect) {
    if (section === "review") {
      const current = useAexusStore.getState();
      const deck = visibleStudies.find(set => decks.get(set.id)?.due) ?? visibleStudies.find(set => decks.has(set.id));
      const algorithms = [["fsrs","FSRS v5"],["sm2","SM-2"]];
      const scheduler = current.settings["review.algorithm"] || "fsrs";
      show(anchor,[
        {...action(deck && decks.get(deck.id)?.due ? t("开始到期复习","Start due review") : t("打开复习卡片组","Open review deck"),()=>{
          if(deck)setRoute({kind:"review",studySetId:deck.id});
        }),disabled:!deck},
        {...action(t("从学习集同步全部卡片到复习","Sync all cards from study sets"),()=>void perform(async()=>{
          for(const set of visibleStudies) await api.syncStudyFlashcards(set.id);
          setReviewReload(count=>count+1); await refreshLibrary();
        })),disabled:!visibleStudies.length},
        ...algorithms.map(([id,label])=>({...action(label,()=>void perform(()=>current.setSetting("review.algorithm",id))), checked:scheduler===id})),
      ],"library-review-options");
    } else {
      show(anchor,[
        action(t("导入本地文档…","Import local documents…"),()=>importFiles()),
        action(t("新建笔记本…","New notebook…"),()=>setSheet({type:"notebook",parent:activeFolderId}),"library.createBlankNotebook"),
        action(t("新建学习集…","New study set…"),()=>newStudy(section === "documents" ? selected : [])),
        action(t("新建文件夹…","New folder…"),()=>setSheet({type:"folder",parent:activeFolderId})),
        action(t("导入学习集备份…","Import study set backup…"),()=>packageImportMenu(anchor)),
        {...action(t("打开本地入门实验学习集","Open local introductory study set"),importQuickstart),actionKey:"quickstart"},
      ],"library-creation");
    }
  }
  function shellItems(anchor: DOMRect): LibraryAction[] {
    const { theme, setTheme } = useAexusStore.getState();
    return [
      action(t("新建学习集…","New study set…"),()=>newStudy(selected)),
      action(t("导入本地文档…","Import local documents…"),()=>importFiles()),
      action(t("新建文件夹…","New folder…"),()=>setSheet({type:"folder",parent:activeFolderId})),
      {...action(t("最近打开的文档","Recently opened documents"),()=>{navigate("documents");setScope("recent");}),separatorBefore:true},
      action(t("新建标签…","New tag…"),()=>{setShowTags(true);setSheet({type:"newTag",parentName:null});}),
      {...action(t("显示标签栏","Show tags"),()=>setShowTags(visible=>!visible)),checked:showTags,toggle:true},
      action(sections.trash,()=>navigate("trash")),
      {...action(t("界面主题","Interface theme"),()=>show(anchor,THEME_OPTIONS.map(preset=>({
        ...action(t(preset.label,preset.englishLabel),()=>void perform(()=>setTheme(preset.preset))),
        checked:preset.preset===theme,
      })),"library-sidebar")),separatorBefore:true},
      action(t("界面设置…","Interface settings…"),()=>setAppearance(true),"reader.library.themeButton"),
      action(t("快捷键指南","Keyboard shortcuts"),()=>{setShowOmniSearch(false);setShowShortcuts(true);}),
      {...action(t("新建空白笔记本…","New blank notebook…"),()=>setSheet({type:"notebook",parent:activeFolderId}),"library.menu.createBlankNotebook"),separatorBefore:true},
      action(t("打开独立脑图…","Open mind map…"),()=>window.dispatchEvent(new CustomEvent("aexus-open-workbook"))),
      action(t("导入笔记包文件…","Import notebook package files…"),()=>importFiles("packages")),
      action(t("导入笔记包目录…","Import notebook package folders…"),()=>importFiles("directory")),
      action(t("全局搜索","Search library"),()=>setShowOmniSearch(true)),
      action(t("界面语言：English","Language: 简体中文"),()=>void perform(()=>useAexusStore.getState().setSetting("language",t("en-US","zh-CN")))),
    ];
  }
  function exportStudy(study:StudySet, format:StudyExportFormat) {
    const owner = {kind:"study" as const,id:study.id,title:study.title};
    if (format==="pdf") {setPdfOwner(owner);return;}
    if (format==="opkg") {setPackageOwner(owner);return;}
    void perform(async () => {
      if (format!=="png") return saveStudyAs(study,format,useAexusStore.getState().theme);
      const {pngMap,saveOutput} = await import("../mindmap/LiveCodeExport");
      await saveOutput(study.title,"png",async () => {
        const {workbook}=await api.getStudyWorkbook(study.id);
        const active=workbook.metadata.activeSheetId;
        const sheet=workbook.sheets.find(row=>row.id===active || !!row.foreignID && row.foreignID===active) ?? workbook.sheets[0];
        const host=libraryRoot.current;
        if (!sheet || !host?.isConnected) throw new Error(t("没有可导出的工作表","No sheet is available to export"));
        return pngMap(sheet,host,false,workbook.resources);
      });
    });
  }
  function entityMenu(entry:Entry,anchor:DOMRect){
    const doc=documents.find(d=>entry.kind==="document" && d.id===entry.id);
    const study=studySets.find(s=>entry.kind==="study" && s.id===entry.id);
    const actions=[action(t("打开","Open"),()=>openEntry(entry)),action(t("重命名…","Rename…"),()=>setSheet({type:"rename",entry}))];
    if (entry.kind === "folder") {
      actions.push(
        action(t("新建子文件夹…","New subfolder…"), () => setSheet({type:"folder",parent:entry.id})),
        action(t("移到文件夹…","Move to folder…"), () => setSheet({type:"move",entries:[entry]}))
      );
    }
    else {
      actions.push(action(t("详细信息…","Details…"),()=>setSheet({type:"info",entry})), action(t("编辑标签…","Edit tags…"),()=>setSheet({type:"tags",entry})),
        action(t("移到文件夹…","Move to folder…"),()=>setSheet({type:"move",entries:[entry]})),
        action((doc ?? study)?.isPinned?t("取消置顶","Unpin"):t("置顶","Pin"),()=>void perform(async()=>{
          if(doc)await api.updateDocument({...doc,isPinned:!doc.isPinned}); if(study)await api.updateStudySet({...study,isPinned:!study.isPinned}); await refreshLibrary();
        })));
      const owner = doc ? {kind:"document" as const,id:doc.id,title:doc.title}
        : study ? {kind:"study" as const,id:study.id,title:study.title} : null;
      if (doc) actions.push(action(t("从文档新建学习集…","Create study set from document…"), () => newStudy([doc.id])));
      if (study) actions.push(action(t("关联文档…","Attach documents…"), () => setSheet({type:"attach",entry})));
      if (owner) actions.push(action(t("导出…","Export…"), () => {
        const choices = [action(t("笔记备份包…","Notebook package…"), () => setPackageOwner(owner))];
        const hasPdf = doc?.format === "pdf" || study?.documentIDs.some(id => activeDocs.some(d => d.id === id && d.format === "pdf"));
        if (hasPdf) choices.push(action(t("导出 PDF…","Export PDF…"), () => setPdfOwner(owner)));
        if (study) {
          choices.push(...directStudyFormats.map(format=>action(format.toUpperCase(),()=>exportStudy(study,format))));
          choices.push(action(t("脑图长图 (.png)…","Mind map image (.png)…"),()=>exportStudy(study,"png")));
        }
        show(anchor, choices);
      }));
    }
    actions.push({title:entry.kind==="folder"?t("删除文件夹…","Delete folder…"):t("移到回收站…","Move to trash…"),controlId:entry.kind==="document"?"reader.library.doc.trash":entry.kind==="study"?"reader.library.studySet.trash":undefined,destructive:true,run:()=>setSheet({type:entry.kind==="folder"?"purge":"trash",entries:[entry]})});
    show(anchor,actions);
  }
  useEffect(()=>{
    function nativeMenu(event:Event){
      const id=(event as CustomEvent<unknown>).detail;
      if(typeof id!=="string") return;
      if(id==="review.sync_current" || id.startsWith("export.")) {
        const state=useAexusStore.getState();
        if(!menuStudyID || state.route.kind!=="library" || state.route.section!==section ||
          state.activeFolderId!==activeFolderId || state.activeTag!==activeTag || libraryRoot.current?.dataset.menuStudyId!==menuStudyID) return;
        const study=state.studySets.find(item=>item.id===menuStudyID && !item.isTrashed);
        if(!study) return;
        if(id==="review.sync_current") syncDeck(study.id);
        else {
          const ext=id.slice(7);
          const format=ext==="mind_png"?"png":ext==="pdf"||ext==="opkg"?ext:directStudyFormats.find(value=>value===ext);
          if(format) exportStudy(study,format);
        }
        return;
      }
      if(id==="view.toggle_sidebar")setSidebarVisible(!sidebar);
      if(id==="file.new_folder")setSheet({type:"folder",parent:activeFolderId});
      if(id==="file.new_notebook")setSheet({type:"notebook",parent:activeFolderId});
      if(id==="file.new_study")newStudy();
      if(id==="file.import_docs") importFiles();
      if(id==="file.import_pkg") packageImportMenu(headMenu.current?.getBoundingClientRect() ?? new DOMRect(80,64,0,0));
    }
    function surface(event: CustomEvent<PresentationRequest>) {
      const request = event.detail;
      const { surface: s, isPresented, folderID, documentID, studySetID } = request;
      if (route.kind !== "library" || (s !== "appearance" && !s.startsWith("library-"))) return;

      if (pendingRequest.current && pendingRequest.current.id !== request.id) {
        finishPresentation(pendingRequest.current, false, "A newer request replaced the library presentation.");
      }
      pendingRequest.current = request;
      setRequestedSurface(request);
      const reject = () => {
        finishPresentation(request, false, t("当前项目与面板请求不匹配", "The requested item does not match the panel."));
        pendingRequest.current = null;
        setRequestedSurface(null);
      };
      if (!isPresented) {
        if (!matchesContext(request, sheet, activeFolderId)) { reject(); return; }
        if (s === "appearance") setAppearance(false);
        if (sheetSurface(sheet) === s) setSheet(null);
        if (menu?.surface === s) setMenu(null);
        return;
      }
      setMenu(null);
      setSheet(null);
      setPackageOwner(null);
      setPdfOwner(null);
      setAppearance(s === "appearance");
      if (s === "appearance") return;

      if (s === "library-new-folder") setSheet({type:"folder",parent:folderID ?? activeFolderId});
      else if (s === "library-new-studyset") setSheet({type:"study",documents:documentID ? [documentID] : [],parent:folderID ?? activeFolderId});
      else if (s === "library-sort") show(headMenu.current?.getBoundingClientRect() ?? new DOMRect(80,64,0,0),sortItems(),s);
      else if (s === "library-filter") show(filterButton.current?.getBoundingClientRect() ?? headMenu.current?.getBoundingClientRect() ?? new DOMRect(80,86,0,0),filterItems(),s);
      else if (s === "library-move") {
        const entry:Entry | undefined = documentID ? {kind:"document",id:documentID}
          : studySetID ? {kind:"study",id:studySetID} : folderID ? {kind:"folder",id:folderID} : undefined;
        if (entry) setSheet({type:"move",entries:[entry]}); else reject();
      } else if (s === "library-rename-folder" && folderID) setSheet({type:"rename",entry:{kind:"folder",id:folderID}});
      else if (s === "library-document-info" && documentID) setSheet({type:"info",entry:{kind:"document",id:documentID}});
      else if (s === "library-studyset-info" && studySetID) setSheet({type:"info",entry:{kind:"study",id:studySetID}});
      else reject();
    }
    window.addEventListener("aexus-menu-action",nativeMenu);window.addEventListener("aexus-presentation",surface);
    return ()=>{window.removeEventListener("aexus-menu-action",nativeMenu);window.removeEventListener("aexus-presentation",surface);};
  });
  useEffect(() => {
    if (!requestedSurface || pendingRequest.current?.id !== requestedSurface.id) return;
    const { surface, isPresented } = requestedSurface;
    const visible = surface === "appearance" ? appearance : sheetSurface(sheet) === surface || menu?.surface === surface;
    const applied = visible === isPresented && (!isPresented || matchesContext(requestedSurface, sheet, activeFolderId));
    finishPresentation(requestedSurface, applied, applied ? undefined : t("面板状态已改变", "The library panel changed before confirmation."));
    pendingRequest.current = null;
    setRequestedSurface(null);
  }, [requestedSurface, menu, sheet, appearance, activeFolderId, t]);
  useEffect(() => () => {
    if (pendingRequest.current) finishPresentation(pendingRequest.current, false, "The library closed before confirming.");
  }, []);
  function toggleOne(id:string) {
    setSelection(previous => updateLibrarySelection(orderedIDs, previous, id, "toggle"));
  }
  function selectOne(ids:string[]) {
    setSelection(replaceLibrarySelection(ids));
  }
  function activateCard(event:MouseEvent<HTMLButtonElement>, id:string, ordered:string[], open:()=>void) {
    if (platform === "macos" && event.ctrlKey) return;
    const toggle = platform === "macos" ? event.metaKey : event.ctrlKey;
    if (event.shiftKey) {
      setSelection(previous => updateLibrarySelection(ordered, previous, id, toggle ? "additiveRange" : "range"));
    } else if (toggle || select) {
      toggleOne(id);
    } else open();
  }
  useLiveCommands(request => {
    if (request.command !== "library.select" && request.command !== "snapshot-prepare-library") return undefined;
    const root = libraryRoot.current;
    if (!root || useAexusStore.getState().route.kind !== "library") throw new Error("Library is not mounted");
    if (request.command === "library.select") {
      const kind = librarySelectionKind(request.args.kind);
      if (!kind) throw new Error("Expected document, study, or review as the library item kind");
      return selectLibraryCard(request,root,kind,request.args.id ?? "",selectOne);
    }
    return prepareLibrarySnapshot(request,root,{
      navigate, select:selectOne,
      configure:(nextView,nextSheet) => {
        setSnapshotRequest(request.id); setView(nextView); setSidebar(true); setMenu(null); setAppearance(request.args.scene === "library-settings");
        setPackageOwner(null); setPdfOwner(null); setSheet(nextSheet);
        root.querySelector(".al-scroll")?.scrollTo(0,0);
      },
    });
  });
  const selectedSet = useMemo(() => new Set(selected), [selected]);
  const orderedIDs = useMemo(() => (section==="documents" ? visibleDocs : visibleStudies).map(item=>item.id), [section,visibleDocs,visibleStudies]);
  const scrollPane = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const pane = scrollPane.current;
    if (!pane || view !== "grid") return;
    const cardWidth = section==="studySets" || section==="review" ? 190 : 160;
    const observer = new ResizeObserver(([entry]) => {
      const usable = entry.contentRect.width;
      const columns = Math.max(1, Math.floor((usable + 44) / (cardWidth + 44)));
      const gap = cardWidth===160 && columns>1 ? Math.min(96,Math.max(44,Math.floor((usable-columns*cardWidth)/(columns-1)))) : 44;
      pane.style.setProperty("--shelf-count", String(columns));
      pane.style.setProperty("--shelf-gap", gap+"px");
    });
    observer.observe(pane);
    return () => observer.disconnect();
  }, [section,view,coverRevision]);
  function documentCard(d:AexusDocument){
    const entry:Entry={kind:"document",id:d.id};
    const badge=d.format==="image"?"IMG":d.format==="media"?t("媒体","Media"):formatName[d.format];
    const cardCount=stats?.documentCardCounts?.[d.id];
    const pages=Math.max(1,d.pageCount)+(d.format==="epub"?t(" 章"," chapters"):t(" 页"," pages"))+
      (cardCount!==undefined && cardCount>0 ? t(` · ${cardCount} 卡`,` · ${cardCount} cards`) : "");
    const progress=(Number.isFinite(d.readingProgress)?Math.round(Math.max(0,Math.min(1,d.readingProgress))*100):0)+"%";
    const folder=folderNames.get(d.folderID ?? "");
    return <DocumentShelfItem key={d.id} doc={d} badge={badge} pageCount={!shelfTable && d.format!=="image" && d.pageCount>0?d.pageCount:undefined}
      pinned={d.isPinned} draggableId={d.id} kind="document" itemID={d.id} batchMode={select} onToggle={()=>toggleOne(d.id)}
      selected={selectedSet.has(d.id)} subtitle={shelfTable?badge:folder || d.tags[0]} description={badge+" · "+pages+" · "+progress}
      rowColumns={shelfTable && <ShelfTableCells folder={folder ?? t("根目录","Root")} tags={d.tags} count={pages} review={progress}
        bytes={d.fileSize} date={d.lastOpenedAt ?? d.updatedAt}/>}
      onOpen={event=>activateCard(event,d.id,orderedIDs,()=>openEntry(entry))} onMenu={e=>entityMenu(entry,rect(e))}/>;
  }
  function studyCard(s:StudySet,review=false){
    const entry:Entry={kind:"study",id:s.id};
    const linked=linkedByStudy.get(s.id) ?? [];
    const common={itemID:s.id,selected:selectedSet.has(s.id),batchMode:select,onToggle:()=>toggleOne(s.id)};
    if (!review) return <StudyShelfItem key={s.id} {...common} study={s} linked={linked} folder={folderNames.get(s.folderID ?? "")}
      rows={view==="rows"} batch={previewBatch} summary={rankItems?.[s.id]} moreControlId={"reader.library.studySet.more."+s.id}
      onOpen={event=>activateCard(event,s.id,orderedIDs,()=>openEntry(entry))} onMenu={event=>entityMenu(entry,rect(event))}/>;
    const deck=decks.get(s.id), due=deck?.due ?? 0, total=deck?.total ?? 0, fresh=deck?.fresh ?? 0;
    const metrics=t(`${total} 张卡片 · ${due} 张待复习`,`${total} cards · ${due} due`);
    const start=()=>setRoute({kind:"review",studySetId:s.id});
    return <ShelfItem key={s.id} {...common} kind="review" title={s.title} moreControlId={"reader.library.reviewDeck.more."+s.id}
      openControlId={"reader.review.deck."+s.id} due={due} description={metrics+" · "+t(`${fresh} 张新卡片`,`${fresh} new`)}
      subtitle={view==="rows"?metrics:undefined} onPlay={view==="rows"?start:undefined}
      onOpen={event=>activateCard(event,s.id,orderedIDs,start)} onMenu={event=>show(rect(event),[
        action(t("开始复习","Start review"),start),action(t("同步学习集卡片","Sync study cards"),()=>syncDeck(s.id)),
        action(t("导出 Anki…","Export Anki…"),()=>exportStudy(s,"apkg"))
      ])}>
      <DeckCover cards={deck?.preview ?? []} doc={linked[0]} compact={view==="rows"}/>
    </ShelfItem>;
  }
  const viewItems=():LibraryAction[]=>[
    {...action(t("网格","Grid"),()=>setView("grid")),checked:view==="grid"},
    {...action(t("列表","List"),()=>setView("rows")),checked:view==="rows"},
    {...action(t("排序…","Sort…"),()=>show(headMenu.current?.getBoundingClientRect()??new DOMRect(),sortItems(),"library-sort"),"reader.library.sortMenu"),separatorBefore:true},
    ...shellItems(headMenu.current?.getBoundingClientRect() ?? new DOMRect())];
  const shelfClass=view==="grid"?"al-grid":"al-rows";
  const empty=(label:string,button?:string,run?:()=>void)=><div className="al-empty"><FolderSearch size={34} strokeWidth={1.25}/><h3>{label}</h3>{button && <button className="al-primary" onClick={run}>{button}</button>}</div>;
  const filtered=Boolean(query || format!=="all" || scope!=="all" || readStatus!=="all" || activeTag);
  function clearFilters(){setFind(false);setQuery("");setFormat("all");setScope("all");setReadStatus("all");if(activeTag)setActiveTag(null);}
  const chosen = orderedIDs.filter(id=>selectedSet.has(id));
  const menuStudyID = (section==="studySets" || (section==="review" && cards!==null)) && selected.length===1 && chosen.length===1 ? chosen[0] : undefined;
  const selectionActive = select || chosen.length > 0;
  const selectedEntries = chosen.map(id => ({kind:section === "documents" ? "document" as const : "study" as const,id}));
  const toggleSelection=()=>{setSelect(!selectionActive);selectOne([]);};
  const allSelectedPinned = selectedEntries.length > 0 && selectedEntries.every(entry =>
    entry.kind === "document"
      ? documents.find(x => x.id === entry.id)?.isPinned === true
      : studySets.find(x => x.id === entry.id)?.isPinned === true
  );
  const moveEntryToFolder = (entryId: string, folderId: string | null) => {
    const batchIds = selectedSet.has(entryId) ? chosen : [entryId];
    void perform(async () => {
      for (const id of batchIds) {
        const d = documents.find(v => v.id === id);
        if (d) { await api.updateDocument({ ...d, folderID: folderId }); continue; }
        const s = studySets.find(v => v.id === id);
        if (s) await api.updateStudySet({ ...s, folderID: folderId });
      }
      await refreshLibrary();
    });
  };
  const trashEntry = (entryId: string) => {
    const batchIds = selectedSet.has(entryId) ? chosen : [entryId];
    void perform(async () => {
      for (const id of batchIds) {
        const d = documents.find(v => v.id === id);
        if (d) { await api.updateDocument({ ...d, isTrashed: true }); continue; }
        const s = studySets.find(v => v.id === id);
        if (s) await api.updateStudySet({ ...s, isTrashed: true });
      }
      await refreshLibrary();
    });
  };
  const folderCards=subfolders.map(f=><div className="al-folder-tile" key={f.id} data-library-folder={f.id} onDragOver={e=>{if(e.dataTransfer.types.includes("application/x-aexus-document")){e.preventDefault();e.currentTarget.classList.add("al-drop-target");}}}
            onDragLeave={e=>{if(!(e.relatedTarget instanceof Node) || !e.currentTarget.contains(e.relatedTarget))e.currentTarget.classList.remove("al-drop-target");}}
            onDrop={e=>{e.currentTarget.classList.remove("al-drop-target");const id=e.dataTransfer.getData("application/x-aexus-document");if(!id)return;e.preventDefault();moveEntryToFolder(id,f.id);}}>
            <ShelfItem rowColumns={shelfTable && <ShelfTableCells count={t((folderCounts.get(f.id) ?? 0)+" 项",(folderCounts.get(f.id) ?? 0)+" items")} date={f.createdAt}/>}
              moreControlId={"reader.library.folder.more." + f.id} title={f.name} onOpen={()=>navigate(section==="studySets"?"studySets":"documents",f.id)} onMenu={e=>entityMenu({kind:"folder",id:f.id},rect(e))}><FolderCover/></ShelfItem></div>);

  return <div className="al-library" ref={libraryRoot} data-library-section={section} data-menu-study-id={menuStudyID} data-snapshot-request={snapshotRequest || undefined} aria-label={t("资料库","Library")}>
    <div id="library-sidebar" className="al-sidebar-slot" data-expanded={sidebar} inert={!sidebar}><LibrarySidebar section={section} categories={categoryTree} showTags={showTags} toggle={()=>setSidebarVisible(false)} nav={navigate} onSelectRecent={()=>{navigate("studySets");setScope("recent");}} newCategory={parentName=>setSheet({type:"newTag",parentName})}
      categoryMenu={(parentName,anchor)=>show(anchor,[action(t("新建子分类…","New subcategory…"),()=>setSheet({type:"newTag",parentName}))])} newFolder={()=>setSheet({type:"folder",parent:activeFolderId})}
      menuOpen={menu?.surface === "library-sidebar"} showMenu={anchor=>show(anchor,shellItems(anchor),"library-sidebar")} folderMenu={(id,pos)=>entityMenu({kind:"folder",id},pos)}
      onMove={(id,folderId)=>moveEntryToFolder(id,folderId)} onTrash={trashEntry}/></div>
    <main className="al-main">
      {platform==="macos" && <div className="al-safe" data-tauri-drag-region/>}
      <header className="al-header" data-tauri-drag-region>
        <div>{!sidebar && <button className="al-icon" data-control-id="reader.library.expandSidebarButton" aria-controls="library-sidebar" aria-expanded={false} aria-label={t("展开侧栏","Show sidebar")} onClick={()=>setSidebarVisible(true)}><LibraryGlyph name="sidebar" size={18.5}/></button>}
          {activeFolderId && (section==="documents" || section==="studySets") && <button className="al-icon" aria-label={t("上一级","Parent folder")} onClick={()=>navigate(section,folder?.parentID)}><ChevronLeft/></button>}</div>
        <h1 data-tauri-drag-region>{title}</h1>
        <div><button className="al-icon" data-control-id="reader.library.displayOptions" ref={headMenu} aria-haspopup="menu" aria-expanded={menu?.surface === "library-display" || menu?.surface === "library-sort"} aria-label={t("显示与操作","Display and actions")} onClick={e=>show(rect(e),viewItems(),"library-display")}><LibraryGlyph name="more" size={18.5}/></button>
          <button className="al-icon" data-control-id="reader.library.help" aria-label={t("快捷键帮助","Keyboard shortcuts")} onClick={()=>setShowShortcuts(true)}><LibraryGlyph name="help" size={18.5}/></button></div>
      </header>
      {["documents","studySets","review","trash"].includes(section) && <div className="al-actions">
        <div className="al-tools">{section!=="trash" && <button data-control-id="reader.library.batchSelectButton" aria-pressed={selectionActive} onClick={toggleSelection}>{selectionActive?t("完成","Done"):t("选择","Select")}</button>}
          {find ? <label className="al-find"><Search size={13}/><input data-control-id="reader.library.searchField" ref={search} aria-label={t("搜索","Search")} value={query} onChange={e=>setQuery(e.target.value)} onKeyDown={e=>{if(e.key==="Escape"){setFind(false);setQuery("");}}}/><button className="al-icon" aria-label={t("清除搜索","Clear search")} onClick={()=>{setQuery("");setFind(false);}}><X size={12}/></button></label> : <button className="al-icon al-search-toggle" aria-label={t("搜索","Search")} onClick={()=>setFind(true)}><LibraryGlyph name="search" size={18.5}/></button>}
        </div>
        {section!=="trash" && <button className="al-center-button" data-control-id="reader.library.filterButton" ref={filterButton} aria-haspopup="menu" aria-expanded={menu?.surface === "library-filter"} onClick={e=>show(rect(e),filterItems(),"library-filter")}>{format!=="all"?formatName[format]:readStatus!=="all"?readStatusNames[readStatus]:scopeNames[scope]}<ChevronDown size={10}/></button>}
        <div className="al-tools">{section!=="trash" && <button className="al-primary" data-control-id="reader.library.newButton" disabled={busy}
          aria-haspopup="menu" aria-expanded={menu?.surface === "library-review-options" || menu?.surface === "library-creation"}
          onClick={event=>primaryMenu(rect(event))}>{section === "review" ? <ReaderGlyph kind="play" size={14}/> : <Plus size={17}/>}
          {section === "documents" ? t("导入","Import") : section === "review" ? t("复习","Review") : t("新建","New")}</button>}</div>
      </div>}
      {error && <div className="al-error al-alert" role="alert"><span>{error}</span><button aria-label={t("关闭","Dismiss")} onClick={()=>setError("")}><X size={15}/></button></div>}
      {busy && <p role="status" className="al-progress">{t("正在处理…","Working…")}</p>}
      {(format !== "all" || scope !== "all" || readStatus !== "all" || activeTag) && section !== "trash" && <div className="al-active-filters" role="region" aria-label={t("当前筛选条件","Active filters")}>
        {scope !== "all" && <button type="button" className="al-filter-chip" onClick={()=>setScope("all")}>{scopeNames[scope]}<X size={11}/></button>}
        {readStatus !== "all" && <button type="button" className="al-filter-chip" onClick={()=>setReadStatus("all")}>{readStatusNames[readStatus]}<X size={11}/></button>}
        {format !== "all" && <button type="button" className="al-filter-chip" onClick={()=>setFormat("all")}>{format === "image" ? t("图像","Images") : format === "media" ? t("媒体","Media") : formatName[format]}<X size={11}/></button>}
        {activeTag && <button type="button" className="al-filter-chip" onClick={()=>setActiveTag(null)}>#{activeTag}<X size={11}/></button>}
        <button type="button" className="al-filter-reset" onClick={clearFilters}>{t("清除筛选","Clear filters")}</button>
      </div>}
      {section === "trash" && allTrashedEntries.length > 0 && <div className="al-trash-bar">
        <span>{t(`回收站共 ${allTrashedEntries.length} 项`, `${allTrashedEntries.length} items in Trash`)}{query.trim() ? t(`（当前匹配 ${allEntries.length} 项）`, ` (${allEntries.length} matching)`) : ""}</span>
        <div>
          <button type="button" disabled={busy} onClick={()=>void perform(async()=>{
            for (const e of allTrashedEntries) {
              if (e.kind === "document") { const d = documents.find(x => x.id === e.id); if (d) await api.updateDocument({...d, isTrashed: false}); }
              else { const s = studySets.find(x => x.id === e.id); if (s) await api.updateStudySet({...s, isTrashed: false}); }
            }
            await refreshLibrary();
          })}>{t("全部恢复","Restore all")}</button>
          <button type="button" className="al-danger" disabled={busy} onClick={()=>setSheet({type:"purge",entries:allTrashedEntries,emptyTrash:true})}>{t("清空回收站…","Empty Trash…")}</button>
        </div>
      </div>}
      {selectionActive && section !== "trash" && <div className="al-batch">
        <span>{t(`已选择 ${chosen.length} 项`, `${chosen.length} selected`)}</span>
        <button className="al-batch-accent" onClick={()=>selectOne(chosen.length===orderedIDs.length ? [] : orderedIDs)}>{chosen.length===orderedIDs.length && orderedIDs.length > 0 ? t("取消全选","Deselect all") : t("全选","Select all")}</button>
        <i aria-hidden="true"/>
        {section === "documents" && <button disabled={!chosen.length} onClick={()=>newStudy(chosen)}><ReaderGlyph kind="notebook" size={14}/>{t("创建学习集","New study set")}</button>}
        {section === "review" && <button disabled={chosen.length!==1} onClick={()=>setRoute({kind:"review",studySetId:chosen[0]})}><ReaderGlyph kind="play" size={13}/>{t("开始复习","Start review")}</button>}
        <button disabled={!chosen.length} onClick={()=>setSheet({type:"move",entries:selectedEntries})}><ReaderGlyph kind="folder" size={14}/>{t("移动","Move")}</button>
        <button disabled={!chosen.length} onClick={()=>void perform(async()=>{
          const targetPin = !allSelectedPinned;
          for (const entry of selectedEntries) {
            if (entry.kind === "document") { const d = documents.find(x => x.id === entry.id); if (d && d.isPinned !== targetPin) await api.updateDocument({...d, isPinned: targetPin}); }
            else { const s = studySets.find(x => x.id === entry.id); if (s && s.isPinned !== targetPin) await api.updateStudySet({...s, isPinned: targetPin}); }
          }
          await refreshLibrary();
        })}><Star size={13} strokeWidth={1.6}/>{allSelectedPinned ? t("取消收藏","Unpin") : t("收藏","Pin")}</button>
        <button disabled={!chosen.length} onClick={()=>setSheet({type:"batchTags",entries:selectedEntries})}><Tag size={13} strokeWidth={1.6}/>{t("标签","Tags")}</button>
        <button disabled={!chosen.length} onClick={()=>setSheet({type:"trash",entries:selectedEntries})}><ReaderGlyph kind="trash" size={14}/>{t("移入回收站","Trash")}</button>
        <button className="al-danger" disabled={!chosen.length} onClick={()=>setSheet({type:"purge",entries:selectedEntries})}>{t("直接删除…","Delete…")}</button>
      </div>}
      <div ref={scrollPane} className="al-scroll" data-library-view={view} data-library-folder={activeFolderId ?? undefined} data-library-tag={activeTag ?? undefined} aria-busy={busy || catalogStatus === "loading" || (section === "review" && cards === null)} key={section + "-" + coverRevision}>
        {shelfTable && (subfolders.length>0 || (section==="documents"?visibleDocs:visibleStudies).length>0) && <section className="al-rows al-study-table">
          <ShelfTableHeader study={section==="studySets"} sort={sort} reverse={reverse} choose={field=>{
            if(sort===field || section==="studySets" && field==="updated" && sort==="recent") setReverse(!reverse);
            else {setSort(field);setReverse(false);}
          }}/>
          {folderCards}{section==="documents"?visibleDocs.map(documentCard):visibleStudies.map(s=>studyCard(s))}
        </section>}
        {!shelfTable && subfolders.length>0 && <section className="al-shelf"><h2>{t("文件夹","Folders")} · {subfolders.length}</h2><div className={shelfClass}>{folderCards}</div></section>}
        {section==="documents" && <>
          {!shelfTable && visibleDocs.length>0 && <section className="al-shelf">{!!subfolders.length && <h2>{folder?.name || (activeTag?"# "+activeTag:scopeNames[scope])} · {visibleDocs.length} {t("个文档","documents")}</h2>}<div className={shelfClass}>{visibleDocs.map(documentCard)}</div></section>}
          {!visibleDocs.length && !subfolders.length && empty(filtered?t("没有匹配的文档","No matching documents"):t("暂无文档","No documents yet"),filtered?t("清除筛选","Clear filters"):t("导入文档…","Import documents…"),filtered?clearFilters:()=>importFiles())}
        </>}
        {section==="studySets" && (visibleStudies.length>0 ? !shelfTable && <section className="al-shelf">
          {!!subfolders.length && <h2>{t("全部","All")} · {visibleStudies.length} {t("个学习集","study sets")}</h2>}
          <div className={shelfClass}>{visibleStudies.map(s=>studyCard(s))}</div></section> : !subfolders.length &&
          empty(filtered?t("没有匹配的学习集","No matching study sets"):t("暂无学习集","No study sets yet"),
            filtered?t("清除筛选","Clear filters"):t("新建学习集…","New study set…"),filtered?clearFilters:()=>newStudy()))}
        {section==="review" && (cards===null ? <p role="status">{t("正在读取卡片…","Loading cards…")}</p> : visibleStudies.length>0?<section className="al-shelf" aria-label={t("学习集卡片组","Study decks")}><div className={shelfClass}>{visibleStudies.map(s=>studyCard(s,true))}</div></section>:empty(t("暂无卡片组","No review decks"),t("前往学习集库","Open study sets"),()=>navigate("studySets")))}
        {section==="versions" && <VersionLibrary t={t}/>}
        {section==="backup" && <BackupLibrary t={t}/>}
        {section==="trash" && (allEntries.length?<div className="al-utility">{allEntries.map(e=><div className="al-detail-row" key={e.kind+e.id}><span>{e.title}</span><div><button disabled={busy} onClick={()=>void perform(async()=>{
          if(e.kind==="document"){const d=documents.find(d=>d.id===e.id);if(d)await api.updateDocument({...d,isTrashed:false});}
          else {const s=studySets.find(s=>s.id===e.id);if(s)await api.updateStudySet({...s,isTrashed:false});}await refreshLibrary();
        })}>{t("恢复","Restore")}</button><button className="al-danger" onClick={()=>setSheet({type:"purge",entries:[e]})}>{t("永久删除","Delete permanently")}</button></div></div>)}</div>:empty(allTrashedEntries.length>0?t("没有匹配的回收站项目","No matching items in Trash"):t("回收站为空","Trash is empty"),allTrashedEntries.length>0?t("清除搜索","Clear search"):undefined,allTrashedEntries.length>0?()=>{setQuery("");setFind(false);}:undefined))}
      </div>
    </main>
    {menu && <ActionMenu {...menu} close={closeMenu}/>}
    {sheet && <LibrarySheet key={JSON.stringify(sheet)} request={sheet} close={()=>setSheet(null)} completed={()=>{setSheet(null);setSelect(false);selectOne([]);}}/>}
    <Suspense fallback={null}>{packageOwner && <LibraryPackageExport owner={packageOwner} onClose={() => setPackageOwner(null)}/>}
    {pdfOwner && <DocumentPdfExport title={pdfOwner.title} documentId={pdfOwner.kind === "document" ? pdfOwner.id : undefined}
      studySetId={pdfOwner.kind === "study" ? pdfOwner.id : undefined} onClose={() => setPdfOwner(null)}/>}</Suspense>
    {appearance && <ThemePopover anchor="left" onClose={()=>setAppearance(false)}/>}
    {dragging && <div className="al-drop" role="status">{t("松开以导入文档","Drop to import documents")}</div>}
  </div>;
}
