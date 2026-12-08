import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ArrowLeftRight,
  BookMarked,
  ChevronDown,
  ChevronsUpDown,
  Columns2,
  CornerUpRight,
  Eraser,
  FileText,
  GitBranch,
  Hand,
  Highlighter,
  Home,
  Lasso,
  Layers,
  Link2,
  ListFilter,
  ListTree,
  MessageSquarePlus,
  MoreHorizontal,
  Network,
  PanelLeft,
  PanelRight,
  PenTool,
  Plus,
  Redo2,
  ScanText,
  Search,
  Settings2,
  SquareDashed,
  Type,
  Undo2,
  X,
} from "lucide-react";
import { save as saveDialog } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import {
  HIGHLIGHT_PALETTE,
  type AexusDocument,
  type Excerpt,
  type MindMapViewTab,
  type ReaderToolMode,
  type Sheet,
  type SheetLayout,
  type SplitOrientation,
  type Topic,
  type TopicStyle,
  type Workbook,
} from "../../types/aexus";
import { MindMapCanvas } from "../mindmap/MindMapCanvas";
import { FormatInspector } from "../mindmap/FormatInspector";
import { LiveCodeSplit } from "../mindmap/LiveCodeSplit";
import { OutlineView, TaskBoardView } from "../mindmap/OutlineAndTasks";
import { DocumentReaderPane } from "../reader/DocumentReaderPane";
import { ThemePopover } from "../common/ThemePopover";

interface Props {
  studySetId: string;
  initialDocId?: string;
  initialPage?: number;
}

type LinkMode = "both" | "docToMap" | "mapToDoc" | "none";

export const StudyWorkspace: React.FC<Props> = ({ studySetId, initialDocId, initialPage }) => {
  const {
    theme,
    studySets,
    documents,
    setRoute,
    refreshLibrary,
    setShowOmniSearch,
    setShowShortcuts,
    showToast,
    platform,
  } = useAexusStore();

  const isDark = theme === "darkBlack" || theme === "softGray";
  const isMac = platform === "macos";

  const study = useMemo(
    () => studySets.find((s) => s.id === studySetId) ?? null,
    [studySets, studySetId]
  );

  const attachedDocs = useMemo(() => {
    if (!study) return [];
    return study.documentIDs
      .map((id) => documents.find((d) => d.id === id))
      .filter((d): d is AexusDocument => Boolean(d));
  }, [study, documents]);

  const [hiddenTabDocIds, setHiddenTabDocIds] = useState<Set<string>>(new Set());
  const visibleTabDocs = useMemo(
    () => attachedDocs.filter((d) => !hiddenTabDocIds.has(d.id)),
    [attachedDocs, hiddenTabDocIds]
  );

  const [activeDocId, setActiveDocId] = useState<string | null>(
    initialDocId ?? study?.activeDocumentID ?? attachedDocs[0]?.id ?? null
  );
  const [workbook, setWorkbook] = useState<Workbook | null>(null);
  const [activeSheetIdx, setActiveSheetIdx] = useState(0);
  const [layout, setLayout] = useState<SheetLayout | null>(null);
  const [selectedTopicId, setSelectedTopicId] = useState<string | null>(null);
  const [studyExcerpts, setStudyExcerpts] = useState<Excerpt[]>([]);

  // Undo / Redo stack
  const [undoStack, setUndoStack] = useState<Workbook[]>([]);
  const [redoStack, setRedoStack] = useState<Workbook[]>([]);

  // Workspace chrome controls (1:1 parity with StudyTopToolbarView.swift & hero-study-split.png)
  const [navSidebarOpen, setNavSidebarOpen] = useState(false);
  const [navSidebarTab, setNavSidebarTab] = useState<"current" | "all">("current");
  const [showDocPane, setShowDocPane] = useState(true);
  const [showMapPane, setShowMapPane] = useState(true);
  const [orientation, setOrientation] = useState<SplitOrientation>(
    study?.splitOrientation ?? "leftMapRightDoc"
  );
  const [splitRatio, setSplitRatio] = useState<number>(study?.splitRatio ?? 0.52);
  const [mindTab, setMindTab] = useState<MindMapViewTab>("map");
  const [inspectorOpen, setInspectorOpen] = useState(false);
  const [cardInspectorOpen, setCardInspectorOpen] = useState(false);
  const [researchDrawerOpen, setResearchDrawerOpen] = useState(false);
  const [toolMode, setToolMode] = useState<ReaderToolMode>("selectText");
  const [activeColorIndex, setActiveColorIndex] = useState(1);
  const [linkMode, setLinkMode] = useState<LinkMode>("both");
  const [autoAddToMap, setAutoAddToMap] = useState(true);
  const [autoOcrRect, setAutoOcrRect] = useState(true);
  const [continuousExcerpt, setContinuousExcerpt] = useState(false);
  const [snapToMargins, setSnapToMargins] = useState(false);

  // Popovers
  const [openMenu, setOpenMenu] = useState<
    | null
    | "theme"
    | "link"
    | "autoExcerpt"
    | "studyManage"
    | "splitLayout"
    | "more"
    | "viewMode"
    | "excerptPicker"
    | "mapAnnotations"
    | "sheetList"
    | "docList"
    | "addDoc"
  >(null);

  // Inline rename for StudySet & Sheets, plus In-Map Search
  const [studyRenameDraft, setStudyRenameDraft] = useState("");
  const [renamingSheetIdx, setRenamingSheetIdx] = useState<number | null>(null);
  const [sheetRenameDraft, setSheetRenameDraft] = useState("");
  const [mapSearchOpen, setMapSearchOpen] = useState(false);
  const [mapSearchQuery, setMapSearchQuery] = useState("");
  const [excerptFilterText, setExcerptFilterText] = useState("");

  const [jumpReq, setJumpReq] = useState<{ pageIndex: number; excerptId?: string; nonce: number } | null>(
    initialPage !== undefined ? { pageIndex: initialPage, nonce: 1 } : null
  );

  const splitStageRef = useRef<HTMLDivElement>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  const loadWorkbook = useCallback(async () => {
    try {
      const env = await api.getStudyWorkbook(studySetId);
      setWorkbook(env.workbook);
      const firstRoot = env.workbook.sheets[0]?.root.id ?? null;
      setSelectedTopicId((prev) => prev ?? firstRoot);
    } catch (e) {
      showToast(`加载脑图工作簿失败：${String(e)}`);
    }
  }, [studySetId, showToast]);

  const loadStudyExcerpts = useCallback(async () => {
    try {
      const list = await api.listExcerpts(null, studySetId);
      setStudyExcerpts(list);
    } catch {}
  }, [studySetId]);

  useEffect(() => {
    loadWorkbook();
    loadStudyExcerpts();
  }, [loadWorkbook, loadStudyExcerpts]);

  useEffect(() => {
    if (study) setStudyRenameDraft(study.title);
  }, [study?.title]);

  useEffect(() => {
    if (!activeDocId && attachedDocs.length > 0) {
      setActiveDocId(attachedDocs[0].id);
    }
  }, [attachedDocs, activeDocId]);

  const activeSheet: Sheet | null = workbook?.sheets[activeSheetIdx] ?? workbook?.sheets[0] ?? null;
  const activeDoc = attachedDocs.find((d) => d.id === activeDocId) ?? attachedDocs[0] ?? null;

  useEffect(() => {
    if (!activeSheet) return;
    let cancelled = false;
    api
      .computeMindmapLayout(activeSheet, isDark)
      .then((l) => {
        if (!cancelled) setLayout(l);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, [activeSheet, isDark]);

  const commitWorkbook = useCallback(
    async (nextWb: Workbook, pushUndo = true) => {
      if (pushUndo && workbook) {
        setUndoStack((s) => [...s.slice(-40), workbook]);
        setRedoStack([]);
      }
      setWorkbook(nextWb);
      try {
        await api.saveStudyWorkbook(studySetId, nextWb, null);
      } catch (e) {
        showToast(`保存脑图失败：${String(e)}`);
      }
    },
    [studySetId, workbook, showToast]
  );

  const mutateActiveSheet = useCallback(
    (mutator: (sheet: Sheet) => Sheet) => {
      if (!workbook) return;
      const idx = Math.min(activeSheetIdx, workbook.sheets.length - 1);
      const cloned: Workbook = structuredClone(workbook);
      cloned.sheets[idx] = mutator(cloned.sheets[idx]);
      commitWorkbook(cloned, true);
    },
    [workbook, activeSheetIdx, commitWorkbook]
  );

  const handleUndo = () => {
    if (undoStack.length === 0 || !workbook) return;
    const prev = undoStack[undoStack.length - 1];
    setUndoStack((s) => s.slice(0, -1));
    setRedoStack((r) => [...r, workbook]);
    commitWorkbook(prev, false);
  };

  const handleRedo = () => {
    if (redoStack.length === 0 || !workbook) return;
    const next = redoStack[redoStack.length - 1];
    setRedoStack((r) => r.slice(0, -1));
    setUndoStack((s) => [...s, workbook]);
    commitWorkbook(next, false);
  };

  const selectedTopic = useMemo(() => {
    if (!activeSheet || !selectedTopicId) return null;
    return findTopic(activeSheet.root, selectedTopicId);
  }, [activeSheet, selectedTopicId]);

  const handleAddChildTopic = () => {
    if (!activeSheet) return;
    const pid = selectedTopicId ?? activeSheet.root.id;
    const newTopic = createBlankTopic("新建子主题");
    mutateActiveSheet((sh) => {
      const target = findTopic(sh.root, pid);
      if (target) {
        target.collapsed = false;
        target.children.push(newTopic);
      }
      return sh;
    });
    setSelectedTopicId(newTopic.id);
  };

  const handleAddSiblingTopic = () => {
    if (!activeSheet) return;
    const tid = selectedTopicId ?? activeSheet.root.id;
    const newTopic = createBlankTopic("新建同级主题");
    mutateActiveSheet((sh) => {
      if (tid === sh.root.id) {
        sh.root.children.push(newTopic);
      } else {
        const parent = findParentTopic(sh.root, tid);
        if (parent) {
          const idx = parent.children.findIndex((c) => c.id === tid);
          parent.children.splice(idx + 1, 0, newTopic);
        }
      }
      return sh;
    });
    setSelectedTopicId(newTopic.id);
  };

  const handleDeleteSelectedTopic = () => {
    if (!activeSheet || !selectedTopicId || selectedTopicId === activeSheet.root.id) return;
    const targetId = selectedTopicId;
    const parent = findParentTopic(activeSheet.root, targetId);
    mutateActiveSheet((sh) => {
      removeTopicFromTree(sh.root, targetId);
      sh.relationships = sh.relationships.filter((r) => r.source !== targetId && r.target !== targetId);
      sh.boundaries = sh.boundaries
        .map((b) => ({ ...b, topics: b.topics.filter((id) => id !== targetId) }))
        .filter((b) => b.topics.length > 0);
      return sh;
    });
    setSelectedTopicId(parent?.id ?? activeSheet.root.id);
  };

  const handleAddBoundary = () => {
    if (!activeSheet) return;
    const tid =
      selectedTopicId && selectedTopicId !== activeSheet.root.id
        ? selectedTopicId
        : activeSheet.root.children[0]?.id;
    if (!tid) return;
    mutateActiveSheet((sh) => {
      sh.boundaries.push({
        id: crypto.randomUUID(),
        topics: [tid],
        title: "知识分组框",
        lineStyle: "dashed",
        shape: "rounded",
        fillColor: "rgba(96, 156, 235, 0.08)",
        borderColor: "#609CEB",
        borderWidth: 1.4,
      });
      return sh;
    });
    showToast("已为当前分支添加分组外框");
  };

  const handleAddSummary = () => {
    if (!activeSheet) return;
    const tid =
      selectedTopicId && selectedTopicId !== activeSheet.root.id
        ? selectedTopicId
        : activeSheet.root.children[0]?.id;
    if (!tid) return;
    mutateActiveSheet((sh) => {
      sh.summaries.push({
        id: crypto.randomUUID(),
        topics: [tid],
        title: "核心概要",
        braceShape: "curly",
        lineColor: "#5B9BF3",
      });
      return sh;
    });
    showToast("已添加分支概要括弧");
  };

  const handleAddRelationship = () => {
    if (!activeSheet) return;
    const flat = flattenTopics(activeSheet.root).filter((t) => t.id !== activeSheet.root.id);
    if (flat.length < 2) {
      showToast("需要至少 2 个分支节点才能建立联系");
      return;
    }
    const src = selectedTopicId && selectedTopicId !== activeSheet.root.id ? selectedTopicId : flat[0].id;
    const dst = flat.find((t) => t.id !== src)?.id ?? flat[1].id;
    mutateActiveSheet((sh) => {
      sh.relationships.push({
        id: crypto.randomUUID(),
        source: src,
        target: dst,
        title: "关联印证",
        lineStyle: "dashed",
        lineColor: "#E06C75",
        lineWidth: 1.6,
        endArrow: "arrow",
      });
      return sh;
    });
    showToast("已添加跨节点关系连线");
  };

  const applyOrientation = async (next: SplitOrientation, nextRatio = splitRatio) => {
    setOrientation(next);
    setSplitRatio(nextRatio);
    setShowDocPane(true);
    setShowMapPane(true);
    if (study) {
      await api.updateStudySet({ ...study, splitOrientation: next, splitRatio: nextRatio });
      refreshLibrary();
    }
  };

  const swapHorizontalPanes = () => {
    const next: SplitOrientation =
      orientation === "leftMapRightDoc"
        ? "leftDocRightMap"
        : orientation === "leftDocRightMap"
          ? "leftMapRightDoc"
          : orientation === "topMapBottomDoc"
            ? "topDocBottomMap"
            : "topMapBottomDoc";
    applyOrientation(next);
  };

  const createNewSheet = (fromSelectedBranch = false) => {
    if (!workbook) return;
    const nextNum = workbook.sheets.length + 1;
    const rootTopic =
      fromSelectedBranch && selectedTopic
        ? structuredClone(selectedTopic)
        : createBlankTopic(`分支主题 ${nextNum}`);
    const newSheet: Sheet = {
      id: crypto.randomUUID(),
      title: fromSelectedBranch && selectedTopic ? selectedTopic.title.slice(0, 18) : `画布 ${nextNum}`,
      root: rootTopic,
      floating: [],
      skeleton: activeSheet?.skeleton ?? "mindmap",
      theme: activeSheet?.theme ?? "classic",
      options: { rainbow: true, autoBalance: true, freePosition: true, compact: false, numbering: false },
      relationships: [],
      boundaries: [],
      summaries: [],
      allowOverlap: false,
      showLegend: false,
      taperedDefault: false,
      extras: {},
    };
    const cloned = structuredClone(workbook);
    cloned.sheets.push(newSheet);
    commitWorkbook(cloned, true);
    setActiveSheetIdx(cloned.sheets.length - 1);
    setSelectedTopicId(newSheet.root.id);
  };

  // Keyboard shortcuts
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement)?.tagName;
      if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return;
      const mod = e.metaKey || e.ctrlKey;
      if (mod && e.key.toLowerCase() === "z") {
        e.preventDefault();
        if (e.shiftKey) handleRedo();
        else handleUndo();
      } else if (mod && e.key.toLowerCase() === "i") {
        e.preventDefault();
        setInspectorOpen((v) => !v);
      } else if (mod && e.key.toLowerCase() === "m") {
        e.preventDefault();
        setMindTab((t) => (t === "code" ? "map" : "code"));
      } else if (e.key === "Tab" && showMapPane && mindTab === "map") {
        e.preventDefault();
        handleAddChildTopic();
      } else if (e.key === "Enter" && showMapPane && mindTab === "map") {
        e.preventDefault();
        handleAddSiblingTopic();
      } else if ((e.key === "Backspace" || e.key === "Delete") && showMapPane && mindTab === "map") {
        e.preventDefault();
        handleDeleteSelectedTopic();
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  });

  // Native menu bar events
  useEffect(() => {
    const onMenu = (e: Event) => {
      const id = (e as CustomEvent<string>).detail;
      if (id === "view.toggle_sidebar") setNavSidebarOpen((v) => !v);
      else if (id === "study.add_child") handleAddChildTopic();
      else if (id === "study.add_sibling") handleAddSiblingTopic();
      else if (id === "study.add_boundary") handleAddBoundary();
      else if (id === "study.add_summary") handleAddSummary();
      else if (id === "study.add_relationship") handleAddRelationship();
      else if (id === "study.toggle_inspector") setInspectorOpen((v) => !v);
      else if (id === "study.cycle_split") swapHorizontalPanes();
      else if (id === "mind.mode_map") setMindTab("map");
      else if (id === "mind.mode_code") setMindTab("code");
      else if (id === "mind.mode_outline") setMindTab("outline");
      else if (id === "mind.mode_tasks") setMindTab("tasks");
      else if (id.startsWith("export.")) {
        const fmt = id.slice("export.".length) as "xmind" | "svg" | "md" | "opml" | "apkg" | "opkg";
        handleExport(fmt);
      }
    };
    window.addEventListener("aexus-menu-action", onMenu);
    return () => window.removeEventListener("aexus-menu-action", onMenu);
  });

  const startSplitDrag = (e: React.MouseEvent) => {
    e.preventDefault();
    const stage = splitStageRef.current;
    if (!stage) return;
    const isHoriz = orientation === "leftMapRightDoc" || orientation === "leftDocRightMap";
    let latestRatio = splitRatio;
    const onMove = (ev: MouseEvent) => {
      const rect = stage.getBoundingClientRect();
      let ratio = isHoriz ? (ev.clientX - rect.left) / rect.width : (ev.clientY - rect.top) / rect.height;
      ratio = Math.max(0.18, Math.min(0.82, ratio));
      for (const snap of [0.382, 0.5, 0.618]) {
        if (Math.abs(ratio - snap) < 0.012) {
          ratio = snap;
          break;
        }
      }
      latestRatio = ratio;
      setSplitRatio(ratio);
    };
    const onUp = () => {
      window.removeEventListener("mousemove", onMove);
      window.removeEventListener("mouseup", onUp);
      if (study) {
        api.updateStudySet({ ...study, splitOrientation: orientation, splitRatio: latestRatio }).catch(() => {});
      }
    };
    window.addEventListener("mousemove", onMove);
    window.addEventListener("mouseup", onUp);
  };

  const handleJumpSource = (topicId: string) => {
    if (!activeSheet || linkMode === "none" || linkMode === "docToMap") return;
    const t = findTopic(activeSheet.root, topicId);
    if (!t) return;
    const docId = (t.extras?.aexusDocumentID as string) || activeDoc?.id;
    const pageIdx = Number(t.extras?.aexusPageIndex ?? 0);
    const exId = t.extras?.aexusExcerptID as string | undefined;
    if (docId) {
      setShowDocPane(true);
      setHiddenTabDocIds((prev) => {
        const next = new Set(prev);
        next.delete(docId);
        return next;
      });
      setActiveDocId(docId);
      setJumpReq({ pageIndex: pageIdx, excerptId: exId, nonce: Date.now() });
      showToast(`已回源定位至原书第 ${pageIdx + 1} 页`);
    }
  };

  const handleExport = async (fmt: "xmind" | "svg" | "md" | "opml" | "apkg" | "opkg") => {
    setOpenMenu(null);
    const defaultName = `${study?.title ?? "study"}.${fmt}`;
    const out = await saveDialog({ defaultPath: defaultName });
    if (!out) return;
    try {
      await api.exportStudyFile(studySetId, fmt, out, isDark);
      showToast(`已导出 ${fmt.toUpperCase()} 至 ${out}`);
    } catch (e) {
      showToast(`导出失败：${String(e)}`);
    }
  };

  const handleCopyCanvasPng = () => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    canvas.toBlob(async (blob) => {
      if (!blob) return;
      try {
        await navigator.clipboard.write([new ClipboardItem({ "image/png": blob })]);
        showToast("已复制高清脑图 PNG 至剪贴板");
      } catch {
        const url = canvas.toDataURL("image/png");
        const a = document.createElement("a");
        a.href = url;
        a.download = `${study?.title ?? "mindmap"}.png`;
        a.click();
        showToast("已下载高清脑图 PNG");
      }
    });
  };

  const mapSearchMatches = useMemo(() => {
    if (!activeSheet || !mapSearchQuery.trim()) return [];
    const q = mapSearchQuery.trim().toLowerCase();
    return flattenTopics(activeSheet.root).filter(
      (t) => t.title.toLowerCase().includes(q) || t.notes.toLowerCase().includes(q)
    );
  }, [activeSheet, mapSearchQuery]);

  const isHorizontal = orientation === "leftMapRightDoc" || orientation === "leftDocRightMap";
  const mapFirst = orientation === "leftMapRightDoc" || orientation === "topMapBottomDoc";

  const readerTools = useMemo(() => {
    const all = [
      ["hand", Hand, "抓手浏览"],
      ["selectText", Type, "划词摘录"],
      ["rectExcerpt", SquareDashed, "框选摘录"],
      ["lassoExcerpt", Lasso, "套索自由摘录"],
      ["extendNote", MessageSquarePlus, "页边扩展笔记"],
      ["pen", PenTool, "钢笔手写"],
      ["highlighter", Highlighter, "荧光笔"],
      ["eraser", Eraser, "橡皮擦"],
      ["ocrBox", ScanText, "离线 OCR 框选识别"],
    ] as const;
    return all.filter(([id]) => id !== "extendNote" || !activeDoc || activeDoc.format === "pdf");
  }, [activeDoc?.format]);

  const mindPane = (
    <div style={{ display: "flex", flexDirection: "column", width: "100%", height: "100%", minWidth: 0, minHeight: 0, position: "relative" }}>
      {/* MindMap Sub-toolbar (34px, exact 1:1 with hero-study-split.png!) */}
      <div
        style={{
          height: 34,
          padding: "0 8px",
          background: "var(--mindmap-subbar-bg)",
          borderBottom: "0.5px solid var(--divider)",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          gap: 6,
          flexShrink: 0,
          position: "relative",
        }}
      >
        {/* Left: 导图 ▾ | ≡ 摘录 | 同级 | 子主题 */}
        <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
          <div style={{ position: "relative" }}>
            <button
              onClick={(e) => {
                e.stopPropagation();
                setOpenMenu((m) => (m === "viewMode" ? null : "viewMode"));
              }}
              style={{
                height: 24,
                padding: "0 8px",
                borderRadius: 5,
                background: "var(--subtle-surface)",
                border: "0.5px solid var(--divider)",
                color: "var(--primary-text)",
                fontSize: 12,
                fontWeight: 500,
                display: "flex",
                alignItems: "center",
                gap: 4,
              }}
            >
              <span>{mindTab === "map" ? "导图" : mindTab === "code" ? "代码" : mindTab === "outline" ? "大纲" : "任务"}</span>
              <ChevronDown size={11} color="var(--secondary-text)" />
            </button>
            {openMenu === "viewMode" && (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{
                  position: "absolute",
                  top: 30,
                  left: 0,
                  width: 128,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 8,
                  boxShadow: "var(--shadow-popover)",
                  padding: 5,
                  zIndex: 700,
                }}
              >
                {(
                  [
                    ["map", "导图"],
                    ["outline", "大纲"],
                    ["tasks", "任务"],
                    ["code", "代码"],
                  ] as const
                ).map(([k, lbl]) => (
                  <button
                    key={k}
                    onClick={() => {
                      setMindTab(k);
                      setOpenMenu(null);
                    }}
                    style={{
                      width: "100%",
                      textAlign: "left",
                      padding: "6px 8px",
                      borderRadius: 5,
                      fontSize: 12,
                      fontWeight: mindTab === k ? 600 : 400,
                      color: mindTab === k ? "var(--accent)" : "var(--primary-text)",
                      background: mindTab === k ? "var(--selection-fill)" : "transparent",
                    }}
                  >
                    {mindTab === k ? "✓ " : ""}{lbl}
                  </button>
                ))}
              </div>
            )}
          </div>

          <div style={{ width: 0.5, height: 14, background: "var(--divider)", margin: "0 2px" }} />

          {/* ≡ 摘录 Excerpt Picker Button (`StudyMindMapWorkspace.swift:269-329`) */}
          <div style={{ position: "relative" }}>
            <button
              className="icon-btn"
              style={{
                gap: 4,
                fontSize: 11.5,
                padding: "0 7px",
                height: 26,
                background: openMenu === "excerptPicker" ? "var(--selection-fill)" : "transparent",
                color: openMenu === "excerptPicker" ? "var(--accent)" : "var(--primary-text)",
              }}
              title="查看与筛选本学习集摘录"
              onClick={(e) => {
                e.stopPropagation();
                loadStudyExcerpts();
                setOpenMenu((m) => (m === "excerptPicker" ? null : "excerptPicker"));
              }}
            >
              <ListFilter size={13} /> 摘录
            </button>
            {openMenu === "excerptPicker" && (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{
                  position: "absolute",
                  top: 30,
                  left: 0,
                  width: 340,
                  maxHeight: 380,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 10,
                  boxShadow: "var(--shadow-popover)",
                  padding: 10,
                  display: "flex",
                  flexDirection: "column",
                  gap: 8,
                  zIndex: 700,
                }}
              >
                <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
                  <span style={{ fontSize: 12.5, fontWeight: 600 }}>学习集摘录 ({studyExcerpts.length} 条)</span>
                  <input
                    value={excerptFilterText}
                    onChange={(e) => setExcerptFilterText(e.target.value)}
                    placeholder="筛选摘录…"
                    style={{
                      width: 140,
                      height: 24,
                      padding: "0 8px",
                      borderRadius: 5,
                      border: "0.5px solid var(--divider)",
                      background: "var(--subtle-surface)",
                      color: "var(--primary-text)",
                      fontSize: 11.5,
                    }}
                  />
                </div>
                <div style={{ flex: 1, overflowY: "auto", display: "flex", flexDirection: "column", gap: 4 }}>
                  {studyExcerpts
                    .filter((ex) => !excerptFilterText.trim() || ex.text.toLowerCase().includes(excerptFilterText.toLowerCase()))
                    .map((ex) => {
                      const sw = HIGHLIGHT_PALETTE[ex.colorIndex] ?? HIGHLIGHT_PALETTE[0];
                      return (
                        <button
                          key={ex.id}
                          onClick={() => {
                            setOpenMenu(null);
                            if (ex.linkedNodeID) setSelectedTopicId(ex.linkedNodeID);
                            setActiveDocId(ex.documentID);
                            setJumpReq({ pageIndex: ex.pageIndex, excerptId: ex.id, nonce: Date.now() });
                          }}
                          style={{
                            textAlign: "left",
                            padding: "7px 8px",
                            borderRadius: 6,
                            background: "var(--subtle-surface)",
                            borderLeft: `3px solid ${sw.base}`,
                            fontSize: 12,
                          }}
                        >
                          <div style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{ex.text}</div>
                          <div style={{ fontSize: 10.5, color: "var(--muted-text)", marginTop: 2 }}>P.{ex.pageIndex + 1}</div>
                        </button>
                      );
                    })}
                  {studyExcerpts.length === 0 && (
                    <div style={{ padding: 20, textAlign: "center", fontSize: 12, color: "var(--muted-text)" }}>
                      在右侧文档中划词或框选即可自动创建摘录。
                    </div>
                  )}
                </div>
              </div>
            )}
          </div>

          <div style={{ width: 0.5, height: 14, background: "var(--divider)", margin: "0 2px" }} />

          <button className="icon-btn" style={{ gap: 4, fontSize: 11.5, padding: "0 7px", height: 26 }} onClick={handleAddSiblingTopic} title="同级主题 (Return)">
            <Plus size={12} /> 同级
          </button>
          <button className="icon-btn" style={{ gap: 4, fontSize: 11.5, padding: "0 7px", height: 26 }} onClick={handleAddChildTopic} title="子主题 (Tab)">
            <GitBranch size={12} /> 子主题
          </button>
        </div>

        {/* Right: Clean Native Icon Cluster (JumpSource, Swap, Relationship, More ⋯, Search, Format Inspector) */}
        <div style={{ display: "flex", alignItems: "center", gap: 3, position: "relative" }}>
          {selectedTopic && Boolean(selectedTopic.extras?.aexusDocumentID) && (
            <button
              className="icon-btn"
              style={{ fontSize: 11, padding: "0 6px", height: 24, color: "var(--accent)" }}
              title="跳到原书出处"
              onClick={() => handleJumpSource(selectedTopic.id)}
            >
              跳到来源
            </button>
          )}
          {showDocPane && showMapPane && (
            <button
              className="icon-btn"
              style={{ width: 26, height: 26 }}
              title="左右/上下互换脑图与文档"
              onClick={swapHorizontalPanes}
            >
              <ArrowLeftRight size={13.5} />
            </button>
          )}
          <button
            className="icon-btn"
            style={{ width: 26, height: 26 }}
            title="添加跨节点联系"
            onClick={handleAddRelationship}
          >
            <CornerUpRight size={14} />
          </button>
          <button
            className="icon-btn"
            style={{ width: 26, height: 26 }}
            title="外框、概要与更多脑图操作"
            onClick={(e) => {
              e.stopPropagation();
              setOpenMenu((m) => (m === "mapAnnotations" ? null : "mapAnnotations"));
            }}
          >
            <MoreHorizontal size={14.5} />
          </button>
          <button
            className="icon-btn"
            style={{
              width: 26,
              height: 26,
              background: mapSearchOpen ? "var(--selection-fill)" : "transparent",
              color: mapSearchOpen ? "var(--accent)" : undefined,
            }}
            title="在当前脑图中查找主题"
            onClick={() => setMapSearchOpen((v) => !v)}
          >
            <Search size={13.5} />
          </button>
          <button
            className="icon-btn"
            style={{
              width: 26,
              height: 26,
              borderRadius: 6,
              background: inspectorOpen ? "var(--selection-fill)" : "transparent",
              color: inspectorOpen ? "var(--accent)" : undefined,
            }}
            title="样式与 23 骨架检查器 (⌘I / Ctrl+I)"
            onClick={() => setInspectorOpen((v) => !v)}
          >
            <PanelRight size={14} />
          </button>

          {openMenu === "mapAnnotations" && (
            <div
              onClick={(e) => e.stopPropagation()}
              style={{
                position: "absolute",
                top: 30,
                right: 28,
                width: 164,
                background: "var(--card-elevated)",
                border: "0.5px solid var(--card-border)",
                borderRadius: 9,
                boxShadow: "var(--shadow-popover)",
                padding: 5,
                zIndex: 700,
              }}
            >
              <button
                onClick={() => {
                  setOpenMenu(null);
                  handleAddBoundary();
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
              >
                添加分组外框
              </button>
              <button
                onClick={() => {
                  setOpenMenu(null);
                  handleAddSummary();
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
              >
                添加分支概要
              </button>
              <button
                onClick={() => {
                  setOpenMenu(null);
                  handleAddRelationship();
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
              >
                添加跨节点联系
              </button>
              <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
              <button
                onClick={() => {
                  setOpenMenu(null);
                  createNewSheet(true);
                }}
                style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
              >
                从当前分支新建画布
              </button>
            </div>
          )}
        </div>
      </div>

      {/* In-Map Search Bar */}
      {mapSearchOpen && (
        <div
          style={{
            position: "absolute",
            top: 42,
            right: 12,
            width: 260,
            background: "var(--card-elevated)",
            border: "0.5px solid var(--card-border)",
            borderRadius: 8,
            boxShadow: "var(--shadow-popover)",
            padding: 8,
            zIndex: 45,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
            <Search size={13} color="var(--muted-text)" />
            <input
              autoFocus
              value={mapSearchQuery}
              onChange={(e) => setMapSearchQuery(e.target.value)}
              placeholder="查找当前脑图主题…"
              style={{ flex: 1, border: "none", background: "transparent", outline: "none", fontSize: 12, color: "var(--primary-text)" }}
            />
            <span style={{ fontSize: 10.5, color: "var(--muted-text)" }}>{mapSearchMatches.length}</span>
            <button className="icon-btn" style={{ width: 20, height: 20 }} onClick={() => setMapSearchOpen(false)}>
              <X size={12} />
            </button>
          </div>
          {mapSearchMatches.length > 0 && (
            <div style={{ maxHeight: 150, overflowY: "auto", marginTop: 6, display: "flex", flexDirection: "column", gap: 2 }}>
              {mapSearchMatches.map((m) => (
                <button
                  key={m.id}
                  onClick={() => setSelectedTopicId(m.id)}
                  style={{
                    textAlign: "left",
                    padding: "4px 6px",
                    borderRadius: 4,
                    fontSize: 11.5,
                    background: selectedTopicId === m.id ? "var(--selection-fill)" : "transparent",
                    color: selectedTopicId === m.id ? "var(--accent)" : "var(--primary-text)",
                  }}
                >
                  {m.title}
                </button>
              ))}
            </div>
          )}
        </div>
      )}

      {/* MindMap Body */}
      <div style={{ flex: 1, display: "flex", minHeight: 0, position: "relative", overflow: "hidden" }}>
        {activeSheet && mindTab === "code" && (
          <LiveCodeSplit
            sheet={activeSheet}
            onSheetFromCode={(nextSheet) => mutateActiveSheet(() => nextSheet)}
            onCopyPng={handleCopyCanvasPng}
            onToggleInspector={() => setInspectorOpen((v) => !v)}
            onExportCode={async (fmt) => {
              if (fmt === "markdown") {
                handleExport("md");
              } else {
                const mmd = await api.serializeMindmapCode(activeSheet, "mermaid");
                navigator.clipboard?.writeText(mmd);
                showToast("已复制 Mermaid (.mmd) 源码");
              }
            }}
          />
        )}

        {activeSheet && (mindTab === "map" || mindTab === "code") && (
          <div style={{ flex: 1, minWidth: 0, height: "100%", position: "relative" }}>
            <MindMapCanvas
              sheet={activeSheet}
              layout={layout}
              selectedTopicId={selectedTopicId}
              isDark={isDark}
              onSelectTopic={setSelectedTopicId}
              onRenameTopic={(id, newTitle) =>
                mutateActiveSheet((sh) => {
                  const t = findTopic(sh.root, id);
                  if (t) t.title = newTitle;
                  return sh;
                })
              }
              onToggleCollapse={(id) =>
                mutateActiveSheet((sh) => {
                  const t = findTopic(sh.root, id);
                  if (t) t.collapsed = !t.collapsed;
                  return sh;
                })
              }
              onJumpSource={handleJumpSource}
              onAddChild={handleAddChildTopic}
              onAddSibling={handleAddSiblingTopic}
              onDeleteTopic={handleDeleteSelectedTopic}
              onAddBoundary={handleAddBoundary}
              onAddSummary={handleAddSummary}
              onAddRelationship={handleAddRelationship}
              onReparentTopic={(topicId, newParentId) =>
                mutateActiveSheet((sh) => {
                  if (topicId === sh.root.id || topicId === newParentId) return sh;
                  const moving = findTopic(sh.root, topicId);
                  if (!moving || findTopic(moving, newParentId)) return sh;
                  const detached = removeTopicFromTree(sh.root, topicId);
                  if (detached) {
                    const target = findTopic(sh.root, newParentId);
                    if (target) {
                      target.collapsed = false;
                      target.children.push(detached);
                    }
                  }
                  return sh;
                })
              }
              canvasRefOut={canvasRef}
            />
          </div>
        )}

        {activeSheet && mindTab === "outline" && (
          <OutlineView
            sheet={activeSheet}
            selectedTopicId={selectedTopicId}
            onSelect={setSelectedTopicId}
            onRename={(id, title) =>
              mutateActiveSheet((sh) => {
                const t = findTopic(sh.root, id);
                if (t) t.title = title;
                return sh;
              })
            }
            onAddChild={(pid) => {
              const nt = createBlankTopic("新节点");
              mutateActiveSheet((sh) => {
                const p = findTopic(sh.root, pid);
                if (p) {
                  p.collapsed = false;
                  p.children.push(nt);
                }
                return sh;
              });
            }}
            onToggleCollapse={(id) =>
              mutateActiveSheet((sh) => {
                const t = findTopic(sh.root, id);
                if (t) t.collapsed = !t.collapsed;
                return sh;
              })
            }
          />
        )}

        {activeSheet && mindTab === "tasks" && (
          <TaskBoardView
            sheet={activeSheet}
            onToggleTask={(tid, progress) =>
              mutateActiveSheet((sh) => {
                const t = findTopic(sh.root, tid);
                if (t) t.task = { ...(t.task ?? { assignee: "" }), progress };
                return sh;
              })
            }
          />
        )}

        {activeSheet && inspectorOpen && (
          <FormatInspector
            sheet={activeSheet}
            selectedTopic={selectedTopic}
            onUpdateTopic={(tid, patch) =>
              mutateActiveSheet((sh) => {
                const t = findTopic(sh.root, tid);
                if (t) Object.assign(t, patch);
                return sh;
              })
            }
            onUpdateTopicStyle={(tid, patch: Partial<TopicStyle>) =>
              mutateActiveSheet((sh) => {
                const t = findTopic(sh.root, tid);
                if (t) t.style = { ...t.style, ...patch };
                return sh;
              })
            }
            onUpdateSheet={(patch) => mutateActiveSheet((sh) => ({ ...sh, ...patch }))}
          />
        )}
      </div>

      {/* Bottom Sheet Bar (34px, exact 1:1 with hero-study-split.png: [Sheets icon] | Tabs ... [+] [N 个主题 · M 字]) */}
      <div
        style={{
          height: 34,
          padding: "0 8px",
          background: "var(--toolbar-bg)",
          borderTop: "0.5px solid var(--divider)",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          gap: 8,
          flexShrink: 0,
          position: "relative",
        }}
      >
        <div style={{ display: "flex", alignItems: "center", gap: 4, overflowX: "auto", minWidth: 0 }}>
          <button
            className="icon-btn"
            style={{ width: 24, height: 24, flexShrink: 0 }}
            title="画布列表与新建选项"
            onClick={(e) => {
              e.stopPropagation();
              setOpenMenu((m) => (m === "sheetList" ? null : "sheetList"));
            }}
          >
            <Layers size={13.5} />
          </button>
          <div style={{ width: 0.5, height: 16, background: "var(--divider)", margin: "0 2px", flexShrink: 0 }} />

          {(workbook?.sheets ?? []).map((sh, i) =>
            renamingSheetIdx === i ? (
              <input
                key={sh.id}
                autoFocus
                value={sheetRenameDraft}
                onChange={(e) => setSheetRenameDraft(e.target.value)}
                onBlur={() => {
                  if (sheetRenameDraft.trim() && workbook) {
                    const cloned = structuredClone(workbook);
                    cloned.sheets[i].title = sheetRenameDraft.trim();
                    commitWorkbook(cloned, true);
                  }
                  setRenamingSheetIdx(null);
                }}
                onKeyDown={(e) => {
                  if (e.key === "Enter") (e.target as HTMLInputElement).blur();
                  else if (e.key === "Escape") setRenamingSheetIdx(null);
                }}
                style={{
                  height: 24,
                  width: 120,
                  padding: "0 6px",
                  borderRadius: 5,
                  border: "1px solid var(--accent)",
                  background: "var(--card-elevated)",
                  color: "var(--primary-text)",
                  fontSize: 11.5,
                }}
              />
            ) : (
              <button
                key={sh.id}
                onClick={() => {
                  setActiveSheetIdx(i);
                  setSelectedTopicId(sh.root.id);
                }}
                onDoubleClick={() => {
                  setRenamingSheetIdx(i);
                  setSheetRenameDraft(sh.title);
                }}
                title="双击重命名画布"
                style={{
                  height: 26,
                  padding: "0 10px",
                  borderRadius: 6,
                  fontSize: 11.5,
                  fontWeight: i === activeSheetIdx ? 600 : 400,
                  background: i === activeSheetIdx ? "var(--subtle-surface)" : "transparent",
                  border: i === activeSheetIdx ? "0.5px solid var(--divider)" : "0.5px solid transparent",
                  color: i === activeSheetIdx ? "var(--primary-text)" : "var(--secondary-text)",
                  whiteSpace: "nowrap",
                }}
              >
                {sh.title}
              </button>
            )
          )}
        </div>

        <div style={{ display: "flex", alignItems: "center", gap: 8, flexShrink: 0 }}>
          <button
            className="icon-btn"
            style={{ width: 24, height: 24 }}
            title="新建子画布 Sheet"
            onClick={() => createNewSheet(false)}
          >
            <Plus size={13.5} />
          </button>
          <div style={{ fontSize: 11, color: "var(--muted-text)", whiteSpace: "nowrap", fontVariantNumeric: "tabular-nums" }}>
            {layout?.topicCount ?? 0} 个主题 · {layout?.wordCount ?? 0} 字
          </div>
        </div>

        {openMenu === "sheetList" && workbook && (
          <div
            onClick={(e) => e.stopPropagation()}
            style={{
              position: "absolute",
              bottom: 36,
              left: 8,
              width: 210,
              background: "var(--card-elevated)",
              border: "0.5px solid var(--card-border)",
              borderRadius: 9,
              boxShadow: "var(--shadow-popover)",
              padding: 6,
              zIndex: 700,
            }}
          >
            {workbook.sheets.map((sh, i) => (
              <button
                key={sh.id}
                onClick={() => {
                  setActiveSheetIdx(i);
                  setSelectedTopicId(sh.root.id);
                  setOpenMenu(null);
                }}
                style={{
                  width: "100%",
                  textAlign: "left",
                  padding: "6px 8px",
                  borderRadius: 5,
                  fontSize: 12,
                  color: i === activeSheetIdx ? "var(--accent)" : "var(--primary-text)",
                  background: i === activeSheetIdx ? "var(--selection-fill)" : "transparent",
                }}
              >
                {i === activeSheetIdx ? "✓ " : ""}{sh.title}
              </button>
            ))}
            <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
            <button
              onClick={() => {
                setOpenMenu(null);
                createNewSheet(false);
              }}
              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
            >
              + 新建空白画布
            </button>
            <button
              onClick={() => {
                setOpenMenu(null);
                createNewSheet(true);
              }}
              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
            >
              从当前分支新建画布
            </button>
          </div>
        )}
      </div>
    </div>
  );

  // Seamless open-bottom Document Tabs (`DocumentTabStripView.swift` — closing `×` hides tab WITHOUT removing doc from StudySet!)
  const docTabStrip =
    visibleTabDocs.length > 0 ? (
      <>
        {visibleTabDocs.map((d) => {
          const active = d.id === activeDoc?.id;
          return (
            <div
              key={d.id}
              onClick={() => setActiveDocId(d.id)}
              style={{
                height: active ? 30 : 26,
                maxWidth: 184,
                padding: "0 9px",
                borderRadius: active ? "6px 6px 0 0" : 6,
                background: active ? "var(--reader-paper-bg)" : "transparent",
                border: active ? "0.5px solid var(--divider)" : "0.5px solid transparent",
                borderBottom: active ? "none" : "0.5px solid transparent",
                marginBottom: active ? -1 : 3,
                display: "flex",
                alignItems: "center",
                gap: 5,
                cursor: "pointer",
                fontSize: 11.5,
                fontWeight: active ? 600 : 400,
                color: active ? "var(--primary-text)" : "var(--secondary-text)",
                flexShrink: 0,
              }}
            >
              <FileText size={12} color={active ? "var(--accent)" : "var(--muted-text)"} style={{ flexShrink: 0 }} />
              <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{d.title}</span>
              {visibleTabDocs.length > 1 && (
                <button
                  className="icon-btn"
                  style={{ width: 14, height: 14, minWidth: 14, padding: 0 }}
                  title="关闭标签页（保留在学习集中）"
                  onClick={(e) => {
                    e.stopPropagation();
                    setHiddenTabDocIds((prev) => {
                      const next = new Set(prev);
                      next.add(d.id);
                      return next;
                    });
                    if (activeDocId === d.id) {
                      const remaining = visibleTabDocs.find((x) => x.id !== d.id);
                      if (remaining) setActiveDocId(remaining.id);
                    }
                  }}
                >
                  <X size={10} />
                </button>
              )}
            </div>
          );
        })}
      </>
    ) : undefined;

  const docHeaderRightExtra = (
    <>
      <div style={{ position: "relative" }}>
        <button
          className="icon-btn"
          style={{ width: 24, height: 26 }}
          title="学习集全部关联文档"
          onClick={(e) => {
            e.stopPropagation();
            setOpenMenu((m) => (m === "docList" ? null : "docList"));
          }}
        >
          <ChevronsUpDown size={13} />
        </button>
        {openMenu === "docList" && (
          <div
            onClick={(e) => e.stopPropagation()}
            style={{
              position: "absolute",
              top: 32,
              right: 0,
              width: 240,
              background: "var(--card-elevated)",
              border: "0.5px solid var(--card-border)",
              borderRadius: 9,
              boxShadow: "var(--shadow-popover)",
              padding: 6,
              zIndex: 700,
            }}
          >
            <div style={{ fontSize: 11, color: "var(--muted-text)", padding: "4px 6px" }}>学习集文档 ({attachedDocs.length})</div>
            {attachedDocs.map((d) => (
              <button
                key={d.id}
                onClick={() => {
                  setHiddenTabDocIds((prev) => {
                    const next = new Set(prev);
                    next.delete(d.id);
                    return next;
                  });
                  setActiveDocId(d.id);
                  setOpenMenu(null);
                }}
                style={{
                  width: "100%",
                  textAlign: "left",
                  padding: "6px 8px",
                  borderRadius: 5,
                  fontSize: 12,
                  color: d.id === activeDoc?.id ? "var(--accent)" : "var(--primary-text)",
                  background: d.id === activeDoc?.id ? "var(--selection-fill)" : "transparent",
                }}
              >
                {d.title}
              </button>
            ))}
          </div>
        )}
      </div>

      <div style={{ position: "relative" }}>
        <button
          className="icon-btn"
          style={{ width: 24, height: 26 }}
          title="关联更多文档到此学习集"
          onClick={(e) => {
            e.stopPropagation();
            setOpenMenu((m) => (m === "addDoc" ? null : "addDoc"));
          }}
        >
          <Plus size={14} />
        </button>
        {openMenu === "addDoc" && study && (
          <div
            onClick={(e) => e.stopPropagation()}
            style={{
              position: "absolute",
              top: 32,
              right: 0,
              width: 250,
              background: "var(--card-elevated)",
              border: "0.5px solid var(--card-border)",
              borderRadius: 9,
              boxShadow: "var(--shadow-popover)",
              padding: 6,
              zIndex: 700,
            }}
          >
            <div style={{ fontSize: 11, color: "var(--muted-text)", padding: "4px 6px" }}>添加文档到学习集</div>
            {documents
              .filter((d) => !d.isTrashed && !study.documentIDs.includes(d.id))
              .map((d) => (
                <button
                  key={d.id}
                  onClick={async () => {
                    const nextIds = [...study.documentIDs, d.id];
                    await api.updateStudySet({ ...study, documentIDs: nextIds });
                    await refreshLibrary();
                    setActiveDocId(d.id);
                    setOpenMenu(null);
                    showToast(`已关联文档「${d.title}」`);
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                >
                  + {d.title}
                </button>
              ))}
            {documents.filter((d) => !d.isTrashed && !study.documentIDs.includes(d.id)).length === 0 && (
              <div style={{ padding: "8px 6px", fontSize: 11.5, color: "var(--muted-text)" }}>资料库文档均已关联</div>
            )}
          </div>
        )}
      </div>
    </>
  );

  const docPane = (
    <div style={{ display: "flex", flexDirection: "column", width: "100%", height: "100%", minWidth: 0, minHeight: 0 }}>
      <div style={{ flex: 1, minHeight: 0 }}>
        {activeDoc ? (
          <DocumentReaderPane
            document={activeDoc}
            studySetId={studySetId}
            toolMode={toolMode}
            activeColorIndex={activeColorIndex}
            jumpRequest={jumpReq}
            targetParentTopicId={selectedTopicId}
            sheetIndex={activeSheetIdx}
            headerCenter={docTabStrip}
            headerRightExtra={docHeaderRightExtra}
            onFocusTopic={(tid) => {
              setShowMapPane(true);
              setSelectedTopicId(tid);
            }}
            onSelectColor={setActiveColorIndex}
            onExcerptCreated={() => {
              loadWorkbook();
              loadStudyExcerpts();
            }}
            onDocumentUpdated={() => refreshLibrary()}
          />
        ) : (
          <div style={{ padding: 40, textAlign: "center", color: "var(--muted-text)" }}>
            该学习集暂未关联文档，点击右上角 + 添加文档。
          </div>
        )}
      </div>
    </div>
  );

  return (
    <div
      style={{ display: "flex", flexDirection: "column", width: "100%", height: "100%", background: "var(--window-bg)" }}
      onClick={() => openMenu && setOpenMenu(null)}
    >
      {openMenu === "theme" && <ThemePopover anchor="right" onClose={() => setOpenMenu(null)} />}

      {/* Row 1: Unified Study Workspace Top Toolbar (EXACT 1:1 left-to-right order matching hero-study-split.png!) */}
      <header
        style={{
          background: "var(--toolbar-bg)",
          borderBottom: "0.5px solid var(--divider)",
          flexShrink: 0,
          position: "relative",
          zIndex: 60,
        }}
      >
        {isMac && <div data-tauri-drag-region style={{ height: 32, width: "100%" }} />}
        <div
          data-tauri-drag-region
          style={{
            height: 32,
            padding: "0 12px",
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            gap: 8,
          }}
        >
          {/* Left Cluster: [PanelLeft] [Home] [Undo] [Redo] | [文档] [脑图] [Link] | [Gear] [9 Reader Tools] [StudyTitle ▾] | [Outline] */}
          <div style={{ display: "flex", alignItems: "center", gap: 3, minWidth: 0 }}>
            <button
              className="icon-btn"
              style={{
                width: 28,
                height: 28,
                background: navSidebarOpen ? "var(--selection-fill)" : "transparent",
                color: navSidebarOpen ? "var(--accent)" : undefined,
              }}
              title="学习集导航侧栏 (⌘\)"
              onClick={() => setNavSidebarOpen((v) => !v)}
            >
              <PanelLeft size={16} strokeWidth={1.55} />
            </button>
            <button
              className="icon-btn"
              style={{ width: 28, height: 28 }}
              title="返回学习集库"
              onClick={() => setRoute({ kind: "library", section: "studySets" })}
            >
              <Home size={15.5} strokeWidth={1.55} />
            </button>
            <button className="icon-btn" style={{ width: 26, height: 28 }} title="撤销 (⌘Z)" disabled={undoStack.length === 0} onClick={handleUndo}>
              <Undo2 size={14} strokeWidth={1.55} />
            </button>
            <button className="icon-btn" style={{ width: 26, height: 28 }} title="重做 (⇧⌘Z)" disabled={redoStack.length === 0} onClick={handleRedo}>
              <Redo2 size={14} strokeWidth={1.55} />
            </button>

            <div style={{ width: 0.5, height: 13, background: "var(--divider)", margin: "0 3px" }} />

            <button
              onClick={() => setShowDocPane((v) => (v && !showMapPane ? true : !v))}
              style={{
                minWidth: 40,
                height: 28,
                padding: "0 9px",
                borderRadius: 6,
                fontSize: 12.5,
                fontWeight: showDocPane ? 500 : 400,
                background: showDocPane ? "var(--selection-fill)" : "transparent",
                color: showDocPane ? "var(--accent)" : "var(--secondary-text)",
              }}
            >
              文档
            </button>
            <button
              onClick={() => setShowMapPane((v) => (v && !showDocPane ? true : !v))}
              style={{
                minWidth: 40,
                height: 28,
                padding: "0 9px",
                borderRadius: 6,
                fontSize: 12.5,
                fontWeight: showMapPane ? 500 : 400,
                background: showMapPane ? "var(--selection-fill)" : "transparent",
                color: showMapPane ? "var(--accent)" : "var(--secondary-text)",
              }}
            >
              脑图
            </button>

            {/* StudyLinkMode Button (`StudyNavigationControlsView.swift:492-546`) */}
            <div style={{ position: "relative" }}>
              <button
                className="icon-btn"
                style={{
                  width: 28,
                  height: 28,
                  borderRadius: 6,
                  background: linkMode !== "none" ? "var(--selection-fill)" : "transparent",
                  color: linkMode !== "none" ? "var(--accent)" : "var(--secondary-text)",
                }}
                title="文档与脑图双向联动模式"
                onClick={(e) => {
                  e.stopPropagation();
                  setOpenMenu((m) => (m === "link" ? null : "link"));
                }}
              >
                <Link2 size={14.5} strokeWidth={1.6} />
              </button>
              {openMenu === "link" && (
                <div
                  onClick={(e) => e.stopPropagation()}
                  style={{
                    position: "absolute",
                    top: 32,
                    left: 0,
                    width: 176,
                    background: "var(--card-elevated)",
                    border: "0.5px solid var(--card-border)",
                    borderRadius: 9,
                    boxShadow: "var(--shadow-popover)",
                    padding: 5,
                    zIndex: 700,
                  }}
                >
                  {(
                    [
                      ["both", "双向联动"],
                      ["docToMap", "从文档定位到脑图"],
                      ["mapToDoc", "从脑图定位到文档"],
                      ["none", "联动关闭"],
                    ] as const
                  ).map(([k, lbl]) => (
                    <button
                      key={k}
                      onClick={() => {
                        setLinkMode(k);
                        setOpenMenu(null);
                      }}
                      style={{
                        width: "100%",
                        textAlign: "left",
                        padding: "6px 8px",
                        borderRadius: 5,
                        fontSize: 12,
                        color: linkMode === k ? "var(--accent)" : "var(--primary-text)",
                        background: linkMode === k ? "var(--selection-fill)" : "transparent",
                      }}
                    >
                      {linkMode === k ? "✓ " : ""}{lbl}
                    </button>
                  ))}
                </div>
              )}
            </div>

            <div style={{ width: 0.5, height: 13, background: "var(--divider)", margin: "0 3px" }} />

            {/* Auto-Excerpt Settings Gear */}
            <div style={{ position: "relative" }}>
              <button
                className="icon-btn"
                style={{ width: 28, height: 28 }}
                title="自动摘录与 OCR 设置"
                onClick={(e) => {
                  e.stopPropagation();
                  setOpenMenu((m) => (m === "autoExcerpt" ? null : "autoExcerpt"));
                }}
              >
                <Settings2 size={14.5} strokeWidth={1.55} />
              </button>
              {openMenu === "autoExcerpt" && (
                <div
                  onClick={(e) => e.stopPropagation()}
                  style={{
                    position: "absolute",
                    top: 32,
                    left: 0,
                    width: 224,
                    background: "var(--card-elevated)",
                    border: "0.5px solid var(--card-border)",
                    borderRadius: 9,
                    boxShadow: "var(--shadow-popover)",
                    padding: 8,
                    display: "flex",
                    flexDirection: "column",
                    gap: 6,
                    zIndex: 700,
                  }}
                >
                  {(
                    [
                      ["摘录自动加入脑图", autoAddToMap, setAutoAddToMap],
                      ["截图摘录自动识别文字", autoOcrRect, setAutoOcrRect],
                      ["连续框选后直接保存摘录", continuousExcerpt, setContinuousExcerpt],
                      ["矩形选区横向扩至版心", snapToMargins, setSnapToMargins],
                    ] as const
                  ).map(([lbl, val, setter]) => (
                    <label key={lbl} style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12, cursor: "pointer" }}>
                      <span>{lbl}</span>
                      <input type="checkbox" checked={val} onChange={(e) => setter(e.target.checked)} />
                    </label>
                  ))}
                </div>
              )}
            </div>

            {/* 9 Native Reader Tools with 24x2px bottom accent indicator */}
            {readerTools.map(([id, IconComp, title]) => {
              const active = toolMode === id;
              return (
                <button
                  key={id}
                  className="icon-btn"
                  style={{
                    width: 27,
                    height: 28,
                    position: "relative",
                    color: active ? "var(--accent)" : "var(--secondary-text)",
                    background: "transparent",
                  }}
                  title={title}
                  onClick={() => setToolMode(id)}
                >
                  <IconComp size={14.5} strokeWidth={1.55} />
                  {active && (
                    <span
                      style={{
                        position: "absolute",
                        bottom: 1,
                        left: "50%",
                        transform: "translateX(-50%)",
                        width: 24,
                        height: 2,
                        borderRadius: 1,
                        background: "var(--accent)",
                      }}
                    />
                  )}
                </button>
              );
            })}

            {/* StudySet Quick Manage Title directly right of Reader Tools (matches hero-study-split.png!) */}
            <div style={{ position: "relative", marginLeft: 4 }}>
              <button
                className="icon-btn"
                style={{ fontSize: 12.5, fontWeight: 500, gap: 3, padding: "0 8px", height: 28, color: "var(--primary-text)" }}
                onClick={(e) => {
                  e.stopPropagation();
                  setOpenMenu((m) => (m === "studyManage" ? null : "studyManage"));
                }}
              >
                <span style={{ maxWidth: 168, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                  {study?.title ?? "学习集"}
                </span>
                <ChevronDown size={11} color="var(--secondary-text)" />
              </button>
              {openMenu === "studyManage" && study && (
                <div
                  onClick={(e) => e.stopPropagation()}
                  style={{
                    position: "absolute",
                    top: 32,
                    left: 0,
                    width: 296,
                    background: "var(--card-elevated)",
                    border: "0.5px solid var(--card-border)",
                    borderRadius: 10,
                    boxShadow: "var(--shadow-popover)",
                    padding: 10,
                    zIndex: 700,
                  }}
                >
                  <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 4 }}>学习集名称</div>
                  <div style={{ display: "flex", gap: 6, marginBottom: 10 }}>
                    <input
                      value={studyRenameDraft}
                      onChange={(e) => setStudyRenameDraft(e.target.value)}
                      style={{ flex: 1, padding: "5px 8px", borderRadius: 6, border: "0.5px solid var(--divider)", background: "var(--subtle-surface)", color: "var(--primary-text)", fontSize: 12.5 }}
                    />
                    <button
                      className="pill-btn primary"
                      style={{ height: 26, padding: "0 10px", fontSize: 12 }}
                      onClick={async () => {
                        if (!studyRenameDraft.trim()) return;
                        await api.updateStudySet({ ...study, title: studyRenameDraft.trim() });
                        await refreshLibrary();
                        showToast("已更新学习集名称");
                      }}
                    >
                      保存
                    </button>
                  </div>
                  <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 4 }}>切换学习集</div>
                  <div style={{ maxHeight: 150, overflowY: "auto", marginBottom: 8 }}>
                    {studySets
                      .filter((s) => !s.isTrashed)
                      .map((s) => (
                        <button
                          key={s.id}
                          onClick={() => {
                            setOpenMenu(null);
                            setRoute({ kind: "study", studySetId: s.id });
                          }}
                          style={{
                            width: "100%",
                            textAlign: "left",
                            padding: "5px 8px",
                            borderRadius: 5,
                            fontSize: 12,
                            display: "flex",
                            justifyContent: "space-between",
                            background: s.id === studySetId ? "var(--selection-fill)" : "transparent",
                            color: s.id === studySetId ? "var(--accent)" : "var(--primary-text)",
                          }}
                        >
                          <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{s.title}</span>
                          <span style={{ fontSize: 11, color: "var(--muted-text)" }}>{s.documentIDs.length} 篇</span>
                        </button>
                      ))}
                  </div>
                </div>
              )}
            </div>

            <div style={{ width: 0.5, height: 13, background: "var(--divider)", margin: "0 2px" }} />

            <button
              className="icon-btn"
              style={{
                width: 28,
                height: 28,
                background: mindTab === "outline" ? "var(--selection-fill)" : "transparent",
                color: mindTab === "outline" ? "var(--accent)" : undefined,
              }}
              title="切换脑图大纲视图"
              onClick={() => setMindTab((t) => (t === "outline" ? "map" : "outline"))}
            >
              <ListTree size={15} strokeWidth={1.55} />
            </button>
          </div>

          {/* Right Cluster (exact 1:1 order with hero-study-split.png: 卡片 | 复习 | Research | SplitLayout | Search | ⋯) */}
          <div style={{ display: "flex", alignItems: "center", gap: 4, position: "relative", flexShrink: 0 }}>
            <button
              className="icon-btn"
              style={{
                minWidth: 42,
                height: 28,
                fontSize: 12.5,
                fontWeight: cardInspectorOpen ? 600 : 400,
                background: cardInspectorOpen ? "var(--selection-fill)" : "transparent",
                color: cardInspectorOpen ? "var(--accent)" : "var(--primary-text)",
              }}
              title="卡片检视与编辑面板"
              onClick={() => setCardInspectorOpen((v) => !v)}
            >
              卡片
            </button>
            <button
              className="icon-btn"
              style={{
                minWidth: 42,
                height: 28,
                fontSize: 12.5,
                fontWeight: 400,
                color: "var(--primary-text)",
              }}
              title="进入当前学习集 FSRS 科学复习"
              onClick={() => setRoute({ kind: "review", studySetId })}
            >
              复习
            </button>
            <button
              className="icon-btn"
              style={{
                width: 28,
                height: 28,
                background: researchDrawerOpen ? "var(--selection-fill)" : "transparent",
                color: researchDrawerOpen ? "var(--accent)" : undefined,
              }}
              title="研究与摘录对照侧栏"
              onClick={() => setResearchDrawerOpen((v) => !v)}
            >
              <BookMarked size={15} strokeWidth={1.55} />
            </button>

            {/* Split Layout Popover (`WorkspaceSplitLayoutPopoverView`) */}
            <button
              className="icon-btn"
              style={{ width: 28, height: 28 }}
              title="四向分屏布局与比例预设"
              onClick={(e) => {
                e.stopPropagation();
                setOpenMenu((m) => (m === "splitLayout" ? null : "splitLayout"));
              }}
            >
              <Columns2 size={15} strokeWidth={1.55} />
            </button>

            <button className="icon-btn" style={{ width: 28, height: 28 }} title="全局全文闪搜 (⌘K)" onClick={() => setShowOmniSearch(true)}>
              <Search size={15} strokeWidth={1.55} />
            </button>

            <button
              className="icon-btn"
              style={{ width: 28, height: 28 }}
              title="视图外观、主题、导出与更多操作"
              onClick={(e) => {
                e.stopPropagation();
                setOpenMenu((m) => (m === "more" ? null : "more"));
              }}
            >
              <MoreHorizontal size={16} strokeWidth={1.55} />
            </button>

            {/* Popover: Split Layout 4-Way Grid + Ratios */}
            {openMenu === "splitLayout" && (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{
                  position: "absolute",
                  top: 32,
                  right: 36,
                  width: 300,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 10,
                  boxShadow: "var(--shadow-popover)",
                  padding: 12,
                  zIndex: 700,
                }}
              >
                <div style={{ fontSize: 11.5, color: "var(--muted-text)", marginBottom: 6 }}>分屏方向</div>
                <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 6, marginBottom: 10 }}>
                  {(
                    [
                      ["leftMapRightDoc", "左脑图 · 右文档"],
                      ["leftDocRightMap", "左文档 · 右脑图"],
                      ["topMapBottomDoc", "上脑图 · 下文档"],
                      ["topDocBottomMap", "上文档 · 下脑图"],
                    ] as const
                  ).map(([dir, lbl]) => (
                    <button
                      key={dir}
                      onClick={() => applyOrientation(dir)}
                      style={{
                        height: 32,
                        borderRadius: 6,
                        fontSize: 12,
                        border: orientation === dir ? "1px solid var(--accent)" : "0.5px solid var(--divider)",
                        background: orientation === dir ? "var(--selection-fill)" : "var(--subtle-surface)",
                        color: orientation === dir ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      {lbl}
                    </button>
                  ))}
                </div>
                <div style={{ fontSize: 11.5, color: "var(--muted-text)", marginBottom: 6 }}>分屏比例</div>
                <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 4, marginBottom: 10 }}>
                  {[0.38, 0.5, 0.54, 0.62].map((r) => (
                    <button
                      key={r}
                      onClick={() => applyOrientation(orientation, r)}
                      style={{
                        height: 24,
                        borderRadius: 5,
                        fontSize: 11.5,
                        background: Math.abs(splitRatio - r) < 0.02 ? "var(--selection-fill)" : "var(--subtle-surface)",
                        color: Math.abs(splitRatio - r) < 0.02 ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      {Math.round(r * 100)}%
                    </button>
                  ))}
                </div>
                <div style={{ fontSize: 11.5, color: "var(--muted-text)", marginBottom: 6 }}>单栏专注视图</div>
                <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 4 }}>
                  <button
                    onClick={() => {
                      setShowDocPane(true);
                      setShowMapPane(true);
                      setMindTab("map");
                    }}
                    style={{ height: 24, borderRadius: 5, fontSize: 11.5, background: "var(--subtle-surface)" }}
                  >
                    双栏
                  </button>
                  <button
                    onClick={() => {
                      setShowDocPane(false);
                      setShowMapPane(true);
                      setMindTab("map");
                    }}
                    style={{ height: 24, borderRadius: 5, fontSize: 11.5, background: "var(--subtle-surface)" }}
                  >
                    纯脑图
                  </button>
                  <button
                    onClick={() => {
                      setShowDocPane(false);
                      setShowMapPane(true);
                      setMindTab("outline");
                    }}
                    style={{ height: 24, borderRadius: 5, fontSize: 11.5, background: "var(--subtle-surface)" }}
                  >
                    纯大纲
                  </button>
                  <button
                    onClick={() => {
                      setShowDocPane(true);
                      setShowMapPane(false);
                    }}
                    style={{ height: 24, borderRadius: 5, fontSize: 11.5, background: "var(--subtle-surface)" }}
                  >
                    纯阅读
                  </button>
                </div>
              </div>
            )}

            {/* Popover: More ⋯ (4 native sections: Appearance/Theme, StudySet, Export/Snapshot, Help) */}
            {openMenu === "more" && (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{
                  position: "absolute",
                  top: 32,
                  right: 0,
                  width: 220,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 10,
                  boxShadow: "var(--shadow-popover)",
                  padding: 6,
                  zIndex: 700,
                }}
              >
                <button
                  onClick={() => setOpenMenu("theme")}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
                >
                  主题与阅读外观…
                </button>
                <button
                  onClick={async () => {
                    setOpenMenu(null);
                    const n = await api.syncStudyFlashcards(studySetId);
                    await refreshLibrary();
                    showToast(`已同步 ${n} 张卡片到复习卡组`);
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
                >
                  同步学习集卡片到复习
                </button>
                <button
                  onClick={async () => {
                    setOpenMenu(null);
                    await api.saveVersion(studySetId, "学习集工作台手动快照");
                    showToast("已保存本地版本库快照");
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12, color: "var(--accent)" }}
                >
                  保存当前版本快照
                </button>
                <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
                {(
                  [
                    ["xmind", "导出脑图工作簿 (.xmind)"],
                    ["opkg", "导出开放学习包 (.opkg)"],
                    ["apkg", "导出 Anki 闪卡 (.apkg)"],
                    ["md", "导出 Markdown 笔记 (.md)"],
                    ["opml", "导出 OPML 大纲 (.opml)"],
                    ["svg", "导出高清矢量图 (.svg)"],
                  ] as const
                ).map(([fmt, label]) => (
                  <button
                    key={fmt}
                    onClick={() => handleExport(fmt)}
                    style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12 }}
                  >
                    {label}
                  </button>
                ))}
                <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
                <button
                  onClick={() => {
                    setOpenMenu(null);
                    setShowShortcuts(true);
                  }}
                  style={{ width: "100%", textAlign: "left", padding: "6px 9px", borderRadius: 5, fontSize: 12, display: "flex", justifyContent: "space-between" }}
                >
                  <span>快捷键指南</span>
                  <span style={{ color: "var(--muted-text)" }}>⌘/</span>
                </button>
              </div>
            )}
          </div>
        </div>
      </header>

      {/* Main Stage: Optional 248px Left StudyNavigationSidebar + Split Stage + Optional Card Inspector / Research Drawer */}
      <div style={{ flex: 1, display: "flex", minHeight: 0, overflow: "hidden", position: "relative" }}>
        {/* Left Study Navigation Sidebar (`StudyNavigationSidebarView`, 248px) */}
        {navSidebarOpen && (
          <aside
            style={{
              width: 248,
              background: "var(--sidebar-bg)",
              borderRight: "0.5px solid var(--divider)",
              display: "flex",
              flexDirection: "column",
              flexShrink: 0,
            }}
          >
            <div style={{ padding: 10, borderBottom: "0.5px solid var(--divider)" }}>
              <div className="segmented" style={{ width: "100%", display: "grid", gridTemplateColumns: "1fr 1fr" }}>
                <button className={navSidebarTab === "current" ? "active" : ""} onClick={() => setNavSidebarTab("current")}>
                  当前学习集
                </button>
                <button className={navSidebarTab === "all" ? "active" : ""} onClick={() => setNavSidebarTab("all")}>
                  全部学习集
                </button>
              </div>
            </div>
            <div style={{ flex: 1, overflowY: "auto", padding: 8 }}>
              {navSidebarTab === "current" ? (
                <div style={{ display: "flex", flexDirection: "column", gap: 4 }}>
                  <div style={{ fontSize: 11, color: "var(--muted-text)", padding: "4px 6px" }}>工作区视图</div>
                  {(
                    [
                      ["map", "主脑图画布"],
                      ["outline", "结构化大纲"],
                      ["code", "双向 Live Code"],
                      ["tasks", "任务进度看板"],
                    ] as const
                  ).map(([k, lbl]) => (
                    <button
                      key={k}
                      onClick={() => {
                        setShowMapPane(true);
                        setMindTab(k);
                      }}
                      style={{
                        textAlign: "left",
                        padding: "7px 8px",
                        borderRadius: 6,
                        fontSize: 12.5,
                        background: mindTab === k ? "var(--selection-fill)" : "transparent",
                        color: mindTab === k ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      {lbl}
                    </button>
                  ))}
                  <div style={{ fontSize: 11, color: "var(--muted-text)", padding: "10px 6px 4px" }}>关联文档 ({attachedDocs.length})</div>
                  {attachedDocs.map((d) => (
                    <button
                      key={d.id}
                      onClick={() => {
                        setShowDocPane(true);
                        setActiveDocId(d.id);
                      }}
                      style={{
                        textAlign: "left",
                        padding: "6px 8px",
                        borderRadius: 6,
                        fontSize: 12,
                        background: d.id === activeDoc?.id ? "var(--selection-fill)" : "transparent",
                        color: d.id === activeDoc?.id ? "var(--accent)" : "var(--primary-text)",
                        overflow: "hidden",
                        textOverflow: "ellipsis",
                        whiteSpace: "nowrap",
                      }}
                    >
                      {d.title}
                    </button>
                  ))}
                </div>
              ) : (
                <div style={{ display: "flex", flexDirection: "column", gap: 3 }}>
                  {studySets
                    .filter((s) => !s.isTrashed)
                    .map((s) => (
                      <button
                        key={s.id}
                        onClick={() => setRoute({ kind: "study", studySetId: s.id })}
                        style={{
                          textAlign: "left",
                          padding: "7px 8px",
                          borderRadius: 6,
                          fontSize: 12.5,
                          background: s.id === studySetId ? "var(--selection-fill)" : "transparent",
                          color: s.id === studySetId ? "var(--accent)" : "var(--primary-text)",
                        }}
                      >
                        {s.title}
                      </button>
                    ))}
                </div>
              )}
            </div>
          </aside>
        )}

        {/* 4-Way Resizable Split Stage */}
        <div
          ref={splitStageRef}
          style={{
            flex: 1,
            display: "flex",
            flexDirection: isHorizontal ? "row" : "column",
            minWidth: 0,
            minHeight: 0,
            overflow: "hidden",
          }}
        >
          {showMapPane && showDocPane ? (
            <>
              <div
                style={{
                  [isHorizontal ? "width" : "height"]: `${splitRatio * 100}%`,
                  flexShrink: 0,
                  minWidth: isHorizontal ? 240 : undefined,
                  minHeight: !isHorizontal ? 180 : undefined,
                  overflow: "hidden",
                }}
              >
                {mapFirst ? mindPane : docPane}
              </div>
              <div
                onMouseDown={startSplitDrag}
                onDoubleClick={() => setSplitRatio(0.5)}
                title="拖动调整分屏比例（双击重置 50%）"
                style={{
                  [isHorizontal ? "width" : "height"]: 4,
                  cursor: isHorizontal ? "col-resize" : "row-resize",
                  background: "var(--divider)",
                  flexShrink: 0,
                }}
              />
              <div style={{ flex: 1, minWidth: 0, minHeight: 0, overflow: "hidden" }}>
                {mapFirst ? docPane : mindPane}
              </div>
            </>
          ) : showMapPane ? (
            <div style={{ flex: 1, minHeight: 0 }}>{mindPane}</div>
          ) : (
            <div style={{ flex: 1, minHeight: 0 }}>{docPane}</div>
          )}
        </div>

        {/* Floating Card Editor Window (`WorkspaceFloatingCardEditorPanel`, 412px wide, 38px header, 16-color grid, 34px bottom toolbar) */}
        {cardInspectorOpen && selectedTopic && (
          <div
            onClick={(e) => e.stopPropagation()}
            style={{
              position: "absolute",
              top: 28,
              left: "50%",
              transform: "translateX(-50%)",
              width: 412,
              maxHeight: "calc(100% - 76px)",
              background: "var(--card-bg)",
              border: "0.5px solid var(--card-border)",
              borderRadius: 12,
              boxShadow: "var(--shadow-popover)",
              display: "flex",
              flexDirection: "column",
              overflow: "hidden",
              zIndex: 75,
            }}
          >
            {/* Top Drag Handle Pill + 38px Header (`笔记卡片` + 16-color swatch dot + collapse) */}
            <div
              style={{
                height: 38,
                padding: "0 12px",
                background: "var(--subtle-surface)",
                borderBottom: "0.5px solid var(--divider)",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                flexShrink: 0,
              }}
            >
              <button
                onClick={async () => {
                  const n = await api.syncStudyFlashcards(studySetId);
                  await refreshLibrary();
                  showToast(`已同步 ${n} 张复习卡片`);
                }}
                style={{ fontSize: 12.5, fontWeight: 600, color: "var(--primary-text)", display: "flex", alignItems: "center", gap: 4 }}
                title="点击同步最新内容至复习卡片"
              >
                <span>笔记卡片</span>
                <ChevronDown size={11} color="var(--secondary-text)" />
              </button>
              <div style={{ width: 48, height: 4, borderRadius: 2, background: "var(--divider)" }} />
              <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                <span
                  style={{
                    width: 14,
                    height: 14,
                    borderRadius: "50%",
                    background: selectedTopic.style.fill || HIGHLIGHT_PALETTE[activeColorIndex]?.cardHeader || "#458FF4",
                    border: "1px solid rgba(0,0,0,0.18)",
                  }}
                />
                <button className="icon-btn" style={{ width: 24, height: 24 }} title="收起卡片编辑器" onClick={() => setCardInspectorOpen(false)}>
                  <ChevronDown size={14} />
                </button>
              </div>
            </div>

            {/* 16-Color Quick Swatch Strip (8x2 circles) */}
            <div style={{ padding: "8px 14px", borderBottom: "0.5px solid var(--divider)", display: "grid", gridTemplateColumns: "repeat(8, 1fr)", gap: 6, justifyItems: "center" }}>
              {HIGHLIGHT_PALETTE.map((sw) => (
                <button
                  key={sw.name}
                  title={sw.name}
                  onClick={() =>
                    mutateActiveSheet((sh) => {
                      const t = findTopic(sh.root, selectedTopic.id);
                      if (t) t.style = { ...t.style, fill: sw.cardHeader, border: sw.cardHeader };
                      return sh;
                    })
                  }
                  style={{
                    width: 16,
                    height: 16,
                    borderRadius: "50%",
                    background: sw.base,
                    border: selectedTopic.style.fill === sw.cardHeader ? "2px solid var(--primary-text)" : "0.5px solid rgba(0,0,0,0.18)",
                  }}
                />
              ))}
            </div>

            {/* Continuous Scrollable Paper Stream */}
            <div style={{ flex: 1, overflowY: "auto", padding: "12px 14px", display: "flex", flexDirection: "column", gap: 10 }}>
              <input
                value={selectedTopic.title}
                onChange={(e) =>
                  mutateActiveSheet((sh) => {
                    const t = findTopic(sh.root, selectedTopic.id);
                    if (t) t.title = e.target.value;
                    return sh;
                  })
                }
                placeholder="添加卡片标题…"
                style={{
                  width: "100%",
                  border: "none",
                  outline: "none",
                  background: "transparent",
                  color: "var(--primary-text)",
                  fontSize: 14,
                  fontWeight: 600,
                }}
              />
              <div style={{ height: 0.5, background: "var(--divider)" }} />
              <textarea
                rows={5}
                value={selectedTopic.notes}
                onChange={(e) =>
                  mutateActiveSheet((sh) => {
                    const t = findTopic(sh.root, selectedTopic.id);
                    if (t) t.notes = e.target.value;
                    return sh;
                  })
                }
                placeholder="输入摘录正文、批注、公式 $...$ 或 {{c1::挖空关键词}}…"
                style={{
                  width: "100%",
                  border: "none",
                  outline: "none",
                  background: "transparent",
                  color: "var(--primary-text)",
                  fontSize: 12.5,
                  lineHeight: 1.65,
                  resize: "vertical",
                }}
              />
              <div style={{ height: 0.5, background: "var(--divider)" }} />
              <div style={{ display: "flex", alignItems: "center", gap: 6, flexWrap: "wrap" }}>
                {selectedTopic.labels.map((lbl) => (
                  <span key={lbl} style={{ fontSize: 11.5, color: "var(--accent)", fontWeight: 500 }}>
                    #{lbl}
                  </span>
                ))}
                <input
                  defaultValue={selectedTopic.labels.join(", ")}
                  onBlur={(e) => {
                    const labels = e.target.value.split(/[,，\s]+/).map((s) => s.replace(/^#/, "").trim()).filter(Boolean);
                    mutateActiveSheet((sh) => {
                      const t = findTopic(sh.root, selectedTopic.id);
                      if (t) t.labels = labels;
                      return sh;
                    });
                  }}
                  placeholder="+ 添加标签（逗号分隔）"
                  style={{
                    flex: 1,
                    minWidth: 110,
                    border: "none",
                    outline: "none",
                    background: "transparent",
                    color: "var(--secondary-text)",
                    fontSize: 11.5,
                  }}
                />
              </div>
            </div>

            {/* Bottom Monochrome 34px Card Action Bar (`RichCardEditorView`) */}
            <div
              style={{
                height: 34,
                padding: "0 10px",
                borderTop: "0.5px solid var(--divider)",
                background: "var(--subtle-surface)",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                fontSize: 11.5,
                flexShrink: 0,
              }}
            >
              <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
                <button
                  style={{ color: "var(--secondary-text)" }}
                  onClick={() =>
                    mutateActiveSheet((sh) => {
                      const t = findTopic(sh.root, selectedTopic.id);
                      if (t) t.notes = `${t.notes}${t.notes ? "\n" : ""}{{c1::关键结论}}`;
                      return sh;
                    })
                  }
                >
                  + 挖空
                </button>
                <button
                  style={{ color: "var(--secondary-text)" }}
                  onClick={() =>
                    mutateActiveSheet((sh) => {
                      const t = findTopic(sh.root, selectedTopic.id);
                      if (t) t.notes = `${t.notes}${t.notes ? "\n" : ""}$$R(t, S) = (1 + F \\cdot t/S)^C$$`;
                      return sh;
                    })
                  }
                >
                  公式 Σ
                </button>
                <button style={{ color: "var(--secondary-text)" }} onClick={handleAddChildTopic}>
                  + 子卡
                </button>
              </div>
              <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
                {Boolean(selectedTopic.extras?.aexusDocumentID) && (
                  <button
                    style={{ color: "var(--accent)", fontWeight: 500 }}
                    onClick={() => handleJumpSource(selectedTopic.id)}
                  >
                    返回原文 · 第 {Number(selectedTopic.extras?.aexusPageIndex ?? 0) + 1} 页
                  </button>
                )}
                <button
                  style={{ color: "var(--accent)", fontWeight: 500 }}
                  onClick={() => setRoute({ kind: "review", studySetId })}
                >
                  开始复习
                </button>
              </div>
            </div>
          </div>
        )}

        {/* Right Research & Excerpt Reference Drawer (`ResearchReferenceDrawerView`, 300px) */}
        {researchDrawerOpen && (
          <aside
            style={{
              width: 300,
              background: "var(--sidebar-bg)",
              borderLeft: "0.5px solid var(--divider)",
              display: "flex",
              flexDirection: "column",
              flexShrink: 0,
            }}
          >
            <div style={{ height: 34, padding: "0 12px", borderBottom: "0.5px solid var(--divider)", display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12.5, fontWeight: 600 }}>
              <span>研究与摘录索引</span>
              <button className="icon-btn" style={{ width: 22, height: 22 }} onClick={() => setResearchDrawerOpen(false)}>
                <X size={13} />
              </button>
            </div>
            <div style={{ flex: 1, overflowY: "auto", padding: 10, display: "flex", flexDirection: "column", gap: 6 }}>
              {studyExcerpts.map((ex) => {
                const sw = HIGHLIGHT_PALETTE[ex.colorIndex] ?? HIGHLIGHT_PALETTE[0];
                return (
                  <button
                    key={ex.id}
                    onClick={() => {
                      setActiveDocId(ex.documentID);
                      setJumpReq({ pageIndex: ex.pageIndex, excerptId: ex.id, nonce: Date.now() });
                      if (ex.linkedNodeID) setSelectedTopicId(ex.linkedNodeID);
                    }}
                    style={{
                      textAlign: "left",
                      padding: "8px 9px",
                      borderRadius: 6,
                      background: "var(--subtle-surface)",
                      borderLeft: `3px solid ${sw.base}`,
                      fontSize: 12,
                    }}
                  >
                    <div style={{ lineHeight: 1.5 }}>{ex.text}</div>
                    <div style={{ fontSize: 10.5, color: "var(--muted-text)", marginTop: 3 }}>
                      P.{ex.pageIndex + 1} · {documents.find((d) => d.id === ex.documentID)?.title ?? "文档"}
                    </div>
                  </button>
                );
              })}
              {studyExcerpts.length === 0 && (
                <div style={{ padding: 20, textAlign: "center", fontSize: 12, color: "var(--muted-text)" }}>
                  暂无摘录记录
                </div>
              )}
            </div>
          </aside>
        )}
      </div>
    </div>
  );
};

function createBlankTopic(title: string): Topic {
  return {
    id: crypto.randomUUID().toUpperCase(),
    title,
    children: [],
    skeleton: null,
    style: {
      shape: "rounded",
      lineWidth: 2,
      lineStyle: "curve",
      tapered: false,
      handDrawn: false,
    },
    notes: "",
    labels: [],
    markers: [],
    collapsed: false,
    extras: {},
  };
}

function findTopic(root: Topic, id: string): Topic | null {
  if (root.id === id) return root;
  for (const c of root.children) {
    const f = findTopic(c, id);
    if (f) return f;
  }
  return null;
}

function findParentTopic(root: Topic, id: string): Topic | null {
  for (const c of root.children) {
    if (c.id === id) return root;
    const f = findParentTopic(c, id);
    if (f) return f;
  }
  return null;
}

function removeTopicFromTree(root: Topic, id: string): Topic | null {
  const idx = root.children.findIndex((c) => c.id === id);
  if (idx >= 0) {
    return root.children.splice(idx, 1)[0];
  }
  for (const c of root.children) {
    const r = removeTopicFromTree(c, id);
    if (r) return r;
  }
  return null;
}

function flattenTopics(root: Topic): Topic[] {
  const out: Topic[] = [root];
  for (const c of root.children) {
    out.push(...flattenTopics(c));
  }
  return out;
}
