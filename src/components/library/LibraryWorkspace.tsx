import { useCallback, useEffect, useMemo, useRef, useState, type MouseEvent } from "react";
import { BookCopy, ChevronDown, ChevronLeft, FolderSearch, PanelLeft, Plus, Search, X } from "lucide-react";
import { open, save } from "@tauri-apps/plugin-dialog";
import { getCurrentWebview } from "@tauri-apps/api/webview";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { useLiveCommands } from "../../store/liveCommands";
import { librarySelectionKind, prepareLibrarySnapshot, selectLibraryCard } from "./librarySnapshots";
import { finishPresentation } from "../../store/presentationAck";
import type { PresentationRequest } from "../../types/presentation";
import type { AexusDocument, DocumentFormat, Flashcard, LibraryCategory, StudySet } from "../../types/aexus";
import { ThemePopover } from "../common/ThemePopover";
import { DocumentPdfExport } from "../common/DocumentPdfExport";
import { LibraryPackageExport, type PackageOwner } from "./LibraryPackageExport";
import { ActionMenu, type LibraryAction } from "./LibraryControls";
import { LibrarySidebar, type LibSection } from "./LibrarySidebar";
import { ShelfItem, DocumentShelfItem, DocumentCover, FolderCover, formatName, invalidateDocumentCovers } from "./ShelfItem";
import { LibrarySheet, type Entry, type SheetRequest } from "./LibrarySheet";
import { BackupLibrary, VersionLibrary } from "./LibraryUtilities";
import { LibraryGlyph } from "./LibraryGlyph";
import "./library.css";

const packageExtensions = ["xmind","opkg","marginpkg","marginnotes","json"];
const documentExtensions = ["pdf","epub","md","markdown","txt","html","htm","rtf","csv","docx","doc","pptx","ppt","xlsx","xls","png","jpg","jpeg","webp","gif","bmp","tif","tiff","heic","mp4","mov","m4v","mp3","m4a","wav","ogg","webm"];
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
type Scope = "all" | "pinned" | "recent" | "uncategorized" | "unread" | "reading" | "completed" | "linked" | "bookmarked";

export function LibraryWorkspace() {
  const t = useText();
  const { route, setRoute, documents, folders, studySets, stats, theme, platform, activeFolderId, activeTag, setActiveFolderId, setActiveTag, setShowShortcuts, setShowOmniSearch, refreshLibrary, showToast } = useAexusStore();
  const section = route.kind === "library" ? route.section : "documents";
  const [snapshotRequest,setSnapshotRequest] = useState("");
  const libraryRoot = useRef<HTMLDivElement>(null);
  const anchorSelection = useRef<string | null>(null);
  const [sidebar,setSidebar] = useState(true);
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
  const [sort,setSort] = useState<"recent"|"created"|"name"|"updated"|"progress"|"size"|"pages">("recent");
  const [reverse,setReverse] = useState(false);
  const [view,setView] = useState<"grid"|"rows">("grid");
  const [select,setSelect] = useState(false);
  const [selected,setSelected] = useState<string[]>([]);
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
  const [categories,setCategories] = useState<LibraryCategory[]>([]);
  const [catalogStatus,setCatalogStatus] = useState<"loading"|"ready"|"failed">("loading");
  useEffect(()=>{
    let live=true;
    setCatalogStatus("loading");
    void api.listLibraryCategories().then(list=>{if(live){setCategories(list);setCatalogStatus("ready");}}).catch(error=>{if(live){setError(String(error));setCatalogStatus("failed");}});
    return ()=>{live=false;};
  },[stats]);
  const activeCategoryScope = useMemo(()=>{
    if(!activeTag)return null;
    const names=new Set([activeTag]);
    for(const name of names)for(const item of categories)if(item.parentName===name)names.add(item.name);
    return names;
  },[activeTag,categories]);
  const upperQuery=query.trim().toLocaleLowerCase();
  const match=(s:string) => s.toLocaleLowerCase().includes(upperQuery);
  const sections: Record<LibSection,string>={ documents:t("文档","Documents"), studySets:t("学习集库","Study sets"), review:t("复习卡片组","Review decks"), versions:t("版本库","Version history"), backup:t("备份与恢复","Backup and restore"), trash:t("回收站","Trash") };
  const folder=folders.find(f => f.id===activeFolderId);
  const title=section==="documents" ? folder?.name ?? (activeTag ? "# " + activeTag : sections.documents) : sections[section];
  const scopeNames: Record<Scope,string>={all:t("全部","All"),pinned:t("置顶","Pinned"),recent:t("最近阅读","Recently read"),uncategorized:t("无标签","Untagged"),unread:t("未读","Unread"),reading:t("在读","In progress"),completed:t("已读完","Completed"),linked:t("已关联学习集","In a study set"),bookmarked:t("有书签","Bookmarked")};
  const allEntries=section==="trash" ? [...documents.filter(d=>d.isTrashed).map(d=>({kind:"document" as const,id:d.id,title:d.title})),...studySets.filter(s=>s.isTrashed).map(s=>({kind:"study" as const,id:s.id,title:s.title}))].filter(e=>match(e.title)) : [];
  const folderScope = useMemo(() => {
    if (!activeFolderId) return null;
    const scope = new Set<string>([activeFolderId]);
    for (const id of scope) for (const f of folders) if (f.parentID === id) scope.add(f.id);
    return scope;
  }, [folders, activeFolderId]);
  const linkedDocs = useMemo(() => new Set(activeStudies.flatMap(study => study.documentIDs)), [activeStudies]);
  const visibleDocs = activeDocs.filter(doc => {
    if (folderScope && (!doc.folderID || !folderScope.has(doc.folderID))) return false;
    if (activeCategoryScope && !doc.tags.some(tag=>activeCategoryScope.has(tag))) return false;
    if (format !== "all" && doc.format !== format) return false;
    if (![doc.title, doc.filePath, ...doc.tags].some(match)) return false;
    switch (scope) {
      case "pinned": return doc.isPinned;
      case "recent": return (doc.lastOpenedAt ?? doc.updatedAt) >= Date.now() - 7 * 86400000;
      case "uncategorized": return !doc.tags.length;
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
      case "name": cmp = b.title.localeCompare(a.title, undefined, { numeric:true }); break;
      case "created": cmp = b.createdAt - a.createdAt; break;
      case "updated": cmp = b.updatedAt - a.updatedAt; break;
      case "pages": cmp = b.pageCount - a.pageCount; break;
      case "size": cmp = b.fileSize - a.fileSize; break;
      case "progress": cmp = b.readingProgress - a.readingProgress; break;
      case "recent": cmp = (b.lastOpenedAt ?? b.updatedAt) - (a.lastOpenedAt ?? a.updatedAt); break;
    }
    return (reverse ? -cmp : cmp) || a.id.localeCompare(b.id);
  });
  const subfolders=section==="documents" && !activeTag && format==="all" && scope==="all" ? folders.filter(f=>(f.parentID ?? null)===(activeFolderId ?? null) && match(f.name)) : [];
  const visibleStudies=activeStudies.filter(s => {
    if (!(match(s.title) || s.tags.some(match)) || (activeCategoryScope && !s.tags.some(tag=>activeCategoryScope.has(tag)))) return false;
    if (scope === "pinned") return s.isPinned;
    if (scope === "uncategorized") return !s.tags.length;
    if (scope === "recent") return s.updatedAt >= Date.now() - 7 * 86400000;
    return true;
  }).sort((a,b)=>Number(b.isPinned)-Number(a.isPinned) || (sort==="name" ? a.title.localeCompare(b.title) : b.updatedAt-a.updatedAt)*(reverse?-1:1));
  function navigate(to:LibSection,id:string|null=null,tag?:string) {
    if(tag) setActiveTag(tag); else setActiveFolderId(id);
    setMenu(null); setRoute({kind:"library",section:to}); setQuery(""); setFind(false); setScope("all"); setFormat("all"); setSelected([]); setSelect(false); setError("");
  }
  useEffect(() => {anchorSelection.current=null;setSelected([]);setSelect(false);setQuery("");setFind(false);setError("");},[section,activeFolderId,activeTag]);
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
  async function importPaths(paths: string[], dest: string | null, forcePackage = false) {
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
          if (paths.length === 1) openAfter = { kind:imported.kind, id:imported.value.id };
        } else {
          await api.importDocument(path, dest);
          importedCount++;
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
    else if (openAfter) openEntry(openAfter);
  }

  function importFiles(mode: "all" | "packages" | "directory" = "all") {
    void perform(async () => {
      const picked = mode === "directory"
        ? await open({ title:t("选择笔记包目录", "Choose notebook package folders"), directory:true, multiple:true, canCreateDirectories:false })
        : await open({
            multiple:true,
            title:mode === "packages" ? t("选择笔记包文件","Choose notebook package files") : t("导入文档或笔记包","Import documents or notebook packages"),
            filters:[{ name:t("支持的文件","Supported files"), extensions:mode === "packages" ? packageExtensions : [...documentExtensions, ...packageExtensions] }]
          });
      if (picked) await importPaths(Array.isArray(picked) ? picked : [picked], activeFolderId, mode !== "all");
    });
  }
  function packageImportMenu(anchor: DOMRect) {
    show(anchor, [
      action(t("选择笔记包文件…","Choose notebook package files…"), () => importFiles("packages")),
      action(t("选择笔记包目录…","Choose notebook package folders…"), () => importFiles("directory")),
    ]);
  }
  const dropHandler=useRef((paths:string[],dest:string|null)=>{});
  dropHandler.current=(paths,dest)=>{void perform(()=>importPaths(paths,dest));};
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
          dropHandler.current(payload.paths,dest);
        }}
      }).then(fn=>{if(disposed)fn();else release=fn;}).catch(e=>{if(!disposed)setError(String(e));});
    } catch(e){setError(String(e));}
    return ()=>{disposed=true;release?.();};
  },[]);
  function openEntry(entry:Entry) {
    if(entry.kind==="folder")navigate("documents",entry.id);
    else if(entry.kind==="document")setRoute({kind:"document",documentId:entry.id});
    else setRoute({kind:"study",studySetId:entry.id});
  }
  function action(title:string, run:()=>void, controlId?:string):LibraryAction { return {title,run,controlId}; }
  function show(anchor: DOMRect, items: LibraryAction[], surface?: string) {
    setMenu({ anchor, items, surface });
  }
  function rect(e:MouseEvent<HTMLElement>){return e.type==="contextmenu"?new DOMRect(e.clientX,e.clientY,0,0):e.currentTarget.getBoundingClientRect();}
  function newStudy(ids:string[]=[]){setSheet({type:"study",documents:ids,parent:activeFolderId});}
  function sortItems():LibraryAction[] {
    const names={recent:t("最近打开","Last opened"),size:t("文件大小","File size"),progress:t("阅读进度","Reading progress"),created:t("导入时间","Import date"),updated:t("修改时间","Modified"),name:t("名称","Name"),pages:t("页数","Pages")};
    return [...(Object.keys(names) as Array<keyof typeof names>).map(s=>action((sort===s?"✓  ":"")+names[s],()=>setSort(s))),action(t("反转顺序","Reverse order"),()=>setReverse(!reverse))];
  }
  function filterItems():LibraryAction[] {
    const tags = [...new Set((section === "documents" ? activeDocs : activeStudies).flatMap(record => record.tags))].sort((a,b)=>a.localeCompare(b));
    const scopes:Scope[] = section === "documents" ? Object.keys(scopeNames) as Scope[] : ["all","recent","pinned","uncategorized"];
    const formats:Format[]=section === "documents" ? ["all","pdf","epub","markdown","image","media"] : [];
    return [...formats.map(f=>action((format===f?"✓  ":"")+(f==="all"?t("所有格式","All formats"):f==="image"?t("图像","Images"):f==="media"?t("媒体","Media"):formatName[f]),()=>setFormat(f))),
      ...scopes.map(s=>action((scope===s?"✓  ":"")+scopeNames[s],()=>setScope(s))),
      ...tags.map(tag=>action((activeTag===tag?"✓  ":"")+"# "+tag,()=>setActiveTag(activeTag===tag ? null : tag))), action(t("重置","Reset"),clearFilters)];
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
  function primaryMenu(anchor:DOMRect) {
    if (section === "review") {
      const current = useAexusStore.getState();
      const reviewable = new Set((cards ?? []).map(card => card.studySetID));
      const due = new Set((cards ?? []).filter(card => card.dueAt <= Date.now()).map(card => card.studySetID));
      const deck = visibleStudies.find(set => due.has(set.id)) ?? visibleStudies.find(set => reviewable.has(set.id));
      const algorithms = [["fsrs","FSRS v5"],["sm2","SM-2"]];
      const scheduler = current.settings["review.algorithm"] || "fsrs";
      show(anchor,[
        {...action(deck && due.has(deck.id) ? t("开始到期复习","Start due review") : t("打开复习卡片组","Open review deck"),()=>{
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
  function shellItems():LibraryAction[]{
    return [action(t("新建文件夹…","New folder…"),()=>setSheet({type:"folder",parent:activeFolderId})),action(t("新建空白笔记本…","New blank notebook…"),()=>setSheet({type:"notebook",parent:activeFolderId}),"library.menu.createBlankNotebook"),action(t("新建学习集…","New study set…"),()=>newStudy(selected)),
      action(t("打开独立脑图…","Open mind map…"),()=>window.dispatchEvent(new CustomEvent("aexus-open-workbook"))),action(t("导入笔记包文件…","Import notebook package files…"),()=>importFiles("packages")),
      action(t("导入笔记包目录…","Import notebook package folders…"),()=>importFiles("directory")),
      action(t("全局搜索","Search library"),()=>setShowOmniSearch(true)),action(t("外观","Appearance"),()=>setAppearance(true),"reader.library.themeButton"),action(sections.trash,()=>navigate("trash"))];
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
          for (const format of ["xmind","md","opml","svg","apkg"]) {
            choices.push(action(format.toUpperCase(), () => void perform(async () => {
              const path = await save({ defaultPath:study.title.replace(/[\\\\/:*?"<>|]/g,"-") + "." + format, filters:[{name:format.toUpperCase(),extensions:[format]}] });
              if (path) await api.exportStudyFile(study.id,format,path,theme === "darkBlack" || theme === "softGray");
            })));
          }
        }
        show(anchor, choices);
      }));
    }
    actions.push({title:entry.kind==="folder"?t("删除文件夹…","Delete folder…"):t("移到回收站…","Move to trash…"),controlId:entry.kind==="document"?"reader.library.doc.trash":entry.kind==="study"?"reader.library.studySet.trash":undefined,destructive:true,run:()=>setSheet({type:entry.kind==="folder"?"purge":"trash",entries:[entry]})});
    show(anchor,actions);
  }
  useEffect(()=>{
    function nativeMenu(event:Event){
      const id=(event as CustomEvent<string>).detail;
      if(id==="view.toggle_sidebar")setSidebar(v=>!v);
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
  function selectOne(ids:string[]) {
    anchorSelection.current = ids[0] ?? null;
    setSelected(ids);
  }
  function activateCard(event:MouseEvent<HTMLButtonElement>, id:string, ordered:string[], open:()=>void) {
    if (platform === "macos" && event.ctrlKey) return;
    const toggle = platform === "macos" ? event.metaKey : event.ctrlKey;
    if (event.shiftKey) {
      const target = ordered.indexOf(id);
      const anchor = ordered.indexOf(anchorSelection.current ?? id);
      const from = anchor < 0 ? target : anchor;
      const range = ordered.slice(Math.min(from,target),Math.max(from,target)+1);
      if (!anchorSelection.current || anchor < 0) anchorSelection.current=id;
      setSelected(previous => toggle ? [...new Set([...previous.filter(key => ordered.includes(key)),...range])] : range);
    } else if (toggle || select) {
      anchorSelection.current = id;
      setSelected(previous => previous.includes(id) ? previous.filter(key => key !== id) : [...previous,id]);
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
  function documentCard(d:AexusDocument){
    const entry:Entry={kind:"document",id:d.id};
    const badge=d.format==="image"?t("图像","Image"):d.format==="media"?t("媒体","Media"):formatName[d.format];
    return <DocumentShelfItem key={d.id} doc={d} badge={badge} pageCount={d.format !== "image" && d.pageCount > 0 ? d.pageCount : undefined} pinned={d.isPinned} draggableId={d.id}
      kind="document" itemID={d.id} selected={selected.includes(d.id)} subtitle={folders.find(f=>f.id===d.folderID)?.name || d.tags[0]}
      onOpen={event => activateCard(event,d.id,visibleDocs.map(doc=>doc.id),()=>openEntry(entry))} onMenu={e=>entityMenu(entry,rect(e))}/>;
  }
  function studyCard(s:StudySet,review=false){
    const docs=s.documentIDs.map(id=>documents.find(d=>d.id===id && !d.isTrashed)).filter((d):d is AexusDocument=>Boolean(d)).slice(0,4);
    const entry:Entry={kind:"study",id:s.id};
    const deck=(cards ?? []).filter(c=>c.studySetID===s.id);
    const due=deck.filter(c=>c.dueAt<=Date.now()).length;
    return <ShelfItem key={s.id} kind={review ? "review" : "study"} itemID={s.id} selected={selected.includes(s.id)} moreControlId={(review ? "reader.library.reviewDeck.more." : "reader.library.studySet.more.") + s.id} openControlId={review ? "reader.review.deck." + s.id : undefined} title={s.title} subtitle={review ? due+" "+t("张待复习","due")+" · "+deck.length+" "+t("张卡片","cards") : s.documentIDs.length+" "+t("份关联文档","linked documents")} pinned={s.isPinned}
      onOpen={event=>activateCard(event,s.id,visibleStudies.map(study=>study.id),()=>review ? setRoute({kind:"review",studySetId:s.id}) : openEntry(entry))} onMenu={e=>{
        const anchor=rect(e);
        if(!review)entityMenu(entry,anchor);else show(anchor,[
          action(t("开始复习","Start review"),()=>setRoute({kind:"review",studySetId:s.id})),
          action(t("同步学习集卡片","Sync study cards"),()=>void perform(async()=>{await api.syncStudyFlashcards(s.id);setReviewReload(v=>v+1);await refreshLibrary();})),
          action(t("导出 Anki…","Export Anki…"),()=>void perform(async()=>{const path=await save({defaultPath:s.title.replace(/[\\/:*?"<>|]/g,"-")+".apkg",filters:[{name:"Anki",extensions:["apkg"]}]});if(path)await api.exportStudyFile(s.id,"apkg",path);} ))
        ]);
      }}>
      {docs.length>0 ? <span className={"al-mosaic al-count-"+docs.length}>{docs.map(d=><DocumentCover key={d.id} doc={d}/>)}</span> : <span className="al-set-book"><BookCopy size={38}/>{s.title}</span>}
    </ShelfItem>;
  }
  const viewItems=()=>[
    action((view==="grid"?"✓  ":"")+t("网格","Grid"),()=>setView("grid")),action((view==="rows"?"✓  ":"")+t("列表","List"),()=>setView("rows")),
    action(t("排序…","Sort…"),()=>show(headMenu.current?.getBoundingClientRect()??new DOMRect(),sortItems(),"library-sort"),"reader.library.sortMenu"),...shellItems()];
  const shelfClass=view==="grid"?"al-grid":"al-rows";
  const empty=(label:string,button?:string,run?:()=>void)=><div className="al-empty"><FolderSearch size={34} strokeWidth={1.25}/><h3>{label}</h3>{button && <button className="al-primary" onClick={run}>{button}</button>}</div>;
  const filtered=Boolean(query || format!=="all" || scope!=="all" || activeTag);
  function clearFilters(){setFind(false);setQuery("");setFormat("all");setScope("all");if(activeTag)setActiveTag(null);}
  const orderedIDs = (section === "documents" ? visibleDocs : visibleStudies).map(entry=>entry.id);
  const chosen = orderedIDs.filter(id=>selected.includes(id));
  const selectionActive = select || chosen.length > 0;
  const selectedEntries = chosen.map(id => ({kind:section === "documents" ? "document" as const : "study" as const,id}));
  const toggleSelection=()=>{setSelect(!selectionActive);selectOne([]);};
  return <div className="al-library" ref={libraryRoot} data-library-section={section} data-snapshot-request={snapshotRequest || undefined} aria-label={t("资料库","Library")}>
    {sidebar && <LibrarySidebar section={section} categories={categories} toggle={()=>setSidebar(false)} nav={navigate} newCategory={parentName=>setSheet({type:"newTag",parentName})}
      categoryMenu={(parentName,anchor)=>show(anchor,[action(t("新建子分类…","New subcategory…"),()=>setSheet({type:"newTag",parentName}))])} newFolder={()=>setSheet({type:"folder",parent:activeFolderId})}
      menuOpen={menu?.surface === "library-sidebar"} showMenu={anchor=>show(anchor,shellItems(),"library-sidebar")} folderMenu={(id,pos)=>entityMenu({kind:"folder",id},pos)}
      onMove={(id,folderId)=>void perform(async()=>{const d=documents.find(v=>v.id===id);if(d){await api.updateDocument({...d,folderID:folderId});await refreshLibrary();}})}/>}
    <main className="al-main">
      {platform==="macos" && <div className="al-safe" data-tauri-drag-region/>}
      <header className="al-header" data-tauri-drag-region>
        <div>{!sidebar && <button className="al-icon" data-control-id="reader.library.expandSidebarButton" aria-label={t("展开侧栏","Show sidebar")} onClick={()=>setSidebar(true)}><PanelLeft/></button>}
          {activeFolderId && section==="documents" && <button className="al-icon" aria-label={t("上一级","Parent folder")} onClick={()=>navigate("documents",folder?.parentID)}><ChevronLeft/></button>}</div>
        <h1 data-tauri-drag-region>{title}</h1>
        <div><button className="al-icon" data-control-id="reader.library.displayOptions" ref={headMenu} aria-haspopup="menu" aria-expanded={menu?.surface === "library-display" || menu?.surface === "library-sort"} aria-label={t("显示与操作","Display and actions")} onClick={e=>show(rect(e),viewItems(),"library-display")}><LibraryGlyph name="more" size={18.5}/></button>
          <button className="al-icon" data-control-id="reader.library.help" aria-label={t("快捷键帮助","Keyboard shortcuts")} onClick={()=>setShowShortcuts(true)}><LibraryGlyph name="help" size={18.5}/></button></div>
      </header>
      {["documents","studySets","review","trash"].includes(section) && <div className="al-actions">
        <div className="al-tools">{section!=="trash" && <button data-control-id="reader.library.batchSelectButton" aria-pressed={selectionActive} onClick={toggleSelection}>{selectionActive?t("完成","Done"):t("选择","Select")}</button>}
          {find ? <label className="al-find"><Search size={13}/><input data-control-id="reader.library.searchField" ref={search} aria-label={t("搜索","Search")} value={query} onChange={e=>setQuery(e.target.value)} onKeyDown={e=>{if(e.key==="Escape"){setFind(false);setQuery("");}}}/><button className="al-icon" aria-label={t("清除搜索","Clear search")} onClick={()=>{setQuery("");setFind(false);}}><X size={12}/></button></label> : <button className="al-icon al-search-toggle" aria-label={t("搜索","Search")} onClick={()=>setFind(true)}><LibraryGlyph name="search" size={18.5}/></button>}
        </div>
        {section!=="trash" && <button className="al-center-button" data-control-id="reader.library.filterButton" ref={filterButton} aria-haspopup="menu" aria-expanded={menu?.surface === "library-filter"} onClick={e=>show(rect(e),filterItems(),"library-filter")}>{format==="all"?scopeNames[scope]:formatName[format]}<ChevronDown size={10}/></button>}
        <div className="al-tools">{section!=="trash" && <button className="al-primary" data-control-id="reader.library.newButton" disabled={busy}
          aria-haspopup="menu" aria-expanded={menu?.surface === "library-review-options" || menu?.surface === "library-creation"}
          onClick={event=>primaryMenu(rect(event))}>{section !== "review" && <Plus size={17}/>}
          {section === "documents" ? t("导入","Import") : section === "review" ? t("复习","Review") : t("新建","New")}</button>}</div>
      </div>}
      {error && <div className="al-error al-alert" role="alert"><span>{error}</span><button aria-label={t("关闭","Dismiss")} onClick={()=>setError("")}><X size={15}/></button></div>}
      {busy && <p role="status" className="al-progress">{t("正在处理…","Working…")}</p>}
      {selectionActive && section !== "trash" && <div className="al-batch"><button onClick={()=>selectOne(chosen.length===orderedIDs.length ? [] : orderedIDs)}>{t("全选","Select all")}</button><span>{chosen.length} {t("项","selected")}</span>
        {section === "documents" && <button disabled={!chosen.length} onClick={()=>newStudy(chosen)}>{t("新建学习集","New study set")}</button>}
        {section === "review" && <button disabled={chosen.length!==1} onClick={()=>setRoute({kind:"review",studySetId:chosen[0]})}>{t("开始复习","Start review")}</button>}
        <button disabled={!chosen.length} onClick={()=>setSheet({type:"move",entries:selectedEntries})}>{t("移动","Move")}</button>
        <button disabled={!chosen.length} onClick={()=>setSheet({type:"batchTags",entries:selectedEntries})}>{t("标签","Tags")}</button>
        <button disabled={!chosen.length} onClick={()=>setSheet({type:"trash",entries:selectedEntries})}>{t("回收","Trash")}</button></div>}
      <div className="al-scroll" data-library-view={view} data-library-folder={activeFolderId ?? undefined} data-library-tag={activeTag ?? undefined} aria-busy={busy || catalogStatus === "loading" || (section === "review" && cards === null)} key={section + "-" + coverRevision}>
        {section==="documents" && <>
          {subfolders.length>0 && <section className="al-shelf"><h2>{t("文件夹","Folders")} · {subfolders.length}</h2><div className={shelfClass}>{subfolders.map(f=><div className="al-folder-tile" key={f.id} data-library-folder={f.id} onDragOver={e=>{if(e.dataTransfer.types.includes("application/x-aexus-document"))e.preventDefault();}}
            onDrop={e=>{const id=e.dataTransfer.getData("application/x-aexus-document");if(!id)return;e.preventDefault();const doc=documents.find(d=>d.id===id);if(doc)void perform(async()=>{await api.updateDocument({...doc,folderID:f.id});await refreshLibrary();});}}>
            <ShelfItem moreControlId={"reader.library.folder.more." + f.id} title={f.name} onOpen={()=>navigate("documents",f.id)} onMenu={e=>entityMenu({kind:"folder",id:f.id},rect(e))}><FolderCover/></ShelfItem></div>)}</div></section>}
          {visibleDocs.length>0 && <section className="al-shelf"><h2>{folder?.name || (activeTag?"# "+activeTag:scopeNames[scope])} · {visibleDocs.length} {t("个文档","documents")}</h2><div className={shelfClass}>{visibleDocs.map(documentCard)}</div></section>}
          {!visibleDocs.length && !subfolders.length && empty(filtered?t("没有匹配的文档","No matching documents"):t("暂无文档","No documents yet"),filtered?t("清除筛选","Clear filters"):t("导入文档…","Import documents…"),filtered?clearFilters:()=>importFiles())}
        </>}
        {section==="studySets" && (visibleStudies.length>0?<section className="al-shelf"><h2>{t("全部","All")} · {visibleStudies.length} {t("个学习集","study sets")}</h2><div className={shelfClass}>{visibleStudies.map(s=>studyCard(s))}</div></section>:empty(t("暂无匹配的学习集","No study sets found"),t("新建学习集…","New study set…"),()=>newStudy()))}
        {section==="review" && (cards===null ? <p role="status">{t("正在读取卡片…","Loading cards…")}</p> : visibleStudies.length>0?<section className="al-shelf"><h2>{t("学习集卡片组","Study decks")}</h2><div className={shelfClass}>{visibleStudies.map(s=>studyCard(s,true))}</div></section>:empty(t("暂无卡片组","No review decks"),t("前往学习集库","Open study sets"),()=>navigate("studySets")))}
        {section==="versions" && <VersionLibrary t={t}/>}
        {section==="backup" && <BackupLibrary t={t}/>}
        {section==="trash" && (allEntries.length?<div className="al-utility">{allEntries.map(e=><div className="al-detail-row" key={e.kind+e.id}><span>{e.title}</span><div><button disabled={busy} onClick={()=>void perform(async()=>{
          if(e.kind==="document"){const d=documents.find(d=>d.id===e.id);if(d)await api.updateDocument({...d,isTrashed:false});}
          else {const s=studySets.find(s=>s.id===e.id);if(s)await api.updateStudySet({...s,isTrashed:false});}await refreshLibrary();
        })}>{t("恢复","Restore")}</button><button className="al-danger" onClick={()=>setSheet({type:"purge",entries:[e]})}>{t("永久删除","Delete permanently")}</button></div></div>)}</div>:empty(t("回收站为空","Trash is empty")))}
      </div>
    </main>
    {menu && <ActionMenu {...menu} close={closeMenu}/>}
    {sheet && <LibrarySheet key={JSON.stringify(sheet)} request={sheet} close={()=>setSheet(null)} completed={()=>{setSheet(null);setSelect(false);setSelected([]);}}/>}
    {packageOwner && <LibraryPackageExport owner={packageOwner} onClose={() => setPackageOwner(null)}/>}
    {pdfOwner && <DocumentPdfExport title={pdfOwner.title} documentId={pdfOwner.kind === "document" ? pdfOwner.id : undefined}
      studySetId={pdfOwner.kind === "study" ? pdfOwner.id : undefined} onClose={() => setPdfOwner(null)}/>}
    {appearance && <ThemePopover anchor="left" onClose={()=>setAppearance(false)}/>}
    {dragging && <div className="al-drop" role="status">{t("松开以导入文档","Drop to import documents")}</div>}
  </div>;
}
