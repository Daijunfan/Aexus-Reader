import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { BookOpen, ChevronsUpDown, FileDown, Globe, Home, Maximize2, Minimize2, Network, PanelLeft, Plus, X } from "lucide-react";
import { open as openFiles } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { useLiveCommands } from "../../store/liveCommands";
import { assertLiveDocument, readerBoolean, renderedTabs, reorderedTabs, confirmReaderChrome, confirmStandaloneTabs,
  getStandaloneReaderTabIDs, setStandaloneReaderTabs as setOpenIds, useStandaloneReaderTabs } from "./DirectReaderControls";
import { useAexusStore } from "../../store/useAexusStore";
import type { PresentationRequest } from "../../types/presentation";
import { finishPresentation } from "../../store/presentationAck";
import { useText } from "../../store/i18n";
import type { Excerpt, ReaderToolMode } from "../../types/aexus";
import { ThemePopover } from "../common/ThemePopover";
import { DocumentReaderPane, supportedReaderTools } from "./DocumentReaderPane";
import { DocumentToolbar } from "./DocumentToolbar";
import { StudyResearchDrawer, runResearchBrowser } from "../study/StudyResearchDrawer";
import { DocumentAttachSheet } from "./DocumentAttachSheet";
import { DocumentPdfExport } from "./DocumentPdfExport";
import { DocumentBrowser, DocumentIcon } from "./DocumentBrowser";
import "./DocumentWorkspace.css";

interface Props { documentId: string; initialPage?: number }

export function DocumentWorkspace({ documentId, initialPage }: Props) {
  const { documents, folders, ready, platform, settings, setSetting, setRoute, refreshLibrary, showToast } = useAexusStore();
  const t = useText();
  const docs = documents.filter(d => !d.isTrashed);
  const doc = docs.find(d => d.id === documentId);
  const openIds = useStandaloneReaderTabs();
  const sidebar = (settings["reader.library-visible"] ?? settings["reader.library_visible"]) === "true";
  const immersive = settings["reader.immersive"] === "true";
  const showTabs = (settings["reader.shows-tabs"] ?? settings["reader.shows_tabs"]) !== "false";
  const research = (settings["reader.inspector-visible"] ?? settings["reader.inspector_visible"]) === "true";
  const [researchRequest,setResearchRequest] = useState<{id:string;text:string} | null>(null);
  const [sourceExcerpts,setSourceExcerpts] = useState<{docId:string;rows:Excerpt[]} | null>(null);
  const [excerptRevision,setExcerptRevision] = useState(0);
  const selectedTerm = useRef("");
  const root = useRef<HTMLElement>(null);
  function changeVisibility(key: string, value: boolean) {
    void setSetting(key,String(value)).catch(error => showToast(String(error)));
  }
  const setSidebar = (value: boolean) => { if(value !== sidebar) changeVisibility("reader.library-visible",value); };
  const setImmersive = (value: boolean) => { if(value !== immersive) changeVisibility("reader.immersive",value); };
  const [surface, setSurface] = useState<"picker" | "appearance" | "attach" | "pdf-export" | null>(null);
  const [tool, setTool] = useState<ReaderToolMode>("selectText");
  const [color, setColor] = useState(1);
  const [pageJumpOwner,setPageJumpOwner]=useState<string|null>(null);
  const [jump, setJump] = useState<{ documentId: string; pageIndex: number; excerptId?:string; nonce: number } | null>(null);
  const researchLocation = useRef<{docId:string;pageIndex:number;excerptId?:string} | null>(null);
  const [importing, setImporting] = useState(false);
  const importLock = useRef(false);
  const menu = useRef<HTMLDivElement>(null);
  const [appearanceRequest, setAppearanceRequest] = useState<PresentationRequest | null>(null);
  const pendingAppearance = useRef<PresentationRequest | null>(null);
  const mountedDocument = useRef<string | null>(documentId);
  const tabs = useRef<HTMLDivElement>(null);
  const [tabOrderDrag, setTabOrderDrag] = useState<string | null>(null);
  const pageNonce = useRef(0);

  useEffect(() => {
    if (useAexusStore.getState().documents.some(d => d.id === documentId && !d.isTrashed)) setOpenIds(ids => ids.includes(documentId) ? ids : [...ids, documentId]);
    setSurface(null);
    setPageJumpOwner(null);
    const location = researchLocation.current;
    researchLocation.current = null;
    setJump(location?.docId === documentId ? {documentId, pageIndex:location.pageIndex, excerptId:location.excerptId, nonce:++pageNonce.current} : null);
    setTool("selectText");
  }, [documentId]);
  useEffect(() => {
    if (initialPage !== undefined && Number.isInteger(initialPage) && initialPage >= 0) {
      setJump({ documentId, pageIndex: initialPage, nonce: ++pageNonce.current });
    }
  }, [documentId, initialPage]);

  useEffect(() => {
    if (!research || immersive) return;
    let current = true;
    api.listExcerpts(null,documentId).then(rows => {
      if (current) setSourceExcerpts({docId:documentId,rows:rows.filter(ex => ex.documentID === documentId && !ex.studySetID)});
    }).catch(error => { if (current) showToast(String(error)); });
    return () => { current = false; };
  },[research,immersive,documentId,excerptRevision,showToast]);

  const visibleIds = openIds.filter(id => docs.some(d => d.id === id));
  if (doc && !visibleIds.includes(doc.id)) visibleIds.push(doc.id);
  const tabCount=visibleIds.length;
  useLayoutEffect(()=>{
    const strip=tabs.current;
    if (!strip || !tabCount) return;
    function fit() {
      if (!strip) return;
      const width=strip.clientWidth;
      if (!width) return;
      const fitted=Math.max(136,Math.min(340,Math.floor(width/tabCount)));
      strip.style.setProperty("--doc-tab-width",fitted+"px");
      const active=strip.querySelector<HTMLElement>(".doc-ws-tab.active");
      if (active && strip.scrollWidth>width) {
        const offset=active.getBoundingClientRect().left-strip.getBoundingClientRect().left;
        strip.scrollLeft+=offset+(active.offsetWidth-width)/2;
      }
    }
    fit();
    const resize=new ResizeObserver(fit);
    resize.observe(strip);
    return ()=>resize.disconnect();
  },[documentId,tabCount,showTabs,immersive,ready]);
  const goHome = () => setRoute({ kind: "library", section: "documents" });
  const openDoc = (id: string) => {
    setSurface(null);
    setOpenIds(ids => ids.includes(id) ? ids : [...ids, id]);
    setRoute({ kind: "document", documentId: id });
  };
  function closeTab(id: string) {
    const ids = getStandaloneReaderTabIDs();
    const index = ids.indexOf(id);
    if (index < 0) return;
    const next = ids.filter(v => v !== id);
    setOpenIds(next);
    if (id !== documentId) return;
    if (next.length) openDoc(next[Math.min(index, next.length - 1)]);
    else goHome();
  }

  const importFiles = useCallback(async () => {
    if (importLock.current) return;
    const origin = useAexusStore.getState().route;
    importLock.current = true;
    setImporting(true);
    try {
      const selected = await openFiles({ multiple: true, directory: false, title: t("导入文档", "Import documents") });
      if (!selected) return;
      const imported: string[] = [];
      const failures: string[] = [];
      for (const path of Array.isArray(selected) ? selected : [selected]) {
        try {
          imported.push((await api.importDocument(path, useAexusStore.getState().activeFolderId)).id);
        } catch (err) {
          failures.push(path.split(/[\\/]/).pop() + " · " + String(err));
        }
      }
      if (imported.length) {
        await refreshLibrary();
        if (useAexusStore.getState().route === origin) {
          setOpenIds(ids => [...new Set([...ids, ...imported])]);
          setSurface(null);
          setRoute({ kind: "document", documentId: imported[0] });
        }
      }
      if (failures.length) showToast(failures.join("\n"));
    } catch (err) {
      showToast(String(err));
    } finally {
      importLock.current = false;
      setImporting(false);
    }
  }, [refreshLibrary, setRoute, showToast, t]);

  useEffect(() => {
    mountedDocument.current = documentId;
    return () => {
      const pending = pendingAppearance.current;
      mountedDocument.current = null;
      if (pending) queueMicrotask(() => {
        if (mountedDocument.current !== documentId && pendingAppearance.current === pending) {
          pendingAppearance.current = null;
          finishPresentation(pending, false, "Document reader left before appearance was applied");
        }
      });
    };
  }, [documentId]);

  useEffect(() => {
    if (!appearanceRequest || pendingAppearance.current !== appearanceRequest) return;
    const contextMatches = !!doc && (!appearanceRequest.documentID || appearanceRequest.documentID === doc.id);
    const present = surface === "appearance" && !!menu.current?.querySelector("dialog.ax-theme-right[open]");
    const applied = contextMatches && present === appearanceRequest.isPresented;
    pendingAppearance.current = null;
    finishPresentation(appearanceRequest, applied, applied ? undefined : "Document appearance did not reach the requested state");
  }, [appearanceRequest, surface, doc]);

  const requestPageJump=useCallback(async()=>{
    if (!doc || doc.format==="media" || importLock.current) return;
    const id=doc.id;
    setSurface(null);
    if (immersive) {
      try {await setSetting("reader.immersive","false");}
      catch(error) {showToast(String(error));return;}
    }
    if (mountedDocument.current===id) setPageJumpOwner(id);
  },[doc,immersive,setSetting,showToast]);

  useEffect(()=>{
    if (!pageJumpOwner) return;
    if (pageJumpOwner!==documentId || surface) {setPageJumpOwner(null);return;}
    if (immersive) return;
    const frame=requestAnimationFrame(()=>{
      if (mountedDocument.current===pageJumpOwner && !document.querySelector("dialog[open]")) {
        window.dispatchEvent(new CustomEvent("aexus-reader-jump",{detail:{documentID:pageJumpOwner}}));
      }
      setPageJumpOwner(null);
    });
    return ()=>cancelAnimationFrame(frame);
  },[pageJumpOwner,documentId,surface,immersive]);

  useEffect(() => {
    function nativeAction(ev: Event) {
      const id = (ev as CustomEvent<string>).detail;
      if (window.document.querySelector("dialog[open]")) return;
      if (id === "view.toggle_sidebar") { setImmersive(false); setSidebar(!sidebar); }
      if (id === "file.import_docs") void importFiles();
      if (id === "export.pdf" && useAexusStore.getState().route.kind === "document") {
        if (doc?.format === "pdf") setSurface("pdf-export");
        else showToast(t("请先打开 PDF 文档。","Open a PDF document to export it."));
      }
    }
    function presentation(ev: Event) {
      const request = (ev as CustomEvent<PresentationRequest>).detail;
      if (!request || request.surface !== "appearance") return;
      if (request.studySetID || (request.documentID && request.documentID !== documentId)) {
        finishPresentation(request, false, "Appearance request belongs to another document");
        return;
      }
      const old = pendingAppearance.current;
      if (old && old.id !== request.id) finishPresentation(old, false, "Document appearance request superseded");
      pendingAppearance.current = request;
      setAppearanceRequest(request);
      if (request.isPresented) {
        setImmersive(false);
        setSurface("appearance");
      } else {
        setSurface(current => current === "appearance" ? null : current);
      }
    }
    function key(ev: KeyboardEvent) {
      if (ev.defaultPrevented || ev.isComposing || ev.keyCode === 229 || window.document.querySelector("dialog[open]")) return;
      const target = ev.target instanceof HTMLElement ? ev.target : null;
      if (ev.key === "Escape" && (surface || immersive)) {
        ev.preventDefault();
        if (surface) setSurface(null); else setImmersive(false);
        return;
      }
      if (target?.closest('input,textarea,select,[contenteditable="true"],[role="menu"],[role="dialog"]')) return;
      if (useAexusStore.getState().showOmniSearch || useAexusStore.getState().showShortcuts) return;
      if (doc && (ev.metaKey || ev.ctrlKey) && ev.shiftKey && !ev.altKey && (ev.code === "KeyM" || ev.key.toLowerCase() === "m")) {
        if (ev.repeat || surface || importLock.current || document.querySelector('[aria-modal="true"]')) return;
        ev.preventDefault();
        ev.stopImmediatePropagation();
        const enabled=useAexusStore.getState().settings["excerpt.recall-mask"]!=="true";
        void setSetting("excerpt.recall-mask",String(enabled)).then(()=>{
          showToast(enabled?t("已开启荧光笔遮挡回忆模式","Recall mask enabled"):t("已关闭荧光笔遮挡回忆模式","Recall mask disabled"));
        }).catch(error=>showToast(String(error)));
        return;
      }
      if ((ev.ctrlKey || ev.metaKey) && ev.key.toLowerCase() === "g" && !ev.altKey && !ev.shiftKey) {
        if (ev.repeat || !doc || doc.format === "media") return;
        ev.preventDefault();
        void requestPageJump();
      }
    }
    function outside(ev: PointerEvent) {
      if (ev.target instanceof Element && ev.target.closest("[data-doc-popover-toggle]")) return;
      if (surface === "appearance" && ev.target instanceof Node && !menu.current?.contains(ev.target)) setSurface(null);
    }
    window.addEventListener("aexus-menu-action", nativeAction);
    window.addEventListener("aexus-presentation", presentation);
    window.addEventListener("keydown", key);
    window.addEventListener("pointerdown", outside);
    return () => {
      window.removeEventListener("aexus-menu-action", nativeAction);
      window.removeEventListener("aexus-presentation", presentation);
      window.removeEventListener("keydown", key);
      window.removeEventListener("pointerdown", outside);
    };
  }, [doc, documentId, surface, immersive, sidebar, importFiles, requestPageJump, setSetting, showToast, t]);

  useLiveCommands(request => {
    const aliases: Record<string,string> = {tabs:"reader.tabs",research:"reader.research",
      "reader.list-tabs":"app.reader-tabs","reader.select-tab":"app.select-reader-doc","reader.close-tab":"app.close-reader-doc"};
    const command = aliases[request.command] ?? request.command;
    const appTabs = ["app.reader-tabs","app.select-reader-doc","app.close-reader-doc"].includes(command);
    const reorder = ["tab-reorder","reader.tab-reorder","reader.tabs-reorder"].includes(command);
    const options: Record<string,{key:string;current:boolean;selector:string}> = {
      "reader.tabs": {key:"reader.shows-tabs",current:showTabs,selector:".doc-ws-tabs"},
      "reader.library": {key:"reader.library-visible",current:sidebar,selector:".doc-sidebar"},
      "reader.immersive": {key:"reader.immersive",current:immersive,selector:".doc-immersive-exit"},
    };
    options["reader.inspector"] = {key:"reader.inspector-visible",current:research,selector:".study-research"};
    const option = Object.hasOwn(options,command) ? options[command] : undefined;
    if (!appTabs && !reorder && !option && command !== "reader.research" && command !== "reader.browser") return undefined;
    const host = assertLiveDocument(request,root.current,documentId);
    // Menus and file dialogs retain ownership of their current interaction.
    if (!doc || surface || importing || host.querySelector('[role="dialog"],[role="menu"]')) throw new Error("The document reader is unavailable or busy");
    if (appTabs) {
      const keys = Object.keys(request.args);
      if (command === "app.reader-tabs") {
        if (keys.length || request.documentID) throw new Error("reader-tabs accepts no arguments");
        return confirmStandaloneTabs(request,documentId,visibleIds);
      }
      const target = request.args.documentID;
      if (keys.length !== 1 || !target?.trim() || (request.documentID && request.documentID !== target)) {
        throw new Error("Specify exactly one documentID");
      }
      return (async () => {
        await refreshLibrary();
        assertLiveDocument(request,root.current,documentId);
        if (host.querySelector('[role="dialog"],[role="menu"]') || importLock.current) throw new Error("The reader is busy");
        const ids = getStandaloneReaderTabIDs();
        const index = ids.indexOf(target);
        if (index < 0) throw new Error("Reader tab not found");
        if (command === "app.select-reader-doc") {
          if (target !== documentId) openDoc(target);
          return confirmStandaloneTabs(request,target,ids);
        }
        const remaining = ids.filter(id => id !== target);
        const active = target === documentId ? remaining[Math.min(index,remaining.length-1)] ?? null : documentId;
        closeTab(target);
        return confirmStandaloneTabs(request,active,remaining);
      })();
    }
    const target = request.documentID || request.args.documentID || request.args.documentId;
    if (reorder) {
      if (!target || !showTabs || immersive || !tabs.current?.getClientRects().length) throw new Error("Reordering needs an open, visible reader tab");
      const previous = renderedTabs(host);
      if (previous.join("|") !== visibleIds.join("|")) throw new Error("Tab order is changing");
      const next = reorderedTabs(previous,target,request.args);
      setOpenIds(next);
      return confirmReaderChrome(request,host,documentId,() => {
        const actual = renderedTabs(host);
        return actual.length === next.length && actual.every((id,i) => id === next[i]);
      }).then(() => ({activeDocumentID:documentId,openDocumentIDs:renderedTabs(host)}));
    }
    if (target && target !== documentId) throw new Error("Open the requested document first");
    const openResearch = async () => {
      if (immersive) await setSetting("reader.immersive","false");
      assertLiveDocument(request,host,documentId);
      if (!research) await setSetting("reader.inspector-visible","true");
      await confirmReaderChrome(request,host,documentId,() => {
        const drawer = host.querySelector<HTMLElement>(".study-research[data-browser-owner]");
        return drawer?.dataset.browserOwner === documentId && drawer.dataset.browserDocument === documentId && !!drawer.getClientRects().length;
      });
    };
    if (command === "reader.browser") {
      return runResearchBrowser({...request,documentID:documentId},openResearch);
    }
    if (command === "reader.research") {
      const text = request.args.text ?? request.args.value ?? request.args.query;
      if (!text?.trim()) throw new Error("Research requires a non-empty query");
      return (async () => {
        await openResearch();
        assertLiveDocument(request,host,documentId);
        setResearchRequest({id:request.id,text});
        const result = () => {
          const drawer = host.querySelector<HTMLElement>(".study-research");
          const input = drawer?.querySelector<HTMLTextAreaElement>(".study-research-query");
          return drawer?.dataset.researchRequest === request.id && drawer.getClientRects().length && input ? input.value : null;
        };
        await confirmReaderChrome(request,host,documentId,() => result() === text.replace(/\r\n?/g,"\n"));
        return {activeDocumentID:documentId,research:{requestId:request.id,query:result(),visible:true}};
      })();
    }
    if (!option) return undefined;
    if (immersive && command !== "reader.immersive") throw new Error("Exit immersive reading before changing hidden controls");
    const next = request.args.value === undefined ? option.current : readerBoolean(request.args.value,option.current);
    return (async () => {
      if (next !== option.current) await setSetting(option.key,String(next));
      await confirmReaderChrome(request,host,documentId,() => {
        const control = host.querySelector<HTMLElement>(option.selector);
        return Boolean(control?.getClientRects().length) === next;
      });
      return {activeDocumentID:documentId, preference:option.key, value:next};
    })();
  });

  if (!doc) return <section className="doc-missing" aria-live="polite"><BookOpen size={28} />
    <strong>{ready ? t("此文档已不可用", "Document unavailable") : t("正在打开文档…", "Opening document…")}</strong>
    <button onClick={goHome}>{t("返回文档库", "Back to library")}</button></section>;

  const supported=supportedReaderTools(doc.format);
  const activeTool=supported.includes(tool)?tool:"hand";
  function captureSelection() {
    const selection=window.getSelection();
    selectedTerm.current=selection?.anchorNode && root.current?.querySelector(".ar-reader")?.contains(selection.anchorNode) ? selection.toString().trim() : "";
  }
  function toggleResearch() {
    if (!research && selectedTerm.current) setResearchRequest({id:crypto.randomUUID(),text:selectedTerm.current});
    changeVisibility("reader.inspector-visible",!research);
  }
  function enterImmersive() { setSurface(null);setImmersive(true); }
  const tabStrip = <div className="doc-ws-tabs" ref={tabs} role="tablist" aria-label={t("已打开的文档", "Open documents")}>
    {visibleIds.map(id => {
      const tab = docs.find(d => d.id === id)!;
      return <div key={id} className={"doc-ws-tab" + (id === documentId ? " active" : "")} draggable
        onDragStart={e => { setTabOrderDrag(id); e.dataTransfer.setData("text/plain", id); }}
        onDragEnd={() => setTabOrderDrag(null)} onDragOver={e => { if (tabOrderDrag) e.preventDefault(); }}
        onDrop={e => {
          if (!tabOrderDrag || tabOrderDrag === id) return;
          e.preventDefault();
          const next = visibleIds.filter(v => v !== tabOrderDrag);
          next.splice(visibleIds.indexOf(id), 0, tabOrderDrag);
          setOpenIds(next); setTabOrderDrag(null);
        }}>
        <button role="tab" data-document-id={id} aria-selected={id === documentId} title={tab.title} onClick={() => openDoc(id)}
          onKeyDown={e => {
            if (e.key === "Delete") { e.preventDefault(); closeTab(id); return; }
            if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
            e.preventDefault(); e.stopPropagation();
            const next = (visibleIds.indexOf(id) + (e.key === "ArrowLeft" ? -1 : 1) + visibleIds.length) % visibleIds.length;
            openDoc(visibleIds[next]);
            tabs.current?.querySelectorAll<HTMLButtonElement>('[role="tab"]')[next]?.focus();
          }}><DocumentIcon doc={tab} /><span>{tab.title}</span></button>
        <button className="doc-tab-close" aria-label={t("关闭", "Close") + " " + tab.title} onClick={() => closeTab(id)}><X size={12} /></button>
      </div>;
    })}
  </div>;
  const browserProps = { docs, folders, current: documentId, openIds: visibleIds, importing, onOpen: openDoc, onImport: importFiles, translate: t };
  return <section ref={root} data-active-document={documentId} data-open-reader-tabs={JSON.stringify(visibleIds)} className="doc-ws" aria-label={t("文档阅读器", "Document reader")}>
    {!immersive && <header className={"doc-ws-title" + (platform === "macos" ? " mac" : "")} data-tauri-drag-region>
      <div><button className="doc-icon" aria-pressed={sidebar} title={t("文档侧栏", "Document sidebar")} aria-label={t("文档侧栏", "Document sidebar")} onClick={() => setSidebar(!sidebar)}><PanelLeft size={17} /></button>
        <button className="doc-icon" aria-label={t("返回文档库", "Back to library")} title={t("返回文档库", "Back to library")} onClick={goHome}><Home size={16} /></button>
        <span className="doc-mode">{t("文档", "Document")}</span></div>
      <strong data-tauri-drag-region title={doc.title}>{doc.title}</strong>
      <button className="doc-text-btn" onClick={() => setSurface("attach")}><Network size={14} />{t("加入学习集", "Add to study set")}</button>
    </header>}
    <div className="doc-ws-body">
      {sidebar && !immersive && <DocumentBrowser {...browserProps} kind="sidebar" onClose={() => setSidebar(false)} />}
      <main className="doc-ws-stage">
        <DocumentReaderPane key={doc.id} document={doc} studySetId="" toolMode={activeTool}
          onToolChange={setTool} onExcerptCreated={()=>setExcerptRevision(v=>v+1)} activeColorIndex={color} onSelectColor={setColor} initialPage={initialPage} jumpRequest={jump?.documentId === documentId ? jump : null} immersive={immersive}
          onDocumentUpdated={() => { void refreshLibrary().catch(err => showToast(String(err))); }}
          headerCenter={showTabs ? tabStrip : undefined}
          directToolbar={actions=><DocumentToolbar format={doc.format} actions={actions} tool={activeTool} onTool={setTool}
            appearance={surface==="appearance"} onAppearance={()=>setSurface(current=>current==="appearance"?null:"appearance")}
            onImmersive={enterImmersive} research={research} captureSelection={captureSelection} onResearch={toggleResearch}/>}
          directMoreItems={dismiss=><>
            <button onClick={()=>{dismiss();enterImmersive();}}><Maximize2 size={14}/>{t("沉浸阅读","Immersive reading")}</button>
            <button onPointerDown={captureSelection} onClick={()=>{dismiss();toggleResearch();}}><Globe size={14}/>{t("研究","Research")}</button>
            {doc.format!=="media" && <button onClick={()=>{dismiss();void requestPageJump();}}>{t("跳转到页","Go to page")}</button>}
            {doc.format==="pdf" && <button onClick={()=>{dismiss();setSurface("pdf-export");}}><FileDown size={14}/>{t("导出 PDF","Export PDF")}</button>}
          </>}
          headerRightExtra={<>{showTabs && <label className="doc-ws-open-tabs" title={t("打开的标签列表", "Select an open tab")}>
            <ChevronsUpDown size={15} /><select value={documentId} onChange={e => openDoc(e.target.value)} aria-label={t("打开的标签列表", "Select an open tab")}>
              {visibleIds.map(id => <option key={id} value={id}>{docs.find(d => d.id === id)?.title}</option>)}
            </select></label>}
            <button className="doc-icon" aria-label={t("打开文档", "Open document")} title={t("打开文档", "Open document")}
              onClick={() => setSurface("picker")}><Plus size={17} /></button></>} />
        {immersive && <button className="doc-immersive-exit" onClick={() => setImmersive(false)} title={t("退出沉浸阅读 (Esc)", "Exit immersive reading (Esc)")} aria-label={t("退出沉浸阅读", "Exit immersive reading")}><Minimize2 size={17} /></button>}
        {surface === "appearance" && <div ref={menu} className="doc-ws-pop"><ThemePopover anchor="right" onClose={() => setSurface(null)} reading={{documentId:doc.id, colorIndex:color, onColor:setColor, continuousPdfSpread:true, markdownPaging:true}} /></div>}
      </main>
      {research && !immersive && <StudyResearchDrawer study={null} documents={documents}
        excerpts={sourceExcerpts?.docId === documentId ? sourceExcerpts.rows : []} activeDocumentId={documentId}
        request={researchRequest} onClose={()=>{changeVisibility("reader.inspector-visible",false);setResearchRequest(null);}}
        onJump={(id,pageIndex,excerptId)=>{
          if (!docs.some(d=>d.id === id)) {showToast(t("找不到原文文档","Source document unavailable"));return;}
          if (id === documentId) {setJump({documentId:id,pageIndex,excerptId,nonce:++pageNonce.current});return;}
          researchLocation.current={docId:id,pageIndex,excerptId};
          openDoc(id);
        }}/>}
    </div>
    {surface === "picker" && <DocumentBrowser {...browserProps} kind="picker" onClose={() => setSurface(null)} />}
    {surface === "pdf-export" && doc.format === "pdf" && <DocumentPdfExport key={doc.id} documents={[doc]} activeDocumentId={doc.id} onClose={()=>setSurface(null)}/>}
    {surface === "attach" && <DocumentAttachSheet key={doc.id} doc={doc} translate={t} onDismiss={() => setSurface(null)} />}
  </section>;
}
