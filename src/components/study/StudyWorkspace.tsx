import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ChevronDown,
  Columns2,
  Download,
  Eraser,
  GitBranch,
  Hand,
  Highlighter,
  Home,
  Layers,
  Menu,
  MessageSquarePlus,
  MoreHorizontal,
  PenTool,
  Plus,
  Redo2,
  ScanText,
  Search,
  SlidersHorizontal,
  SquareDashed,
  Type,
  Undo2,
  X,
} from "lucide-react";
import { save as saveDialog } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type {
  AexusDocument,
  MindMapViewTab,
  ReaderToolMode,
  Sheet,
  SheetLayout,
  SplitOrientation,
  StudySet,
  Topic,
  TopicStyle,
  Workbook,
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

export const StudyWorkspace: React.FC<Props> = ({ studySetId, initialDocId, initialPage }) => {
  const {
    theme,
    studySets,
    documents,
    setRoute,
    refreshLibrary,
    setShowOmniSearch,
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

  const [activeDocId, setActiveDocId] = useState<string | null>(
    initialDocId ?? study?.activeDocumentID ?? attachedDocs[0]?.id ?? null
  );
  const [workbook, setWorkbook] = useState<Workbook | null>(null);
  const [revision, setRevision] = useState<number>(0);
  const [activeSheetIdx, setActiveSheetIdx] = useState(0);
  const [layout, setLayout] = useState<SheetLayout | null>(null);
  const [selectedTopicId, setSelectedTopicId] = useState<string | null>(null);

  // Undo / Redo stack for workbook edits
  const [undoStack, setUndoStack] = useState<Workbook[]>([]);
  const [redoStack, setRedoStack] = useState<Workbook[]>([]);

  // Workspace chrome controls (mirrors hero-study-split.png & mindmap-inspector.png)
  const [showDocPane, setShowDocPane] = useState(true);
  const [showMapPane, setShowMapPane] = useState(true);
  const [orientation, setOrientation] = useState<SplitOrientation>(
    study?.splitOrientation ?? "leftMapRightDoc"
  );
  const [splitRatio, setSplitRatio] = useState<number>(study?.splitRatio ?? 0.52);
  const [mindTab, setMindTab] = useState<MindMapViewTab>("map");
  const [inspectorOpen, setInspectorOpen] = useState(false);
  const [toolMode, setToolMode] = useState<ReaderToolMode>("selectText");
  const [activeColorIndex, setActiveColorIndex] = useState(1);
  const [showThemeMenu, setShowThemeMenu] = useState(false);
  const [showExportMenu, setShowExportMenu] = useState(false);
  const [showStudyMenu, setShowStudyMenu] = useState(false);
  const [showViewModeMenu, setShowViewModeMenu] = useState(false);
  const [jumpReq, setJumpReq] = useState<{ pageIndex: number; excerptId?: string; nonce: number } | null>(
    initialPage !== undefined ? { pageIndex: initialPage, nonce: 1 } : null
  );

  const splitStageRef = useRef<HTMLDivElement>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  // Load workbook from SQLite
  const loadWorkbook = useCallback(async () => {
    try {
      const env = await api.getStudyWorkbook(studySetId);
      setWorkbook(env.workbook);
      setRevision(env.revision);
      const firstRoot = env.workbook.sheets[0]?.root.id ?? null;
      setSelectedTopicId((prev) => prev ?? firstRoot);
    } catch (e) {
      showToast(`加载脑图工作簿失败：${String(e)}`);
    }
  }, [studySetId, showToast]);

  useEffect(() => {
    loadWorkbook();
  }, [loadWorkbook]);

  useEffect(() => {
    if (!activeDocId && attachedDocs.length > 0) {
      setActiveDocId(attachedDocs[0].id);
    }
  }, [attachedDocs, activeDocId]);

  const activeSheet: Sheet | null = workbook?.sheets[activeSheetIdx] ?? workbook?.sheets[0] ?? null;
  const activeDoc = attachedDocs.find((d) => d.id === activeDocId) ?? attachedDocs[0] ?? null;

  // Recompute deterministic Rust layout whenever sheet or dark polarity changes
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
        const nextRev = await api.saveStudyWorkbook(studySetId, nextWb, null);
        setRevision(nextRev);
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
    const tid = selectedTopicId && selectedTopicId !== activeSheet.root.id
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
      showToast("需要至少 2 个分支节点才能建立关系连线");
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

  // Keyboard shortcuts for mindmap editing (Return=Sibling, Tab=Child, Delete, Cmd/Ctrl+I/Z)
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

  // Wire native menu bar study/mindmap commands
  useEffect(() => {
    const onMenu = (e: Event) => {
      const id = (e as CustomEvent<string>).detail;
      if (id === "study.add_child") handleAddChildTopic();
      else if (id === "study.add_sibling") handleAddSiblingTopic();
      else if (id === "study.add_boundary") handleAddBoundary();
      else if (id === "study.add_summary") handleAddSummary();
      else if (id === "study.add_relationship") handleAddRelationship();
      else if (id === "study.toggle_inspector") setInspectorOpen((v) => !v);
      else if (id === "study.cycle_split") cycleOrientation();
      else if (id === "mind.mode_map") setMindTab("map");
      else if (id === "mind.mode_code") setMindTab("code");
      else if (id === "mind.mode_outline") setMindTab("outline");
      else if (id === "mind.mode_tasks") setMindTab("tasks");
    };
    window.addEventListener("aexus-menu-action", onMenu);
    return () => window.removeEventListener("aexus-menu-action", onMenu);
  });

  // Cycle 4-way split orientation
  const cycleOrientation = async () => {
    const order: SplitOrientation[] = [
      "leftMapRightDoc",
      "leftDocRightMap",
      "topMapBottomDoc",
      "topDocBottomMap",
    ];
    const next = order[(order.indexOf(orientation) + 1) % order.length];
    setOrientation(next);
    if (study) {
      await api.updateStudySet({ ...study, splitOrientation: next, splitRatio });
      refreshLibrary();
    }
    const labels: Record<SplitOrientation, string> = {
      leftMapRightDoc: "左脑图 · 右文档",
      leftDocRightMap: "左文档 · 右脑图",
      topMapBottomDoc: "上脑图 · 下文档",
      topDocBottomMap: "上文档 · 下脑图",
    };
    showToast(`分屏方向：${labels[next]}`);
  };

  // Split divider drag with golden-ratio magnetic snapping (0.382 / 0.50 / 0.618)
  const startSplitDrag = (e: React.MouseEvent) => {
    e.preventDefault();
    const stage = splitStageRef.current;
    if (!stage) return;
    const isHoriz = orientation === "leftMapRightDoc" || orientation === "leftDocRightMap";
    let latestRatio = splitRatio;
    const onMove = (ev: MouseEvent) => {
      const rect = stage.getBoundingClientRect();
      let ratio = isHoriz
        ? (ev.clientX - rect.left) / rect.width
        : (ev.clientY - rect.top) / rect.height;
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
    if (!activeSheet) return;
    const t = findTopic(activeSheet.root, topicId);
    if (!t) return;
    const docId = (t.extras?.aexusDocumentID as string) || activeDoc?.id;
    const pageIdx = Number(t.extras?.aexusPageIndex ?? 0);
    const exId = t.extras?.aexusExcerptID as string | undefined;
    if (docId) {
      setShowDocPane(true);
      setActiveDocId(docId);
      setJumpReq({ pageIndex: pageIdx, excerptId: exId, nonce: Date.now() });
      showToast(`已回源定位至原书第 ${pageIdx + 1} 页`);
    }
  };

  const handleExport = async (fmt: "xmind" | "svg" | "md" | "opml" | "apkg" | "opkg") => {
    setShowExportMenu(false);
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

  const isHorizontal = orientation === "leftMapRightDoc" || orientation === "leftDocRightMap";
  const mapFirst = orientation === "leftMapRightDoc" || orientation === "topMapBottomDoc";

  const mindPane = (
    <div style={{ display: "flex", flexDirection: "column", width: "100%", height: "100%", minWidth: 0, minHeight: 0, position: "relative" }}>
      {/* MindMap Sub-toolbar (34px, exact 1:1 match with hero-study-split.png & mindmap-inspector.png) */}
      <div
        style={{
          height: 34,
          padding: "0 10px",
          background: "var(--mindmap-subbar-bg)",
          borderBottom: "0.5px solid var(--divider)",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          gap: 6,
          flexShrink: 0,
        }}
      >
        <div style={{ display: "flex", alignItems: "center", gap: 6, position: "relative" }}>
          <button
            onClick={(e) => {
              e.stopPropagation();
              setShowViewModeMenu((v) => !v);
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

          {showViewModeMenu && (
            <div
              onClick={(e) => e.stopPropagation()}
              style={{
                position: "absolute",
                top: 30,
                left: 0,
                width: 124,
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
                  ["code", "代码"],
                  ["outline", "大纲"],
                  ["tasks", "任务"],
                ] as const
              ).map(([k, lbl]) => (
                <button
                  key={k}
                  onClick={() => {
                    setMindTab(k);
                    setShowViewModeMenu(false);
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

          <div style={{ width: 0.5, height: 14, background: "var(--divider)", margin: "0 2px" }} />

          <button className="icon-btn" style={{ gap: 4, fontSize: 11.5, padding: "0 7px", height: 26 }} onClick={handleAddSiblingTopic} title="同级主题 (Return)">
            <Plus size={12} /> 同级
          </button>
          <button className="icon-btn" style={{ gap: 4, fontSize: 11.5, padding: "0 7px", height: 26 }} onClick={handleAddChildTopic} title="子主题 (Tab)">
            <GitBranch size={12} /> 子主题
          </button>
        </div>

        <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
          <button className="icon-btn" style={{ fontSize: 11.5, padding: "0 6px", height: 26 }} onClick={handleAddRelationship} title="添加跨节点关系连线">
            关系
          </button>
          <button className="icon-btn" style={{ fontSize: 11.5, padding: "0 6px", height: 26 }} onClick={handleAddSummary} title="添加分支概要">
            概要
          </button>
          <button className="icon-btn" style={{ fontSize: 11.5, padding: "0 6px", height: 26 }} onClick={handleAddBoundary} title="添加分组外框">
            外框
          </button>
          <div style={{ width: 0.5, height: 14, background: "var(--divider)", margin: "0 2px" }} />
          <button
            className={`icon-btn ${inspectorOpen ? "active" : ""}`}
            style={{
              width: 26,
              height: 26,
              borderRadius: 6,
              background: inspectorOpen ? "var(--selection-fill)" : undefined,
              color: inspectorOpen ? "var(--accent)" : undefined,
            }}
            title="样式与 23 骨架检查器 (⌘I / Ctrl+I)"
            onClick={() => setInspectorOpen((v) => !v)}
          >
            <SlidersHorizontal size={14} />
          </button>
        </div>
      </div>

      {/* MindMap Body (Canvas / Live Code Split / Outline / Tasks + Floating Format Inspector) */}
      <div style={{ flex: 1, display: "flex", minHeight: 0, position: "relative", overflow: "hidden" }}>
        {activeSheet && mindTab === "code" && (
          <LiveCodeSplit
            sheet={activeSheet}
            onSheetFromCode={(nextSheet) => mutateActiveSheet(() => nextSheet)}
            onCopyPng={handleCopyCanvasPng}
            onExportCode={async (fmt) => {
              if (fmt === "markdown") {
                handleExport("md");
              } else {
                const mmd = await api.serializeMindmapCode(activeSheet, "mermaid");
                navigator.clipboard?.writeText(mmd);
                showToast("已复制 Mermaid (.mmd) 源码，可直接粘贴保存");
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
            onUpdateSheet={(patch) =>
              mutateActiveSheet((sh) => ({ ...sh, ...patch }))
            }
          />
        )}
      </div>

      {/* Bottom Sheet Tabs Rail (34px, exact match with hero-study-split.png) */}
      <div
        style={{
          height: 34,
          padding: "0 10px",
          background: "var(--toolbar-bg)",
          borderTop: "1px solid var(--divider)",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          gap: 8,
          flexShrink: 0,
        }}
      >
        <div style={{ display: "flex", alignItems: "center", gap: 4, overflowX: "auto" }}>
          {(workbook?.sheets ?? []).map((sh, i) => (
            <button
              key={sh.id}
              onClick={() => {
                setActiveSheetIdx(i);
                setSelectedTopicId(sh.root.id);
              }}
              style={{
                height: 24,
                padding: "0 10px",
                borderRadius: 6,
                fontSize: 11.5,
                fontWeight: i === activeSheetIdx ? 600 : 400,
                background: i === activeSheetIdx ? "var(--subtle-surface)" : "transparent",
                border: i === activeSheetIdx ? "1px solid var(--divider)" : "1px solid transparent",
                color: i === activeSheetIdx ? "var(--primary-text)" : "var(--secondary-text)",
                whiteSpace: "nowrap",
              }}
            >
              {sh.title}
            </button>
          ))}
          <button
            className="icon-btn"
            style={{ width: 24, height: 24 }}
            title="新建子画布 Sheet"
            onClick={() => {
              if (!workbook) return;
              const nextNum = workbook.sheets.length + 1;
              const newSheet: Sheet = {
                id: crypto.randomUUID(),
                title: `画布 ${nextNum}`,
                root: createBlankTopic(`分支主题 ${nextNum}`),
                floating: [],
                skeleton: "mindmap",
                theme: "classic",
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
            }}
          >
            <Plus size={13} />
          </button>
        </div>

        <div style={{ fontSize: 11, color: "var(--muted-text)", whiteSpace: "nowrap", fontVariantNumeric: "tabular-nums" }}>
          {layout?.topicCount ?? 0} 个主题 · {layout?.wordCount ?? 0} 字
        </div>
      </div>
    </div>
  );

  const docTabStrip =
    attachedDocs.length > 0 ? (
      <>
        {attachedDocs.map((d) => {
          const active = d.id === activeDoc?.id;
          return (
            <div
              key={d.id}
              onClick={() => setActiveDocId(d.id)}
              style={{
                height: active ? 30 : 26,
                maxWidth: 168,
                padding: "0 10px",
                borderRadius: active ? "6px 6px 0 0" : 6,
                background: active ? "var(--reader-paper-bg)" : "transparent",
                border: active ? "0.5px solid var(--divider)" : "0.5px solid transparent",
                borderBottom: active ? "none" : "0.5px solid transparent",
                marginBottom: active ? -1 : 3,
                display: "flex",
                alignItems: "center",
                gap: 6,
                cursor: "pointer",
                fontSize: 11.5,
                fontWeight: active ? 600 : 400,
                color: active ? "var(--primary-text)" : "var(--secondary-text)",
                flexShrink: 0,
              }}
            >
              <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                {d.title}
              </span>
              {attachedDocs.length > 1 && (
                <button
                  className="icon-btn"
                  style={{ width: 14, height: 14, minWidth: 14, padding: 0 }}
                  onClick={async (e) => {
                    e.stopPropagation();
                    if (!study) return;
                    const nextIds = study.documentIDs.filter((id) => id !== d.id);
                    await api.updateStudySet({ ...study, documentIDs: nextIds });
                    await refreshLibrary();
                    if (activeDocId === d.id) setActiveDocId(nextIds[0] ?? null);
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
            onSelectColor={setActiveColorIndex}
            onExcerptCreated={() => {
              // Refresh workbook since Rust auto-added the excerpt node
              loadWorkbook();
            }}
            onDocumentUpdated={() => refreshLibrary()}
          />
        ) : (
          <div style={{ padding: 40, textAlign: "center", color: "var(--muted-text)" }}>
            该学习集暂未关联文档，可在资料库中勾选文档加入学习集。
          </div>
        )}
      </div>
    </div>
  );

  return (
    <div
      style={{ display: "flex", flexDirection: "column", width: "100%", height: "100%", background: "var(--window-bg)" }}
      onClick={() => {
        showThemeMenu && setShowThemeMenu(false);
        showExportMenu && setShowExportMenu(false);
        showStudyMenu && setShowStudyMenu(false);
        showViewModeMenu && setShowViewModeMenu(false);
      }}
    >
      {showThemeMenu && <ThemePopover onClose={() => setShowThemeMenu(false)} />}

      {/* Row 1: Unified Study Workspace Top Toolbar (32px macOS safe rail + 32px control bar, 1:1 with hero-study-split.png) */}
      <header
        style={{
          background: "var(--toolbar-bg)",
          borderBottom: "0.5px solid var(--divider)",
          flexShrink: 0,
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
        {/* Left: Home, Theme, Undo/Redo, Pane toggles, Reader Tools */}
        <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
          <button
            className="icon-btn"
            style={{ width: 28, height: 28 }}
            title="返回资料库主页"
            onClick={() => setRoute({ kind: "library", section: "documents" })}
          >
            <Home size={15} strokeWidth={1.55} />
          </button>
          <button
            className="icon-btn"
            style={{ width: 28, height: 28 }}
            title="护眼主题与设置"
            onClick={(e) => {
              e.stopPropagation();
              setShowThemeMenu((v) => !v);
            }}
          >
            <Menu size={15} strokeWidth={1.55} />
          </button>
          <button className="icon-btn" style={{ width: 26, height: 28 }} title="撤销 (⌘Z)" disabled={undoStack.length === 0} onClick={handleUndo}>
            <Undo2 size={14} strokeWidth={1.55} />
          </button>
          <button className="icon-btn" style={{ width: 26, height: 28 }} title="重做 (⇧⌘Z)" disabled={redoStack.length === 0} onClick={handleRedo}>
            <Redo2 size={14} strokeWidth={1.55} />
          </button>

          <div style={{ display: "inline-flex", alignItems: "center", gap: 4, marginLeft: 4 }}>
            <button
              onClick={() => setShowDocPane((v) => (v && !showMapPane ? true : !v))}
              style={{
                minWidth: 46,
                height: 28,
                padding: "0 10px",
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
                minWidth: 46,
                height: 28,
                padding: "0 10px",
                borderRadius: 6,
                fontSize: 12.5,
                fontWeight: showMapPane ? 500 : 400,
                background: showMapPane ? "var(--selection-fill)" : "transparent",
                color: showMapPane ? "var(--accent)" : "var(--secondary-text)",
              }}
            >
              脑图
            </button>
          </div>

          <div style={{ width: 0.5, height: 16, background: "var(--divider)", margin: "0 4px" }} />

          {/* Reader Annotation Tool Group with 24x2px bottom accent indicator matching StudyTopToolbarView.swift */}
          {(
            [
              ["hand", Hand, "抓手浏览"],
              ["selectText", Type, "划词摘录"],
              ["rectExcerpt", SquareDashed, "框选摘录"],
              ["extendNote", MessageSquarePlus, "页边扩展笔记"],
              ["pen", PenTool, "钢笔手写"],
              ["highlighter", Highlighter, "荧光笔"],
              ["eraser", Eraser, "橡皮擦"],
              ["ocrBox", ScanText, "离线 OCR 框选识别"],
            ] as const
          ).map(([id, IconComp, title]) => {
            const active = toolMode === id;
            return (
              <button
                key={id}
                className="icon-btn"
                style={{
                  width: 28,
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
        </div>

        {/* Center: Interactive Study Set Switcher */}
        <div style={{ position: "relative" }}>
          <button
            className="icon-btn"
            style={{ fontSize: 13, fontWeight: 600, gap: 4, padding: "0 10px", color: "var(--primary-text)" }}
            onClick={(e) => {
              e.stopPropagation();
              setShowStudyMenu((v) => !v);
            }}
          >
            <span style={{ maxWidth: 220, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
              {study?.title ?? "学习集"}
            </span>
            <ChevronDown size={13} color="var(--muted-text)" />
          </button>
          {showStudyMenu && (
            <div
              onClick={(e) => e.stopPropagation()}
              style={{
                position: "absolute",
                top: 34,
                left: "50%",
                transform: "translateX(-50%)",
                width: 240,
                background: "var(--card-elevated)",
                border: "1px solid var(--card-border)",
                borderRadius: 10,
                boxShadow: "var(--shadow-popover)",
                padding: 6,
                zIndex: 700,
              }}
            >
              <div style={{ fontSize: 11, color: "var(--muted-text)", padding: "4px 8px" }}>切换学习集</div>
              {studySets
                .filter((s) => !s.isTrashed)
                .map((s) => (
                  <button
                    key={s.id}
                    onClick={() => {
                      setShowStudyMenu(false);
                      setRoute({ kind: "study", studySetId: s.id });
                    }}
                    style={{
                      width: "100%",
                      textAlign: "left",
                      padding: "6px 8px",
                      borderRadius: 6,
                      fontSize: 12,
                      fontWeight: s.id === studySetId ? 600 : 400,
                      background: s.id === studySetId ? "var(--selection-fill)" : "transparent",
                      color: s.id === studySetId ? "var(--accent)" : "var(--primary-text)",
                    }}
                  >
                    {s.title}
                  </button>
                ))}
              {study && documents.some((d) => !d.isTrashed && !study.documentIDs.includes(d.id)) && (
                <>
                  <div style={{ height: 1, background: "var(--divider)", margin: "5px 0" }} />
                  <div style={{ fontSize: 11, color: "var(--muted-text)", padding: "4px 8px" }}>关联更多文档</div>
                  {documents
                    .filter((d) => !d.isTrashed && !study.documentIDs.includes(d.id))
                    .slice(0, 6)
                    .map((d) => (
                      <button
                        key={d.id}
                        onClick={async () => {
                          const nextIds = [...study.documentIDs, d.id];
                          await api.updateStudySet({ ...study, documentIDs: nextIds });
                          await refreshLibrary();
                          setActiveDocId(d.id);
                          setShowStudyMenu(false);
                          showToast(`已关联文档「${d.title}」`);
                        }}
                        style={{
                          width: "100%",
                          textAlign: "left",
                          padding: "5px 8px",
                          borderRadius: 6,
                          fontSize: 11.5,
                          color: "var(--secondary-text)",
                        }}
                      >
                        + {d.title}
                      </button>
                    ))}
                </>
              )}
            </div>
          )}
        </div>

        {/* Right: Sync Flashcards, Review Studio, Split Orientation, Search, Export */}
        <div style={{ display: "flex", alignItems: "center", gap: 6, position: "relative" }}>
          <button
            className="icon-btn"
            style={{ gap: 4, fontSize: 12, padding: "0 8px" }}
            onClick={async () => {
              const n = await api.syncStudyFlashcards(studySetId);
              await refreshLibrary();
              showToast(`已同步 ${n} 张卡片到复习卡组`);
            }}
          >
            <Layers size={14} /> 卡片
          </button>
          <button
            className="icon-btn"
            style={{ gap: 4, fontSize: 12, padding: "0 8px", color: "var(--accent)", fontWeight: 600 }}
            onClick={() => setRoute({ kind: "review", studySetId })}
          >
            复习
          </button>
          <button className="icon-btn" title="切换四向分屏方向（左右 / 上下）" onClick={cycleOrientation}>
            <Columns2 size={15} />
          </button>
          <button className="icon-btn" title="全局全文闪搜" onClick={() => setShowOmniSearch(true)}>
            <Search size={15} />
          </button>
          <button
            className="icon-btn"
            style={{ width: 28, height: 28 }}
            title="导出学习集与版本快照"
            onClick={(e) => {
              e.stopPropagation();
              setShowExportMenu((v) => !v);
            }}
          >
            <MoreHorizontal size={16} strokeWidth={1.55} />
          </button>

          {showExportMenu && (
            <div
              style={{
                position: "absolute",
                top: 34,
                right: 0,
                width: 210,
                background: "var(--card-elevated)",
                border: "1px solid var(--card-border)",
                borderRadius: 10,
                boxShadow: "var(--shadow-popover)",
                padding: 6,
                zIndex: 700,
              }}
              onClick={(e) => e.stopPropagation()}
            >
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
                  style={{
                    width: "100%",
                    textAlign: "left",
                    padding: "7px 10px",
                    borderRadius: 6,
                    fontSize: 12,
                  }}
                  onMouseEnter={(e) => (e.currentTarget.style.background = "var(--hover-fill)")}
                  onMouseLeave={(e) => (e.currentTarget.style.background = "transparent")}
                >
                  {label}
                </button>
              ))}
              <div style={{ height: 1, background: "var(--divider)", margin: "4px 0" }} />
              <button
                onClick={async () => {
                  setShowExportMenu(false);
                  await api.saveVersion(studySetId, "学习集工作台手动快照");
                  showToast("已保存本地版本库快照");
                }}
                style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12, color: "var(--accent)" }}
              >
                保存当前版本快照
              </button>
            </div>
          )}
        </div>
        </div>
      </header>

      {/* 4-Way Resizable Split Stage */}
      <div
        ref={splitStageRef}
        style={{
          flex: 1,
          display: "flex",
          flexDirection: isHorizontal ? "row" : "column",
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
                [isHorizontal ? "width" : "height"]: 5,
                cursor: isHorizontal ? "col-resize" : "row-resize",
                background: "var(--divider)",
                flexShrink: 0,
                transition: "background 120ms",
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
