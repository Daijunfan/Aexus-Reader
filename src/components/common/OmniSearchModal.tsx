import { memo, useCallback, useEffect, useMemo, useRef, useState, type KeyboardEvent, type Ref } from "react";
import { flushSync } from "react-dom";
import { ChevronDown, ChevronLeft, ChevronUp } from "lucide-react";
import { LibraryGlyph } from "../library/LibraryGlyph";
import { ReaderGlyph, type ReaderGlyphKind } from "./ReaderGlyph";
import { api } from "../../api/tauri";
import { useAexusFields, useAexusStore } from "../../store/useAexusStore";
import { finishPresentation } from "../../store/presentationAck";
import type { PresentationRequest } from "../../types/presentation";
import { HIGHLIGHT_PALETTE } from "../../types/aexus";
import { isDarkTheme } from "../../types/themePresets";
import type { OmniQueryMode, OmniSearchRequest } from "../../types/omniSearch";
import { useText } from "../../store/i18n";
import { CommonDialog } from "./CommonDialog";
import { useLiveCommands } from "../../store/liveCommands";
import { waitForLiveValue } from "../../store/liveWait";
import { deduplicatedSearchSnippet, searchHighlightSegments } from "./searchSnippet";
import { documentNameItems, documentNameOrder, omniKinds as kinds, omniResultItems, type OmniContext, type OmniItem as Item, type OmniKind as Kind } from "./omniSearchModel";
import { omniCommands } from "./omniSearchCommands";
import { useOmniActiveOwner } from "./omniSearchContext";
import { activateOmniItem, assertOmniContext } from "./omniSearchNavigation";

const segments = [
  ["all", "全部", "All"], ["document", "文档", "Documents"],
  ["card", "卡片", "Cards"], ["outline", "大纲与标签", "Outline & tags"],
] as const;
type Segment = (typeof segments)[number][0];
type SearchResponse = { owner: object; items: Item[]; queryMode?: OmniQueryMode; error?: string };

function HighlightedText({ text, query }: { text: string; query: string }) {
  return <>{searchHighlightSegments(text, query).map((part, i) => part.highlighted ? <mark key={i}>{part.text}</mark> : part.text)}</>;
}

type FilterOption = [value: string, label: string, count?: number];
function SearchFilter({ title, value, onChange, options }: {
  title: string; value: string; onChange: (value: string) => void; options: FilterOption[];
}) {
  const t = useText();
  const entries = useMemo(() => options.map(([key, name, count]) =>
    <option key={key} value={key}>{count === undefined ? name : name + t("（" + count + "）", " (" + count + ")")}</option>
  ), [options, t]);
  return <label className="ax-filter"><span>{options.find(([key]) => key === value)?.[1]}</span><ChevronDown size={9} aria-hidden="true"/>
    <select aria-label={title} value={value} onChange={event => onChange(event.target.value)}>
      {entries}
    </select></label>;
}

const resultGlyphs: Record<Exclude<Kind, "flashcard">, ReaderGlyphKind> = {
  documentName: "singleDocument", documentPage: "singleDocument", ocrText: "ocr", excerpt: "highlighter",
  mindMapNode: "mindMapTree", comment: "comment", quickCommand: "command", outlineAndTag: "outline",
};
function SearchResultGlyph({ kind, label, size = 16 }: { kind: Kind; label: string; size?: number }) {
  return <span className="ax-hit-symbol" role="img" aria-label={label}>
    {kind === "flashcard" ? <LibraryGlyph name="review" size={size}/> : <ReaderGlyph kind={resultGlyphs[kind]} size={size}/>}
  </span>;
}
const SearchResult = memo(function SearchResult({ hit, index, selected, label, page, query, selection, select, open }: {
  hit: Item; index: number; selected: boolean; label: string; page: string; query: string;
  selection: Ref<HTMLButtonElement>; select: (index: number) => void; open: (hit: Item) => void;
}) {
  const snippet = deduplicatedSearchSnippet(hit.snippet, hit.title, query);
  return <div role="listitem" className="ax-hit-row" data-active={selected} data-search-hit-id={hit.id} data-search-kind={hit.kind} data-search-source={hit.target.type}>
    <button className="ax-hit" data-search-result ref={selected ? selection : undefined} onFocus={() => select(index)} onClick={() => open(hit)}>
      <SearchResultGlyph kind={hit.kind} label={label}/><span className="ax-hit-copy">
        <span className="ax-hit-title"><strong>{hit.title}</strong>{page && <small>{page}</small>}</span>
        {snippet && <span className="ax-snippet"><HighlightedText text={snippet} query={query}/></span>}
        {hit.breadcrumb && <small className="ax-hit-path">{hit.breadcrumb}</small>}
      </span>
    </button></div>;
});

export function OmniSearchModal() {
  const open = useAexusStore(state => state.showOmniSearch);
  const [request, setRequest] = useState<PresentationRequest | null>(null);
  const currentRequest = useRef<PresentationRequest | null>(null);
  const navigation = useRef<AbortController | null>(null);
  const t = useText();
  useEffect(() => {
    const stop = useAexusStore.subscribe((state, previous) => {
      if (state.dbPath !== previous.dbPath || state.showOmniSearch && !previous.showOmniSearch) navigation.current?.abort();
    });
    return () => { stop(); navigation.current?.abort(); };
  }, []);
  function activate(hit: Item, context: OmniContext) {
    try { assertOmniContext(context); }
    catch (error) { useAexusStore.getState().showToast(String(error)); return; }
    navigation.current?.abort();
    const next = new AbortController();
    navigation.current = next;
    const timeout = window.setTimeout(() => {
      if (navigation.current === next && !next.signal.aborted) {
        next.abort(); useAexusStore.getState().showToast(t("搜索结果未能及时打开", "The search result did not open in time"));
      }
    }, 25000);
    flushSync(() => useAexusStore.getState().setShowOmniSearch(false));
    void (async () => {
      await waitForLiveValue(() => {
        if (next.signal.aborted || useAexusStore.getState().showOmniSearch) throw new Error("Search navigation was superseded");
        assertOmniContext(context);
        return document.querySelector(".ax-search") ? null : true;
      }, next.signal);
      await activateOmniItem(hit, context, next.signal);
    })().catch(error => {
      if (!next.signal.aborted) useAexusStore.getState().showToast(t("未能打开搜索结果", "Could not open the search result") + " · " + String(error));
    }).finally(() => { clearTimeout(timeout); if (navigation.current === next) navigation.current = null; });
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
  return open ? <SearchPanel onActivate={activate}/> : null;
}

function SearchPanel({ onActivate }: { onActivate: (hit: Item, context: OmniContext) => void }) {
  const { documents, studySets, route, setShowOmniSearch, platform, dbPath, theme, ready } =
    useAexusFields("documents", "studySets", "route", "setShowOmniSearch", "platform", "dbPath", "theme", "ready");
  const t = useText();
  const [query, setQuery] = useState(""), [names, setNames] = useState(false);
  const [segment, setSegment] = useState<Segment>("all"), [kind, setKind] = useState("");
  const [scope, setScope] = useState("all"), [docFilter, setDocFilter] = useState("");
  const [selected, setSelected] = useState(0), [preview, setPreview] = useState(false), [retry, setRetry] = useState(0);
  const [response, setResponse] = useState<SearchResponse | null>(null);
  const selection = useRef<HTMLButtonElement>(null), input = useRef<HTMLInputElement>(null);
  const composing = useRef(false);
  // The input owns uncommitted IME text. External commands and Clear update both values.
  function replaceQuery(text: string) {
    if (input.current) input.current.value = text;
    composing.current = false;
    setQuery(text);
    resetSelection();
  }
  const term = query.trim(), active = useOmniActiveOwner(route, dbPath);
  const study = studySets.find(item => !item.isTrashed && item.id === active.activeStudySetId);
  const activeDocId = active.activeDocumentId;
  const activeDocument = documents.find(item => !item.isTrashed && item.id === activeDocId);
  const sourceStudyId = scope === "study" ? active.activeStudySetId : null;
  const sourceDocumentId = scope === "document" ? activeDocId : docFilter || null;
  const scopeReady = ready && active.mounted && (scope !== "study" || Boolean(study)) && (scope !== "document" || Boolean(activeDocument));
  const context = useMemo<OmniContext>(() => ({ dbPath, route, documents, studySets, ...active, scopedStudySetId: sourceStudyId, platform }),
    [dbPath, route, documents, studySets, active, sourceStudyId, platform]);
  const scopeDocs = useMemo(() => {
    const studyDocs = scope === "study" ? new Set(study?.documentIDs) : null;
    return documents.filter(document => !document.isTrashed && (scope === "all"
      || (scope === "document" ? document.id === activeDocId : studyDocs?.has(document.id))))
      .sort((a, b) => documentNameOrder.compare(a.title, b.title) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  }, [documents, scope, activeDocId, study]);
  useEffect(() => {
    if (scope === "study" && !study) setScope(activeDocument ? "document" : "all");
    else if (scope === "document" && !activeDocument) setScope(study ? "study" : "all");
  }, [scope, study, activeDocument]);
  useEffect(() => {
    if (docFilter && !scopeDocs.some(document => document.id === docFilter)) setDocFilter("");
  }, [docFilter, scopeDocs]);
  const commands = useMemo(() => docFilter ? [] : omniCommands(context, t), [context, docFilter, t]);
  const evaluation = useMemo(() => ({ context, term, names, sourceStudyId, sourceDocumentId, scopeReady, commands, retry, t }),
    [context, term, names, sourceStudyId, sourceDocumentId, scopeReady, commands, retry, t]);
  const present = response?.owner === evaluation ? response : null;
  const loading = !names && (!scopeReady || !present), failed = !names ? present?.error : undefined;
  useEffect(() => {
    setSelected(0); setPreview(false);
    if (evaluation.names || !evaluation.scopeReady) return;
    let current = true;
    const owned = () => {
      if (!current || !useAexusStore.getState().showOmniSearch) return false;
      try { assertOmniContext(evaluation.context); return true; } catch { return false; }
    };
    const timer = window.setTimeout(async () => {
      const request: OmniSearchRequest = { query: evaluation.term,
        scope: { studySetId: evaluation.sourceStudyId, documentId: evaluation.sourceDocumentId },
        activeStudySetId: evaluation.context.activeStudySetId,
        quickCommands: evaluation.commands.map(command => ({ id: command.id, text: [command.title, command.description, ...command.keywords].join(" ") })) };
      try {
        const result = await api.searchOmni(request);
        if (owned()) setResponse({ owner: evaluation, queryMode: result.queryMode,
          items: omniResultItems(result, evaluation.commands, evaluation.context, evaluation.t) });
      } catch (error) {
        if (owned()) setResponse({ owner: evaluation, items: [], error: String(error) });
      }
    }, evaluation.term ? 120 : 0);
    return () => { current = false; window.clearTimeout(timer); };
  }, [evaluation]);

  const nameResults = useMemo(() => names
    ? documentNameItems(docFilter ? scopeDocs.filter(document => document.id === docFilter) : scopeDocs, term, platform, t)
    : { items: [], truncated: false }, [names, scopeDocs, docFilter, term, platform, t]);
  const candidates = names ? nameResults.items : present?.items ?? [];
  const grouped = useMemo(() => candidates.filter(hit => names || segment === "all" || kinds[hit.kind][2] === segment), [candidates, names, segment]);
  const found = useMemo(() => kind && !names ? grouped.filter(hit => hit.kind === kind) : grouped, [grouped, kind, names]);
  const index = Math.min(selected, Math.max(0, found.length - 1)), current = found[index];
  const truncated = names && nameResults.truncated;

  useLiveCommands(request => {
    if (request.command !== "search.apply") return;
    const text = request.args.query?.trim();
    if (!text) throw new Error("Search requires a non-empty query");
    const dialog = input.current?.closest("dialog");
    if (!dialog?.open || !dialog.getClientRects().length) throw new Error("Search is not visible");
    replaceQuery(text);
    return waitForLiveValue(() => {
      if (!dialog.isConnected || !dialog.open) throw new Error("Search was closed");
      const list = dialog.querySelector<HTMLElement>("[data-search-query]");
      if (input.current?.value !== text || list?.dataset.searchQuery !== text || list.dataset.searchBusy !== "false") return;
      if (list.dataset.searchError) throw new Error(list.dataset.searchError);
      return { searchQuery: text, resultCount: Number(list.dataset.searchCount), isPresented: true };
    }, request.signal);
  });
  useEffect(() => { selection.current?.scrollIntoView({ block: "center" }); }, [index, current?.id, preview]);
  function resetSelection() { setSelected(0); setPreview(false); }
  function changeSegment(next: Segment) { setSegment(next); setKind(""); resetSelection(); }
  function dismiss() { if (preview) { setPreview(false); input.current?.focus(); } else setShowOmniSearch(false); }
  const open = useCallback((hit: Item) => {
    if (!loading && !failed) onActivate(hit, context);
  }, [loading, failed, onActivate, context]);
  function navigate(event: KeyboardEvent<HTMLDialogElement>) {
    if (event.defaultPrevented || composing.current || event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229) return;
    const mod = platform === "macos" ? event.metaKey && !event.ctrlKey : event.ctrlKey && !event.metaKey;
    const key = event.key.toLowerCase();
    if (mod && !event.altKey && (!event.shiftKey && (key === "/" || key === "k") || event.shiftKey && key === "f")) {
      event.preventDefault();
      if (event.repeat) return;
      const state = useAexusStore.getState();
      if (key === "/") state.setShowShortcuts(true);
      else {
        const studySearch = state.route === route && route.kind === "study" && active.studyOwner?.isConnected
          && active.studyOwner.dataset.studySetId === route.studySetId && active.studyOwner.getClientRects().length > 0;
        state.setShowOmniSearch(!(key === "k" && studySearch));
      }
      return;
    }
    if (!names && !event.altKey && !event.shiftKey && mod && /^[1-4]$/.test(event.key)) {
      event.preventDefault(); changeSegment(segments[Number(event.key) - 1][0]); return;
    }
    if (mod && !event.altKey && !event.shiftKey && event.key === "Enter" && current && !loading) {
      event.preventDefault(); if (!event.repeat) setPreview(value => !value); return;
    }
    if (event.ctrlKey && !event.metaKey && !event.altKey && event.key === "Tab" && !names) {
      event.preventDefault();
      const step = event.shiftKey ? segments.length - 1 : 1;
      changeSegment(segments[(segments.findIndex(value => value[0] === segment) + step) % segments.length][0]); return;
    }
    const target = event.target as HTMLElement;
    if (target !== input.current && !target.closest("[data-search-result]")) return;
    if (event.altKey || event.metaKey || event.ctrlKey) return;
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      setSelected(Math.max(0, Math.min(found.length - 1, index + (event.key === "ArrowDown" ? 1 : -1))));
    } else if (event.key === "Enter" && current) {
      event.preventDefault(); if (!event.repeat) open(current);
    }
  }
  const kindLabel = (value: Kind) => t(kinds[value][0], kinds[value][1]);
  const documentFormats = useMemo(() => new Map(documents.map(document => [document.id, document.format])), [documents]);
  const pageLabel = (hit: Item) => {
    const page = hit.target.type === "documentTag" ? 0 : hit.pageIndex;
    if (!hit.documentID || page === null) return "";
    return documentFormats.get(hit.documentID) === "epub" ? t("第" + (page + 1) + "章", "Ch." + (page + 1)) : "P." + (page + 1);
  };
  const summary = loading ? t("正在搜索…", "Searching…") : failed ? t("搜索未完成", "Search incomplete") :
    (truncated ? t("前 ", "First ") : "") + found.length + t(" 项", " results");
  const scopeOptions: FilterOption[] = [["all", t("全库检索", "Library")]];
  if (study) scopeOptions.push(["study", t("当前学习集", "Current study set")]);
  if (activeDocument) scopeOptions.push(["document", t("当前文档", "Current document")]);
  const docOptions = useMemo<FilterOption[]>(() => [["", t("所有文档", "All documents")],
    ...scopeDocs.map((document): FilterOption => [document.id, document.title])], [scopeDocs, t]);
  const typeOptions = useMemo(() => {
    const counts = new Map<Kind, number>();
    for (const hit of grouped) counts.set(hit.kind, (counts.get(hit.kind) ?? 0) + 1);
    const options: FilterOption[] = [["", t("所有类型", "All types"), grouped.length]];
    for (const key of Object.keys(kinds) as Kind[]) if (key !== "documentName" && (segment === "all" || kinds[key][2] === segment))
      options.push([key, t(kinds[key][0], kinds[key][1]), counts.get(key) ?? 0]);
    return options;
  }, [grouped, segment, t]);
  const togglePreview = () => { if (current && !loading) setPreview(value => !value); };
  const previewSnippet = preview && current ? deduplicatedSearchSnippet(current.snippet, current.title, term) : "";
  const emptyMessage = loading || failed ? summary
    : names ? (term ? t("没有找到匹配的文档", "No matching documents") : t("此范围内暂无文档", "No documents in this scope"))
    : term ? t("没有找到相关内容", "No matching results") : t("输入关键词搜索", "Enter a keyword to search");
  const swatch = current?.colorIndex != null ? HIGHLIGHT_PALETTE[current.colorIndex] : undefined, dark = isDarkTheme(theme);
  return <CommonDialog variant="search" title={t("全库闪搜", "Search library")} onDismiss={dismiss} onKeyDown={navigate}>
    <header className="ax-head" data-control-id="omni.search.input"><ReaderGlyph kind="search" size={18}/>
      <input ref={input} autoFocus type="search" aria-label={t("搜索资料库", "Search library")}
        placeholder={names ? t("按名称搜索文档", "Find documents by name") : t("搜索文档、卡片或标签", "Search documents, cards or tags")}
        onCompositionStart={() => { composing.current = true; }}
        onCompositionEnd={event => { composing.current = false; setQuery(event.currentTarget.value); resetSelection(); }}
        onChange={event => { if (!composing.current) { setQuery(event.currentTarget.value); resetSelection(); } }}/>
      <div className="ax-switch" data-control-id="omni.search.matchMode">{([[false, t("全文", "Text")], [true, t("名称", "Name")]] as const).map(([value, label]) =>
        <button key={String(value)} aria-pressed={names === value} onClick={() => { setNames(value); setSegment("all"); setKind(""); resetSelection(); }}>{label}</button>)}</div>
      {query && <button className="ax-clear" aria-label={t("清除搜索", "Clear search")} onClick={() => { replaceQuery(""); input.current?.focus(); }}><ReaderGlyph kind="close" size={11}/></button>}
      <button className="ax-link" onClick={() => setShowOmniSearch(false)}>{t("取消", "Cancel")}</button>
    </header>
    <div className="ax-filters">
      {!names && <div className="ax-pills">{segments.map(([id, zh, en]) => <button key={id} aria-pressed={segment === id} onClick={() => changeSegment(id)}>{t(zh, en)}</button>)}</div>}
      <div className="ax-scope">
        <SearchFilter title={t("搜索范围", "Search scope")} value={scope} options={scopeOptions} onChange={value => { setScope(value); setDocFilter(""); resetSelection(); }}/>
        {scope !== "document" && <SearchFilter title={t("文档筛选", "Filter documents")} value={docFilter} options={docOptions} onChange={value => { setDocFilter(value); resetSelection(); }}/>}
        {!names && <span className="ax-type-divider" aria-hidden="true"/>}
        {!names && <SearchFilter title={t("结果类型", "Result type")} value={kind} options={typeOptions} onChange={value => { setKind(value); resetSelection(); }}/>}
        <span className="ax-count" role="status" data-control-id="omni.search.resultCount">{summary}</span>
      </div>
    </div>
    {failed && <div className="ax-error" role="alert">{t("全文搜索失败", "Full-text search failed")} · {failed}
      <button onClick={() => setRetry(value => value + 1)}>{t("重试", "Retry")}</button></div>}
    {preview && current ? <section className="ax-preview" data-search-color-index={current.colorIndex ?? undefined}>
      <div className="ax-preview-tools">
        <button type="button" onClick={dismiss}><ChevronLeft size={11}/>{t("返回结果", "Back to results")}</button>
        <span className="ax-preview-counter">{index + 1} / {found.length}</span>
        <button type="button" disabled={loading || index <= 0} data-control-id="omni.search.preview.previous"
          title={t("预览上一项", "Previous")} aria-label={t("预览上一项", "Previous")}
          onClick={() => setSelected(Math.max(0, index - 1))}><ChevronUp size={12}/></button>
        <button type="button" disabled={loading || index >= found.length - 1} data-control-id="omni.search.preview.next"
          title={t("预览下一项", "Next")} aria-label={t("预览下一项", "Next")}
          onClick={() => setSelected(Math.min(found.length - 1, index + 1))}><ChevronDown size={12}/></button>
      </div>
      <div className="ax-preview-body" key={current.id}>
        <div className="ax-preview-kind">
          {swatch ? <svg width="13" height="13" viewBox="0 0 13 13" aria-hidden="true">
            <circle cx="6.5" cy="6.5" r="6.25" fill={dark ? swatch.base : swatch.headerBandLight} stroke={swatch.cardHeader} strokeOpacity={dark ? .25 : .18} strokeWidth=".5"/>
          </svg> : <SearchResultGlyph kind={current.kind} label={kindLabel(current.kind)} size={15.5}/>}
          {kindLabel(current.kind)}<small>{pageLabel(current)}</small>
        </div>
        <h3>{current.title}</h3>
        {current.breadcrumb && <div className="ax-preview-path"><ReaderGlyph kind="folder" size={14}/><span>{current.breadcrumb}</span></div>}
        <hr/>
        {previewSnippet && <p style={swatch ? { borderLeft: "3px solid color-mix(in srgb," + (dark ? swatch.base : swatch.cardHeader) + (dark ? " 62%" : " 72%") + ",transparent)", paddingLeft: 8 } : undefined}><HighlightedText text={previewSnippet} query={term}/></p>}
        {current.tags.length > 0 && <div className="ax-tags">{current.tags.map((tag, i) => <span key={i + ":" + tag}>#{tag.replace(/^#/, "")}</span>)}</div>}
        <button type="button" className="ax-preview-action" onClick={() => open(current)}><ReaderGlyph kind="jumpSource" size={15.5}/>
          {current.kind === "quickCommand" ? t("执行操作", "Run command") : t("打开所在位置", "Open location")}
        </button>
      </div>
    </section> : <div className="ax-results" role="list" aria-label={t("搜索结果", "Search results")}>
      {found.map((hit, indexInList) => <SearchResult key={hit.id} hit={hit} index={indexInList} selected={index === indexInList} label={kindLabel(hit.kind)}
        page={pageLabel(hit)} query={term} selection={selection} select={setSelected} open={open}/>)}
      {!found.length && <div className="ax-empty"><ReaderGlyph kind="search" size={20}/><p>{emptyMessage}</p></div>}
    </div>}
    <footer className="ax-foot" data-search-query={term} data-search-query-mode={names ? "names" : present?.queryMode} data-search-busy={loading} data-search-error={failed} data-search-count={found.length}>
      <span>↑↓ {t("选择", "Select")}</span><span>↵ {t("打开", "Open")}</span>{!names && <span>{platform === "macos" ? "⌃⇥" : "Ctrl+Tab"} {t("分类", "Category")}</span>}
      <button className="ax-preview-toggle" disabled={!current || loading} aria-pressed={preview} onClick={togglePreview}
        title={(platform === "macos" ? "⌘" : "Ctrl+") + "↵"}><ReaderGlyph kind="singleDocument" size={13}/>{preview ? t("搜索结果", "Results") : t("预览", "Preview")}</button>
    </footer>
  </CommonDialog>;
}
