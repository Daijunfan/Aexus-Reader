import {
  buildActiveTocIndex, collapsedChapters, estimateTocRowHeight, lookupActiveTocID,
  rememberCollapsed, resolveVisibleTocID, shouldRevealActiveTocRow, tocIndent, TocHeightIndex,
} from "./readerTocVirtualizer";
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent, type ReactNode } from "react";
import { ChevronDown, ChevronRight, ChevronsDownUp, ChevronsUpDown } from "lucide-react";
import { confirmAction } from "../../api/confirmAction";
import type { AexusDocument, Excerpt, TocItem } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { ActionMenu, type ActionItem } from "../common/ActionMenu";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { tocPageNumber, type ReaderTocState } from "./readerToc";
import { flattenReaderToc, readerTocExcerptCounts, selectedReaderTocRoots, toggleReaderTocSelection, type ReaderTocEdit, type ReaderTocRow } from "./readerTocTree";
import "./ReaderTocEditor.css";

export interface ReaderTocEditorProps {
  doc: AexusDocument; toc: ReaderTocState; page: number; excerpts: Excerpt[];
  scopeKey: string; collapseScope: string; standalone?: boolean; busy: boolean; error?: string;
  panelID?: string; labelledBy?: string;
  go: (page: number, fragment?: string) => void; showFolds: () => void; foldControls?: ReactNode;
  onInsert: (title: string, pageIndex: number) => Promise<boolean>;
  onReset: () => Promise<boolean>;
  onApply: (edit: ReaderTocEdit, expectedItems: TocItem[]) => Promise<boolean>;
  onReorganizeChapter?: (id: string, expectedItems: TocItem[]) => Promise<boolean>;
  onToggleChapterFold?: (id: string, expectedItems: TocItem[]) => Promise<boolean>;
  onImportChapter?: (id: string, expectedItems: TocItem[]) => Promise<boolean>;
  onImportAll?: (expectedItems: TocItem[]) => Promise<boolean>;
  onOpenTocDialog?: () => void;
  onDirtyChange?: (dirty: boolean) => void;
}
type Base = { items: TocItem[]; signature: string };
type Draft = { kind: "insert"; title: string } | { kind: "rename"; id: string; title: string; originalTitle: string; base: Base };
type Menu = { kind: "toc"; anchor: DOMRect } | { kind: "row"; anchor: DOMRect; row: ReaderTocRow; base: Base };

function SelectionCircle({ selected }: { selected: boolean }) {
  return <svg width="17" height="17" viewBox="0 0 100 100" aria-hidden="true" focusable="false">
    {selected ? <><circle cx="50" cy="50" r="41" fill="var(--accent)"/>
      <path d="M24 52L28.5 47.5L42 61L73 30L77.5 34.5L42 70Z" fill="var(--primary-btn-fg, #ffffff)"/></>
      : <circle cx="50" cy="50" r="39" fill="none" stroke="currentColor" strokeWidth="8.5"/>}
  </svg>;
}

function renderHighlightedTitle(title: string, needle: string): ReactNode {
  if (!needle) return title;
  const lower = title.toLocaleLowerCase();
  const parts: ReactNode[] = [];
  let cursor = 0;
  let matchAt = lower.indexOf(needle, cursor);
  let key = 0;
  while (matchAt >= 0) {
    if (matchAt > cursor) parts.push(title.slice(cursor, matchAt));
    parts.push(<mark key={key++}>{title.slice(matchAt, matchAt + needle.length)}</mark>);
    cursor = matchAt + needle.length;
    matchAt = lower.indexOf(needle, cursor);
  }
  if (cursor < title.length) parts.push(title.slice(cursor));
  return parts.length ? parts : title;
}

function rowKey(row: ReaderTocRow, hasCards = false) {
  return JSON.stringify([row.item.id, row.parentID, row.siblingIndex, hasCards ? 1 : 0]);
}

function useTocWindow(rows: ReaderTocRow[], counts: Map<string, number>, editing: boolean, hasTree: boolean, active?: string) {
  const list = useRef<HTMLDivElement>(null);
  const [view, setView] = useState({ top: 0, width: 230, height: 640 });
  const measured = useMemo(() => new Map<string, number>(), [view.width, editing]);
  const heights = useMemo(() => new TocHeightIndex(rows.map(row => {
    const hasCards = (counts.get(row.item.id) ?? 0) > 0;
    return measured.get(rowKey(row, hasCards)) ?? estimateTocRowHeight(row, view.width, hasCards, editing, hasTree);
  })), [rows, measured, counts, view.width, editing, hasTree]);
  const { indices, first } = useMemo(() => {
    const indices = new Map<string, number>(), first = new Map<string, number>();
    rows.forEach((row, i) => {
      const hasCards = (counts.get(row.item.id) ?? 0) > 0;
      indices.set(rowKey(row, hasCards), i);
      if (!first.has(row.item.id)) first.set(row.item.id, i);
    });
    return { indices, first };
  }, [rows, counts]);
  const range = heights.window(view.top, view.height);
  const suppressedUntil = useRef(0), programmatic = useRef<number | null>(null), focusIndex = useRef<number | null>(null);
  const pendingReveal = useRef<number | null>(null);
  const lastActive = useRef<number | undefined>(undefined);
  const suppress = () => { suppressedUntil.current = performance.now() + 450; pendingReveal.current = null; };
  const resumeReveal = () => { suppressedUntil.current = 0; lastActive.current = undefined; };
  const scrollTo = useCallback((top: number) => {
    const host = list.current!;
    host.scrollTop = top;
    const actual = host.scrollTop;
    programmatic.current = actual;
    setView(old => ({ ...old, top: actual }));
  }, []);
  const onScroll = () => {
    const top = list.current!.scrollTop;
    if (programmatic.current === null || Math.abs(top - programmatic.current) > 1) suppress();
    programmatic.current = null;
    setView(old => Math.abs(old.top - top) < 0.5 ? old : { ...old, top });
  };
  const tocRef = useRef({ heights, rows, indices, measured, counts, width: view.width });
  tocRef.current = { heights, rows, indices, measured, counts, width: view.width };
  const observer = useMemo(() => new ResizeObserver(entries => {
    const host = list.current;
    if (!host) return;
    const state = tocRef.current;
    const changes = new Map<number, number>();
    let widthChanged = false;
    for (const entry of entries) {
      if (entry.target === host) {
        const width = Math.round(entry.contentRect.width);
        const height = host.clientHeight || Math.round(entry.contentRect.height);
        if (width && height) {
          if (Math.abs(width - state.width) >= 1) widthChanged = true;
          setView(old => old.width === width && old.height === height ? old : { ...old, width, height });
        }
      } else if (entry.target instanceof HTMLElement && entry.target.isConnected) {
        const i = state.indices.get(entry.target.dataset.rowKey ?? "");
        if (i === undefined || !state.rows[i]) continue;
        const height = entry.borderBoxSize?.[0]?.blockSize ?? entry.target.getBoundingClientRect().height;
        if (height) changes.set(i, height);
      }
    }
    if (widthChanged || changes.size === 0) return;
    const { delta, changed } = state.heights.measure(changes, state.heights.indexAtOffset(host.scrollTop));
    for (const i of changes.keys()) {
      const row = state.rows[i];
      state.measured.set(rowKey(row, (state.counts.get(row.item.id) ?? 0) > 0), state.heights.rowHeight(i));
    }
    let top = host.scrollTop + delta;
    const requested = pendingReveal.current;
    if (requested !== null && state.rows[requested] && changes.size > 0) {
      if (!changed) pendingReveal.current = null;
      top = shouldRevealActiveTocRow(state.heights, requested, top, host.clientHeight, false).targetScrollTop;
    }
    if (Math.abs(top - host.scrollTop) >= 0.5) scrollTo(top);
    else if (changed) setView(old => ({ ...old }));
  }), [scrollTo]);
  useLayoutEffect(() => {
    const host = list.current!;
    observer.observe(host);
    return () => observer.disconnect();
  }, [observer]);
  useLayoutEffect(() => {
    const host = list.current!;
    if (Math.abs(host.scrollTop - view.top) > 1 && (programmatic.current === null || Math.abs(host.scrollTop - programmatic.current) > 1)) suppress();
    const top = Math.min(host.scrollTop, Math.max(0, heights.rowTop(rows.length) + 8 - host.clientHeight));
    if (Math.abs(top - view.top) >= 0.5) scrollTo(top);
  }, [heights, rows, scrollTo]);
  const observeRow = useCallback((el: HTMLDivElement | null) => {
    if (!el) return;
    observer.observe(el);
    return () => observer.unobserve(el);
  }, [observer]);
  function reveal(i: number, suppressed: boolean) {
    pendingReveal.current = suppressed ? null : i;
    const host = list.current!;
    const top = host.scrollTop;
    const next = shouldRevealActiveTocRow(heights, i, top, host.clientHeight || view.height, suppressed);
    if (next.shouldScroll || Math.abs(top - view.top) >= 0.5) scrollTo(next.shouldScroll ? next.targetScrollTop : top);
  }
  const activeIndex = active ? first.get(active) : undefined;
  useLayoutEffect(() => {
    if (lastActive.current === activeIndex) return;
    lastActive.current = activeIndex;
    if (activeIndex === undefined) pendingReveal.current = null;
    else reveal(activeIndex, performance.now() < suppressedUntil.current);
  });
  useLayoutEffect(() => {
    if (focusIndex.current === null) return;
    const button = list.current?.querySelector<HTMLButtonElement>('[data-toc-index="' + focusIndex.current + '"]');
    if (button) { button.focus({ preventScroll: true }); focusIndex.current = null; }
  });
  function focus(i: number) {
    if (i < 0 || i >= rows.length) return;
    const button = list.current?.querySelector<HTMLButtonElement>('[data-toc-index="' + i + '"]');
    if (button) button.focus({ preventScroll: true });
    else focusIndex.current = i;
    reveal(i, false);
  }
  return { list, onScroll, suppress, resumeReveal, focus, first, observeRow, width: view.width, ...range,
    bottom: range.totalHeight - heights.rowTop(range.end) };
}

export function ReaderTocEditor({ doc, toc, page, excerpts, scopeKey, collapseScope, standalone = false, busy, error, panelID, labelledBy, go, showFolds, foldControls, onInsert, onReset, onApply, onReorganizeChapter, onToggleChapterFold, onImportChapter, onImportAll, onOpenTocDialog, onDirtyChange }: ReaderTocEditorProps) {
  const t = useText(), input = useRef<HTMLInputElement>(null), menuButton = useRef<HTMLButtonElement>(null);
  const [query, setQuery] = useState(""), [collapsed, setCollapsed] = useState(() => collapsedChapters(collapseScope));
  const [editing, setEditing] = useState(false), [selected, setSelected] = useState<Set<string>>(new Set());
  const [selectionBase, setSelectionBase] = useState<Base | null>(null), [draft, setDraft] = useState<Draft | null>(null);
  const [menu, setMenu] = useState<Menu | null>(null), [resetConfirmation, setResetConfirmation] = useState(false);
  const [pending, setPending] = useState(false), [failure, setFailure] = useState("");
  const owned = useRef(scopeKey), alive = useRef(false), operation = useRef(0), inFlight = useRef(false);
  useLayoutEffect(() => {
    owned.current = scopeKey; alive.current = true; inFlight.current = false;
    setQuery(""); setEditing(false); setSelected(new Set()); setSelectionBase(null);
    setDraft(null); setMenu(null); setResetConfirmation(false); setPending(false); setFailure("");
    return () => { alive.current = false; operation.current++; };
  }, [scopeKey]);
  useLayoutEffect(() => setCollapsed(collapsedChapters(collapseScope)), [scopeKey, collapseScope]);
  const rows = useMemo(() => flattenReaderToc(toc.items), [toc.items]);
  const rowsByID = useMemo(() => new Map(rows.map(row => [row.item.id, row])), [rows]);
  const excerptCounts = useMemo(() => readerTocExcerptCounts(rows, excerpts, doc.id, doc.pageCount), [rows, excerpts, doc.id, doc.pageCount]);
  const signature = useMemo(() => JSON.stringify(toc.items), [toc.items]);
  const base = useMemo<Base>(() => ({ items: toc.items, signature }), [toc.items, signature]);
  const ready = toc.status === "ready", blocked = busy || pending, writable = doc.format === "pdf" && ready && !blocked;
  const activeBase = draft?.kind === "rename" ? draft.base : selectionBase;
  const changed = ready && !!activeBase && activeBase.signature !== signature;
  const roots = useMemo(() => selected.size ? selectedReaderTocRoots(toc.items, selected) : [], [toc.items, selected]);
  const selectedMissing = selected.size > 0 && [...selected].some(id => !rowsByID.has(id));
  const parents = useMemo(() => rows.filter(row => row.item.children?.length).map(row => row.item.id), [rows]);
  const allCollapsed = useMemo(() => parents.length > 0 && parents.every(id => collapsed.has(id)), [parents, collapsed]);
  const needle = query.trim().toLocaleLowerCase();
  const visible = useMemo(() => {
    let collapsedDepth: number | null = null;
    return rows.filter(row => {
      if (needle) return row.item.title.toLocaleLowerCase().includes(needle);
      if (collapsedDepth !== null && row.depth > collapsedDepth) return false;
      collapsedDepth = collapsed.has(row.item.id) ? row.depth : null;
      return true;
    });
  }, [rows, needle, collapsed]);
  const visibleIDs = useMemo(() => new Set(visible.map(row => row.item.id)), [visible]);
  const allVisibleSelected = visible.length > 0 && visible.every(row => selected.has(row.item.id)) && !selectedMissing;
  const activeIndex = useMemo(() => toc.jumpToHeading ? [] : buildActiveTocIndex(toc.items, visibleIDs), [toc.items, visibleIDs, toc.jumpToHeading]);
  const pageHeadingID = !toc.jumpToHeading && toc.headingID && rowsByID.get(toc.headingID)?.item.pageIndex === page ? toc.headingID : undefined;
  const active = toc.jumpToHeading
    ? resolveVisibleTocID(rowsByID, visibleIDs, toc.headingID ?? rows[0]?.item.id)
    : pageHeadingID
      ? resolveVisibleTocID(rowsByID, visibleIDs, pageHeadingID)
      : lookupActiveTocID(activeIndex, page);
  const windowed = useTocWindow(visible, excerptCounts, editing, parents.length > 0, editing || draft ? undefined : active);
  const { list, suppress } = windowed;
  const lastNavigated = useRef<string | null>(null);
  function collapse(ids: Set<string>) {
    lastNavigated.current = null;
    rememberCollapsed(collapseScope, ids);
    setCollapsed(ids);
  }
  function toggleCollapse(id: string) {
    suppress();
    const next = new Set(collapsed);
    if (!next.delete(id)) next.add(id);
    collapse(next);
  }
  function collapseAll(value: boolean) {
    windowed.resumeReveal();
    collapse(new Set(value ? parents : []));
  }
  const toggleLabel = allCollapsed ? t("展开全部章节", "Expand all chapters") : t("收起全部章节", "Collapse all chapters");
  function navigate(item: TocItem) {
    suppress();
    if (toc.jumpToHeading) toc.jumpToHeading(item);
    else go(item.pageIndex, item.anchor);
  }
  function onTargetClick(item: TocItem, detail: number) {
    if (editing) return toggle(item.id);
    const parent = Boolean(item.children?.length && !needle);
    if (parent && detail >= 2) {
      if (lastNavigated.current === item.id) toggleCollapse(item.id);
      return;
    }
    const onCurrentLocation = toc.jumpToHeading
      ? toc.headingID === item.id
      : pageHeadingID
        ? pageHeadingID === item.id
        : (active === item.id || item.pageIndex === page);
    if (parent && onCurrentLocation) return toggleCollapse(item.id);
    lastNavigated.current = parent ? item.id : null;
    navigate(item);
  }
  function arrow(event: KeyboardEvent, row: ReaderTocRow, index: number) {
    if (!event.key.startsWith("Arrow") || event.altKey || event.metaKey || event.ctrlKey) return;
    event.preventDefault(); event.stopPropagation();
    const { item, parentID } = row;
    if (event.key === "ArrowUp" || event.key === "ArrowDown") windowed.focus(index + (event.key === "ArrowUp" ? -1 : 1));
    else if (event.key === "ArrowLeft") {
      if (!needle && item.children?.length && !collapsed.has(item.id)) toggleCollapse(item.id);
      else if (parentID) windowed.focus(windowed.first.get(parentID) ?? index);
    } else if (!needle && item.children?.length) {
      if (collapsed.has(item.id)) toggleCollapse(item.id);
      else windowed.focus(index + 1);
    }
  }
  const draftKind = draft?.kind, renameID = draft?.kind === "rename" ? draft.id : null;
  const draftDirty = draft !== null && (draft.kind === "insert" ? draft.title.trim().length > 0 : draft.title !== draft.originalTitle);
  const confirmDiscardDraft = async () => {
    if (!draftDirty) return true;
    const msg = t("当前目录项标题有未保存的编辑，继续将会放弃修改。确定继续？", "This chapter title has unsaved edits. Continuing will discard them. Continue?");
    return confirmAction({
      title: t("放弃未保存的目录编辑", "Discard unsaved TOC edit"),
      message: msg,
      kind: "warning",
      okLabel: t("放弃", "Discard"),
      cancelLabel: t("取消", "Cancel"),
    });
  };
  useEffect(() => {
    onDirtyChange?.(draftDirty);
    return () => { onDirtyChange?.(false); };
  }, [draftDirty, onDirtyChange]);
  useEffect(() => { if (draftKind) input.current?.focus({ preventScroll: true }); }, [draftKind, renameID]);
  useEffect(() => {
    if (!menu) return;
    const close = () => setMenu(null);
    list.current?.addEventListener("scroll", close);
    const element = list.current;
    return () => element?.removeEventListener("scroll", close);
  }, [menu]);

  async function run(action: () => Promise<boolean>, success?: () => void) {
    if (blocked || inFlight.current) return;
    const owner = scopeKey, id = ++operation.current;
    const current = () => alive.current && owned.current === owner && operation.current === id;
    inFlight.current = true; setPending(true); setFailure("");
    try { if (await action() && current()) success?.(); }
    catch (reason) { if (current()) setFailure(reason instanceof Error ? reason.message : String(reason)); }
    finally { if (current()) { inFlight.current = false; setPending(false); } }
  }
  const clearSelection = () => { setSelected(new Set()); setSelectionBase(null); };
  function toggle(id: string) {
    if (!writable || changed) return;
    const next = toggleReaderTocSelection(toc.items, selected, id);
    setSelected(next); setSelectionBase(next.size ? selectionBase ?? base : null);
  }
  function rename(row: ReaderTocRow, expected: Base) {
    if (!writable) return;
    void confirmDiscardDraft().then(ok => {
      if (!ok || !alive.current) return;
      setEditing(false); clearSelection(); setResetConfirmation(false);
      setDraft({ kind: "rename", id: row.item.id, title: row.item.title, originalTitle: row.item.title, base: expected });
    });
  }
  function apply(kind: "indent" | "outdent" | "delete", ids: string[], expected: Base) {
    if (!writable || !ids.length) return;
    if (kind === "delete") {
      const targetRoots = selectedReaderTocRoots(expected.items, new Set(ids));
      const totalItems = targetRoots.reduce((sum, root) => sum + flattenReaderToc([root.item]).length, 0);
      void confirmAction({
        title: t("删除目录项", "Delete TOC items"),
        message: t(
          `确定要删除选中的 ${targetRoots.length} 个章节（共 ${totalItems} 项）吗？`,
          `Delete ${targetRoots.length} selected chapter(s) (${totalItems} items total)?`,
        ),
        kind: "warning",
        okLabel: t("删除", "Delete"),
        cancelLabel: t("取消", "Cancel"),
      }).then(ok => {
        if (ok && alive.current) void run(() => onApply({ kind, ids }, expected.items), clearSelection);
      });
      return;
    }
    void run(() => onApply({ kind, ids }, expected.items), clearSelection);
  }
  function submit() {
    if (!draft || !draft.title.trim() || !writable || changed) return;
    const value = draft;
    void run(() => value.kind === "rename"
      ? onApply({ kind: "rename", id: value.id, title: value.title.trim() }, value.base.items)
      : onInsert(value.title.trim(), page), () => setDraft(null));
  }
  function reviewLatest() {
    if (!ready || blocked) return;
    if (draft?.kind === "rename") {
      if (!rowsByID.has(draft.id)) { setFailure(t("此目录项已移除，标题输入已保留。请取消后选择另一项。", "This chapter was removed. Your title is preserved; cancel and choose another chapter.")); return; }
      setDraft({ ...draft, base });
    }
    if (selectionBase) {
      const existing = new Set([...selected].filter(id => rowsByID.has(id)));
      let next = new Set<string>();
      for (const root of selectedReaderTocRoots(toc.items, existing)) next = toggleReaderTocSelection(toc.items, next, root.item.id);
      setSelected(next); setSelectionBase(next.size ? base : null);
    }
    setFailure("");
  }
  function openRowMenu(row: ReaderTocRow, anchor: DOMRect) { if (!blocked) setMenu({ kind: "row", anchor, row, base }); }
  function chapterAction(action: ReaderTocEditorProps["onReorganizeChapter"], row: ReaderTocRow, expected: Base) {
    if (!action || !writable || expected.signature !== signature) return;
    void run(() => action(row.item.id, expected.items));
  }
  const chapterFolded = menu?.kind === "row" && !!doc.pdfReadingFolds?.some(fold => fold.chapterID === menu.row.item.id);
  const menuItems: ActionItem[] = menu?.kind === "toc" ? [
    { title: t("展开全部章节", "Expand all chapters"), disabled: !ready || blocked || !collapsed.size, run: () => collapseAll(false) },
    { title: t("收起全部章节", "Collapse all chapters"), disabled: !ready || blocked || !parents.length || allCollapsed, run: () => collapseAll(true) },
    { title: t("重新读取文档目录", "Reload document contents"), separatorBefore: true, disabled: blocked || toc.status === "loading", run: toc.retry },
    ...(doc.format === "pdf" ? [{ title: t("还原原始目录…", "Restore original contents…"), destructive: true, disabled: !writable, run: () => setResetConfirmation(true) }] : []),
  ] : menu?.kind === "row" ? [
    { title: t("跳转到第 " + tocPageNumber(toc, menu.row.item) + (doc.format === "epub" ? " 章" : " 页"), "Go to " + (doc.format === "epub" ? "chapter " : "page ") + tocPageNumber(toc, menu.row.item)), run: () => navigate(menu.row.item) },
    ...(doc.format === "pdf" ? [
      ...(onReorganizeChapter ? [{ title: t("加入重组清单", "Add chapter to reorganization"), separatorBefore: true,
        disabled: !writable || menu.base.signature !== signature, run: () => chapterAction(onReorganizeChapter, menu.row, menu.base) }] : []),
      ...(onToggleChapterFold ? [{ title: chapterFolded ? t("取消本章折叠", "Remove chapter fold") : t("折叠本章", "Fold this chapter"), destructive: chapterFolded,
        disabled: !writable || menu.base.signature !== signature, run: () => chapterAction(onToggleChapterFold, menu.row, menu.base) }] : []),
    ] : []),
    ...(!standalone && onImportChapter ? [{ title: t("将此章节转为脑图卡片", "Create a mind map card from this chapter"),
      separatorBefore: doc.format === "pdf", disabled: !ready || blocked || menu.base.signature !== signature,
      run: () => { void run(() => onImportChapter(menu.row.item.id, menu.base.items)); } }] : []),
    ...(doc.format === "pdf" ? [
      { title: t("重命名目录项", "Rename chapter"), separatorBefore: true, disabled: !writable, run: () => rename(menu.row, menu.base) },
      { title: t("增加缩进", "Indent"), disabled: !writable || menu.row.siblingIndex === 0, run: () => apply("indent", [menu.row.item.id], menu.base) },
      { title: t("减少缩进", "Outdent"), disabled: !writable || menu.row.depth === 0, run: () => apply("outdent", [menu.row.item.id], menu.base) },
      { title: t("删除目录项及子目录", "Delete chapter and descendants"), destructive: true, disabled: !writable, run: () => apply("delete", [menu.row.item.id], menu.base) },
    ] : []),
  ] : [];
  const toggleEditing = () => {
    void confirmDiscardDraft().then(ok => {
      if (!ok || !alive.current) return;
      setEditing(value => !value); clearSelection(); setDraft(null); setMenu(null); setResetConfirmation(false);
    });
  };
  const canBatch = writable && !changed && !selectedMissing && roots.length > 0;
  return <div id={panelID} className="ar-toc-editor" data-has-tree={parents.length > 0} onPointerDownCapture={suppress} onWheelCapture={suppress} onTouchStartCapture={suppress} onKeyDownCapture={suppress} role="tabpanel" data-nav-tab="0" aria-labelledby={labelledBy} aria-label={labelledBy ? undefined : t("目录", "Contents")} data-toc-editing={editing} data-toc-menu-open={menu ? "" : undefined} data-standalone={standalone} aria-busy={pending}>
    <div className="ar-nav-search">
      <div className="ar-toc-search-line"><label><ReaderGlyph kind="search" size={12}/><input type="search" disabled={!ready} aria-label={t("搜索章节标题", "Search chapter titles")} placeholder={t("搜索章节标题", "Search chapter titles")} value={query} onChange={event => setQuery(event.target.value)}/></label>
        <button type="button" className="ar-toc-toggle" data-control-id="reader.drawer.toc.toggleAll" disabled={!ready || !parents.length || Boolean(needle)}
          aria-label={toggleLabel} title={toggleLabel} onClick={() => collapseAll(!allCollapsed)}>{allCollapsed ? <ChevronsUpDown size={14}/> : <ChevronsDownUp size={14}/>}</button>
        {doc.format === "pdf" && <button type="button" className="ar-toc-add" disabled={!writable} aria-expanded={draft !== null} aria-label={draft ? t("关闭目录编辑", "Close chapter editing") : t("在当前页新增目录项", "Add chapter at this page")} title={draft ? t("关闭目录编辑", "Close chapter editing") : t("在当前页 (P." + (page + 1) + ") 新增目录项", "Add chapter at page " + (page + 1))} onClick={() => {
          void confirmDiscardDraft().then(ok => {
            if (!ok || !alive.current) return;
            setEditing(false); clearSelection(); setResetConfirmation(false); setDraft(draft ? null : { kind: "insert", title: "" });
          });
        }}><ReaderGlyph kind={draft ? "close" : "plus"} size={12}/></button>}
      </div>
      {draft && <form className="ar-toc-title-form" onSubmit={event => { event.preventDefault(); submit(); }} onKeyDown={event => {
        if (event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229) { if (event.key === "Enter") event.preventDefault(); return; }
        if (event.key === "Escape" && !blocked) {
          event.preventDefault(); event.stopPropagation();
          void confirmDiscardDraft().then(ok => { if (ok && alive.current) setDraft(null); });
        }
      }}><input ref={input} disabled={blocked} aria-label={t("章节标题", "Chapter title")} placeholder={draft.kind === "rename" ? t("输入新的章节标题…", "Enter a new chapter title…") : t("输入 P." + (page + 1) + " 章节标题…", "Enter a chapter title for page " + (page + 1) + "…")} value={draft.title} onChange={event => setDraft({ ...draft, title: event.target.value })}/>
        <button type="submit" disabled={!writable || changed || !draft.title.trim()}>{draft.kind === "rename" ? t("保存", "Save") : t("添加", "Add")}</button></form>}
    </div>
    {(error || failure || changed) && <div className="ar-toc-edit-feedback" role="alert">
      {(error || failure) && <p>{failure || error}</p>}
      {changed && <><p>{t("目录已更新。输入和选择已保留，请核对当前目录后继续。", "Contents changed. Your input and selection are preserved; review the current chapters before continuing.")}</p>
        <div><button type="button" disabled={blocked} onClick={toc.retry}>{t("重新读取", "Reload")}</button>
          <button type="button" disabled={blocked || !ready} onClick={reviewLatest}>{t("已核对，保留编辑继续", "Reviewed; keep editing")}</button></div></>}
    </div>}
    <div ref={list} className="ar-nav-list" onScroll={windowed.onScroll}>
      {(toc.status === "idle" || toc.status === "loading") && <div className="ar-nav-empty" role="status"><ReaderGlyph kind="contents" size={24}/><p>{t("正在读取目录…", "Loading contents…")}</p></div>}
      {toc.status === "error" && <div className="ar-nav-empty" role="alert"><ReaderGlyph kind="contents" size={24}/><p>{t("未能读取目录", "Could not load contents")}</p><p>{toc.error}</p><button type="button" onClick={toc.retry}>{t("重试", "Retry")}</button></div>}
      {ready && <div className="ar-toc-spacer" style={{ height: windowed.offsetTop }}/>}
      {ready && visible.slice(windowed.start, windowed.end).map((row, offset) => {
        const index = windowed.start + offset;
        const { item, depth } = row;
        const count = excerptCounts.get(item.id) ?? 0;
        const key = rowKey(row, count > 0);
        return <div key={key} ref={windowed.observeRow} data-row-key={key} data-has-cards={count > 0 || undefined}
          onKeyDown={event => arrow(event, row, index)} className="ar-toc-row" data-active={active === item.id} style={{ paddingLeft: needle ? 6 : tocIndent(depth, windowed.width, editing) }} onContextMenu={event => {
          event.preventDefault(); event.currentTarget.querySelector<HTMLButtonElement>(".ar-toc-target")?.focus({ preventScroll: true }); openRowMenu(row, new DOMRect(event.clientX, event.clientY, 0, 0));
        }}>
          {editing && <button type="button" className="ar-toc-select" disabled={!writable || changed} aria-label={t("选择 " + item.title + " 及子目录", "Select " + item.title + " and descendants")} aria-pressed={selected.has(item.id)} data-control-id={"reader.drawer.toc.select." + item.id} onClick={() => toggle(item.id)}><SelectionCircle selected={selected.has(item.id)}/></button>}
          {item.children?.length && !needle ? <button className="ar-toc-disclosure" type="button" aria-label={(collapsed.has(item.id) ? t("展开 ", "Expand ") : t("收起 ", "Collapse ")) + item.title} aria-expanded={!collapsed.has(item.id)} onClick={e => { e.stopPropagation(); toggleCollapse(item.id); }}>{collapsed.has(item.id) ? <ChevronRight size={13}/> : <ChevronDown size={13}/>}</button> : <span className="ar-toc-disclosure"/>}
          <button className="ar-toc-target" type="button" disabled={editing && (!writable || changed)} aria-current={active === item.id ? "location" : undefined} aria-pressed={editing ? selected.has(item.id) : undefined} aria-label={item.title + "，" + t("第 ", "page ") + tocPageNumber(toc, item) + (doc.format === "epub" ? t(" 章", "") : t(" 页", ""))} title={item.title} data-toc-index={index} data-control-id={"reader.drawer.toc.item." + item.id} onClick={event => onTargetClick(item, event.detail)} onKeyDown={event => {
            if (event.key === "ContextMenu" || event.shiftKey && event.key === "F10") { event.preventDefault(); event.stopPropagation(); openRowMenu(row, event.currentTarget.getBoundingClientRect()); }
          }}><span><b className="ar-toc-title-text">{renderHighlightedTitle(item.title, needle)}</b>{count > 0 && <em>{count}{t(" 张卡片", " cards")}</em>}</span><small>{tocPageNumber(toc, item)}</small></button>
        </div>;
      })}
      {ready && <div className="ar-toc-spacer" style={{ height: windowed.bottom }}/> }
      {ready && !visible.length && <div className="ar-nav-empty"><ReaderGlyph kind="contents" size={24}/><p>{query ? t("没有匹配的章节", "No matching chapters") : t("这份文档没有目录", "This document has no table of contents")}</p>
        {!query && doc.format === "pdf" && writable && <button type="button" className="ar-nav-action-btn" data-control-id="reader.drawer.toc.emptyAdd" onClick={() => { setEditing(false); clearSelection(); setDraft({ kind: "insert", title: "" }); }}>{t("新增目录项", "Add chapter")}</button>}
      </div>}
    </div>
    <footer className="ar-nav-footer">
      {doc.format === "pdf" && <><button type="button" data-control-id="reader.drawer.toc.edit" disabled={!writable || rows.length === 0} onClick={toggleEditing}>{editing ? t("完成", "Done") : t("编辑", "Edit")}</button>{foldControls ?? <button type="button" disabled={blocked} onClick={showFolds}>{t("折叠", "Folds")}</button>}</>}
      <span title={ready && visible.length < rows.length ? t(`显示 ${visible.length} / 共 ${rows.length} 节`, `Showing ${visible.length} of ${rows.length} chapters`) : undefined}>{ready ? (needle ? t(`匹配 ${visible.length}/${rows.length}`, `${visible.length}/${rows.length} match`) : visible.length < rows.length ? `${visible.length}/${rows.length}${t(" 节", "")}` : <>{standalone ? t("共 ", "") : ""}{rows.length}{t(" 节", " chapters")}</>) : toc.status === "error" ? "—" : "…"}</span>
      <button ref={menuButton} type="button" className="ar-toc-menu-trigger" data-control-id="reader.drawer.toc.actions" aria-label={t("目录操作", "Contents actions")} aria-haspopup="menu" aria-expanded={menu?.kind === "toc"} disabled={!ready || blocked} onClick={event => setMenu(menu?.kind === "toc" ? null : { kind: "toc", anchor: event.currentTarget.getBoundingClientRect() })}>{t("目录", "Contents")}<ChevronDown size={9.5}/></button>
      {((!standalone && onImportAll) || onOpenTocDialog) && <button type="button" className="ar-toc-import" data-control-id="reader.drawer.toc.import"
        title={t("目录一键生成脑图", "Generate mind map from contents")} aria-label={t("目录一键生成脑图", "Generate mind map from contents")}
        disabled={!ready || blocked || rows.length === 0} onClick={() => {
          if (onOpenTocDialog) { onOpenTocDialog(); return; }
          if (onImportAll) void run(() => onImportAll(base.items));
        }}><ReaderGlyph kind="mindMapTree" size={11}/>{t("入脑图", "To map")}</button>}
    </footer>
    {editing && <div className="ar-toc-batch" role="group" aria-label={t("目录批量编辑", "Batch chapter editing")}>
      <button type="button" disabled={!writable || changed || !visible.length} data-control-id="reader.drawer.toc.selectAll" onClick={() => {
        const next = allVisibleSelected
          ? new Set<string>()
          : new Set(visible.flatMap(row => flattenReaderToc([row.item]).map(entry => entry.item.id)));
        setSelected(next); setSelectionBase(next.size ? base : null);
      }}>{allVisibleSelected ? t("取消全选", "None") : t("全选", "All")}</button>
      <span>{t("已选 ", "")}{selected.size}</span>
      <button type="button" disabled={!canBatch || roots.length !== 1} aria-label={t("重命名所选目录项", "Rename selected chapter")} data-control-id="reader.drawer.toc.rename" onClick={() => { const row = roots[0]; if (row) rename(row, selectionBase ?? base); }}>{t("重命名", "Rename")}</button>
      <button type="button" disabled={!canBatch || roots.some(row => row.siblingIndex === 0)} aria-label={t("增加所选目录缩进", "Indent selected chapters")} data-control-id="reader.drawer.toc.indent" onClick={() => apply("indent", [...selected], selectionBase ?? base)}>{t("缩进", "Indent")}</button>
      <button type="button" disabled={!canBatch || roots.some(row => row.depth === 0)} aria-label={t("减少所选目录缩进", "Outdent selected chapters")} data-control-id="reader.drawer.toc.outdent" onClick={() => apply("outdent", [...selected], selectionBase ?? base)}>{t("反缩进", "Outdent")}</button>
      <button type="button" className="ar-toc-delete" disabled={!canBatch} aria-label={t("删除所选目录及子目录", "Delete selected chapters and descendants")} data-control-id="reader.drawer.toc.delete" onClick={() => apply("delete", [...selected], selectionBase ?? base)}><ReaderGlyph kind="trash" size={13}/></button>
    </div>}
    {resetConfirmation && <div className="ar-toc-reset-confirm" role="group" aria-label={t("还原原始目录", "Restore original contents")} onKeyDown={event => {
      if (event.key === "Escape" && !event.nativeEvent.isComposing && event.nativeEvent.keyCode !== 229 && !blocked) { event.preventDefault(); event.stopPropagation(); setResetConfirmation(false); menuButton.current?.focus(); }
    }}><span>{t("还原原始目录？", "Restore original contents?")}</span><button type="button" autoFocus disabled={blocked} onClick={() => { setResetConfirmation(false); menuButton.current?.focus(); }}>{t("取消", "Cancel")}</button>
      <button type="button" className="ar-toc-reset-action" disabled={!writable} onClick={() => void run(onReset, () => { setResetConfirmation(false); collapse(new Set()); setDraft(null); clearSelection(); menuButton.current?.focus(); })}>{t("还原", "Restore")}</button></div>}
    {menu && <ActionMenu surface="reader-toc-actions" anchor={menu.anchor} trigger={menu.kind === "toc" ? menuButton : null} items={menuItems} container={list.current?.closest<HTMLDialogElement>("dialog[open]") ?? document.body} close={() => setMenu(null)}/>}
  </div>;
}
