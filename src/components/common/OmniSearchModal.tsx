import { useEffect, useMemo, useRef, useState, type KeyboardEvent } from "react";
import { flushSync } from "react-dom";
import { openSourceSearchHit } from "./searchSourceNavigation";
import { ArrowLeft, Command, Eye, FileText, FolderSearch, Layers, ListTree, Network, Search, Tag } from "lucide-react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { finishPresentation } from "../../store/presentationAck";
import { navigateThen } from "../../store/workspaceNavigation";
import type { PresentationRequest } from "../../types/presentation";
import { desktopCommand } from "../../store/desktopCommands";
import { useText } from "../../store/i18n";
import type { SearchHit, TocItem } from "../../types/aexus";
import { CommonDialog } from "./CommonDialog";
import { useLiveCommands } from "../../store/liveCommands";
import { waitForLiveValue } from "../../store/liveWait";

const segments = [
  ["all", "全部", "All"], ["document", "文档", "Documents"],
  ["card", "卡片", "Cards"], ["outline", "大纲与标签", "Outline & tags"],
] as const;
type Segment = (typeof segments)[number][0];
const kinds = {
  documentName: ["文档名称", "Document name", "document"], documentPage: ["文档原文", "Page text", "document"],
  ocrText: ["离线 OCR", "OCR", "document"], excerpt: ["摘录", "Excerpt", "document"],
  mindMapNode: ["脑图卡片", "Mind map topic", "card"], comment: ["卡片评论", "Comment", "card"],
  flashcard: ["复习闪卡", "Flashcard", "card"], studySet: ["学习集", "Study set", "card"],
  quickCommand: ["快捷指令", "Command", "all"],
  outline: ["大纲", "Outline", "outline"], tag: ["标签", "Tag", "outline"],
} as const;
type Kind = keyof typeof kinds;
type Item = Omit<SearchHit, "kind"> & { kind: Kind };

function normalizeHit(hit: SearchHit): Item | null {
  const kind = hit.id.startsWith("doc:") ? "documentName" : hit.kind;
  if (!Object.hasOwn(kinds, kind)) return null;
  return { ...hit, kind: kind as Kind };
}

function HighlightedText({ text }: { text: string }) {
  return <>{text.split(/(【[^】]*】)/g).map((part, i) =>
    part.startsWith("【") && part.endsWith("】") ? <mark key={i}>{part.slice(1, -1)}</mark> : part)}</>;
}

export function OmniSearchModal() {
  const open = useAexusStore(state => state.showOmniSearch);
  const [request, setRequest] = useState<PresentationRequest | null>(null);
  const currentRequest = useRef<PresentationRequest | null>(null);
  const navigation = useRef<AbortController | null>(null);
  const t=useText();
  useEffect(()=>{
    const stop=useAexusStore.subscribe((state,previous)=>{
      if(state.showOmniSearch && !previous.showOmniSearch)navigation.current?.abort();
    });
    return ()=>{stop();navigation.current?.abort();};
  },[]);
  function openSource(hit:Parameters<typeof openSourceSearchHit>[0]) {
    navigation.current?.abort();
    const next=new AbortController();
    navigation.current=next;
    const timeout=window.setTimeout(()=>{
      if(navigation.current===next&&!next.signal.aborted){next.abort();useAexusStore.getState().showToast(t("搜索来源未能及时打开","The search source did not open in time"));}
    },25000);
    flushSync(()=>useAexusStore.getState().setShowOmniSearch(false));
    void openSourceSearchHit(hit,next.signal).catch(error=>{
      if(!next.signal.aborted)useAexusStore.getState().showToast(t("未能打开搜索来源","Could not open the search source")+" · "+String(error));
    }).finally(()=>{clearTimeout(timeout);if(navigation.current===next)navigation.current=null;});
  }
  useEffect(() => {
    const receive = ({ detail }: WindowEventMap["aexus-presentation"]) => {
      if (detail.surface !== "omni-search") return;
      const previous = currentRequest.current;
      if (previous && previous.id !== detail.id) finishPresentation(previous, false, "Search request superseded.");
      currentRequest.current = detail;
      useAexusStore.getState().setShowOmniSearch(detail.isPresented);
      setRequest(detail);
    };
    window.addEventListener("aexus-presentation", receive);
    return () => {
      window.removeEventListener("aexus-presentation", receive);
      if (currentRequest.current) finishPresentation(currentRequest.current, false, "Search workspace unmounted.");
      currentRequest.current = null;
    };
  }, []);
  useEffect(() => {
    if (!request) return;
    // CommonDialog calls showModal in its mount effect. Read the actual dialog
    // after React commits both the shell state and the dialog's native open flag.
    queueMicrotask(() => {
      if (currentRequest.current !== request) return;
      const dialog = document.querySelector<HTMLDialogElement>("dialog.ax-search");
      const visible = Boolean(dialog?.open && dialog.getClientRects().length);
      const applied = useAexusStore.getState().showOmniSearch === request.isPresented && visible === request.isPresented;
      finishPresentation(request, applied, applied ? undefined : "Search dialog did not reach the requested state.");
      currentRequest.current = null;
      setRequest(null);
    });
  }, [open, request]);
  return open ? <SearchPanel onSource={openSource}/> : null;
}

function SearchPanel({onSource}:{onSource:(hit:Parameters<typeof openSourceSearchHit>[0])=>void}) {
  const { documents, studySets, route, setRoute, setShowOmniSearch, platform } = useAexusStore();
  const t = useText();
  const [query, setQuery] = useState("");
  const [names, setNames] = useState(false);
  const [segment, setSegment] = useState<Segment>("all");
  const [kind, setKind] = useState("");
  const [scope, setScope] = useState("all");
  const [docFilter, setDocFilter] = useState("");
  const [selected, setSelected] = useState(0);
  const [preview, setPreview] = useState(false);
  const [retry, setRetry] = useState(0);
  const [response, setResponse] = useState<{ query: string; hits: SearchHit[]; error?: string } | null>(null);
  const selection = useRef<HTMLButtonElement>(null);
  const input = useRef<HTMLInputElement>(null);
  const term = query.trim();
  const low = term.toLocaleLowerCase();
  const wantsFullText = Boolean(term) && !names;
  const loading = wantsFullText && response?.query !== term;
  const failed = wantsFullText && response?.query === term ? response.error : undefined;

  const studyId = route.kind === "study" || route.kind === "review" ? route.studySetId : null;
  const study = studySets.find(s => !s.isTrashed && s.id === studyId);
  const activeDocId = route.kind === "document" ? route.documentId :
    route.kind === "study" ? study?.activeDocumentID ?? route.initialDocId : undefined;
  const scopeDocs = documents.filter(d => !d.isTrashed && (scope === "all" ||
    (scope === "document" ? d.id === activeDocId : study?.documentIDs.includes(d.id))));
  const allowedDocs = new Set(scopeDocs.filter(d => !docFilter || d.id === docFilter).map(d => d.id));

  useEffect(() => {
    if (!wantsFullText) { setResponse(null); return; }
    let active = true;
    const timer = window.setTimeout(async () => {
      try {
        const hits = await api.searchLibrary(term, 240);
        if (active) setResponse({ query: term, hits });
      } catch (error) {
        if (active) setResponse({ query: term, hits: [], error: String(error) });
      }
    }, 120);
    return () => { active = false; window.clearTimeout(timer); };
  }, [term, wantsFullText, retry]);

  const candidates = useMemo(() => {
    const items = new Map<string, Item>();
    const matches = (value: string) => value.toLocaleLowerCase().includes(low);
    for (const doc of documents) {
      if (doc.isTrashed) continue;
      const base: Item = { id: "doc:" + doc.id, entityID: doc.id, kind: "documentName", title: doc.title,
        documentID: doc.id, pageIndex: doc.currentPage, tags: doc.tags, score: 0,
        snippet: doc.format.toUpperCase() + " · " + doc.pageCount + t(" 页", " pages") };
      if (matches(doc.title)) items.set(base.id, base);
      if (!names && low) {
        function walk(nodes: TocItem[]) {
          for (const node of nodes) {
            if (matches(node.title)) {
              const id = "outline:" + doc.id + ":" + node.id;
              items.set(id, { ...base, id, kind: "outline", title: node.title, snippet: doc.title, pageIndex: node.pageIndex });
            }
            if (node.children?.length) walk(node.children);
          }
        }
        walk(doc.customToc ?? []);
        for (const tag of doc.tags) {
          if (!matches(tag) && !matches("#" + tag)) continue;
          const id = "doc-tag:" + doc.id + ":" + tag;
          items.set(id, { ...base, id, title: "#" + tag, kind: "tag", snippet: doc.title });
        }
      }
    }
    if (!names) {
      const commands = [
        ["theme.cycle", "切换阅读主题", "Cycle reading theme", "纯白 暖纸 护眼 柔灰 暗黑 theme dark light parchment"],
        ["help.shortcuts", "打开快捷键指南", "Open keyboard shortcuts", "快捷键 帮助 keyboard shortcuts help"],
        ...(route.kind === "study" ? [["review", "进入当前学习集复习", "Review current study set", "FSRS review deck 闪卡 复习"]] : []),
      ];
      for (const [id, zh, en, keywords] of commands) {
        if (!matches([zh, en, keywords].join(" "))) continue;
        items.set("cmd:" + id, { id: "cmd:" + id, entityID: id, kind: "quickCommand", title: t(zh, en),
          snippet: t("工作区快捷指令", "Workspace command"), tags: [], score: 0 });
      }
      for (const set of studySets) {
        if (set.isTrashed || !matches(set.title)) continue;
        const id = "set:" + set.id;
        items.set(id, { id, entityID: set.id, studySetID: set.id, kind: "studySet", title: set.title,
          snippet: set.documentIDs.length + t(" 份关联文档", " linked documents"), tags: set.tags, score: 0 });
      }
      if (response?.query === term && term) {
        for (const hit of response.hits) {
          const item = normalizeHit(hit);
          if (item) items.set(item.id, item);
        }
      }
    }
    return Array.from(items.values());
  }, [documents, studySets, names, low, term, response, route.kind, t]);

  const liveStudies = new Set(studySets.filter(item => !item.isTrashed).map(item => item.id));
  const scoped = candidates.filter(hit => {
    if (hit.kind === "quickCommand") return !docFilter && scope === "all";
    if (hit.documentID && !allowedDocs.has(hit.documentID)) return false;
    if (hit.studySetID && !liveStudies.has(hit.studySetID)) return false;
    if (scope === "study" && hit.studySetID && hit.studySetID !== study?.id) return false;
    if ((!hit.documentID && (docFilter || scope === "document")) || (!hit.studySetID && !hit.documentID)) return false;
    return true;
  });
  const matching = scoped.filter(hit => (names || segment === "all" || kinds[hit.kind][2] === segment) &&
    (names || !kind || hit.kind === kind));
  const found = matching.slice(0, 240);
  const truncated = matching.length > found.length;
  const index = Math.min(selected, Math.max(0, found.length - 1));
  const current = found[index];

  useLiveCommands(request => {
    if (request.command !== "search.apply") return;
    const text = request.args.query?.trim();
    if (!text) throw new Error("Search requires a non-empty query");
    const dialog = input.current?.closest("dialog");
    if (!dialog?.open || !dialog.getClientRects().length) throw new Error("Search is not visible");
    setQuery(text);
    resetSelection();
    return waitForLiveValue(() => {
      if (!dialog.isConnected || !dialog.open) throw new Error("Search was closed");
      const list = dialog.querySelector<HTMLElement>("[data-search-query]");
      if (input.current?.value !== text || list?.dataset.searchQuery !== text || list.dataset.searchBusy !== "false") return;
      if (list.dataset.searchError) throw new Error(list.dataset.searchError);
      return {searchQuery: text, resultCount: Number(list.dataset.searchCount), isPresented: true};
    }, request.signal);
  });

  useEffect(() => { selection.current?.scrollIntoView({ block: "nearest" }); }, [index, current?.id, preview]);
  function resetSelection() { setSelected(0); setPreview(false); }
  function changeSegment(next: Segment) { setSegment(next); setKind(""); resetSelection(); }
  function dismiss() {
    if (preview) { setPreview(false); input.current?.focus(); } else setShowOmniSearch(false);
  }
  function open(hit: Item) {
    if (hit.kind === "quickCommand") {
      setShowOmniSearch(false);
      if (hit.entityID === "review" && route.kind === "study") setRoute({ kind: "review", studySetId: route.studySetId });
      else desktopCommand(hit.entityID);
      return;
    }
    if (hit.kind === "excerpt" || hit.kind === "comment" || hit.kind === "mindMapNode") {
      onSource({...hit,kind:hit.kind});
      return;
    }
    if (hit.kind === "flashcard" && hit.studySetID) {
      const target = { kind: "review" as const, studySetId: hit.studySetID };
      const detail: PresentationRequest = { id: crypto.randomUUID(), surface: "card-editor", isPresented: true,
        studySetID: hit.studySetID, documentID: hit.documentID, nodeID: hit.entityID };
      navigateThen(target, () => window.dispatchEvent(new CustomEvent("aexus-presentation", { detail })));
    } else if (hit.studySetID) setRoute({ kind: "study", studySetId: hit.studySetID, initialDocId: hit.documentID ?? undefined, initialPage: hit.pageIndex ?? undefined });
    else if (scope === "study" && study && hit.documentID) setRoute({ kind: "study", studySetId: study.id, initialDocId: hit.documentID, initialPage: hit.pageIndex ?? undefined });
    else if (hit.documentID) setRoute({ kind: "document", documentId: hit.documentID, initialPage: hit.pageIndex ?? undefined });
    else return;
  }
  function navigate(event: KeyboardEvent<HTMLDialogElement>) {
    if ((event.ctrlKey || event.metaKey) && event.key === "Enter" && current) {
      event.preventDefault(); setPreview(value => !value); return;
    }
    if (event.ctrlKey && event.key === "Tab" && !names) {
      event.preventDefault();
      const step = event.shiftKey ? segments.length - 1 : 1;
      changeSegment(segments[(segments.findIndex(s => s[0] === segment) + step) % segments.length][0]); return;
    }
    const target = event.target as HTMLElement;
    if (target !== input.current && !target.closest("[data-search-result]")) return;
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      setSelected(Math.max(0, Math.min(found.length - 1, index + (event.key === "ArrowDown" ? 1 : -1))));
    } else if (event.key === "Enter" && current) {
      event.preventDefault(); open(current);
    }
  }
  const kindLabel = (k: Kind) => t(kinds[k][0], kinds[k][1]);
  const pageLabel = (hit: Item) => hit.documentID && hit.pageIndex != null && hit.pageIndex >= 0 ? "p." + (hit.pageIndex + 1) : "";
  const location = (hit: Item) => [studySets.find(s => s.id === hit.studySetID)?.title, documents.find(d => d.id === hit.documentID)?.title, pageLabel(hit)].filter(Boolean).join(" › ");
  return <CommonDialog variant="search" title={t("全库闪搜", "Search library")} onDismiss={dismiss} onKeyDown={navigate}>
    <header className="ax-head"><Search size={17} />
      <input ref={input} autoFocus type="search" value={query} aria-label={t("搜索资料库", "Search library")}
        placeholder={names ? t("搜索文档名称", "Find a document by name") : t("搜索文档、摘录、卡片或标签", "Search documents, excerpts, cards or tags")}
        onChange={e => { setQuery(e.target.value); resetSelection(); }} />
      <div className="ax-switch">{([[false, t("全文", "Text")], [true, t("名称", "Name")]] as const).map(([value, label]) =>
        <button key={String(value)} aria-pressed={names === value} onClick={() => { setNames(value); resetSelection(); }}>{label}</button>)}</div>
      <button className="ax-link" onClick={() => setShowOmniSearch(false)}>{t("取消", "Cancel")}</button>
    </header>
    <div className="ax-filters">
      {!names && <div className="ax-pills">{segments.map(([id, zh, en]) => <button key={id} aria-pressed={segment === id} onClick={() => changeSegment(id)}>{t(zh, en)}</button>)}</div>}
      <div className="ax-scope"><select aria-label={t("搜索范围", "Search scope")} value={scope} onChange={e => { setScope(e.target.value); setDocFilter(""); resetSelection(); }}>
        <option value="all">{t("全库检索", "Library")}</option>{study && <option value="study">{t("当前学习集", "Current study set")}</option>}
        {activeDocId && <option value="document">{t("当前文档", "Current document")}</option>}</select>
        {scope !== "document" && <select aria-label={t("文档筛选", "Filter documents")} value={docFilter} onChange={e => { setDocFilter(e.target.value); resetSelection(); }}>
          <option value="">{t("所有文档", "All documents")}</option>{scopeDocs.map(d => <option key={d.id} value={d.id}>{d.title}</option>)}</select>}
        {!names && <select aria-label={t("结果类型", "Result type")} value={kind} onChange={e => { setKind(e.target.value); resetSelection(); }}>
          <option value="">{t("所有类型", "All types")}</option>{(Object.keys(kinds) as Kind[]).filter(k => segment === "all" || kinds[k][2] === segment).map(k => <option value={k} key={k}>{kindLabel(k)}</option>)}</select>}
      </div>
    </div>
    {failed && <div className="ax-error" role="alert">{t("全文搜索失败", "Full-text search failed")} · {failed}
      <button onClick={() => { setResponse(null); setRetry(n => n + 1); }}>{t("重试", "Retry")}</button></div>}
    {preview && current ? <section className="ax-preview">
      <div className="ax-preview-tools"><button onClick={dismiss}><ArrowLeft size={14}/>{t("返回结果", "Back to results")}</button><button onClick={() => open(current)}>{t("打开", "Open")}</button></div>
      <small>{kindLabel(current.kind)} · {location(current)}</small><h3>{current.title}</h3><p><HighlightedText text={current.snippet} /></p>
      <div className="ax-tags">{current.tags.map(tag => <span key={tag}>#{tag}</span>)}</div>
    </section> : <div className="ax-results" role="list" aria-label={t("搜索结果", "Search results")}>
      {found.map((hit, i) => {
        const Icon = hit.kind === "quickCommand" ? Command : hit.kind === "tag" ? Tag : hit.kind === "outline" ? ListTree : hit.kind === "mindMapNode" ? Network : kinds[hit.kind][2] === "card" ? Layers : FileText;
        return <div role="listitem" key={hit.id} className="ax-hit-row" data-active={index === i}>
          <button className="ax-hit" data-search-result ref={i === index ? selection : undefined} onFocus={() => setSelected(i)} onClick={() => open(hit)}>
            <Icon size={15}/><span className="ax-hit-copy"><strong>{hit.title}</strong><span><HighlightedText text={hit.snippet}/></span></span>
            <small>{kindLabel(hit.kind)} {pageLabel(hit)}</small>
          </button><button className="ax-icon ax-eye" aria-label={t("预览", "Preview") + " " + hit.title}
            onClick={() => { setSelected(i); setPreview(true); }}><Eye size={14}/></button></div>;
      })}
      {!found.length && <div className="ax-empty"><FolderSearch size={24}/><p>{loading ? t("正在搜索…", "Searching…") : term ? t("没有找到相关内容", "No matching results") : t("此范围内暂无内容", "Nothing in this scope")}</p></div>}
    </div>}
    <footer className="ax-foot" data-search-query={term} data-search-busy={loading} data-search-error={failed} data-search-count={found.length}><span role="status">{loading ? t("正在搜索…", "Searching…") : (truncated ? t("前 ", "First ") : "") + found.length + t(" 项", " results")}</span>
      <span>↑↓ {t("选择", "Select")}　↵ {t("打开", "Open")}　{platform === "macos" ? "⌘" : "Ctrl+"}↵ {t("预览", "Preview")}</span></footer>
  </CommonDialog>;
}
