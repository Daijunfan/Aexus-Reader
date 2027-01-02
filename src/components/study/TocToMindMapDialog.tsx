import { useEffect, useMemo, useRef, useState } from "react";
import { ChevronDown, ChevronRight, Search, Sparkles, X } from "lucide-react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, Sheet, TocItem } from "../../types/aexus";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { AxSelect } from "../common/AxSelect";
import { shortcutKeyLabel } from "../common/ShortcutCatalog";
import { entries } from "../mindmap/workbookEditing";
import { topicDisplayLabel } from "../mindmap/topicDisplayLabel";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import {
  collectImportedTocKeys,
  normalizeTocTree,
  tocImportIdentityKey,
  type StudyTocImportRequest,
} from "../mindmap/StudyTocImportPlan";
import "./tocToMindMap.css";

interface FlatNode {
  item: TocItem;
  depth: number;
  parentId: string | null;
  descendantIds: string[];
  alreadyImported: boolean;
}

function flattenTree(
  roots: readonly TocItem[],
  importedKeys: ReadonlySet<string>,
  maxDepth: number | null,
  docFormat?: AexusDocument["format"],
): FlatNode[] {
  const result: FlatNode[] = [];
  const walk = (nodes: readonly TocItem[], depth: number, parentId: string | null): string[] => {
    const collected: string[] = [];
    for (const item of nodes) {
      if (maxDepth !== null && depth > maxDepth) continue;
      const itemAnchor = item.anchor ?? (docFormat === "markdown" ? item.id : undefined);
      const alreadyImported =
        importedKeys.has(tocImportIdentityKey(item.pageIndex, item.title, itemAnchor)) ||
        importedKeys.has(tocImportIdentityKey(item.pageIndex, item.title));
      const entry: FlatNode = {
        item,
        depth,
        parentId,
        descendantIds: [],
        alreadyImported,
      };
      result.push(entry);
      const childIds = walk(item.children, depth + 1, item.id);
      entry.descendantIds = childIds;
      collected.push(item.id, ...childIds);
    }
    return collected;
  };
  walk(roots, 0, null);
  return result;
}

function measureTree(roots: readonly TocItem[]): { total: number; maxDepth: number; countByMaxDepth: number[] } {
  const perDepth: number[] = [];
  const walk = (nodes: readonly TocItem[], depth: number) => {
    for (const item of nodes) {
      perDepth[depth] = (perDepth[depth] ?? 0) + 1;
      walk(item.children, depth + 1);
    }
  };
  walk(roots, 0);
  const countByMaxDepth: number[] = [];
  let running = 0;
  for (let d = 0; d < perDepth.length; d++) {
    running += perDepth[d] ?? 0;
    countByMaxDepth.push(running);
  }
  return { total: running, maxDepth: Math.max(0, perDepth.length - 1), countByMaxDepth };
}

function pruneSelectedTree(
  roots: readonly TocItem[],
  selected: ReadonlySet<string>,
  maxDepth: number | null,
  depth = 0,
): TocItem[] {
  if (maxDepth !== null && depth > maxDepth) return [];
  const out: TocItem[] = [];
  for (const item of roots) {
    const prunedChildren = pruneSelectedTree(item.children, selected, maxDepth, depth + 1);
    if (selected.has(item.id)) {
      out.push({ ...item, children: prunedChildren });
    } else if (prunedChildren.length) {
      // Promote selected children cleanly when an intermediate heading was unchecked.
      out.push(...prunedChildren);
    }
  }
  return out;
}

export interface TocToMindMapDialogProps {
  studySetID: string;
  studyTitle: string;
  documents: readonly AexusDocument[];
  initialDocumentId: string | null;
  activeSheet: Sheet | null;
  selectedTopic: { id: string; title: string; isRoot: boolean } | null;
  onImport: (request: Extract<StudyTocImportRequest, { mode: "all" }>) => Promise<number>;
  onOpenManualToc?: (documentId: string) => void;
  onClose: () => void;
}

export function TocToMindMapDialog({
  studySetID,
  studyTitle,
  documents,
  initialDocumentId,
  activeSheet,
  selectedTopic,
  onImport,
  onOpenManualToc,
  onClose,
}: TocToMindMapDialogProps) {
  const t = useText();
  const undoKey = shortcutKeyLabel("Mod+Z", useAexusStore(s => s.platform === "macos"));
  const eligibleDocs = useMemo(
    () => documents.filter(d => d.format !== "media" && d.format !== "image"),
    [documents],
  );
  const [docId, setDocId] = useState<string>(
    () => (initialDocumentId && eligibleDocs.some(d => d.id === initialDocumentId) ? initialDocumentId : eligibleDocs[0]?.id ?? ""),
  );
  const doc = useMemo(() => eligibleDocs.find(d => d.id === docId) ?? null, [eligibleDocs, docId]);

  const [loading, setLoading] = useState(false);
  const [loadError, setLoadError] = useState("");
  const [rawTree, setRawTree] = useState<TocItem[]>([]);
  const [depthLimit, setDepthLimit] = useState<number | null>(null);
  const [selected, setSelected] = useState<Set<string>>(() => new Set());
  const [collapsed, setCollapsed] = useState<Set<string>>(() => new Set());
  const [query, setQuery] = useState("");
  const [submitting, setSubmitting] = useState(false);
  const [submitError, setSubmitError] = useState("");

  const hasNonRootSelected = Boolean(selectedTopic && !selectedTopic.isRoot);
  const selectedFullTopic = useMemo(
    () => (hasNonRootSelected && activeSheet && selectedTopic
      ? entries(activeSheet).find(r => r.topic.id === selectedTopic.id)?.topic ?? null
      : null),
    [activeSheet, hasNonRootSelected, selectedTopic],
  );
  const defaultTargetRootFor = (targetDoc: AexusDocument | null, nonRoot: boolean, fullTopic: typeof selectedFullTopic): "selected" | "sheetRoot" => {
    if (!nonRoot) return "sheetRoot";
    const extraDoc = fullTopic?.extras.aexusDocumentID;
    if (typeof extraDoc === "string" && targetDoc && extraDoc.toLowerCase() !== targetDoc.id.toLowerCase()) {
      return "sheetRoot";
    }
    return "selected";
  };
  const [targetRoot, setTargetRoot] = useState<"selected" | "sheetRoot">(
    () => defaultTargetRootFor(doc, hasNonRootSelected, selectedFullTopic),
  );
  const sheetHasContent = Boolean(activeSheet && (activeSheet.root.children.length > 0 || activeSheet.floating.length > 0));
  const [wrapWithBookTitle, setWrapWithBookTitle] = useState<boolean>(() => {
    if (!doc) return false;
    if (eligibleDocs.length > 1 || sheetHasContent) return true;
    return doc.title.trim().toLowerCase() !== studyTitle.trim().toLowerCase();
  });
  const [autoCollapseDeep, setAutoCollapseDeep] = useState<boolean>(true);
  const dialogRef = useRef<HTMLDialogElement>(null);
  const ime = useDialogImeGuard(() => { if (!submitting) onClose(); });

  const importedKeys = useMemo(
    () => (doc ? collectImportedTocKeys(activeSheet, doc.id) : new Set<string>()),
    [activeSheet, doc?.id],
  );
  const loadContextRef = useRef({
    doc,
    importedKeys,
    eligibleCount: eligibleDocs.length,
    sheetHasContent,
    studyTitle,
    hasNonRootSelected,
    selectedFullTopic,
  });
  loadContextRef.current = {
    doc,
    importedKeys,
    eligibleCount: eligibleDocs.length,
    sheetHasContent,
    studyTitle,
    hasNonRootSelected,
    selectedFullTopic,
  };

  // Load effective TOC strictly when the chosen document ID changes so background activeSheet updates never reset selections.
  useEffect(() => {
    const ctx = loadContextRef.current;
    const currentDoc = ctx.doc;
    setQuery("");
    setTargetRoot(defaultTargetRootFor(currentDoc, ctx.hasNonRootSelected, ctx.selectedFullTopic));
    if (!currentDoc) {
      setRawTree([]);
      return;
    }
    let alive = true;
    setLoading(true);
    setLoadError("");
    setSubmitError("");
    void api
      .getEffectiveToc(currentDoc.id)
      .then(items => {
        if (!alive) return;
        const ctx = loadContextRef.current;
        const normalized = normalizeTocTree(items);
        const metrics = measureTree(normalized);
        const initialLimit = metrics.total > 60 && metrics.maxDepth >= 1 ? 1 : null;
        const flat = flattenTree(normalized, ctx.importedKeys, initialLimit, currentDoc.format);
        const freshIds = new Set(flat.filter(n => !n.alreadyImported).map(n => n.item.id));
        // If everything was already imported, keep nothing pre-checked so user explicitly chooses.
        setRawTree(normalized);
        setDepthLimit(initialLimit);
        setSelected(freshIds);
        setCollapsed(new Set(flat.filter(n => n.depth >= 1 && n.descendantIds.length > 0).map(n => n.item.id)));
        setAutoCollapseDeep(freshIds.size > 24);
        setWrapWithBookTitle(
          ctx.eligibleCount > 1 ||
            ctx.sheetHasContent ||
            currentDoc.title.trim().toLowerCase() !== ctx.studyTitle.trim().toLowerCase(),
        );
      })
      .catch(err => {
        if (!alive) return;
        setLoadError(String(err));
        setRawTree([]);
      })
      .finally(() => {
        if (alive) setLoading(false);
      });
    return () => {
      alive = false;
    };
  }, [doc?.id]);

  const metrics = useMemo(() => measureTree(rawTree), [rawTree]);
  const flatNodes = useMemo(
    () => flattenTree(rawTree, importedKeys, depthLimit, doc?.format),
    [rawTree, importedKeys, depthLimit, doc?.format],
  );
  const nodeById = useMemo(() => new Map(flatNodes.map(n => [n.item.id, n])), [flatNodes]);

  const trimmedQuery = query.trim().toLowerCase();
  const visibleNodes = useMemo(() => {
    if (trimmedQuery) {
      return flatNodes.filter(n => n.item.title.toLowerCase().includes(trimmedQuery));
    }
    const hidden = new Set<string>();
    const out: FlatNode[] = [];
    for (const node of flatNodes) {
      if (node.parentId && hidden.has(node.parentId)) {
        hidden.add(node.item.id);
        continue;
      }
      out.push(node);
      if (collapsed.has(node.item.id)) hidden.add(node.item.id);
    }
    return out;
  }, [flatNodes, trimmedQuery, collapsed]);

  const selectedCount = useMemo(
    () => flatNodes.reduce((acc, n) => acc + (selected.has(n.item.id) ? 1 : 0), 0),
    [flatNodes, selected],
  );
  const duplicateCount = useMemo(
    () => flatNodes.reduce((acc, n) => acc + (n.alreadyImported ? 1 : 0), 0),
    [flatNodes],
  );

  const depthOptions = useMemo(() => {
    const opts: Array<{ limit: number | null; label: string; count: number }> = [];
    if (metrics.maxDepth >= 1) {
      opts.push({ limit: 0, label: t("仅 1 级", "Level 1"), count: metrics.countByMaxDepth[0] ?? 0 });
    }
    if (metrics.maxDepth >= 2) {
      opts.push({ limit: 1, label: t("前 2 级", "Top 2"), count: metrics.countByMaxDepth[1] ?? 0 });
    }
    if (metrics.maxDepth >= 3) {
      opts.push({ limit: 2, label: t("前 3 级", "Top 3"), count: metrics.countByMaxDepth[2] ?? 0 });
    }
    opts.push({ limit: null, label: t("全部层级", "All levels"), count: metrics.total });
    return opts;
  }, [metrics, t]);

  const applyDepthLimit = (limit: number | null) => {
    setDepthLimit(limit);
    const nextFlat = flattenTree(rawTree, importedKeys, limit, doc?.format);
    const nextSelected = new Set(nextFlat.filter(n => !n.alreadyImported).map(n => n.item.id));
    setSelected(nextSelected);
    setCollapsed(new Set(nextFlat.filter(n => n.depth >= 1 && n.descendantIds.length > 0).map(n => n.item.id)));
    setAutoCollapseDeep(nextSelected.size > 24);
  };

  const toggleCollapseNode = (id: string) => {
    setCollapsed(prev => {
      const next = new Set(prev);
      if (next.has(id)) next.delete(id);
      else next.add(id);
      return next;
    });
  };

  const toggleNode = (id: string) => {
    const node = nodeById.get(id);
    if (!node) return;
    setSelected(prev => {
      const next = new Set(prev);
      const willCheck = !next.has(id);
      if (willCheck) {
        next.add(id);
        for (const childId of node.descendantIds) next.add(childId);
      } else {
        next.delete(id);
        for (const childId of node.descendantIds) next.delete(childId);
      }
      return next;
    });
  };

  const targetSelectionPool = () => {
    if (!trimmedQuery) return flatNodes;
    const ids = new Set<string>();
    for (const node of visibleNodes) {
      ids.add(node.item.id);
      for (const childId of node.descendantIds) ids.add(childId);
    }
    return flatNodes.filter(n => ids.has(n.item.id));
  };

  const selectAllVisible = () => {
    setSelected(new Set(targetSelectionPool().map(n => n.item.id)));
  };

  const selectOnlyFresh = () => {
    setSelected(new Set(targetSelectionPool().filter(n => !n.alreadyImported).map(n => n.item.id)));
  };

  const clearSelection = () => {
    setSelected(new Set());
  };

  const handleSubmit = async () => {
    if (!doc || submitting || selectedCount === 0) return;
    const pruned = pruneSelectedTree(rawTree, selected, depthLimit);
    if (!pruned.length) return;
    setSubmitting(true);
    setSubmitError("");
    try {
      const effectiveDepth = depthLimit ?? metrics.maxDepth;
      const collapseFromDepth = autoCollapseDeep
        ? (pruned.length === 1 && effectiveDepth >= 2 ? 1 : effectiveDepth >= 1 ? 0 : null)
        : null;
      await onImport({
        studySetID,
        documentID: doc.id,
        pageCount: doc.pageCount,
        mode: "all",
        items: pruned,
        wrapTitle: wrapWithBookTitle ? doc.title : null,
        collapseFromDepth,
        cleanFramework: true,
        targetRoot,
      });
      onClose();
    } catch (err) {
      setSubmitError(String(err));
    } finally {
      setSubmitting(false);
    }
  };

  const keyActionsRef = useRef({ onClose, handleSubmit, submitting, selectedCount, ime });
  keyActionsRef.current = { onClose, handleSubmit, submitting, selectedCount, ime };

  useEffect(() => {
    const host = dialogRef.current;
    const opener = document.activeElement;
    if (host && typeof host.showModal === "function" && !host.open) {
      host.showModal();
    }
    host?.focus({ preventScroll: true });
    const onKeyDown = (event: KeyboardEvent) => {
      const state = keyActionsRef.current;
      if (state.ime.isImeActive(event)) return;
      if (event.key === "Escape") {
        if (document.querySelector('[role="listbox"],[role="menu"],.ax-confirm-scrim')) return;
        if (!state.submitting) {
          event.preventDefault();
          event.stopPropagation();
          state.onClose();
        }
        return;
      }
      if ((event.metaKey || event.ctrlKey) && event.key === "Enter" && !state.submitting && state.selectedCount > 0) {
        event.preventDefault();
        event.stopPropagation();
        void state.handleSubmit();
        return;
      }
      if (event.key === "Tab" && !event.ctrlKey && !event.metaKey && !event.altKey && host) {
        const controls = Array.from(host.querySelectorAll<HTMLElement>(
          'button,input,select,textarea,a[href],[tabindex]',
        )).filter(el => !el.matches(':disabled,[type="hidden"],[tabindex="-1"]') && el.getClientRects().length > 0);
        const first = controls[0];
        const last = controls.at(-1);
        const active = document.activeElement;
        if (!controls.length) {
          event.preventDefault();
          return;
        }
        if (first && last && (!host.contains(active) || (event.shiftKey && active === first) || (!event.shiftKey && active === last))) {
          event.preventDefault();
          (event.shiftKey ? last : first).focus();
        }
      }
    };
    window.addEventListener("keydown", onKeyDown, true);
    return () => {
      window.removeEventListener("keydown", onKeyDown, true);
      if (host?.open) host.close();
      if (opener instanceof HTMLElement && opener.isConnected) opener.focus({ preventScroll: true });
    };
  }, []);

  const collapsibleIds = useMemo(
    () => flatNodes.filter(n => n.descendantIds.length > 0).map(n => n.item.id),
    [flatNodes],
  );
  const allExpanded = collapsibleIds.length > 0 && collapsibleIds.every(id => !collapsed.has(id));
  const toggleExpandAll = () => {
    if (allExpanded) {
      setCollapsed(new Set(collapsibleIds));
    } else {
      setCollapsed(new Set());
    }
  };
  const emptyTocHint = doc?.format === "markdown"
    ? t(
        "当前 Markdown 文档暂无标题层级；请在原文档中添加 # / ## 等 Markdown 标题，保存后重新打开即可一键生成脑图框架。",
        "This Markdown document has no headings yet. Add # / ## headings to the document, save, and reopen to generate a mind map.",
      )
    : doc?.format === "epub"
      ? t(
          "当前 EPUB 电子书未包含内置目录（NCX/NAV），暂不支持自动提取章节框架；你可以直接在阅读中划词摘录构建脑图。",
          "This EPUB has no embedded table of contents (NCX/NAV). You can still build your mind map with text excerpts while reading.",
        )
      : t(
          "部分扫描版 PDF 未自带书签目录；你可以先在阅读器「目录」侧栏快速添加几个大章，再一键生成脑图框架。",
          "This PDF has no embedded outline yet. Add chapters in the Reader Contents drawer, then generate your mind map.",
        );

  return (
    <dialog
      ref={dialogRef}
      tabIndex={-1}
      className="toc-map-dialog"
      aria-label={t("目录一键生成思维导图", "Generate Mind Map from Table of Contents")}
      data-control-id="study.tocToMindMap.dialog"
      onCancel={e => {
        e.preventDefault();
        if (!ime.isImeActive() && !submitting && !document.querySelector('[role="listbox"],[role="menu"],.ax-confirm-scrim')) {
          onClose();
        }
      }}
      onMouseDown={e => {
        if (e.target === e.currentTarget && !submitting) onClose();
      }}
      onCompositionStartCapture={ime.onCompositionStart}
      onCompositionEndCapture={ime.onCompositionEnd}
    >
      <div className="toc-map-shell">
        <header className="toc-map-header">
          <div className="toc-map-title-group">
            <span className="toc-map-icon" aria-hidden="true">
              <ReaderGlyph kind="mindMapTree" size={16} />
            </span>
            <div>
              <h2>{t("目录一键生成思维导图", "Generate Mind Map from Contents")}</h2>
              <p className="toc-map-subtitle">
                {t(
                  `按章节层级秒建知识框架，点击任意节点直达原文页，${undoKey} 可一键撤销`,
                  `Build a structured mind map framework in one click. Every chapter jumps back to its source page (${undoKey} to undo).`,
                )}
              </p>
            </div>
          </div>
          <button
            type="button"
            className="toc-map-close"
            aria-label={t("关闭", "Close")}
            disabled={submitting}
            onClick={onClose}
          >
            <X size={16} />
          </button>
        </header>

        {eligibleDocs.length > 1 && (
          <div className="toc-map-doc-row">
            <span>{t("来源文档", "Source document")}</span>
            <AxSelect
              className="toc-map-doc-select"
              aria-label={t("来源文档", "Source document")}
              value={docId}
              disabled={submitting}
              options={eligibleDocs.map(item => ({
                value: item.id,
                label: `${item.title} (${item.format.toUpperCase()})`,
              }))}
              onChange={setDocId}
            />
          </div>
        )}

        {loading ? (
          <div className="toc-map-state" role="status">
            <ReaderGlyph kind="contents" size={26} />
            <p>{t("正在读取文档目录…", "Loading table of contents…")}</p>
          </div>
        ) : loadError ? (
          <div className="toc-map-state toc-map-state-error" role="alert">
            <ReaderGlyph kind="contents" size={26} />
            <p>{t("读取目录失败", "Failed to load contents")}</p>
            <small>{loadError}</small>
          </div>
        ) : !rawTree.length ? (
          <div className="toc-map-state">
            <ReaderGlyph kind="contents" size={28} />
            <strong>{t("当前文档暂无内置目录", "No table of contents found")}</strong>
            <p>{emptyTocHint}</p>
            {doc?.format === "pdf" && onOpenManualToc && (
              <button
                type="button"
                className="toc-map-secondary-btn"
                onClick={() => {
                  onClose();
                  onOpenManualToc(doc.id);
                }}
              >
                {t("去目录面板添加章节", "Open Contents Drawer")}
              </button>
            )}
          </div>
        ) : (
          <>
            <div className="toc-map-controls">
              <div className="toc-map-depths" role="group" aria-label={t("导入深度", "Import depth")}>
                {depthOptions.map(opt => (
                  <button
                    key={String(opt.limit)}
                    type="button"
                    className={"toc-map-depth-btn" + (depthLimit === opt.limit ? " active" : "")}
                    aria-pressed={depthLimit === opt.limit}
                    disabled={submitting}
                    onClick={() => applyDepthLimit(opt.limit)}
                  >
                    <span>{opt.label}</span>
                    <em>{opt.count}</em>
                  </button>
                ))}
              </div>
              <div className="toc-map-filter-bar">
                <label className="toc-map-search">
                  <Search size={13} aria-hidden="true" />
                  <input
                    type="search"
                    value={query}
                    placeholder={t("筛选章节标题…", "Filter chapters…")}
                    onChange={e => setQuery(e.target.value)}
                  />
                </label>
                <div className="toc-map-quick-actions">
                  <button type="button" onClick={selectAllVisible} disabled={submitting}>
                    {t("全选", "All")}
                  </button>
                  {duplicateCount > 0 && (
                    <button type="button" onClick={selectOnlyFresh} disabled={submitting}>
                      {t("仅选未导入", "New only")}
                    </button>
                  )}
                  <button type="button" onClick={clearSelection} disabled={submitting}>
                    {t("清空", "Clear")}
                  </button>
                  {collapsibleIds.length > 0 && !trimmedQuery && (
                    <button type="button" onClick={toggleExpandAll} disabled={submitting}>
                      {allExpanded ? t("全部收起", "Collapse") : t("全部展开", "Expand")}
                    </button>
                  )}
                </div>
              </div>
            </div>

            <div className="toc-map-tree" role="tree" aria-label={t("章节预览", "Chapter preview")}>
              {visibleNodes.map(node => {
                const isChecked = selected.has(node.item.id);
                const hasKids = node.descendantIds.length > 0;
                const isCollapsed = collapsed.has(node.item.id);
                const checkedKids = hasKids
                  ? node.descendantIds.filter(id => selected.has(id)).length
                  : 0;
                const indeterminate = !isChecked && checkedKids > 0;
                return (
                  <div
                    key={node.item.id}
                    className={"toc-map-row" + (isChecked ? " is-checked" : "") + (node.alreadyImported ? " is-imported" : "") + (hasKids && !trimmedQuery ? " has-kids" : "")}
                    style={{ paddingLeft: 8 + Math.min(node.depth, 6) * 18 }}
                    onClick={e => {
                      if (!hasKids || trimmedQuery) return;
                      if ((e.target as Element).closest("input,label,button")) return;
                      toggleCollapseNode(node.item.id);
                    }}
                  >
                    {hasKids && !trimmedQuery ? (
                      <button
                        type="button"
                        className="toc-map-chevron"
                        aria-expanded={!isCollapsed}
                        aria-label={(isCollapsed ? t("展开", "Expand") : t("收起", "Collapse")) + " " + node.item.title}
                        onClick={() => toggleCollapseNode(node.item.id)}
                      >
                        {isCollapsed ? <ChevronRight size={13} /> : <ChevronDown size={13} />}
                      </button>
                    ) : (
                      <span className="toc-map-chevron-spacer" />
                    )}
                    <label
                      className="toc-map-check-hit"
                      onClick={e => e.stopPropagation()}
                      onDoubleClick={e => e.stopPropagation()}
                    >
                      <input
                        type="checkbox"
                        aria-label={node.item.title}
                        checked={isChecked}
                        ref={el => {
                          if (el) el.indeterminate = indeterminate;
                        }}
                        disabled={submitting}
                        onChange={() => toggleNode(node.item.id)}
                      />
                    </label>
                    <span className="toc-map-row-title" title={node.item.title}>
                      {node.item.title}
                    </span>
                    {node.alreadyImported && (
                      <span className="toc-map-badge">{t("已在脑图", "In map")}</span>
                    )}
                    <span className="toc-map-page">
                      {doc?.format === "epub"
                        ? `Ch.${node.item.pageIndex + 1}`
                        : doc?.format === "markdown"
                          ? `§ H${node.item.level + 1}`
                          : `P.${node.item.pageIndex + 1}`}
                    </span>
                  </div>
                );
              })}
              {!visibleNodes.length && (
                <div className="toc-map-empty-search">{t("没有匹配的章节", "No matching chapters")}</div>
              )}
            </div>

            <div className="toc-map-options">
              <label className="toc-map-option">
                <input
                  type="checkbox"
                  checked={wrapWithBookTitle}
                  disabled={submitting}
                  onChange={e => setWrapWithBookTitle(e.target.checked)}
                />
                <span>{t("以书名为独立主题根", "Group under book title")}</span>
              </label>
              {metrics.maxDepth >= 1 && (
                <label className="toc-map-option">
                  <input
                    type="checkbox"
                    checked={autoCollapseDeep}
                    disabled={submitting}
                    onChange={e => setAutoCollapseDeep(e.target.checked)}
                  />
                  <span>{t("折叠 1 级以下子章节（画布更清爽）", "Auto-fold subchapters for a clean map")}</span>
                </label>
              )}
              {hasNonRootSelected && selectedTopic && (() => {
                const selectedLabel = selectedFullTopic
                  ? topicDisplayLabel(selectedFullTopic, documents, t)
                  : selectedTopic.title.trim() || t("当前选中主题", "Selected topic");
                return (
                <div className="toc-map-target-toggle" role="group" aria-label={t("挂载位置", "Insert location")}>
                  <button
                    type="button"
                    className={targetRoot === "selected" ? "active" : ""}
                    aria-pressed={targetRoot === "selected"}
                    onClick={() => setTargetRoot("selected")}
                    title={selectedLabel}
                  >
                    {t("挂到「", "Under “")}
                    {selectedLabel.slice(0, 10)}
                    {selectedLabel.length > 10 ? "…" : ""}
                    {t("」下", "”")}
                  </button>
                  <button
                    type="button"
                    className={targetRoot === "sheetRoot" ? "active" : ""}
                    aria-pressed={targetRoot === "sheetRoot"}
                    onClick={() => setTargetRoot("sheetRoot")}
                  >
                    {t("挂到画布根节点", "Under map root")}
                  </button>
                </div>
                );
              })()}
            </div>
          </>
        )}

        {submitError && (
          <div className="toc-map-error" role="alert">
            {submitError}
          </div>
        )}

        <footer className="toc-map-footer">
          <span className="toc-map-summary">
            {rawTree.length > 0
              ? t(
                  `已选 ${selectedCount} / ${flatNodes.length} 个章节${wrapWithBookTitle && selectedCount > 0 ? " + 1 个书名根节点" : ""}`,
                  `${selectedCount} / ${flatNodes.length} chapters selected${wrapWithBookTitle && selectedCount > 0 ? " + 1 book root" : ""}`,
                )
              : ""}
          </span>
          <div className="toc-map-footer-actions">
            <button type="button" className="toc-map-cancel-btn" disabled={submitting} onClick={onClose}>
              {t("取消", "Cancel")}
            </button>
            <button
              type="button"
              className="toc-map-primary-btn"
              data-control-id="study.tocToMindMap.submit"
              disabled={submitting || loading || selectedCount === 0}
              onClick={() => void handleSubmit()}
            >
              <Sparkles size={14} aria-hidden="true" />
              {submitting
                ? t("正在生成…", "Generating…")
                : t(`一键生成脑图（${selectedCount}）`, `Generate Mind Map (${selectedCount})`)}
            </button>
          </div>
        </footer>
      </div>
    </dialog>
  );
}
