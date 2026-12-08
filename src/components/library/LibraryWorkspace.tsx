import React, { useEffect, useMemo, useState } from "react";
import {
  BookOpen,
  Check,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  Folder,
  FolderPlus,
  HardDriveDownload,
  Hash,
  HelpCircle,
  History,
  Layers,
  Menu,
  MoreHorizontal,
  Network,
  PanelLeft,
  Play,
  Plus,
  RefreshCw,
  RotateCcw,
  Search,
  ShieldCheck,
  Sparkles,
  Trash2,
  Upload,
  X,
} from "lucide-react";
import { open as openDialog, save as saveDialog } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import {
  THEME_OPTIONS,
  type AexusDocument,
  type BackupManifest,
  type BackupScheduleConfig,
  type Flashcard,
  type NotebookVersionInfo,
  type SheetLayout,
  type ThemePreset,
} from "../../types/aexus";
import { ThemePopover } from "../common/ThemePopover";

export const LibraryWorkspace: React.FC = () => {
  const {
    route,
    setRoute,
    folders,
    documents,
    studySets,
    stats,
    activeFolderId,
    activeTag,
    setActiveFolderId,
    setActiveTag,
    refreshLibrary,
    setShowShortcuts,
    setShowOmniSearch,
    showToast,
    platform,
    theme,
    setTheme,
    settings,
    setSetting,
  } = useAexusStore();

  const section = route.kind === "library" ? route.section : "documents";
  const [sidebarOpen, setSidebarOpen] = useState(true);
  const [showThemeMenu, setShowThemeMenu] = useState(false);
  const [themeAnchor, setThemeAnchor] = useState<"left" | "right">("left");
  const [searchText, setSearchText] = useState("");
  const [formatFilter, setFormatFilter] = useState<string>("all");
  const [scopeFilter, setScopeFilter] = useState<"all" | "recent" | "uncategorized">("all");
  const [readStatusFilter, setReadStatusFilter] = useState<"all" | "unread" | "reading" | "bookmarked">("all");
  const [sortField, setSortField] = useState<"updated" | "name" | "pages">("updated");
  const [sortAsc, setSortAsc] = useState(false);
  const [selectMode, setSelectMode] = useState(false);
  const [selectedDocIds, setSelectedDocIds] = useState<Set<string>>(new Set());
  const [coverDataUrls, setCoverDataUrls] = useState<Record<string, string>>({});
  const [mdPreviews, setMdPreviews] = useState<Record<string, { title: string; body: string }>>({});
  const [foldersExpanded, setFoldersExpanded] = useState(true);
  const [recentExpanded, setRecentExpanded] = useState(true);
  const [tagsExpanded, setTagsExpanded] = useState(true);
  const [showTagsSection, setShowTagsSection] = useState(true);
  const [showSidebarMenu, setShowSidebarMenu] = useState(false);
  const [showFolderOpsMenu, setShowFolderOpsMenu] = useState(false);
  const [inlineCreatingFolder, setInlineCreatingFolder] = useState(false);
  const [inlineFolderParentId, setInlineFolderParentId] = useState<string | null>(null);
  const [inlineFolderDraft, setInlineFolderDraft] = useState("");
  const [inlineCreatingTag, setInlineCreatingTag] = useState(false);
  const [inlineTagDraft, setInlineTagDraft] = useState("");
  const [customTags, setCustomTags] = useState<string[]>([]);
  const [showDisplayMenu, setShowDisplayMenu] = useState(false);
  const [showFormatMenu, setShowFormatMenu] = useState(false);
  const [showReviewOptsMenu, setShowReviewOptsMenu] = useState(false);
  const [showBatchMoveMenu, setShowBatchMoveMenu] = useState(false);
  const [viewStyle, setViewStyle] = useState<"grid" | "list">("grid");
  const [recentOpenedStudyIds, setRecentOpenedStudyIds] = useState<string[]>(() => {
    try {
      const saved = localStorage.getItem("aexus_recent_studies");
      return saved ? JSON.parse(saved) : [];
    } catch {
      return [];
    }
  });
  const [openCardMenuId, setOpenCardMenuId] = useState<string | null>(null);
  const [renameTarget, setRenameTarget] = useState<{ kind: "folder" | "doc" | "study"; id: string; name: string } | null>(null);
  const [tagEditorDoc, setTagEditorDoc] = useState<AexusDocument | null>(null);
  const [tagEditorDraft, setTagEditorDraft] = useState("");
  const [allReviewCards, setAllReviewCards] = useState<Flashcard[]>([]);
  const [studyLayouts, setStudyLayouts] = useState<Record<string, SheetLayout>>({});
  const [selectedVersionOwnerId, setSelectedVersionOwnerId] = useState<string>("all");
  const [selectedVersionId, setSelectedVersionId] = useState<string | null>(null);
  const [versionDiffText, setVersionDiffText] = useState<string>("");
  const [versionNoteDraft, setVersionNoteDraft] = useState<string>("");
  const [versionOwnerSearch, setVersionOwnerSearch] = useState("");
  const [backupTab, setBackupTab] = useState<"create" | "restore" | "schedule">("create");
  const [inspectedBackup, setInspectedBackup] = useState<{ path: string; manifest: BackupManifest } | null>(null);

  // Modals
  const [showNewFolder, setShowNewFolder] = useState(false);
  const [newFolderName, setNewFolderName] = useState("");
  const [showNewStudy, setShowNewStudy] = useState(false);
  const [newStudyTitle, setNewStudyTitle] = useState("");
  const [newStudyDocIds, setNewStudyDocIds] = useState<string[]>([]);
  const [showNewNotebook, setShowNewNotebook] = useState(false);
  const [nbTitle, setNbTitle] = useState("新建空白笔记本");
  const [nbPaper, setNbPaper] = useState("ruled");
  const [nbPages, setNbPages] = useState(12);
  const [showInlineSearch, setShowInlineSearch] = useState(false);
  const [showCreateMenu, setShowCreateMenu] = useState(false);

  // Versions & Backup state
  const [versions, setVersions] = useState<NotebookVersionInfo[]>([]);
  const [versionStorage, setVersionStorage] = useState<{
    versionCount: number;
    uniqueObjectCount: number;
    dedupedBytes: number;
  } | null>(null);
  const [backupSchedule, setBackupSchedule] = useState<BackupScheduleConfig | null>(null);
  const [backupHistory, setBackupHistory] = useState<{ path: string; manifest: BackupManifest }[]>([]);
  const [backupBusy, setBackupBusy] = useState(false);
  const [versionStudyId, setVersionStudyId] = useState<string>("");

  const activeDocs = useMemo(() => documents.filter((d) => !d.isTrashed), [documents]);
  const trashedDocs = useMemo(() => documents.filter((d) => d.isTrashed), [documents]);
  const activeStudies = useMemo(() => studySets.filter((s) => !s.isTrashed), [studySets]);
  const trashedStudies = useMemo(() => studySets.filter((s) => s.isTrashed), [studySets]);
  const recentOpenedStudies = useMemo(
    () =>
      recentOpenedStudyIds
        .map((id) => activeStudies.find((s) => s.id === id))
        .filter((s): s is NonNullable<typeof s> => Boolean(s))
        .slice(0, 3),
    [recentOpenedStudyIds, activeStudies]
  );

  const openStudySet = (id: string) => {
    setRecentOpenedStudyIds((prev) => {
      const next = [id, ...prev.filter((x) => x !== id)].slice(0, 5);
      try {
        localStorage.setItem("aexus_recent_studies", JSON.stringify(next));
      } catch {}
      return next;
    });
    setRoute({ kind: "study", studySetId: id });
  };

  // Load real cover PNG previews & miniature Markdown text previews lazily (1:1 parity with LibraryCoverCache.swift)
  useEffect(() => {
    let cancelled = false;
    activeDocs.forEach((doc) => {
      if (doc.coverImagePath && !coverDataUrls[doc.id]) {
        api
          .readMediaBase64(doc.coverImagePath)
          .then((url) => {
            if (!cancelled) {
              setCoverDataUrls((prev) => ({ ...prev, [doc.id]: url }));
            }
          })
          .catch(() => {});
      }
      if (doc.format === "markdown" && !mdPreviews[doc.id]) {
        api
          .getMarkdownContent(doc.id)
          .then((raw) => {
            if (cancelled) return;
            const lines = raw.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
            const firstHeading = lines[0]?.replace(/^#+\s*/, "") || doc.title;
            const body = lines
              .slice(1)
              .join(" ")
              .replace(/[#>*`$\\]/g, "")
              .replace(/\s+/g, " ")
              .slice(0, 260);
            setMdPreviews((prev) => ({ ...prev, [doc.id]: { title: firstHeading, body } }));
          })
          .catch(() => {});
      }
    });
    return () => {
      cancelled = true;
    };
  }, [activeDocs]);

  useEffect(() => {
    if (section === "versions") {
      Promise.all([api.listVersions(), api.getVersionStorage()])
        .then(([v, s]) => {
          setVersions(v);
          setVersionStorage(s);
          if (v.length > 0 && !selectedVersionId) {
            setSelectedVersionId(v[0].id);
          }
        })
        .catch(() => {});
    } else if (section === "backup") {
      Promise.all([api.getBackupSchedule(), api.listBackups()])
        .then(([cfg, hist]) => {
          setBackupSchedule(cfg);
          setBackupHistory(hist);
        })
        .catch(() => {});
    } else if (section === "review") {
      api
        .listFlashcards(null, false)
        .then(setAllReviewCards)
        .catch(() => {});
    } else if (section === "studySets") {
      const dark = theme === "darkBlack" || theme === "softGray";
      activeStudies.forEach((st) => {
        if (studyLayouts[st.id]) return;
        api
          .getStudyWorkbook(st.id)
          .then(async (env) => {
            const sh = env.workbook.sheets[0];
            if (!sh) return;
            const lay = await api.computeMindmapLayout(sh, dark);
            setStudyLayouts((prev) => ({ ...prev, [st.id]: lay }));
          })
          .catch(() => {});
      });
    }
  }, [section, activeStudies.length, theme]);

  useEffect(() => {
    if (!selectedVersionId || section !== "versions") return;
    api
      .previewVersion(selectedVersionId)
      .then((d) => setVersionDiffText(d.summary))
      .catch(() => setVersionDiffText(""));
  }, [selectedVersionId, section]);

  const filteredDocs = useMemo(() => {
    const list = activeDocs.filter((d) => {
      if (activeFolderId && d.folderID !== activeFolderId) return false;
      if (activeTag && !d.tags.includes(activeTag)) return false;
      if (formatFilter !== "all" && d.format !== formatFilter) return false;
      if (scopeFilter === "uncategorized" && d.folderID) return false;
      if (readStatusFilter === "unread" && (d.currentPage ?? 0) > 0) return false;
      if (readStatusFilter === "reading" && (d.currentPage ?? 0) === 0) return false;
      if (readStatusFilter === "bookmarked" && d.bookmarks.length === 0) return false;
      if (searchText.trim()) {
        const q = searchText.trim().toLowerCase();
        if (!d.title.toLowerCase().includes(q) && !d.tags.some((t) => t.toLowerCase().includes(q))) {
          return false;
        }
      }
      return true;
    });
    const sorted = [...list];
    sorted.sort((a, b) => {
      let cmp = 0;
      if (sortField === "name") cmp = a.title.localeCompare(b.title);
      else if (sortField === "pages") cmp = a.pageCount - b.pageCount;
      else cmp = (b.createdAt ?? 0) - (a.createdAt ?? 0);
      return sortAsc ? -cmp : cmp;
    });
    return sorted;
  }, [activeDocs, activeFolderId, activeTag, formatFilter, scopeFilter, readStatusFilter, searchText, sortField, sortAsc]);

  const folderNameMap = useMemo(() => {
    const m: Record<string, string> = {};
    folders.forEach((f) => (m[f.id] = f.name));
    return m;
  }, [folders]);

  const sortedTags = useMemo(() => {
    const counts: Record<string, number> = { ...(stats?.tagCounts ?? {}) };
    customTags.forEach((t) => {
      if (counts[t] === undefined) counts[t] = 0;
    });
    return Object.entries(counts).sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
  }, [stats, customTags]);

  const activeFolderChain = useMemo(() => {
    if (!activeFolderId) return [];
    const chain: { id: string; name: string }[] = [];
    let cur = folders.find((f) => f.id === activeFolderId);
    let guard = 0;
    while (cur && guard < 12) {
      chain.unshift({ id: cur.id, name: cur.name });
      cur = cur.parentID ? folders.find((f) => f.id === cur!.parentID) : undefined;
      guard++;
    }
    return chain;
  }, [activeFolderId, folders]);

  const childFoldersOfCurrent = useMemo(() => {
    return folders.filter((f) => {
      if ((f.parentID ?? null) !== (activeFolderId ?? null)) return false;
      if (searchText.trim() && !f.name.toLowerCase().includes(searchText.trim().toLowerCase())) return false;
      return true;
    });
  }, [folders, activeFolderId, searchText]);

  const handleImportFile = async () => {
    const selected = await openDialog({
      multiple: true,
      filters: [
        {
          name: "Aexus 支持的文档与学习包",
          extensions: [
            "pdf", "epub", "md", "markdown", "txt", "html", "docx", "pptx", "xlsx",
            "png", "jpg", "jpeg", "webp", "mp4", "mov", "mp3", "m4a",
            "xmind", "opkg", "marginpkg", "marginnotes",
          ],
        },
      ],
    });
    if (!selected) return;
    const paths = Array.isArray(selected) ? selected : [selected];
    let importedCount = 0;
    for (const p of paths) {
      const low = p.toLowerCase();
      try {
        if (low.endsWith(".xmind") || low.endsWith(".opkg") || low.endsWith(".marginpkg") || low.endsWith(".marginnotes")) {
          await api.importPackageFile(p);
        } else {
          await api.importDocument(p, activeFolderId);
        }
        importedCount++;
      } catch (err) {
        showToast(`导入失败：${String(err)}`);
      }
    }
    if (importedCount > 0) {
      await refreshLibrary();
      showToast(`已成功导入 ${importedCount} 项到托管资料库`);
    }
  };

  const handleCreateFolder = async () => {
    if (!newFolderName.trim()) return;
    await api.createFolder(newFolderName.trim(), null);
    setNewFolderName("");
    setShowNewFolder(false);
    await refreshLibrary();
    showToast("已创建文件夹");
  };

  const handleCreateStudy = async () => {
    if (!newStudyTitle.trim()) return;
    const study = await api.createStudySet(newStudyTitle.trim(), newStudyDocIds, activeFolderId);
    setNewStudyTitle("");
    setNewStudyDocIds([]);
    setShowNewStudy(false);
    await refreshLibrary();
    setRoute({ kind: "study", studySetId: study.id });
  };

  const handleCreateNotebook = async () => {
    if (!nbTitle.trim()) return;
    const doc = await api.createBlankNotebook(nbTitle.trim(), nbPaper, nbPages, activeFolderId);
    setShowNewNotebook(false);
    await refreshLibrary();
    showToast(`已创建 ${nbPages} 页笔记本「${doc.title}」`);
    setRoute({ kind: "document", documentId: doc.id });
  };

  const handleCreateStudyFromSelected = () => {
    const ids = Array.from(selectedDocIds);
    setNewStudyDocIds(ids);
    const first = activeDocs.find((d) => d.id === ids[0]);
    setNewStudyTitle(first ? `${first.title} · 学习集` : "新建学习集");
    setShowNewStudy(true);
  };

  const handleBackupNow = async () => {
    if (!backupSchedule) return;
    const stamp = new Date().toISOString().replace(/[:.]/g, "-").slice(0, 19);
    const sep = backupSchedule.folder.includes("\\") ? "\\" : "/";
    const outPath = `${backupSchedule.folder}${sep}Aexus-${stamp}.aexusbackup`;
    setBackupBusy(true);
    try {
      const m = await api.exportBackup(backupSchedule.mode, outPath);
      const [cfg, hist] = await Promise.all([api.getBackupSchedule(), api.listBackups()]);
      setBackupSchedule(cfg);
      setBackupHistory(hist);
      showToast(`备份完成（已校验 ${m.entries.length} 个文件）`);
    } catch (e) {
      showToast(`备份失败：${String(e)}`);
    } finally {
      setBackupBusy(false);
    }
  };

  const handleCustomBackupExport = async () => {
    const out = await saveDialog({
      defaultPath: "Aexus-Library.aexusbackup",
      filters: [{ name: "Aexus 整库备份", extensions: ["aexusbackup"] }],
    });
    if (!out) return;
    setBackupBusy(true);
    try {
      const m = await api.exportBackup(backupSchedule?.mode ?? "full", out);
      showToast(`整库备份已导出（${m.entries.length} 个校验项）`);
    } catch (e) {
      showToast(`导出失败：${String(e)}`);
    } finally {
      setBackupBusy(false);
    }
  };

  const sectionTitle =
    section === "documents"
      ? activeFolderId
        ? folderNameMap[activeFolderId] ?? "文件夹"
        : activeTag
          ? `# ${activeTag}`
          : "文档"
      : section === "studySets"
        ? "学习集库"
        : section === "review"
          ? "复习卡片组"
          : section === "versions"
            ? "本地版本库"
            : section === "backup"
              ? "备份与恢复"
              : "回收站";

  const isMac = platform === "macos";
  const safeTopHeight = isMac ? 32 : 0;
  const trashTotalCount = trashedDocs.length + trashedStudies.length;

  useEffect(() => {
    const onMenu = (e: Event) => {
      const id = (e as CustomEvent<string>).detail;
      if (id === "view.toggle_sidebar") setSidebarOpen((v) => !v);
      else if (id === "file.new_folder") setShowNewFolder(true);
      else if (id === "file.new_notebook") setShowNewNotebook(true);
      else if (id === "file.new_study") {
        setNewStudyTitle("");
        setNewStudyDocIds(activeDocs.slice(0, 1).map((d) => d.id));
        setShowNewStudy(true);
      } else if (id === "file.import_docs" || id === "file.import_pkg") {
        handleImportFile();
      }
    };
    window.addEventListener("aexus-menu-action", onMenu);
    return () => window.removeEventListener("aexus-menu-action", onMenu);
  });

  const closeAllMenus = () => {
    if (showThemeMenu) setShowThemeMenu(false);
    if (showSidebarMenu) setShowSidebarMenu(false);
    if (showFolderOpsMenu) setShowFolderOpsMenu(false);
    if (showDisplayMenu) setShowDisplayMenu(false);
    if (showFormatMenu) setShowFormatMenu(false);
    if (showReviewOptsMenu) setShowReviewOptsMenu(false);
    if (showBatchMoveMenu) setShowBatchMoveMenu(false);
    if (showCreateMenu) setShowCreateMenu(false);
    if (openCardMenuId) setOpenCardMenuId(null);
  };

  return (
    <div style={{ display: "flex", width: "100%", height: "100%", background: "var(--shelf-bg)" }} onClick={closeAllMenus}>
      {showThemeMenu && <ThemePopover anchor={themeAnchor} onClose={() => setShowThemeMenu(false)} />}

      {/* Left Sidebar (280px, exact 1:1 pixel match with LibrarySidebarView.swift & LibraryChromeTokens) */}
      {sidebarOpen && (
        <aside
          style={{
            width: 280,
            flexShrink: 0,
            background: "var(--sidebar-bg)",
            borderRight: "0.5px solid var(--divider)",
            display: "flex",
            flexDirection: "column",
            height: "100%",
            position: "relative",
          }}
        >
          {/* Native Traffic Light Safe Rail (32px on macOS) + 32px Sidebar Control Row */}
          <div
            style={{
              flexShrink: 0,
              background: "var(--sidebar-bg)",
              borderBottom: "0.5px solid var(--divider)",
            }}
          >
            {safeTopHeight > 0 && (
              <div data-tauri-drag-region style={{ height: safeTopHeight, width: "100%" }} />
            )}
            <div
              data-tauri-drag-region
              style={{
                height: 32,
                padding: "0 12px",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                position: "relative",
              }}
            >
              <button
                className="icon-btn"
                style={{ width: 30, height: 28 }}
                title="收起边栏"
                onClick={() => setSidebarOpen(false)}
              >
                <PanelLeft size={18} strokeWidth={1.5} />
              </button>
              <button
                className="icon-btn"
                style={{ width: 28, height: 28 }}
                title="书库菜单"
                onClick={(e) => {
                  e.stopPropagation();
                  setShowSidebarMenu((v) => !v);
                  setShowThemeMenu(false);
                }}
              >
                <Menu size={18} strokeWidth={1.5} />
              </button>

              {showSidebarMenu && (
                <div
                  onClick={(e) => e.stopPropagation()}
                  style={{
                    position: "absolute",
                    top: 34,
                    right: 10,
                    width: 210,
                    background: "var(--card-elevated)",
                    border: "0.5px solid var(--card-border)",
                    borderRadius: 10,
                    boxShadow: "var(--shadow-popover)",
                    padding: 6,
                    zIndex: 700,
                  }}
                >
                  <button
                    onClick={() => {
                      setShowSidebarMenu(false);
                      setNewStudyTitle("");
                      setNewStudyDocIds(activeDocs.slice(0, 1).map((d) => d.id));
                      setShowNewStudy(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                  >
                    <Network size={14} color="var(--secondary-text)" /> 新建学习集…
                  </button>
                  <button
                    onClick={() => {
                      setShowSidebarMenu(false);
                      handleImportFile();
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                  >
                    <Upload size={14} color="var(--secondary-text)" /> 导入本地文档…
                  </button>
                  <button
                    onClick={() => {
                      setShowSidebarMenu(false);
                      setShowNewNotebook(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                  >
                    <Sparkles size={14} color="var(--secondary-text)" /> 新建空白笔记本…
                  </button>
                  <button
                    onClick={() => {
                      setShowSidebarMenu(false);
                      setShowNewFolder(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                  >
                    <FolderPlus size={14} color="var(--secondary-text)" /> 新建文件夹…
                  </button>
                  <div style={{ height: 0.5, background: "var(--divider)", margin: "5px 4px" }} />
                  <button
                    onClick={() => {
                      setShowSidebarMenu(false);
                      setScopeFilter("recent");
                      setActiveFolderId(null);
                      setActiveTag(null);
                      setRoute({ kind: "library", section: "documents" });
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                  >
                    <BookOpen size={14} color="var(--secondary-text)" /> 最近打开的文档
                  </button>
                  <button
                    onClick={() => {
                      setShowSidebarMenu(false);
                      setShowTagsSection(true);
                      setTagsExpanded(true);
                      setInlineCreatingTag(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                  >
                    <Hash size={14} color="var(--secondary-text)" /> 新建标签…
                  </button>
                  <button
                    onClick={() => {
                      setShowTagsSection((v) => !v);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", justifyContent: "space-between" }}
                  >
                    <span style={{ display: "flex", alignItems: "center", gap: 8 }}>
                      <Hash size={14} color="var(--secondary-text)" /> 显示标签栏
                    </span>
                    {showTagsSection && <Check size={13} color="var(--accent)" />}
                  </button>
                  <button
                    onClick={() => {
                      setShowSidebarMenu(false);
                      setRoute({ kind: "library", section: "trash" });
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                  >
                    <Trash2 size={14} color="var(--secondary-text)" /> 回收站 {trashTotalCount > 0 ? `(${trashTotalCount})` : ""}
                  </button>
                  <div style={{ height: 0.5, background: "var(--divider)", margin: "5px 4px" }} />
                  <div style={{ padding: "4px 10px 2px", fontSize: 11, color: "var(--muted-text)" }}>界面主题</div>
                  <div style={{ display: "flex", gap: 5, padding: "4px 10px 6px" }}>
                    {THEME_OPTIONS.map((opt) => (
                      <button
                        key={opt.preset}
                        title={opt.label}
                        onClick={() => setTheme(opt.preset as ThemePreset)}
                        style={{
                          width: 24,
                          height: 18,
                          borderRadius: 4,
                          background: opt.fill,
                          border: theme === opt.preset ? "2px solid var(--accent)" : "0.5px solid rgba(128,128,128,0.4)",
                        }}
                      />
                    ))}
                  </div>
                  <button
                    onClick={() => {
                      setShowSidebarMenu(false);
                      setThemeAnchor("left");
                      setShowThemeMenu(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                  >
                    <Sparkles size={14} color="var(--accent)" /> 界面设置…
                  </button>
                  <button
                    onClick={() => {
                      setShowSidebarMenu(false);
                      setShowShortcuts(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", justifyContent: "space-between" }}
                  >
                    <span>快捷键指南</span>
                    <span style={{ fontSize: 11, color: "var(--muted-text)" }}>⌘/</span>
                  </button>
                </div>
              )}
            </div>
          </div>

          {/* Scrollable navigation sections (full-bleed edge-to-edge rows, zero counts on primary/utility rows) */}
          <div style={{ flex: 1, overflowY: "auto", padding: "18px 0 16px" }}>
            <SidebarSectionLabel label="学习集" style={{ marginBottom: 12 }} />
            <SidebarItem
              icon={<Network size={16.5} strokeWidth={1.6} />}
              label="学习集库"
              active={section === "studySets"}
              onClick={() => {
                setActiveFolderId(null);
                setActiveTag(null);
                setRoute({ kind: "library", section: "studySets" });
              }}
            />

            {recentOpenedStudies.length > 0 && (
              <div style={{ marginTop: 8 }}>
                <button
                  onClick={() => setRecentExpanded((v) => !v)}
                  style={{
                    width: "100%",
                    height: 40,
                    padding: "0 20px",
                    display: "flex",
                    alignItems: "center",
                    gap: 8,
                    fontSize: 15,
                    color: "var(--primary-text)",
                    textAlign: "left",
                  }}
                >
                  <ChevronDown
                    size={12}
                    color="var(--secondary-text)"
                    style={{ transform: recentExpanded ? "rotate(0deg)" : "rotate(-90deg)", transition: "transform 140ms" }}
                  />
                  <span>最近</span>
                </button>
                {recentExpanded &&
                  recentOpenedStudies.map((st) => (
                    <button
                      key={st.id}
                      onClick={() => openStudySet(st.id)}
                      style={{
                        width: "100%",
                        height: 40,
                        paddingLeft: 32,
                        paddingRight: 20,
                        display: "flex",
                        alignItems: "center",
                        gap: 8,
                        fontSize: 14,
                        color: "var(--primary-text)",
                        textAlign: "left",
                      }}
                      onMouseEnter={(e) => (e.currentTarget.style.background = "var(--hover-fill)")}
                      onMouseLeave={(e) => (e.currentTarget.style.background = "transparent")}
                    >
                      <BookOpen size={15} color="var(--secondary-text)" style={{ flexShrink: 0 }} />
                      <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                        {st.title}
                      </span>
                    </button>
                  ))}
              </div>
            )}

            <SidebarSectionLabel label="文档" style={{ marginTop: 36 }} />
            <SidebarItem
              icon={<BookOpen size={16.5} strokeWidth={1.6} />}
              label="分类"
              active={section === "documents" && !activeFolderId && !activeTag}
              onClick={() => {
                setActiveFolderId(null);
                setActiveTag(null);
                setRoute({ kind: "library", section: "documents" });
              }}
            />

            <div
              style={{
                height: 40,
                padding: "0 20px",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                position: "relative",
              }}
            >
              <button
                onClick={() => setFoldersExpanded((v) => !v)}
                style={{ display: "flex", alignItems: "center", gap: 8, fontSize: 15, color: "var(--primary-text)" }}
              >
                <ChevronDown
                  size={12}
                  color="var(--secondary-text)"
                  style={{ transform: foldersExpanded ? "rotate(0deg)" : "rotate(-90deg)", transition: "transform 140ms" }}
                />
                <span>文件夹</span>
              </button>
              <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
                <button
                  className="icon-btn"
                  style={{ width: 22, height: 22 }}
                  title="在边栏内新建文件夹"
                  onClick={() => {
                    setFoldersExpanded(true);
                    setInlineFolderParentId(null);
                    setInlineFolderDraft("");
                    setInlineCreatingFolder(true);
                  }}
                >
                  <Plus size={13} />
                </button>
                <button
                  className="icon-btn"
                  style={{ width: 24, height: 26 }}
                  title="文件夹操作菜单"
                  onClick={(e) => {
                    e.stopPropagation();
                    setShowFolderOpsMenu((v) => !v);
                  }}
                >
                  <MoreHorizontal size={14} />
                </button>
              </div>
              {showFolderOpsMenu && (
                <div
                  onClick={(e) => e.stopPropagation()}
                  style={{
                    position: "absolute",
                    top: 38,
                    right: 14,
                    width: 176,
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
                      setShowFolderOpsMenu(false);
                      setFoldersExpanded(true);
                      setInlineFolderParentId(null);
                      setInlineFolderDraft("");
                      setInlineCreatingFolder(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                  >
                    新建文件夹…
                  </button>
                  {activeFolderId && (
                    <button
                      onClick={() => {
                        setShowFolderOpsMenu(false);
                        setFoldersExpanded(true);
                        setInlineFolderParentId(activeFolderId);
                        setInlineFolderDraft("");
                        setInlineCreatingFolder(true);
                      }}
                      style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                    >
                      新建子文件夹…
                    </button>
                  )}
                  <button
                    onClick={() => {
                      setShowFolderOpsMenu(false);
                      handleImportFile();
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                  >
                    导入到当前文件夹…
                  </button>
                </div>
              )}
            </div>
            {inlineCreatingFolder && (
              <div style={{ padding: "4px 20px 6px 32px", display: "flex", alignItems: "center", gap: 4 }}>
                <input
                  autoFocus
                  value={inlineFolderDraft}
                  onChange={(e) => setInlineFolderDraft(e.target.value)}
                  onKeyDown={async (e) => {
                    if (e.key === "Enter" && inlineFolderDraft.trim()) {
                      await api.createFolder(inlineFolderDraft.trim(), inlineFolderParentId);
                      setInlineCreatingFolder(false);
                      setInlineFolderDraft("");
                      await refreshLibrary();
                      showToast("已创建文件夹");
                    } else if (e.key === "Escape") {
                      setInlineCreatingFolder(false);
                    }
                  }}
                  placeholder={inlineFolderParentId ? "子文件夹名称…" : "文件夹名称…"}
                  style={{
                    flex: 1,
                    height: 26,
                    padding: "0 7px",
                    borderRadius: 5,
                    border: "1px solid var(--accent)",
                    background: "var(--subtle-surface)",
                    color: "var(--primary-text)",
                    fontSize: 12.5,
                    outline: "none",
                  }}
                />
                <button
                  className="pill-btn primary"
                  style={{ height: 24, padding: "0 8px", fontSize: 11 }}
                  onClick={async () => {
                    if (!inlineFolderDraft.trim()) return;
                    await api.createFolder(inlineFolderDraft.trim(), inlineFolderParentId);
                    setInlineCreatingFolder(false);
                    setInlineFolderDraft("");
                    await refreshLibrary();
                    showToast("已创建文件夹");
                  }}
                >
                  确定
                </button>
                <button className="icon-btn" style={{ width: 20, height: 20 }} onClick={() => setInlineCreatingFolder(false)}>
                  <X size={12} />
                </button>
              </div>
            )}
            {foldersExpanded &&
              (() => {
                const renderBranch = (parentId: string | null, depth: number): React.ReactNode =>
                  folders
                    .filter((f) => (f.parentID ?? null) === parentId)
                    .map((f) => (
                      <React.Fragment key={f.id}>
                        <SidebarItem
                          icon={<Folder size={15} strokeWidth={1.55} />}
                          label={f.name}
                          indent={32 + depth * 14}
                          subRow
                          active={section === "documents" && activeFolderId === f.id}
                          onClick={() => {
                            setActiveFolderId(f.id);
                            setRoute({ kind: "library", section: "documents" });
                          }}
                        />
                        {renderBranch(f.id, depth + 1)}
                      </React.Fragment>
                    ));
                return renderBranch(null, 0);
              })()}

            <SidebarSectionLabel label="复习" style={{ marginTop: 20 }} />
            <SidebarItem
              icon={<Layers size={16.5} strokeWidth={1.6} />}
              label="复习卡片组"
              active={section === "review"}
              onClick={() => setRoute({ kind: "library", section: "review" })}
            />

            <div style={{ height: 0.5, background: "var(--divider)", margin: "8px 22px" }} />

            <SidebarItem
              icon={<History size={15} strokeWidth={1.55} />}
              label="版本库"
              active={section === "versions"}
              onClick={() => setRoute({ kind: "library", section: "versions" })}
            />
            <SidebarItem
              icon={<HardDriveDownload size={15} strokeWidth={1.55} />}
              label="备份与恢复"
              active={section === "backup"}
              onClick={() => setRoute({ kind: "library", section: "backup" })}
            />

            {/* Collapsible Tags section (native `+` creates new tag, clicking active tag toggles off, `清除` button!) */}
            {showTagsSection && (
              <div style={{ marginTop: 24 }}>
                <div
                  style={{
                    height: 24,
                    padding: "0 22px",
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                    marginBottom: 4,
                  }}
                >
                  <button
                    onClick={() => setTagsExpanded((v) => !v)}
                    style={{ display: "flex", alignItems: "center", gap: 6, fontSize: 15, fontWeight: 600, color: "var(--secondary-text)" }}
                  >
                    <ChevronDown
                      size={11}
                      style={{ transform: tagsExpanded ? "rotate(0deg)" : "rotate(-90deg)", transition: "transform 140ms" }}
                    />
                    <span>标签</span>
                  </button>
                  <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
                    {activeTag && (
                      <button
                        onClick={() => setActiveTag(null)}
                        style={{ fontSize: 11, color: "var(--accent)", padding: "0 4px" }}
                      >
                        清除
                      </button>
                    )}
                    <button
                      className="icon-btn"
                      style={{ width: 22, height: 22 }}
                      title="新建标签分类"
                      onClick={() => {
                        setTagsExpanded(true);
                        setInlineTagDraft("");
                        setInlineCreatingTag(true);
                      }}
                    >
                      <Plus size={12.5} />
                    </button>
                  </div>
                </div>
                {inlineCreatingTag && (
                  <div style={{ padding: "4px 20px 6px", display: "flex", alignItems: "center", gap: 4 }}>
                    <input
                      autoFocus
                      value={inlineTagDraft}
                      onChange={(e) => setInlineTagDraft(e.target.value)}
                      onKeyDown={(e) => {
                        if (e.key === "Enter" && inlineTagDraft.trim()) {
                          const clean = inlineTagDraft.trim().replace(/^#/, "");
                          if (clean && !customTags.includes(clean)) setCustomTags((prev) => [...prev, clean]);
                          setInlineCreatingTag(false);
                          setInlineTagDraft("");
                          showToast(`已创建标签 #${clean}`);
                        } else if (e.key === "Escape") {
                          setInlineCreatingTag(false);
                        }
                      }}
                      placeholder="新标签名…"
                      style={{
                        flex: 1,
                        height: 24,
                        padding: "0 7px",
                        borderRadius: 5,
                        border: "1px solid var(--accent)",
                        background: "var(--subtle-surface)",
                        color: "var(--primary-text)",
                        fontSize: 12,
                        outline: "none",
                      }}
                    />
                    <button className="icon-btn" style={{ width: 20, height: 20 }} onClick={() => setInlineCreatingTag(false)}>
                      <X size={12} />
                    </button>
                  </div>
                )}
                {tagsExpanded &&
                  sortedTags.map(([tag, count]) => (
                    <SidebarItem
                      key={tag}
                      icon={<Hash size={14} strokeWidth={1.6} />}
                      label={tag}
                      badge={count}
                      tagRow
                      active={section === "documents" && activeTag === tag}
                      onClick={() => {
                        if (section === "documents" && activeTag === tag) {
                          setActiveTag(null);
                        } else {
                          setActiveTag(tag);
                          setRoute({ kind: "library", section: "documents" });
                        }
                      }}
                    />
                  ))}
              </div>
            )}
          </div>

          {/* Trash pinned at bottom ONLY when trash has items or currently viewing trash (matches LibrarySidebarView.swift:227) */}
          {(section === "trash" || trashTotalCount > 0) && (
            <div style={{ flexShrink: 0, background: "var(--sidebar-bg)" }}>
              <div style={{ height: 0.5, background: "var(--divider)", margin: "0 22px" }} />
              <div style={{ padding: "4px 0" }}>
                <SidebarItem
                  icon={<Trash2 size={15} />}
                  label="回收站"
                  badge={trashTotalCount > 0 ? trashTotalCount : undefined}
                  active={section === "trash"}
                  onClick={() => setRoute({ kind: "library", section: "trash" })}
                />
              </div>
            </div>
          )}
        </aside>
      )}

      {/* Main Content Stage */}
      <main style={{ flex: 1, display: "flex", flexDirection: "column", minWidth: 0, height: "100%", background: "var(--shelf-bg)" }}>
        {/* Row 1: Top Mode Header (32px safe rail + 32px header row = 64px on macOS, bottom hairline inset 28px) */}
        <header
          style={{
            flexShrink: 0,
            background: "var(--shelf-bg)",
          }}
        >
          {safeTopHeight > 0 && (
            <div data-tauri-drag-region style={{ height: safeTopHeight, width: "100%" }} />
          )}
          <div
            data-tauri-drag-region
            style={{
              height: 32,
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              padding: "0 28px",
              position: "relative",
            }}
          >
            <div style={{ display: "flex", alignItems: "center", gap: 6, width: 120 }}>
              {!sidebarOpen && (
                <button className="icon-btn" style={{ width: 28, height: 28 }} onClick={() => setSidebarOpen(true)} title="展开边栏">
                  <PanelLeft size={18} strokeWidth={1.5} />
                </button>
              )}
              {section === "documents" && activeFolderChain.length > 0 && (
                <button
                  className="icon-btn"
                  style={{ width: 26, height: 26 }}
                  title="返回上一级文件夹"
                  onClick={() => {
                    const parent = activeFolderChain.length > 1 ? activeFolderChain[activeFolderChain.length - 2].id : null;
                    setActiveFolderId(parent);
                  }}
                >
                  <ChevronLeft size={16} />
                </button>
              )}
            </div>
            {section === "documents" && activeFolderChain.length > 0 ? (
              <div style={{ display: "flex", alignItems: "center", gap: 5, fontSize: 15, fontWeight: 500, color: "var(--primary-text)" }}>
                <button
                  onClick={() => setActiveFolderId(null)}
                  style={{ color: "var(--secondary-text)", fontSize: 14 }}
                >
                  文档
                </button>
                {activeFolderChain.map((seg, i) => (
                  <React.Fragment key={seg.id}>
                    <ChevronRight size={13} color="var(--muted-text)" />
                    <button
                      onClick={() => setActiveFolderId(seg.id)}
                      style={{
                        color: i === activeFolderChain.length - 1 ? "var(--primary-text)" : "var(--secondary-text)",
                        fontWeight: i === activeFolderChain.length - 1 ? 600 : 400,
                      }}
                    >
                      {seg.name}
                    </button>
                  </React.Fragment>
                ))}
                <span style={{ fontSize: 11.5, color: "var(--muted-text)", fontVariantNumeric: "tabular-nums", marginLeft: 4 }}>
                  {filteredDocs.length}
                </span>
              </div>
            ) : (
              <div style={{ fontSize: 16, fontWeight: 500, color: "var(--primary-text)" }}>
                {scopeFilter === "recent" && section === "documents" ? "最近打开" : sectionTitle}
              </div>
            )}
            <div style={{ display: "flex", alignItems: "center", gap: 8, width: 120, justifyContent: "flex-end", position: "relative" }}>
              <button
                className="icon-btn"
                style={{ width: 28, height: 28 }}
                title="书库显示与排序选项"
                onClick={(e) => {
                  e.stopPropagation();
                  setShowDisplayMenu((v) => !v);
                }}
              >
                <MoreHorizontal size={18} strokeWidth={1.5} />
              </button>
              <button
                className="icon-btn"
                style={{ width: 28, height: 28 }}
                title="快捷键与操作帮助 (⌘/)"
                onClick={() => setShowShortcuts(true)}
              >
                <HelpCircle size={18} strokeWidth={1.5} />
              </button>

              {showDisplayMenu && (
                <div
                  onClick={(e) => e.stopPropagation()}
                  style={{
                    position: "absolute",
                    top: 34,
                    right: 0,
                    width: 214,
                    background: "var(--card-elevated)",
                    border: "0.5px solid var(--card-border)",
                    borderRadius: 10,
                    boxShadow: "var(--shadow-popover)",
                    padding: 6,
                    zIndex: 700,
                  }}
                >
                  <button
                    onClick={() => {
                      setViewStyle("grid");
                      setShowDisplayMenu(false);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 10px", borderRadius: 6, fontSize: 12.5, fontWeight: viewStyle === "grid" ? 600 : 400, color: viewStyle === "grid" ? "var(--accent)" : "var(--primary-text)" }}
                  >
                    {viewStyle === "grid" ? "✓ " : ""}封面网格
                  </button>
                  <button
                    onClick={() => {
                      setViewStyle("list");
                      setShowDisplayMenu(false);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 10px", borderRadius: 6, fontSize: 12.5, fontWeight: viewStyle === "list" ? 600 : 400, color: viewStyle === "list" ? "var(--accent)" : "var(--primary-text)" }}
                  >
                    {viewStyle === "list" ? "✓ " : ""}详细列表
                  </button>
                  <div style={{ height: 0.5, background: "var(--divider)", margin: "5px 4px" }} />
                  <div style={{ padding: "3px 10px", fontSize: 11, color: "var(--muted-text)" }}>排序方式</div>
                  {(
                    [
                      ["updated", "最近添加 / 更新"],
                      ["name", "名称"],
                      ["pages", "页数"],
                    ] as const
                  ).map(([field, lbl]) => (
                    <button
                      key={field}
                      onClick={() => {
                        if (sortField === field) setSortAsc((v) => !v);
                        else {
                          setSortField(field);
                          setSortAsc(false);
                        }
                      }}
                      style={{
                        width: "100%",
                        textAlign: "left",
                        padding: "5px 10px",
                        borderRadius: 6,
                        fontSize: 12,
                        display: "flex",
                        justifyContent: "space-between",
                        color: sortField === field ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      <span>{sortField === field ? "✓ " : ""}{lbl}</span>
                      {sortField === field && <span style={{ fontSize: 10.5 }}>{sortAsc ? "升序 ↑" : "降序 ↓"}</span>}
                    </button>
                  ))}
                  <div style={{ height: 0.5, background: "var(--divider)", margin: "5px 4px" }} />
                  <button
                    onClick={() => {
                      setShowDisplayMenu(false);
                      setShowOmniSearch(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", justifyContent: "space-between" }}
                  >
                    <span>全局全文闪搜</span>
                    <span style={{ color: "var(--muted-text)", fontSize: 11 }}>⌘K</span>
                  </button>
                  <button
                    onClick={() => {
                      setShowDisplayMenu(false);
                      setThemeAnchor("right");
                      setShowThemeMenu(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 10px", borderRadius: 6, fontSize: 12.5 }}
                  >
                    界面主题与设置…
                  </button>
                  <button
                    onClick={() => {
                      setShowDisplayMenu(false);
                      setShowShortcuts(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "6px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", justifyContent: "space-between" }}
                  >
                    <span>快捷键指南</span>
                    <span style={{ color: "var(--muted-text)", fontSize: 11 }}>⌘/</span>
                  </button>
                </div>
              )}
            </div>
          </div>
          <div style={{ height: 0.5, background: "var(--divider)", margin: "0 28px" }} />
        </header>

        {/* Row 2: Action & Filter Bar across documents, studySets, review & trash (exact match with LibraryToolbarAndSubBarsView.swift) */}
        {(section === "documents" || section === "studySets" || section === "review" || section === "trash") && (
          <>
            <div
              style={{
                height: 50,
                padding: "0 28px",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                position: "relative",
                flexShrink: 0,
              }}
            >
              <div style={{ display: "flex", alignItems: "center", gap: 28 }}>
                <button
                  onClick={() => {
                    setSelectMode((v) => !v);
                    setSelectedDocIds(new Set());
                  }}
                  style={{
                    fontSize: 13.5,
                    fontWeight: 500,
                    color: selectMode ? "var(--accent)" : "var(--secondary-text)",
                    minWidth: 30,
                    height: 30,
                    background: "transparent",
                    border: "none",
                  }}
                >
                  {selectMode ? "完成" : "选择"}
                </button>
                {showInlineSearch || searchText ? (
                  <div
                    style={{
                      display: "flex",
                      alignItems: "center",
                      gap: 6,
                      background: "var(--subtle-surface)",
                      border: "0.5px solid var(--accent)",
                      borderRadius: 6,
                      padding: "0 8px",
                      height: 30,
                      width: 200,
                    }}
                  >
                    <Search size={14.5} color="var(--secondary-text)" />
                    <input
                      autoFocus
                      value={searchText}
                      onChange={(e) => setSearchText(e.target.value)}
                      onBlur={() => {
                        if (!searchText) setShowInlineSearch(false);
                      }}
                      placeholder={
                        section === "studySets"
                          ? "搜索学习集…"
                          : section === "review"
                            ? "搜索卡片组…"
                            : section === "trash"
                              ? "搜索回收站…"
                              : "搜索文档…"
                      }
                      style={{
                        border: "none",
                        background: "transparent",
                        outline: "none",
                        fontSize: 12.5,
                        color: "var(--primary-text)",
                        width: "100%",
                      }}
                    />
                    {searchText && (
                      <button
                        onClick={() => {
                          setSearchText("");
                          setShowInlineSearch(false);
                        }}
                      >
                        <X size={12} color="var(--muted-text)" />
                      </button>
                    )}
                  </div>
                ) : (
                  <button
                    className="icon-btn"
                    style={{ width: 28, height: 28 }}
                    title="搜索筛选"
                    onClick={() => setShowInlineSearch(true)}
                  >
                    <Search size={18} strokeWidth={1.55} />
                  </button>
                )}
              </div>

              {section !== "trash" && (
                <div style={{ position: "absolute", left: "50%", transform: "translateX(-50%)" }}>
                  <button
                    onClick={(e) => {
                      e.stopPropagation();
                      setShowFormatMenu((v) => !v);
                    }}
                    style={{
                      height: 30,
                      padding: "0 8px",
                      display: "flex",
                      alignItems: "center",
                      gap: 4,
                      background: "transparent",
                      border: "none",
                      color:
                        formatFilter !== "all" || scopeFilter !== "all" || readStatusFilter !== "all" || activeTag
                          ? "var(--accent)"
                          : "var(--secondary-text)",
                      fontSize: 13.5,
                      fontWeight: 400,
                      cursor: "pointer",
                    }}
                  >
                    <span>
                      {formatFilter !== "all" || readStatusFilter !== "all" || activeTag
                        ? "筛选"
                        : scopeFilter === "recent"
                          ? "最近"
                          : scopeFilter === "uncategorized"
                            ? "未分类"
                            : "全部"}
                    </span>
                    <ChevronDown size={11} strokeWidth={1.8} />
                  </button>
                  {showFormatMenu && (
                    <div
                      onClick={(e) => e.stopPropagation()}
                      style={{
                        position: "absolute",
                        top: 34,
                        left: "50%",
                        transform: "translateX(-50%)",
                        width: 288,
                        background: "var(--card-elevated)",
                        border: "0.5px solid var(--card-border)",
                        borderRadius: 10,
                        boxShadow: "var(--shadow-popover)",
                        padding: 12,
                        zIndex: 700,
                      }}
                    >
                      <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 8 }}>
                        <span style={{ fontSize: 12, fontWeight: 600 }}>书库范围与多维筛选</span>
                        <button
                          style={{ fontSize: 11.5, color: "var(--accent)" }}
                          onClick={() => {
                            setScopeFilter("all");
                            setFormatFilter("all");
                            setReadStatusFilter("all");
                            setActiveTag(null);
                          }}
                        >
                          重置
                        </button>
                      </div>

                      <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 4 }}>书库范围</div>
                      <div style={{ display: "grid", gridTemplateColumns: "repeat(3, 1fr)", gap: 4, marginBottom: 10 }}>
                        {(
                          [
                            ["all", "全部"],
                            ["recent", "最近"],
                            ["uncategorized", "未分类"],
                          ] as const
                        ).map(([k, lbl]) => (
                          <button
                            key={k}
                            onClick={() => setScopeFilter(k)}
                            style={{
                              height: 24,
                              borderRadius: 5,
                              fontSize: 11.5,
                              background: scopeFilter === k ? "var(--selection-fill)" : "var(--subtle-surface)",
                              color: scopeFilter === k ? "var(--accent)" : "var(--primary-text)",
                            }}
                          >
                            {lbl}
                          </button>
                        ))}
                      </div>

                      {section === "documents" && (
                        <>
                          <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 4 }}>文档格式</div>
                          <div style={{ display: "grid", gridTemplateColumns: "repeat(3, 1fr)", gap: 4, marginBottom: 10 }}>
                            {(
                              [
                                ["all", "全部"],
                                ["pdf", "PDF"],
                                ["epub", "EPUB"],
                                ["markdown", "Markdown"],
                                ["image", "图片"],
                                ["media", "音视频"],
                              ] as const
                            ).map(([k, lbl]) => (
                              <button
                                key={k}
                                onClick={() => setFormatFilter(k)}
                                style={{
                                  height: 24,
                                  borderRadius: 5,
                                  fontSize: 11.5,
                                  background: formatFilter === k ? "var(--selection-fill)" : "var(--subtle-surface)",
                                  color: formatFilter === k ? "var(--accent)" : "var(--primary-text)",
                                }}
                              >
                                {lbl}
                              </button>
                            ))}
                          </div>

                          <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 4 }}>阅读状态</div>
                          <div style={{ display: "grid", gridTemplateColumns: "repeat(2, 1fr)", gap: 4, marginBottom: 10 }}>
                            {(
                              [
                                ["all", "全部状态"],
                                ["unread", "未读"],
                                ["reading", "阅读中"],
                                ["bookmarked", "含书签"],
                              ] as const
                            ).map(([k, lbl]) => (
                              <button
                                key={k}
                                onClick={() => setReadStatusFilter(k)}
                                style={{
                                  height: 24,
                                  borderRadius: 5,
                                  fontSize: 11.5,
                                  background: readStatusFilter === k ? "var(--selection-fill)" : "var(--subtle-surface)",
                                  color: readStatusFilter === k ? "var(--accent)" : "var(--primary-text)",
                                }}
                              >
                                {lbl}
                              </button>
                            ))}
                          </div>
                        </>
                      )}

                      {sortedTags.length > 0 && (
                        <>
                          <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 4 }}>标签过滤</div>
                          <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 4, maxHeight: 110, overflowY: "auto" }}>
                            {sortedTags.map(([tag, cnt]) => (
                              <button
                                key={tag}
                                onClick={() => setActiveTag(activeTag === tag ? null : tag)}
                                style={{
                                  height: 24,
                                  padding: "0 7px",
                                  borderRadius: 5,
                                  fontSize: 11.5,
                                  display: "flex",
                                  justifyContent: "space-between",
                                  alignItems: "center",
                                  background: activeTag === tag ? "var(--selection-fill)" : "var(--subtle-surface)",
                                  color: activeTag === tag ? "var(--accent)" : "var(--primary-text)",
                                }}
                              >
                                <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>#{tag}</span>
                                <span style={{ fontSize: 10, opacity: 0.7 }}>{cnt}</span>
                              </button>
                            ))}
                          </div>
                        </>
                      )}
                    </div>
                  )}
                </div>
              )}

              <div style={{ display: "flex", alignItems: "center", position: "relative" }}>
                {section === "review" ? (
                  <>
                    <button
                      className="pill-btn primary"
                      style={{
                        minWidth: 74,
                        height: 34,
                        padding: "0 14px",
                        borderRadius: 6,
                        fontSize: 13.5,
                        fontWeight: 500,
                        gap: 6,
                      }}
                      onClick={(e) => {
                        e.stopPropagation();
                        setShowReviewOptsMenu((v) => !v);
                      }}
                    >
                      <Play size={13.5} fill="#FFFFFF" /> 复习
                    </button>
                    {showReviewOptsMenu && (
                      <div
                        onClick={(e) => e.stopPropagation()}
                        style={{
                          position: "absolute",
                          top: 40,
                          right: 0,
                          width: 220,
                          background: "var(--card-elevated)",
                          border: "0.5px solid var(--card-border)",
                          borderRadius: 10,
                          boxShadow: "var(--shadow-popover)",
                          padding: 8,
                          zIndex: 700,
                        }}
                      >
                        <button
                          onClick={() => {
                            setShowReviewOptsMenu(false);
                            setRoute({ kind: "review", studySetId: null });
                          }}
                          style={{ width: "100%", textAlign: "left", padding: "7px 8px", borderRadius: 6, fontSize: 12.5, fontWeight: 500, color: "var(--accent)" }}
                        >
                          开始全部到期复习 ({stats?.dueFlashcardCount ?? 0} 张)
                        </button>
                        <button
                          onClick={async () => {
                            setShowReviewOptsMenu(false);
                            let total = 0;
                            for (const st of activeStudies) {
                              total += await api.syncStudyFlashcards(st.id);
                            }
                            await refreshLibrary();
                            const cards = await api.listFlashcards(null, false);
                            setAllReviewCards(cards);
                            showToast(`已从全部学习集同步 ${total} 张复习卡片`);
                          }}
                          style={{ width: "100%", textAlign: "left", padding: "7px 8px", borderRadius: 6, fontSize: 12.5 }}
                        >
                          从学习集同步全部卡片
                        </button>
                        <div style={{ height: 0.5, background: "var(--divider)", margin: "6px 2px" }} />
                        <div style={{ fontSize: 11, color: "var(--muted-text)", padding: "2px 6px 5px" }}>间隔复习调度算法</div>
                        <div className="segmented" style={{ width: "100%", display: "grid", gridTemplateColumns: "1fr 1fr" }}>
                          <button
                            className={(settings["review.algorithm"] || "fsrs") === "fsrs" ? "active" : ""}
                            onClick={() => setSetting("review.algorithm", "fsrs")}
                          >
                            FSRS v5
                          </button>
                          <button
                            className={settings["review.algorithm"] === "sm2" ? "active" : ""}
                            onClick={() => setSetting("review.algorithm", "sm2")}
                          >
                            SM-2
                          </button>
                        </div>
                      </div>
                    )}
                  </>
                ) : section !== "trash" ? (
                  <>
                    <button
                      className="pill-btn primary"
                      style={{
                        minWidth: 74,
                        height: 34,
                        padding: "0 14px",
                        borderRadius: 6,
                        fontSize: 13.5,
                        fontWeight: 500,
                        gap: 6,
                      }}
                      onClick={(e) => {
                        e.stopPropagation();
                        setShowCreateMenu((v) => !v);
                      }}
                    >
                      <Plus size={16} strokeWidth={1.8} /> {section === "studySets" ? "新建" : "导入"}
                    </button>
                    {showCreateMenu && (
                      <div
                        onClick={(e) => e.stopPropagation()}
                        style={{
                          position: "absolute",
                          top: 40,
                          right: 0,
                          width: 214,
                          background: "var(--card-elevated)",
                          border: "0.5px solid var(--card-border)",
                          borderRadius: 10,
                          boxShadow: "var(--shadow-popover)",
                          padding: 6,
                          zIndex: 700,
                        }}
                      >
                        <button
                          onClick={() => {
                            setShowCreateMenu(false);
                            handleImportFile();
                          }}
                          style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", justifyContent: "space-between" }}
                        >
                          <span style={{ display: "flex", alignItems: "center", gap: 8 }}>
                            <Upload size={14} color="var(--accent)" /> 导入本地文档…
                          </span>
                          <span style={{ fontSize: 11, color: "var(--muted-text)" }}>⌘O</span>
                        </button>
                        <button
                          onClick={() => {
                            setShowCreateMenu(false);
                            setNewStudyTitle("");
                            setNewStudyDocIds(activeDocs.slice(0, 1).map((d) => d.id));
                            setShowNewStudy(true);
                          }}
                          style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", justifyContent: "space-between" }}
                        >
                          <span style={{ display: "flex", alignItems: "center", gap: 8 }}>
                            <Network size={14} color="var(--accent)" /> 新建学习集…
                          </span>
                          <span style={{ fontSize: 11, color: "var(--muted-text)" }}>⌘N</span>
                        </button>
                        <button
                          onClick={() => {
                            setShowCreateMenu(false);
                            setShowNewNotebook(true);
                          }}
                          style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                        >
                          <Sparkles size={14} color="var(--accent)" /> 新建空白笔记本…
                        </button>
                        <button
                          onClick={() => {
                            setShowCreateMenu(false);
                            setShowNewFolder(true);
                          }}
                          style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", justifyContent: "space-between" }}
                        >
                          <span style={{ display: "flex", alignItems: "center", gap: 8 }}>
                            <FolderPlus size={14} color="var(--accent)" /> 新建文件夹…
                          </span>
                          <span style={{ fontSize: 11, color: "var(--muted-text)" }}>⇧⌘N</span>
                        </button>
                        <div style={{ height: 0.5, background: "var(--divider)", margin: "5px 4px" }} />
                        <button
                          onClick={() => {
                            setShowCreateMenu(false);
                            setRoute({ kind: "library", section: "backup" });
                          }}
                          style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12.5, display: "flex", alignItems: "center", gap: 8 }}
                        >
                          <HardDriveDownload size={14} color="var(--secondary-text)" /> 导入学习集备份…
                        </button>
                      </div>
                    )}
                  </>
                ) : (
                  <div style={{ width: 74 }} />
                )}
              </div>
            </div>

            {/* Active Filter Removable Chips Sub-bar (`readerCategoryAndActionSubBar`) */}
            {(formatFilter !== "all" || scopeFilter !== "all" || readStatusFilter !== "all" || activeTag) && (
              <div style={{ padding: "0 28px 10px", display: "flex", alignItems: "center", gap: 8, flexWrap: "wrap" }}>
                {scopeFilter !== "all" && (
                  <span style={{ fontSize: 11.5, padding: "2px 8px", borderRadius: 99, background: "var(--selection-fill)", color: "var(--accent)", display: "inline-flex", alignItems: "center", gap: 5 }}>
                    范围：{scopeFilter === "recent" ? "最近" : "未分类"}
                    <button onClick={() => setScopeFilter("all")}>×</button>
                  </span>
                )}
                {formatFilter !== "all" && (
                  <span style={{ fontSize: 11.5, padding: "2px 8px", borderRadius: 99, background: "var(--selection-fill)", color: "var(--accent)", display: "inline-flex", alignItems: "center", gap: 5 }}>
                    格式：{formatFilter.toUpperCase()}
                    <button onClick={() => setFormatFilter("all")}>×</button>
                  </span>
                )}
                {readStatusFilter !== "all" && (
                  <span style={{ fontSize: 11.5, padding: "2px 8px", borderRadius: 99, background: "var(--selection-fill)", color: "var(--accent)", display: "inline-flex", alignItems: "center", gap: 5 }}>
                    状态：{readStatusFilter === "unread" ? "未读" : readStatusFilter === "reading" ? "阅读中" : "含书签"}
                    <button onClick={() => setReadStatusFilter("all")}>×</button>
                  </span>
                )}
                {activeTag && (
                  <span style={{ fontSize: 11.5, padding: "2px 8px", borderRadius: 99, background: "var(--selection-fill)", color: "var(--accent)", display: "inline-flex", alignItems: "center", gap: 5 }}>
                    #{activeTag}
                    <button onClick={() => setActiveTag(null)}>×</button>
                  </span>
                )}
                <button
                  style={{ fontSize: 11.5, color: "var(--secondary-text)" }}
                  onClick={() => {
                    setScopeFilter("all");
                    setFormatFilter("all");
                    setReadStatusFilter("all");
                    setActiveTag(null);
                  }}
                >
                  清除筛选
                </button>
              </div>
            )}
          </>
        )}

        {/* Main Scrollable Area */}
        <div style={{ flex: 1, overflowY: "auto", padding: "18px 28px 36px" }}>
          {/* SECTION 1: DOCUMENTS */}
          {section === "documents" && (
            <>
              {!activeTag && childFoldersOfCurrent.length > 0 && (
                <section style={{ marginBottom: 28 }}>
                  <div style={{ fontSize: 12.5, color: "var(--secondary-text)", marginBottom: 14, fontWeight: 400 }}>
                    文件夹 · {childFoldersOfCurrent.length}
                  </div>
                  <div style={{ display: "flex", flexWrap: "wrap", gap: 28 }}>
                    {childFoldersOfCurrent.map((folder) => (
                      <div
                        key={folder.id}
                        onClick={() => setActiveFolderId(folder.id)}
                        style={{
                          width: 160,
                          height: 200,
                          background: "var(--card-bg)",
                          border: "0.5px solid var(--card-border)",
                          borderRadius: 2,
                          cursor: "pointer",
                          boxShadow: "var(--shadow-card)",
                          display: "flex",
                          flexDirection: "column",
                          position: "relative",
                          transition: "border-color 120ms ease",
                        }}
                      >
                        {/* Top 140px stage with exact ReaderBigFolderCoverView 80x74 polygon vector */}
                        <div style={{ height: 140, display: "flex", alignItems: "center", justifyContent: "center" }}>
                          <svg width="80" height="74" viewBox="0 0 160 148">
                            <defs>
                              <linearGradient id={`fld-${folder.id}`} x1="0" y1="0" x2="0" y2="1">
                                <stop offset="0%" stopColor="#94A3B5" />
                                <stop offset="100%" stopColor="#B8C4D1" />
                              </linearGradient>
                            </defs>
                            <polygon points="9,0 150,0 145,64 14,64" fill="#8998AA" />
                            <polygon points="23,12 137,12 143,65 17,65" fill="#FFFFFF" opacity="0.65" />
                            <polygon points="20,18 140,18 143,65 17,65" fill="#FFFFFF" opacity="0.82" />
                            <polygon points="17,26 143,26 143,65 17,65" fill="#FFFFFF" />
                            <polygon points="0,36 63,36 75,48 160,48 153,148 7,148" fill={`url(#fld-${folder.id})`} />
                            <polygon points="0,36 63,36 75,48 160,48 159.4,56 0.8,56" fill="#7D8C9E" />
                          </svg>
                        </div>
                        <div
                          style={{
                            height: 38,
                            padding: "0 10px",
                            fontSize: 13,
                            fontWeight: 400,
                            textAlign: "center",
                            display: "flex",
                            alignItems: "center",
                            justifyContent: "center",
                            color: "var(--primary-text)",
                          }}
                        >
                          <span style={{ overflow: "hidden", textOverflow: "ellipsis", display: "-webkit-box", WebkitLineClamp: 2, WebkitBoxOrient: "vertical" }}>
                            {folder.name}
                          </span>
                        </div>
                        <div style={{ height: 22, padding: "0 5px", display: "flex", alignItems: "center", justifyContent: "flex-end", position: "relative" }}>
                          <button
                            className="icon-btn"
                            style={{ width: 24, height: 20 }}
                            title="文件夹操作"
                            onClick={(e) => {
                              e.stopPropagation();
                              setOpenCardMenuId((cur) => (cur === `folder:${folder.id}` ? null : `folder:${folder.id}`));
                            }}
                          >
                            <MoreHorizontal size={14} />
                          </button>
                          {openCardMenuId === `folder:${folder.id}` && (
                            <div
                              onClick={(e) => e.stopPropagation()}
                              style={{
                                position: "absolute",
                                bottom: 24,
                                right: 4,
                                width: 150,
                                background: "var(--card-elevated)",
                                border: "0.5px solid var(--card-border)",
                                borderRadius: 8,
                                boxShadow: "var(--shadow-popover)",
                                padding: 5,
                                zIndex: 500,
                              }}
                            >
                              <button
                                onClick={() => {
                                  setOpenCardMenuId(null);
                                  setActiveFolderId(folder.id);
                                }}
                                style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                              >
                                打开文件夹
                              </button>
                              <button
                                onClick={() => {
                                  setOpenCardMenuId(null);
                                  setRenameTarget({ kind: "folder", id: folder.id, name: folder.name });
                                }}
                                style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                              >
                                重命名…
                              </button>
                              <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
                              <button
                                onClick={async () => {
                                  setOpenCardMenuId(null);
                                  await api.deleteFolder(folder.id);
                                  await refreshLibrary();
                                  showToast(`已删除文件夹「${folder.name}」`);
                                }}
                                style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12, color: "var(--status-danger)" }}
                              >
                                删除文件夹
                              </button>
                            </div>
                          )}
                        </div>
                      </div>
                    ))}
                  </div>
                </section>
              )}

              <section>
                <div style={{ fontSize: 12.5, color: "var(--secondary-text)", marginBottom: 14, fontWeight: 400 }}>
                  全部 · {filteredDocs.length} 个文档
                </div>
                {viewStyle === "list" ? (
                  <div style={{ border: "0.5px solid var(--divider)", borderRadius: 6, overflow: "hidden", background: "var(--card-bg)" }}>
                    <div
                      style={{
                        height: 30,
                        padding: "0 14px",
                        borderBottom: "0.5px solid var(--divider)",
                        background: "var(--subtle-surface)",
                        display: "grid",
                        gridTemplateColumns: "1fr 140px 140px 72px 84px",
                        alignItems: "center",
                        fontSize: 11.5,
                        color: "var(--muted-text)",
                      }}
                    >
                      <button style={{ textAlign: "left", color: "inherit" }} onClick={() => { setSortField("name"); setSortAsc((v) => !v); }}>
                        名称 {sortField === "name" ? (sortAsc ? "↑" : "↓") : ""}
                      </button>
                      <span>所属文件夹</span>
                      <span>标签</span>
                      <button style={{ textAlign: "left", color: "inherit" }} onClick={() => { setSortField("pages"); setSortAsc((v) => !v); }}>
                        页数 {sortField === "pages" ? (sortAsc ? "↑" : "↓") : ""}
                      </button>
                      <span style={{ textAlign: "right" }}>操作</span>
                    </div>
                    {filteredDocs.map((doc) => (
                      <div
                        key={doc.id}
                        onClick={() => (selectMode ? setSelectedDocIds((prev) => { const n = new Set(prev); n.has(doc.id) ? n.delete(doc.id) : n.add(doc.id); return n; }) : setRoute({ kind: "document", documentId: doc.id }))}
                        style={{
                          height: 48,
                          padding: "0 14px",
                          borderBottom: "0.5px solid var(--divider)",
                          display: "grid",
                          gridTemplateColumns: "1fr 140px 140px 72px 84px",
                          alignItems: "center",
                          cursor: "pointer",
                          background: selectedDocIds.has(doc.id) ? "var(--selection-fill)" : "transparent",
                        }}
                      >
                        <div style={{ display: "flex", alignItems: "center", gap: 10, minWidth: 0 }}>
                          <span style={{ fontSize: 10, fontWeight: 700, color: doc.format === "pdf" ? "#D94842" : "#458FF4", width: 32, flexShrink: 0 }}>
                            {doc.format === "markdown" ? "MD" : doc.format.toUpperCase()}
                          </span>
                          <span style={{ fontSize: 13, fontWeight: 500, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{doc.title}</span>
                        </div>
                        <span style={{ fontSize: 12, color: "var(--secondary-text)", overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                          {doc.folderID ? folderNameMap[doc.folderID] : "未分类"}
                        </span>
                        <span style={{ fontSize: 11.5, color: "var(--accent)", overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                          {doc.tags.slice(0, 2).map((t) => `#${t}`).join(" ")}
                        </span>
                        <span style={{ fontSize: 12, color: "var(--muted-text)", fontVariantNumeric: "tabular-nums" }}>
                          {doc.pageCount} 页
                        </span>
                        <div style={{ display: "flex", justifyContent: "flex-end", gap: 4 }}>
                          <button
                            className="icon-btn"
                            style={{ width: 24, height: 24 }}
                            title="设置标签"
                            onClick={(e) => {
                              e.stopPropagation();
                              setTagEditorDoc(doc);
                              setTagEditorDraft(doc.tags.join(", "));
                            }}
                          >
                            <Hash size={13} />
                          </button>
                          <button
                            className="icon-btn"
                            style={{ width: 24, height: 24 }}
                            title="移入回收站"
                            onClick={async (e) => {
                              e.stopPropagation();
                              await api.deleteDocument(doc.id, false);
                              await refreshLibrary();
                              showToast(`已将「${doc.title}」移入回收站`);
                            }}
                          >
                            <Trash2 size={13} />
                          </button>
                        </div>
                      </div>
                    ))}
                  </div>
                ) : (
                  <div style={{ display: "flex", flexWrap: "wrap", gap: 28 }}>
                    {filteredDocs.map((doc) => (
                      <DocumentCard
                        key={doc.id}
                        doc={doc}
                        coverUrl={coverDataUrls[doc.id]}
                        mdPreview={mdPreviews[doc.id]}
                        folderName={doc.folderID ? folderNameMap[doc.folderID] : undefined}
                        selectMode={selectMode}
                        selected={selectedDocIds.has(doc.id)}
                        menuOpen={openCardMenuId === `doc:${doc.id}`}
                        onToggleMenu={() =>
                          setOpenCardMenuId((cur) => (cur === `doc:${doc.id}` ? null : `doc:${doc.id}`))
                        }
                        onToggleSelect={() => {
                          setSelectedDocIds((prev) => {
                            const next = new Set(prev);
                            if (next.has(doc.id)) next.delete(doc.id);
                            else next.add(doc.id);
                            return next;
                          });
                        }}
                        onOpen={() => setRoute({ kind: "document", documentId: doc.id })}
                        onOpenNewStudy={() => {
                          setOpenCardMenuId(null);
                          setNewStudyTitle(`${doc.title} · 学习集`);
                          setNewStudyDocIds([doc.id]);
                          setShowNewStudy(true);
                        }}
                        onRename={() => {
                          setOpenCardMenuId(null);
                          setRenameTarget({ kind: "doc", id: doc.id, name: doc.title });
                        }}
                        onDelete={async () => {
                          setOpenCardMenuId(null);
                          await api.deleteDocument(doc.id, false);
                          await refreshLibrary();
                          showToast(`已将「${doc.title}」移入回收站`);
                        }}
                      />
                    ))}
                    {filteredDocs.length === 0 && (
                      <div style={{ padding: 40, color: "var(--muted-text)", fontSize: 13 }}>
                        暂无匹配文档，点击右上角「+ 导入」添加 PDF、EPUB、Markdown、Office、图片或音视频。
                      </div>
                    )}
                  </div>
                )}
              </section>
            </>
          )}

          {/* SECTION 2: STUDY SETS (1:1 LibraryStudySetGridCard + real LibraryMindMapContactPreview from workbook!) */}
          {section === "studySets" && (
            <>
              {!activeTag && childFoldersOfCurrent.length > 0 && (
                <section style={{ marginBottom: 28 }}>
                  <div style={{ fontSize: 12.5, color: "var(--secondary-text)", marginBottom: 14, fontWeight: 400 }}>
                    文件夹 · {childFoldersOfCurrent.length}
                  </div>
                  <div style={{ display: "flex", flexWrap: "wrap", gap: 28 }}>
                    {childFoldersOfCurrent.map((folder) => (
                      <div
                        key={folder.id}
                        onClick={() => setActiveFolderId(folder.id)}
                        style={{
                          width: 160,
                          height: 200,
                          background: "var(--card-bg)",
                          border: "0.5px solid var(--card-border)",
                          borderRadius: 2,
                          cursor: "pointer",
                          boxShadow: "var(--shadow-card)",
                          display: "flex",
                          flexDirection: "column",
                        }}
                      >
                        <div style={{ height: 140, display: "flex", alignItems: "center", justifyContent: "center" }}>
                          <svg width="80" height="74" viewBox="0 0 160 148">
                            <defs>
                              <linearGradient id={`sfld-${folder.id}`} x1="0" y1="0" x2="0" y2="1">
                                <stop offset="0%" stopColor="#94A3B5" />
                                <stop offset="100%" stopColor="#B8C4D1" />
                              </linearGradient>
                            </defs>
                            <polygon points="9,0 150,0 145,64 14,64" fill="#8998AA" />
                            <polygon points="23,12 137,12 143,65 17,65" fill="#FFFFFF" opacity="0.65" />
                            <polygon points="20,18 140,18 143,65 17,65" fill="#FFFFFF" opacity="0.82" />
                            <polygon points="17,26 143,26 143,65 17,65" fill="#FFFFFF" />
                            <polygon points="0,36 63,36 75,48 160,48 153,148 7,148" fill={`url(#sfld-${folder.id})`} />
                            <polygon points="0,36 63,36 75,48 160,48 159.4,56 0.8,56" fill="#7D8C9E" />
                          </svg>
                        </div>
                        <div style={{ height: 38, padding: "0 10px", fontSize: 13, textAlign: "center", display: "flex", alignItems: "center", justifyContent: "center", color: "var(--primary-text)" }}>
                          {folder.name}
                        </div>
                        <div style={{ height: 22 }} />
                      </div>
                    ))}
                  </div>
                </section>
              )}

              <section>
                <div style={{ fontSize: 12.5, color: "var(--secondary-text)", marginBottom: 14, fontWeight: 400 }}>
                  全部 · {activeStudies.filter((s) => !searchText.trim() || s.title.toLowerCase().includes(searchText.toLowerCase())).length} 个学习集
                </div>
                <div style={{ display: "flex", flexWrap: "wrap", gap: 28 }}>
                  {activeStudies
                    .filter((s) => !searchText.trim() || s.title.toLowerCase().includes(searchText.toLowerCase()))
                    .map((study) => {
                      const firstDocId = study.documentIDs[0];
                      const firstDoc = firstDocId ? activeDocs.find((d) => d.id === firstDocId) : undefined;
                      const firstCover = firstDocId ? coverDataUrls[firstDocId] : undefined;
                      const firstMd = firstDocId ? mdPreviews[firstDocId] : undefined;
                      const realLayout = studyLayouts[study.id];
                      const hasNodes = Boolean(realLayout && realLayout.nodes.length > 0);
                      const footerCategory =
                        (study.folderID ? folderNameMap[study.folderID] : undefined) ??
                        study.tags[0] ??
                        (firstDoc?.folderID ? folderNameMap[firstDoc.folderID] : "") ??
                        "";
                      return (
                        <div
                          key={study.id}
                          onClick={() => openStudySet(study.id)}
                          onContextMenu={(e) => {
                            e.preventDefault();
                            setOpenCardMenuId(`study:${study.id}`);
                          }}
                          style={{
                            width: 190,
                            height: 176,
                            background: "var(--card-bg)",
                            border: "0.5px solid var(--card-border)",
                            borderRadius: 2,
                            cursor: "pointer",
                            boxShadow: "var(--shadow-card)",
                            display: "flex",
                            flexDirection: "column",
                            position: "relative",
                          }}
                        >
                          {/* Top 112px Mosaic Stage: pure cardBackground, 10px 9px padding, 3px gap (exact LibraryStudySetMosaicCoverView!) */}
                          <div
                            style={{
                              height: 112,
                              padding: "10px 9px",
                              display: "flex",
                              gap: 3,
                              background: "var(--card-bg)",
                            }}
                          >
                            {firstDoc ? (
                              <div
                                style={{
                                  width: hasNodes ? "44%" : "100%",
                                  height: "100%",
                                  borderRadius: 1,
                                  background: "#FFFFFF",
                                  border: "0.5px solid rgba(0,0,0,0.12)",
                                  overflow: "hidden",
                                  display: "flex",
                                  flexDirection: "column",
                                  flexShrink: 0,
                                }}
                              >
                                {firstCover ? (
                                  <img src={firstCover} alt="" style={{ width: "100%", height: "100%", objectFit: "cover", objectPosition: "top" }} />
                                ) : firstDoc.format === "markdown" ? (
                                  <div style={{ width: "100%", height: "100%", padding: "6px 5px", background: "#FFFFFF", color: "#1C1D20", overflow: "hidden", textAlign: "left" }}>
                                    <div style={{ fontSize: 5.2, fontWeight: 700, lineHeight: 1.3, marginBottom: 3 }}>
                                      {firstMd?.title || firstDoc.title}
                                    </div>
                                    <div style={{ height: 0.5, background: "#E4E4E4", marginBottom: 3 }} />
                                    <div style={{ fontSize: 4, lineHeight: 1.45, color: "#606367", wordBreak: "break-word" }}>
                                      {firstMd?.body || ""}
                                    </div>
                                  </div>
                                ) : (
                                  <div style={{ width: "100%", height: "100%", display: "flex", background: "#F7F8FA" }}>
                                    <div style={{ width: 10, background: "#DCE3EE", height: "100%" }} />
                                    <div style={{ flex: 1, padding: "8px 5px", display: "flex", flexDirection: "column", gap: 3 }}>
                                      <div style={{ height: 2, width: "75%", background: "#C4CDD8", borderRadius: 1 }} />
                                      <div style={{ height: 1.5, width: "55%", background: "#D5DCE5", borderRadius: 1 }} />
                                      <div style={{ height: 1.5, width: "65%", background: "#D5DCE5", borderRadius: 1 }} />
                                    </div>
                                    <div style={{ width: 4, background: "#458FF4", height: "100%", opacity: 0.85 }} />
                                  </div>
                                )}
                              </div>
                            ) : null}

                            {hasNodes && realLayout ? (
                              <div
                                style={{
                                  flex: 1,
                                  height: "100%",
                                  background: "var(--card-bg)",
                                  overflow: "hidden",
                                  display: "flex",
                                  alignItems: "center",
                                  justifyContent: "center",
                                }}
                              >
                                <svg
                                  width="100%"
                                  height="100%"
                                  viewBox={`${realLayout.boundsMinX - 18} ${realLayout.boundsMinY - 18} ${Math.max(120, realLayout.boundsMaxX - realLayout.boundsMinX + 36)} ${Math.max(100, realLayout.boundsMaxY - realLayout.boundsMinY + 36)}`}
                                  preserveAspectRatio="xMidYMid meet"
                                >
                                  {realLayout.edges.map((e, ei) => {
                                    const pts = e.points;
                                    if (!pts || pts.length < 2) return null;
                                    const d =
                                      pts.length === 4
                                        ? `M ${pts[0].x} ${pts[0].y} C ${pts[1].x} ${pts[1].y}, ${pts[2].x} ${pts[2].y}, ${pts[3].x} ${pts[3].y}`
                                        : `M ${pts[0].x} ${pts[0].y} ` + pts.slice(1).map((p) => `L ${p.x} ${p.y}`).join(" ");
                                    return (
                                      <path
                                        key={ei}
                                        d={d}
                                        stroke={e.color || "#8E9AAF"}
                                        strokeWidth={Math.max(4, e.width * 2)}
                                        strokeOpacity={0.75}
                                        fill="none"
                                      />
                                    );
                                  })}
                                  {realLayout.nodes.map((n) => (
                                    <g key={n.id}>
                                      <rect
                                        x={n.x}
                                        y={n.y}
                                        width={n.width}
                                        height={n.height}
                                        rx={6}
                                        fill={n.effectiveFill || "#FFFFFF"}
                                        stroke={n.effectiveBorder || "#458FF4"}
                                        strokeWidth={3}
                                      />
                                      <text
                                        x={n.x + n.width / 2}
                                        y={n.y + n.height / 2 + 4}
                                        textAnchor="middle"
                                        fontSize={Math.max(11, n.fontSize * 0.85)}
                                        fill={n.effectiveText || "#1C1D20"}
                                      >
                                        {n.title.slice(0, 10)}
                                      </text>
                                    </g>
                                  ))}
                                </svg>
                              </div>
                            ) : !firstDoc ? (
                              /* Empty StudySet Spiral Notebook (`ReaderNotebookCoverView`, 138x176 ratio) */
                              <div style={{ flex: 1, height: "100%", display: "flex", alignItems: "center", justifyContent: "center" }}>
                                <svg width="72" height="92" viewBox="0 0 138 176">
                                  <defs>
                                    <linearGradient id={`nb-${study.id}`} x1="0" y1="0" x2="0" y2="1">
                                      <stop offset="0%" stopColor="rgba(69,143,244,0.46)" />
                                      <stop offset="100%" stopColor="rgba(69,143,244,0.34)" />
                                    </linearGradient>
                                  </defs>
                                  <rect x="6" y="0" width="130" height="176" rx="3" fill="#FFFFFF" />
                                  <rect x="6" y="0" width="130" height="176" rx="3" fill={`url(#nb-${study.id})`} />
                                  <rect x="6" y="0" width="8" height="176" fill="rgba(0,0,0,0.12)" />
                                  {[8, 21, 34, 47, 60, 73, 86, 99, 112, 125, 138, 151, 164].map((ry) => (
                                    <rect key={ry} x="0" y={ry - 1} width="13" height="3" rx="1" fill="rgba(96,99,103,0.72)" />
                                  ))}
                                  <rect x="38" y="26" width="72" height="24" fill="rgba(255,255,255,0.26)" />
                                  <rect x="78" y="128" width="32" height="8" fill="rgba(255,255,255,0.26)" />
                                  <rect x="78" y="144" width="32" height="8" fill="rgba(255,255,255,0.26)" />
                                </svg>
                              </div>
                            ) : null}
                          </div>

                          {/* Title (42px, 13px regular centered, top-aligned matching LibraryStudySetGridCard) */}
                          <div
                            style={{
                              height: 42,
                              padding: "2px 9px 0",
                              fontSize: 13,
                              fontWeight: 400,
                              lineHeight: 1.32,
                              textAlign: "center",
                              display: "flex",
                              alignItems: "flex-start",
                              justifyContent: "center",
                              color: "var(--primary-text)",
                            }}
                          >
                            <span style={{ overflow: "hidden", textOverflow: "ellipsis", display: "-webkit-box", WebkitLineClamp: 2, WebkitBoxOrient: "vertical" }}>
                              {study.title}
                            </span>
                          </div>

                          {/* Footer (22px: category/tag left + ⋯ right) */}
                          <div
                            style={{
                              height: 22,
                              paddingLeft: 8,
                              paddingRight: 4,
                              display: "flex",
                              alignItems: "center",
                              justifyContent: "space-between",
                              fontSize: 10,
                              color: "var(--secondary-text)",
                              position: "relative",
                            }}
                          >
                            <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                              {footerCategory}
                            </span>
                            <button
                              className="icon-btn"
                              style={{ width: 24, height: 20 }}
                              onClick={(e) => {
                                e.stopPropagation();
                                setOpenCardMenuId((cur) => (cur === `study:${study.id}` ? null : `study:${study.id}`));
                              }}
                            >
                              <MoreHorizontal size={14} />
                            </button>
                            {openCardMenuId === `study:${study.id}` && (
                              <div
                                onClick={(e) => e.stopPropagation()}
                                style={{
                                  position: "absolute",
                                  bottom: 24,
                                  right: 4,
                                  width: 164,
                                  background: "var(--card-elevated)",
                                  border: "0.5px solid var(--card-border)",
                                  borderRadius: 8,
                                  boxShadow: "var(--shadow-popover)",
                                  padding: 5,
                                  zIndex: 500,
                                }}
                              >
                                <button
                                  onClick={() => {
                                    setOpenCardMenuId(null);
                                    openStudySet(study.id);
                                  }}
                                  style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                                >
                                  打开学习集
                                </button>
                                <button
                                  onClick={() => {
                                    setOpenCardMenuId(null);
                                    setRoute({ kind: "review", studySetId: study.id });
                                  }}
                                  style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                                >
                                  开始复习
                                </button>
                                <button
                                  onClick={() => {
                                    setOpenCardMenuId(null);
                                    setRenameTarget({ kind: "study", id: study.id, name: study.title });
                                  }}
                                  style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                                >
                                  重命名…
                                </button>
                                <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
                                <button
                                  onClick={async () => {
                                    setOpenCardMenuId(null);
                                    await api.deleteStudySet(study.id, false);
                                    await refreshLibrary();
                                    showToast(`已将学习集「${study.title}」移入回收站`);
                                  }}
                                  style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12, color: "var(--status-danger)" }}
                                >
                                  移入回收站
                                </button>
                              </div>
                            )}
                          </div>
                        </div>
                      );
                    })}
                </div>
              </section>
            </>
          )}

          {/* SECTION 3: REVIEW DECKS (190x176px 3-Card Stack Preview + Red Due Pill Badge matching ReviewDeckShelfCard!) */}
          {section === "review" && (
            <div style={{ display: "flex", flexWrap: "wrap", gap: 28 }}>
              {activeStudies
                .filter((s) => !searchText.trim() || s.title.toLowerCase().includes(searchText.toLowerCase()))
                .map((study) => {
                  const deckCards = allReviewCards.filter((c) => c.studySetID === study.id);
                  const dueCount = deckCards.filter((c) => c.dueAt <= Date.now()).length;
                  return (
                    <div
                      key={study.id}
                      onClick={() => setRoute({ kind: "review", studySetId: study.id })}
                      style={{
                        width: 190,
                        height: 176,
                        background: "var(--card-bg)",
                        border: "0.5px solid var(--card-border)",
                        borderRadius: 2,
                        cursor: "pointer",
                        boxShadow: "var(--shadow-card)",
                        display: "flex",
                        flexDirection: "column",
                        position: "relative",
                      }}
                    >
                      {/* Top-right Red Due Pill Badge */}
                      {dueCount > 0 && (
                        <span
                          style={{
                            position: "absolute",
                            top: 6,
                            right: 6,
                            padding: "1px 6px",
                            borderRadius: 99,
                            background: "#E54D4D",
                            color: "#FFFFFF",
                            fontSize: 10,
                            fontWeight: 600,
                            fontVariantNumeric: "tabular-nums",
                            zIndex: 5,
                          }}
                        >
                          {dueCount}
                        </span>
                      )}

                      {/* Top 108px 3-Card Stack Preview */}
                      <div
                        style={{
                          height: 108,
                          padding: "10px 12px 6px",
                          background: "var(--subtle-surface)",
                          borderBottom: "0.5px solid var(--divider)",
                          display: "flex",
                          flexDirection: "column",
                          gap: 5,
                          overflow: "hidden",
                        }}
                      >
                        {deckCards.length > 0 ? (
                          deckCards.slice(0, 3).map((c, ci) => (
                            <div
                              key={c.id}
                              style={{
                                background: "var(--card-elevated)",
                                border: "0.5px solid var(--divider)",
                                borderLeft: `3px solid ${ci === 0 ? "#458FF4" : ci === 1 ? "#3BB273" : "#F0922B"}`,
                                borderRadius: 3,
                                padding: "3px 6px",
                                fontSize: 9.5,
                                color: "var(--primary-text)",
                                overflow: "hidden",
                                textOverflow: "ellipsis",
                                whiteSpace: "nowrap",
                              }}
                            >
                              {c.frontTitle}
                            </div>
                          ))
                        ) : (
                          <div style={{ flex: 1, display: "flex", flexDirection: "column", alignItems: "center", justifyContent: "center", gap: 4, color: "var(--muted-text)", fontSize: 11 }}>
                            <Layers size={20} />
                            <span>暂无卡片</span>
                          </div>
                        )}
                      </div>

                      <div
                        style={{
                          height: 46,
                          padding: "0 10px",
                          fontSize: 13,
                          textAlign: "center",
                          display: "flex",
                          alignItems: "center",
                          justifyContent: "center",
                          color: "var(--primary-text)",
                        }}
                      >
                        <span style={{ overflow: "hidden", textOverflow: "ellipsis", display: "-webkit-box", WebkitLineClamp: 2, WebkitBoxOrient: "vertical" }}>
                          {study.title}
                        </span>
                      </div>

                      <div
                        style={{
                          height: 22,
                          paddingLeft: 8,
                          paddingRight: 4,
                          display: "flex",
                          alignItems: "center",
                          justifyContent: "space-between",
                          fontSize: 10,
                          color: "var(--secondary-text)",
                          position: "relative",
                        }}
                      >
                        <span>{deckCards.length} 张卡片</span>
                        <button
                          className="icon-btn"
                          style={{ width: 24, height: 20 }}
                          onClick={(e) => {
                            e.stopPropagation();
                            setOpenCardMenuId((cur) => (cur === `deck:${study.id}` ? null : `deck:${study.id}`));
                          }}
                        >
                          <MoreHorizontal size={14} />
                        </button>
                        {openCardMenuId === `deck:${study.id}` && (
                          <div
                            onClick={(e) => e.stopPropagation()}
                            style={{
                              position: "absolute",
                              bottom: 24,
                              right: 4,
                              width: 176,
                              background: "var(--card-elevated)",
                              border: "0.5px solid var(--card-border)",
                              borderRadius: 8,
                              boxShadow: "var(--shadow-popover)",
                              padding: 5,
                              zIndex: 500,
                            }}
                          >
                            <button
                              onClick={() => {
                                setOpenCardMenuId(null);
                                setRoute({ kind: "review", studySetId: study.id });
                              }}
                              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12, color: "var(--accent)" }}
                            >
                              开始复习
                            </button>
                            <button
                              onClick={async () => {
                                setOpenCardMenuId(null);
                                const n = await api.syncStudyFlashcards(study.id);
                                await refreshLibrary();
                                setAllReviewCards(await api.listFlashcards(null, false));
                                showToast(`已同步 ${n} 张卡片`);
                              }}
                              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                            >
                              从学习集同步卡片
                            </button>
                            <button
                              onClick={() => {
                                setOpenCardMenuId(null);
                                openStudySet(study.id);
                              }}
                              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                            >
                              在学习集中打开
                            </button>
                            <button
                              onClick={async () => {
                                setOpenCardMenuId(null);
                                const out = await saveDialog({ defaultPath: `${study.title}.apkg` });
                                if (!out) return;
                                await api.exportStudyFile(study.id, "apkg", out, false);
                                showToast(`已导出 Anki 卡片组 (.apkg)`);
                              }}
                              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
                            >
                              导出 Anki (.apkg)…
                            </button>
                          </div>
                        )}
                      </div>
                    </div>
                  );
                })}
            </div>
          )}

          {/* SECTION 4: NOTEBOOK VERSIONS (3-Pane Split Browser matching NotebookVersionBrowser.swift!) */}
          {section === "versions" && (
            <div style={{ display: "flex", flexDirection: "column", height: "100%", minHeight: 520, border: "0.5px solid var(--divider)", borderRadius: 8, overflow: "hidden", background: "var(--card-bg)" }}>
              {/* Top Storage Metrics Strip */}
              <div style={{ padding: "10px 14px", borderBottom: "0.5px solid var(--divider)", background: "var(--subtle-surface)", display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12 }}>
                <span>
                  版本库 · {versionStorage?.versionCount ?? versions.length} 个历史版本 · 去重对象 {versionStorage?.uniqueObjectCount ?? 0} 个 · 占用 {((versionStorage?.dedupedBytes ?? 0) / 1024).toFixed(1)} KB
                </span>
                <button
                  className="pill-btn subtle"
                  style={{ height: 26, fontSize: 11.5 }}
                  onClick={async () => {
                    const s = await api.compactVersions();
                    setVersionStorage(s);
                    showToast("已完成对象去重与 SQLite VACUUM 整理");
                  }}
                >
                  整理磁盘空间
                </button>
              </div>

              {/* 3-Pane Split */}
              <div style={{ flex: 1, display: "flex", minHeight: 0 }}>
                {/* Pane 1: Owner StudySets */}
                <div style={{ width: 220, borderRight: "0.5px solid var(--divider)", display: "flex", flexDirection: "column", flexShrink: 0 }}>
                  <div style={{ padding: 8, borderBottom: "0.5px solid var(--divider)" }}>
                    <input
                      value={versionOwnerSearch}
                      onChange={(e) => setVersionOwnerSearch(e.target.value)}
                      placeholder="查找笔记…"
                      style={{ width: "100%", height: 26, padding: "0 8px", borderRadius: 5, border: "0.5px solid var(--divider)", background: "var(--subtle-surface)", color: "var(--primary-text)", fontSize: 12 }}
                    />
                  </div>
                  <div style={{ flex: 1, overflowY: "auto", padding: 6 }}>
                    <button
                      onClick={() => setSelectedVersionOwnerId("all")}
                      style={{
                        width: "100%",
                        textAlign: "left",
                        padding: "7px 8px",
                        borderRadius: 6,
                        fontSize: 12.5,
                        background: selectedVersionOwnerId === "all" ? "var(--selection-fill)" : "transparent",
                        color: selectedVersionOwnerId === "all" ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      全部学习集 ({versions.length})
                    </button>
                    {activeStudies
                      .filter((s) => !versionOwnerSearch.trim() || s.title.toLowerCase().includes(versionOwnerSearch.toLowerCase()))
                      .map((s) => (
                        <button
                          key={s.id}
                          onClick={() => {
                            setSelectedVersionOwnerId(s.id);
                            setVersionStudyId(s.id);
                          }}
                          style={{
                            width: "100%",
                            textAlign: "left",
                            padding: "7px 8px",
                            borderRadius: 6,
                            fontSize: 12.5,
                            background: selectedVersionOwnerId === s.id ? "var(--selection-fill)" : "transparent",
                            color: selectedVersionOwnerId === s.id ? "var(--accent)" : "var(--primary-text)",
                          }}
                        >
                          {s.title}
                        </button>
                      ))}
                  </div>
                </div>

                {/* Pane 2: Version Timeline */}
                <div style={{ width: 240, borderRight: "0.5px solid var(--divider)", overflowY: "auto", padding: 6, flexShrink: 0 }}>
                  <div style={{ fontSize: 11, color: "var(--muted-text)", padding: "4px 6px" }}>历史版本</div>
                  {versions
                    .filter((v) => selectedVersionOwnerId === "all" || v.ownerId === selectedVersionOwnerId)
                    .map((v) => (
                      <button
                        key={v.id}
                        onClick={() => setSelectedVersionId(v.id)}
                        style={{
                          width: "100%",
                          textAlign: "left",
                          padding: "8px 9px",
                          borderRadius: 6,
                          marginBottom: 3,
                          background: selectedVersionId === v.id ? "var(--selection-fill)" : "transparent",
                        }}
                      >
                        <div style={{ fontSize: 12.5, fontWeight: 500, color: selectedVersionId === v.id ? "var(--accent)" : "var(--primary-text)" }}>
                          {v.note || v.reason}
                        </div>
                        <div style={{ fontSize: 11, color: "var(--muted-text)", marginTop: 2 }}>
                          {v.ownerTitle} · {new Date(v.createdAt).toLocaleString()}
                        </div>
                      </button>
                    ))}
                </div>

                {/* Pane 3: Version Detail & Diff */}
                <div style={{ flex: 1, padding: 16, overflowY: "auto" }}>
                  {(() => {
                    const sel = versions.find((v) => v.id === selectedVersionId) ?? versions[0] ?? null;
                    if (!sel) {
                      return <div style={{ color: "var(--muted-text)", fontSize: 12.5 }}>请选择或保存一个版本快照以查看详情与差异。</div>;
                    }
                    return (
                      <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
                        <div>
                          <div style={{ fontSize: 15, fontWeight: 600 }}>{sel.ownerTitle}</div>
                          <div style={{ fontSize: 12, color: "var(--secondary-text)", marginTop: 3 }}>
                            {sel.reason} · {sel.note} · {new Date(sel.createdAt).toLocaleString()}
                          </div>
                        </div>
                        <div style={{ display: "grid", gridTemplateColumns: "repeat(3, 1fr)", gap: 10 }}>
                          <div style={{ padding: 10, borderRadius: 6, background: "var(--subtle-surface)" }}>
                            <div style={{ fontSize: 11, color: "var(--muted-text)" }}>记录条数</div>
                            <div style={{ fontSize: 16, fontWeight: 600, marginTop: 2 }}>{sel.recordCount}</div>
                          </div>
                          <div style={{ padding: 10, borderRadius: 6, background: "var(--subtle-surface)" }}>
                            <div style={{ fontSize: 11, color: "var(--muted-text)" }}>逻辑体积</div>
                            <div style={{ fontSize: 16, fontWeight: 600, marginTop: 2 }}>{(sel.sizeBytes / 1024).toFixed(1)} KB</div>
                          </div>
                          <div style={{ padding: 10, borderRadius: 6, background: "var(--subtle-surface)" }}>
                            <div style={{ fontSize: 11, color: "var(--muted-text)" }}>快照类型</div>
                            <div style={{ fontSize: 14, fontWeight: 600, marginTop: 2 }}>{sel.reason}</div>
                          </div>
                        </div>
                        <div style={{ padding: 12, borderRadius: 6, background: "var(--subtle-surface)", fontSize: 12.5, lineHeight: 1.6 }}>
                          <div style={{ fontSize: 11.5, fontWeight: 600, color: "var(--secondary-text)", marginBottom: 4 }}>与当前工作区差异预览</div>
                          <div>{versionDiffText || "正在比对快照内容…"}</div>
                        </div>
                        <div style={{ display: "flex", gap: 8 }}>
                          <button
                            className="pill-btn primary"
                            onClick={async () => {
                              await api.restoreVersion(sel.id);
                              setVersions(await api.listVersions());
                              await refreshLibrary();
                              showToast("已安全回滚至所选版本（已自动留存回滚前保护快照）");
                            }}
                          >
                            <RotateCcw size={12.5} /> 恢复此版本
                          </button>
                          <button
                            className="pill-btn subtle"
                            style={{ color: "var(--status-danger)" }}
                            onClick={async () => {
                              await api.deleteVersion(sel.id);
                              const [list, st] = await Promise.all([api.listVersions(), api.getVersionStorage()]);
                              setVersions(list);
                              setVersionStorage(st);
                              setSelectedVersionId(list[0]?.id ?? null);
                            }}
                          >
                            <Trash2 size={12.5} /> 删除版本
                          </button>
                        </div>
                      </div>
                    );
                  })()}
                </div>
              </div>

              {/* Bottom Save Snapshot Bar */}
              <div style={{ padding: "8px 14px", borderTop: "0.5px solid var(--divider)", background: "var(--subtle-surface)", display: "flex", alignItems: "center", gap: 8 }}>
                <input
                  value={versionNoteDraft}
                  onChange={(e) => setVersionNoteDraft(e.target.value)}
                  placeholder="版本说明（可选）…"
                  style={{ flex: 1, height: 28, padding: "0 10px", borderRadius: 6, border: "0.5px solid var(--divider)", background: "var(--card-elevated)", color: "var(--primary-text)", fontSize: 12 }}
                />
                {activeStudies.length > 0 && (
                  <button
                    className="pill-btn primary"
                    style={{ height: 28 }}
                    onClick={async () => {
                      const targetId = (selectedVersionOwnerId !== "all" ? selectedVersionOwnerId : versionStudyId) || activeStudies[0].id;
                      await api.saveVersion(targetId, versionNoteDraft.trim() || "手动留档快照");
                      setVersionNoteDraft("");
                      const [v, s] = await Promise.all([api.listVersions(), api.getVersionStorage()]);
                      setVersions(v);
                      setVersionStorage(s);
                      if (v[0]) setSelectedVersionId(v[0].id);
                      await refreshLibrary();
                      showToast("已保存新版本快照");
                    }}
                  >
                    <Plus size={13} /> 保存当前版本
                  </button>
                )}
              </div>
            </div>
          )}

          {/* SECTION 5: BACKUP & RESTORE (3-Tab Workflow matching LibraryBackupWorkspace.swift!) */}
          {section === "backup" && backupSchedule && (
            <div style={{ maxWidth: 880, display: "flex", flexDirection: "column", gap: 16 }}>
              <div style={{ display: "flex", justifyContent: "center" }}>
                <div className="segmented">
                  {(
                    [
                      ["create", "创建备份"],
                      ["restore", "恢复备份"],
                      ["schedule", "定时计划"],
                    ] as const
                  ).map(([k, lbl]) => (
                    <button key={k} className={backupTab === k ? "active" : ""} style={{ minWidth: 96 }} onClick={() => setBackupTab(k)}>
                      {lbl}
                    </button>
                  ))}
                </div>
              </div>

              {backupTab === "create" && (
                <div style={{ background: "var(--card-bg)", border: "0.5px solid var(--divider)", borderRadius: 10, padding: 18 }}>
                  <div style={{ fontWeight: 600, fontSize: 14, marginBottom: 4 }}>选择 .aexusbackup 备份模式</div>
                  <div style={{ fontSize: 12, color: "var(--secondary-text)", marginBottom: 14 }}>
                    macOS 与 Windows 100% 跨端互通，自动执行全量 SHA-256 校验
                  </div>
                  <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 10, marginBottom: 16 }}>
                    {(
                      [
                        ["full", "完整文库", "包含全部原文、摘录、脑图与历史版本"],
                        ["studyDocuments", "学习集原文 + 笔记", "仅打包已关联学习集的原文与笔记"],
                        ["notesAndHistory", "笔记与历史版本", "轻量化备份，不含大体积原文件"],
                        ["notesOnly", "仅笔记与脑图", "极速快照，仅备份 SQLite 与脑图结构"],
                      ] as const
                    ).map(([m, title, desc]) => (
                      <button
                        key={m}
                        onClick={async () => setBackupSchedule(await api.saveBackupSchedule({ ...backupSchedule, mode: m }))}
                        style={{
                          textAlign: "left",
                          padding: 12,
                          borderRadius: 8,
                          border: backupSchedule.mode === m ? "1.5px solid var(--accent)" : "0.5px solid var(--divider)",
                          background: backupSchedule.mode === m ? "var(--selection-fill)" : "var(--subtle-surface)",
                        }}
                      >
                        <div style={{ fontSize: 13, fontWeight: 600, color: backupSchedule.mode === m ? "var(--accent)" : "var(--primary-text)" }}>{title}</div>
                        <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginTop: 3 }}>{desc}</div>
                      </button>
                    ))}
                  </div>
                  <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
                    <button className="pill-btn subtle" disabled={backupBusy} onClick={handleCustomBackupExport}>
                      <Upload size={13} /> 另存备份包…
                    </button>
                    <button className="pill-btn primary" disabled={backupBusy} onClick={handleBackupNow}>
                      <HardDriveDownload size={13} /> {backupBusy ? "备份中..." : "立即创建备份"}
                    </button>
                  </div>
                </div>
              )}

              {backupTab === "restore" && (
                <div style={{ background: "var(--card-bg)", border: "0.5px solid var(--divider)", borderRadius: 10, padding: 18, display: "flex", flexDirection: "column", gap: 12 }}>
                  <div style={{ fontWeight: 600, fontSize: 14 }}>检查并恢复 .aexusbackup 备份包</div>
                  <div style={{ display: "flex", gap: 8 }}>
                    <button
                      className="pill-btn subtle"
                      onClick={async () => {
                        const bundle = await openDialog({ directory: true, title: "选择 .aexusbackup 备份包" });
                        if (!bundle || typeof bundle !== "string") return;
                        try {
                          const manifest = await api.inspectBackup(bundle);
                          setInspectedBackup({ path: bundle, manifest });
                          showToast(`SHA-256 完整性校验通过（${manifest.entries.length} 个校验项）`);
                        } catch (e) {
                          showToast(`校验失败：${String(e)}`);
                        }
                      }}
                    >
                      <ShieldCheck size={13} /> 检查备份包…
                    </button>
                    <button
                      className="pill-btn primary"
                      disabled={backupBusy}
                      onClick={async () => {
                        const bundle = inspectedBackup?.path ?? (await openDialog({ directory: true, title: "选择 .aexusbackup 备份包" }));
                        if (!bundle || typeof bundle !== "string") return;
                        const dest = await openDialog({ directory: true, title: "选择恢复目标空目录" });
                        if (!dest || typeof dest !== "string") return;
                        try {
                          const restored = await api.restoreBackup(bundle, dest);
                          showToast(`已校验并恢复独立资料库至：${restored}`);
                        } catch (e) {
                          showToast(`恢复失败：${String(e)}`);
                        }
                      }}
                    >
                      <RotateCcw size={13} /> 恢复为独立资料库…
                    </button>
                  </div>
                  {inspectedBackup && (
                    <div style={{ padding: 12, borderRadius: 8, background: "var(--subtle-surface)", fontSize: 12 }}>
                      <div style={{ fontWeight: 600, color: "var(--status-success)", marginBottom: 4 }}>
                        ✓ SHA-256 完整性校验通过 · {inspectedBackup.manifest.entries.length} 个文件
                      </div>
                      <div style={{ color: "var(--secondary-text)" }}>
                        模式：{inspectedBackup.manifest.mode} · 创建于 {new Date(inspectedBackup.manifest.createdAt).toLocaleString()}
                      </div>
                    </div>
                  )}
                </div>
              )}

              {backupTab === "schedule" && (
                <>
                  <div style={{ background: "var(--card-bg)", border: "0.5px solid var(--divider)", borderRadius: 10, padding: 18 }}>
                    <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 12 }}>
                      <span style={{ fontWeight: 600, fontSize: 14 }}>定时自动增量备份计划</span>
                      <button className="pill-btn primary" disabled={backupBusy} onClick={handleBackupNow}>
                        <HardDriveDownload size={13} /> 立即备份
                      </button>
                    </div>
                    <div style={{ display: "flex", alignItems: "center", gap: 12, marginBottom: 10 }}>
                      <span style={{ fontSize: 12, color: "var(--secondary-text)" }}>备份频率：</span>
                      <select
                        value={backupSchedule.frequency}
                        onChange={async (e) => setBackupSchedule(await api.saveBackupSchedule({ ...backupSchedule, frequency: e.target.value as BackupScheduleConfig["frequency"] }))}
                        style={{ height: 30, borderRadius: 6, border: "0.5px solid var(--card-border)", background: "var(--subtle-surface)", color: "var(--primary-text)", padding: "0 8px" }}
                      >
                        <option value="manual">仅手动</option>
                        <option value="hourly">每小时</option>
                        <option value="6h">每 6 小时</option>
                        <option value="12h">每 12 小时</option>
                        <option value="daily">每日</option>
                        <option value="weekly">每周</option>
                      </select>
                    </div>
                    <div style={{ fontSize: 12, color: "var(--muted-text)" }}>
                      本地备份目录：<code>{backupSchedule.folder}</code>
                    </div>
                  </div>
                  <div style={{ background: "var(--card-bg)", border: "0.5px solid var(--divider)", borderRadius: 10, padding: 16 }}>
                    <div style={{ fontWeight: 600, fontSize: 13, marginBottom: 10 }}>计划目录中的备份 ({backupHistory.length})</div>
                    {backupHistory.length === 0 ? (
                      <div style={{ fontSize: 12, color: "var(--muted-text)", padding: 10 }}>暂无本地备份记录</div>
                    ) : (
                      <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
                        {backupHistory.map((item) => (
                          <div key={item.manifest.snapshotId} style={{ display: "flex", alignItems: "center", justifyContent: "space-between", padding: "10px 12px", borderRadius: 8, background: "var(--subtle-surface)" }}>
                            <div>
                              <div style={{ fontSize: 12.5, fontWeight: 600, display: "flex", alignItems: "center", gap: 6 }}>
                                <ShieldCheck size={14} color="var(--status-success)" />
                                {new Date(item.manifest.createdAt).toLocaleString()} · {item.manifest.mode}
                              </div>
                              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginTop: 2 }}>
                                {item.manifest.entries.length} 个校验文件
                              </div>
                            </div>
                            <button
                              className="pill-btn subtle"
                              onClick={async () => {
                                await api.inspectBackup(item.path);
                                showToast("SHA-256 全量完整性校验通过");
                              }}
                            >
                              校验完整性
                            </button>
                          </div>
                        ))}
                      </div>
                    )}
                  </div>
                </>
              )}
            </div>
          )}

          {/* SECTION 6: TRASH (with Trash Action Sub-bar: Restore All + Empty Trash) */}
          {section === "trash" && (
            <div style={{ display: "flex", flexDirection: "column", gap: 12, maxWidth: 820 }}>
              <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", paddingBottom: 8, borderBottom: "0.5px solid var(--divider)" }}>
                <span style={{ fontSize: 12.5, color: "var(--secondary-text)" }}>
                  {trashedDocs.length} 个文档，{trashedStudies.length} 个学习集
                </span>
                {trashTotalCount > 0 && (
                  <div style={{ display: "flex", gap: 8 }}>
                    <button
                      className="pill-btn subtle"
                      onClick={async () => {
                        for (const s of trashedStudies) await api.updateStudySet({ ...s, isTrashed: false });
                        for (const d of trashedDocs) await api.updateDocument({ ...d, isTrashed: false });
                        await refreshLibrary();
                        showToast("已恢复回收站全部项目");
                      }}
                    >
                      全部恢复
                    </button>
                    <button
                      className="pill-btn subtle"
                      style={{ color: "var(--status-danger)" }}
                      onClick={async () => {
                        for (const s of trashedStudies) await api.deleteStudySet(s.id, true);
                        for (const d of trashedDocs) await api.deleteDocument(d.id, true);
                        await refreshLibrary();
                        showToast("已清空回收站");
                      }}
                    >
                      清空回收站
                    </button>
                  </div>
                )}
              </div>
              {trashedDocs.length === 0 && trashedStudies.length === 0 ? (
                <div style={{ padding: 48, textAlign: "center", color: "var(--muted-text)" }}>
                  <div style={{ marginBottom: 12 }}>回收站为空</div>
                  <button className="pill-btn subtle" onClick={() => setRoute({ kind: "library", section: "documents" })}>
                    返回文档库
                  </button>
                </div>
              ) : (
                <>
                  {trashedStudies.map((st) => (
                    <div
                      key={st.id}
                      style={{
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "space-between",
                        background: "var(--card-bg)",
                        border: "0.5px solid var(--divider)",
                        borderRadius: 6,
                        padding: "10px 14px",
                      }}
                    >
                      <div>
                        <div style={{ fontWeight: 500 }}>[学习集] {st.title}</div>
                        <div style={{ fontSize: 11.5, color: "var(--muted-text)" }}>含 {st.documentIDs.length} 份关联文档</div>
                      </div>
                      <div style={{ display: "flex", gap: 8 }}>
                        <button
                          className="pill-btn subtle"
                          onClick={async () => {
                            await api.updateStudySet({ ...st, isTrashed: false });
                            await refreshLibrary();
                            showToast(`已恢复学习集「${st.title}」`);
                          }}
                        >
                          恢复
                        </button>
                        <button
                          className="pill-btn subtle"
                          style={{ color: "var(--status-danger)" }}
                          onClick={async () => {
                            await api.deleteStudySet(st.id, true);
                            await refreshLibrary();
                            showToast(`已彻底删除学习集「${st.title}」`);
                          }}
                        >
                          彻底删除
                        </button>
                      </div>
                    </div>
                  ))}
                  {trashedDocs.map((doc) => (
                    <div
                      key={doc.id}
                      style={{
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "space-between",
                        background: "var(--card-bg)",
                        border: "0.5px solid var(--divider)",
                        borderRadius: 6,
                        padding: "10px 14px",
                      }}
                    >
                      <div>
                        <div style={{ fontWeight: 500 }}>{doc.title}</div>
                        <div style={{ fontSize: 11.5, color: "var(--muted-text)" }}>彻底删除仅清理托管副本，绝不删除磁盘原文件</div>
                      </div>
                      <div style={{ display: "flex", gap: 8 }}>
                        <button
                          className="pill-btn subtle"
                          onClick={async () => {
                            await api.updateDocument({ ...doc, isTrashed: false });
                            await refreshLibrary();
                            showToast(`已恢复「${doc.title}」`);
                          }}
                        >
                          恢复
                        </button>
                        <button
                          className="pill-btn subtle"
                          style={{ color: "var(--status-danger)" }}
                          onClick={async () => {
                            await api.deleteDocument(doc.id, true);
                            await refreshLibrary();
                            showToast(`已彻底清理托管副本「${doc.title}」`);
                          }}
                        >
                          彻底删除
                        </button>
                      </div>
                    </div>
                  ))}
                </>
              )}
            </div>
          )}
        </div>

        {/* Bottom-Centered Floating Batch HUD Capsule (`MainLibraryShellView.swift:969-973`) */}
        {selectMode && section === "documents" && (
          <div
            onClick={(e) => e.stopPropagation()}
            style={{
              position: "fixed",
              bottom: 24,
              left: "55%",
              transform: "translateX(-50%)",
              height: 44,
              padding: "0 14px",
              borderRadius: 22,
              background: "var(--floating-bar-bg)",
              border: "0.5px solid var(--card-border)",
              boxShadow: "var(--shadow-popover)",
              display: "flex",
              alignItems: "center",
              gap: 10,
              zIndex: 600,
            }}
          >
            <span style={{ fontSize: 12.5, fontWeight: 600, color: "var(--primary-text)" }}>
              已选择 {selectedDocIds.size} 项
            </span>
            <button
              style={{ fontSize: 12, color: "var(--accent)" }}
              onClick={() => {
                if (selectedDocIds.size === filteredDocs.length) setSelectedDocIds(new Set());
                else setSelectedDocIds(new Set(filteredDocs.map((d) => d.id)));
              }}
            >
              {selectedDocIds.size === filteredDocs.length ? "取消全选" : "全选"}
            </button>
            <div style={{ width: 0.5, height: 16, background: "var(--divider)" }} />
            <button
              disabled={selectedDocIds.size === 0}
              className="pill-btn primary"
              style={{ height: 28, fontSize: 12 }}
              onClick={handleCreateStudyFromSelected}
            >
              创建学习集
            </button>
            <div style={{ position: "relative" }}>
              <button
                disabled={selectedDocIds.size === 0}
                className="pill-btn subtle"
                style={{ height: 28, fontSize: 12 }}
                onClick={() => setShowBatchMoveMenu((v) => !v)}
              >
                移动到文件夹 ▾
              </button>
              {showBatchMoveMenu && (
                <div
                  style={{
                    position: "absolute",
                    bottom: 36,
                    left: 0,
                    width: 170,
                    background: "var(--card-elevated)",
                    border: "0.5px solid var(--card-border)",
                    borderRadius: 8,
                    boxShadow: "var(--shadow-popover)",
                    padding: 5,
                    zIndex: 700,
                  }}
                >
                  <button
                    onClick={async () => {
                      for (const id of selectedDocIds) {
                        const doc = activeDocs.find((d) => d.id === id);
                        if (doc) await api.updateDocument({ ...doc, folderID: null });
                      }
                      setShowBatchMoveMenu(false);
                      setSelectMode(false);
                      setSelectedDocIds(new Set());
                      await refreshLibrary();
                      showToast("已移至未分类");
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "5px 8px", borderRadius: 5, fontSize: 12 }}
                  >
                    未分类（根目录）
                  </button>
                  {folders.map((f) => (
                    <button
                      key={f.id}
                      onClick={async () => {
                        for (const id of selectedDocIds) {
                          const doc = activeDocs.find((d) => d.id === id);
                          if (doc) await api.updateDocument({ ...doc, folderID: f.id });
                        }
                        setShowBatchMoveMenu(false);
                        setSelectMode(false);
                        setSelectedDocIds(new Set());
                        await refreshLibrary();
                        showToast(`已移至「${f.name}」`);
                      }}
                      style={{ width: "100%", textAlign: "left", padding: "5px 8px", borderRadius: 5, fontSize: 12 }}
                    >
                      {f.name}
                    </button>
                  ))}
                </div>
              )}
            </div>
            <button
              disabled={selectedDocIds.size === 0}
              className="pill-btn subtle"
              style={{ height: 28, fontSize: 12, color: "var(--status-danger)" }}
              onClick={async () => {
                for (const id of selectedDocIds) {
                  await api.deleteDocument(id, false);
                }
                setSelectMode(false);
                setSelectedDocIds(new Set());
                await refreshLibrary();
                showToast("已移入回收站");
              }}
            >
              移入回收站
            </button>
          </div>
        )}
      </main>

      {/* Modal: New Folder */}
      {showNewFolder && (
        <div className="modal-backdrop" onClick={() => setShowNewFolder(false)}>
          <div className="modal-card" style={{ width: 360, padding: 18 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontWeight: 600, fontSize: 14, marginBottom: 12, display: "flex", alignItems: "center", gap: 6 }}>
              <FolderPlus size={16} color="var(--accent)" /> 新建文件夹
            </div>
            <input
              autoFocus
              value={newFolderName}
              onChange={(e) => setNewFolderName(e.target.value)}
              onKeyDown={(e) => e.key === "Enter" && handleCreateFolder()}
              placeholder="输入文件夹名称..."
              style={{
                width: "100%",
                height: 34,
                borderRadius: 7,
                border: "1px solid var(--card-border)",
                background: "var(--subtle-surface)",
                color: "var(--primary-text)",
                padding: "0 10px",
                marginBottom: 14,
              }}
            />
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
              <button className="pill-btn subtle" onClick={() => setShowNewFolder(false)}>取消</button>
              <button className="pill-btn primary" onClick={handleCreateFolder}>创建</button>
            </div>
          </div>
        </div>
      )}

      {/* Modal: New Study Set */}
      {showNewStudy && (
        <div className="modal-backdrop" onClick={() => setShowNewStudy(false)}>
          <div className="modal-card" style={{ width: 440, padding: 18 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontWeight: 600, fontSize: 14, marginBottom: 12 }}>新建分屏学习集</div>
            <input
              autoFocus
              value={newStudyTitle}
              onChange={(e) => setNewStudyTitle(e.target.value)}
              placeholder="学习集名称（例如：Transformer 论文精读）"
              style={{
                width: "100%",
                height: 34,
                borderRadius: 7,
                border: "1px solid var(--card-border)",
                background: "var(--subtle-surface)",
                color: "var(--primary-text)",
                padding: "0 10px",
                marginBottom: 12,
              }}
            />
            <div style={{ fontSize: 12, color: "var(--secondary-text)", marginBottom: 6 }}>勾选关联文档：</div>
            <div style={{ maxHeight: 180, overflowY: "auto", border: "1px solid var(--divider)", borderRadius: 7, padding: 8, marginBottom: 14 }}>
              {activeDocs.map((d) => (
                <label key={d.id} style={{ display: "flex", alignItems: "center", gap: 8, padding: "4px 2px", fontSize: 12.5, cursor: "pointer" }}>
                  <input
                    type="checkbox"
                    checked={newStudyDocIds.includes(d.id)}
                    onChange={(e) => {
                      setNewStudyDocIds((prev) =>
                        e.target.checked ? [...prev, d.id] : prev.filter((id) => id !== d.id)
                      );
                    }}
                  />
                  <span>{d.title}</span>
                </label>
              ))}
            </div>
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
              <button className="pill-btn subtle" onClick={() => setShowNewStudy(false)}>取消</button>
              <button className="pill-btn primary" onClick={handleCreateStudy}>创建并打开</button>
            </div>
          </div>
        </div>
      )}

      {/* Modal: New Blank Notebook */}
      {showNewNotebook && (
        <div className="modal-backdrop" onClick={() => setShowNewNotebook(false)}>
          <div className="modal-card" style={{ width: 400, padding: 18 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontWeight: 600, fontSize: 14, marginBottom: 12 }}>新建向量 PDF 笔记本</div>
            <input
              value={nbTitle}
              onChange={(e) => setNbTitle(e.target.value)}
              placeholder="笔记本名称"
              style={{
                width: "100%",
                height: 34,
                borderRadius: 7,
                border: "1px solid var(--card-border)",
                background: "var(--subtle-surface)",
                color: "var(--primary-text)",
                padding: "0 10px",
                marginBottom: 12,
              }}
            />
            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 10, marginBottom: 14 }}>
              <label style={{ fontSize: 12 }}>
                <div style={{ color: "var(--secondary-text)", marginBottom: 4 }}>纸张样式</div>
                <select
                  value={nbPaper}
                  onChange={(e) => setNbPaper(e.target.value)}
                  style={{ width: "100%", height: 32, borderRadius: 6, border: "1px solid var(--card-border)", background: "var(--subtle-surface)", color: "var(--primary-text)", padding: "0 8px" }}
                >
                  <option value="blank">纯白空白</option>
                  <option value="ruled">横线稿纸</option>
                  <option value="grid">方格坐标</option>
                  <option value="dotted">点阵手账</option>
                </select>
              </label>
              <label style={{ fontSize: 12 }}>
                <div style={{ color: "var(--secondary-text)", marginBottom: 4 }}>页数 (1-500)</div>
                <input
                  type="number"
                  min={1}
                  max={500}
                  value={nbPages}
                  onChange={(e) => setNbPages(Math.max(1, Math.min(500, Number(e.target.value) || 1)))}
                  style={{ width: "100%", height: 32, borderRadius: 6, border: "1px solid var(--card-border)", background: "var(--subtle-surface)", color: "var(--primary-text)", padding: "0 8px" }}
                />
              </label>
            </div>
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
              <button className="pill-btn subtle" onClick={() => setShowNewNotebook(false)}>取消</button>
              <button className="pill-btn primary" onClick={handleCreateNotebook}>生成并打开</button>
            </div>
          </div>
        </div>
      )}
      {/* Modal: Rename Folder, Document or StudySet */}
      {renameTarget && (
        <div className="modal-backdrop" onClick={() => setRenameTarget(null)}>
          <div className="modal-card" style={{ width: 360, padding: 18 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontWeight: 600, fontSize: 14, marginBottom: 12 }}>
              重命名{renameTarget.kind === "folder" ? "文件夹" : renameTarget.kind === "study" ? "学习集" : "文档"}
            </div>
            <input
              autoFocus
              value={renameTarget.name}
              onChange={(e) => setRenameTarget({ ...renameTarget, name: e.target.value })}
              onKeyDown={async (e) => {
                if (e.key === "Enter" && renameTarget.name.trim()) {
                  if (renameTarget.kind === "folder") {
                    await api.renameFolder(renameTarget.id, renameTarget.name.trim());
                  } else if (renameTarget.kind === "study") {
                    const st = studySets.find((s) => s.id === renameTarget.id);
                    if (st) await api.updateStudySet({ ...st, title: renameTarget.name.trim() });
                  } else {
                    const target = documents.find((d) => d.id === renameTarget.id);
                    if (target) await api.updateDocument({ ...target, title: renameTarget.name.trim() });
                  }
                  setRenameTarget(null);
                  await refreshLibrary();
                  showToast("已更新名称");
                }
              }}
              style={{
                width: "100%",
                height: 34,
                borderRadius: 6,
                border: "1px solid var(--card-border)",
                background: "var(--subtle-surface)",
                color: "var(--primary-text)",
                padding: "0 10px",
                marginBottom: 14,
              }}
            />
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
              <button className="pill-btn subtle" onClick={() => setRenameTarget(null)}>取消</button>
              <button
                className="pill-btn primary"
                onClick={async () => {
                  if (!renameTarget.name.trim()) return;
                  if (renameTarget.kind === "folder") {
                    await api.renameFolder(renameTarget.id, renameTarget.name.trim());
                  } else if (renameTarget.kind === "study") {
                    const st = studySets.find((s) => s.id === renameTarget.id);
                    if (st) await api.updateStudySet({ ...st, title: renameTarget.name.trim() });
                  } else {
                    const target = documents.find((d) => d.id === renameTarget.id);
                    if (target) await api.updateDocument({ ...target, title: renameTarget.name.trim() });
                  }
                  setRenameTarget(null);
                  await refreshLibrary();
                  showToast("已更新名称");
                }}
              >
                确定
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Modal: Document Tag Editor */}
      {tagEditorDoc && (
        <div className="modal-backdrop" onClick={() => setTagEditorDoc(null)}>
          <div className="modal-card" style={{ width: 380, padding: 18 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontWeight: 600, fontSize: 14, marginBottom: 8 }}>设置标签 · {tagEditorDoc.title}</div>
            <input
              autoFocus
              value={tagEditorDraft}
              onChange={(e) => setTagEditorDraft(e.target.value)}
              placeholder="输入标签，用逗号或空格分隔（例如：FSRS, 论文）"
              style={{
                width: "100%",
                height: 34,
                borderRadius: 6,
                border: "1px solid var(--card-border)",
                background: "var(--subtle-surface)",
                color: "var(--primary-text)",
                padding: "0 10px",
                marginBottom: 14,
              }}
            />
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
              <button className="pill-btn subtle" onClick={() => setTagEditorDoc(null)}>取消</button>
              <button
                className="pill-btn primary"
                onClick={async () => {
                  const tags = tagEditorDraft
                    .split(/[,，\s]+/)
                    .map((s) => s.replace(/^#/, "").trim())
                    .filter(Boolean);
                  await api.updateDocument({ ...tagEditorDoc, tags });
                  setTagEditorDoc(null);
                  await refreshLibrary();
                  showToast("已更新文档标签");
                }}
              >
                保存
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

const SidebarSectionLabel: React.FC<{ label: string; style?: React.CSSProperties }> = ({ label, style }) => (
  <div
    style={{
      fontSize: 15,
      fontWeight: 400,
      height: 30,
      display: "flex",
      alignItems: "center",
      color: "var(--muted-text)",
      opacity: 0.62,
      padding: "0 22px",
      ...style,
    }}
  >
    {label}
  </div>
);

const SidebarItem: React.FC<{
  icon: React.ReactNode;
  label: string;
  badge?: number;
  active?: boolean;
  indent?: number;
  subRow?: boolean;
  tagRow?: boolean;
  onClick: () => void;
}> = ({ icon, label, badge, active, indent, subRow, tagRow, onClick }) => (
  <button
    onClick={onClick}
    style={{
      width: "100%",
      height: tagRow ? 32 : 40,
      display: "flex",
      alignItems: "center",
      justifyContent: "space-between",
      paddingLeft: indent ?? 20,
      paddingRight: 20,
      borderRadius: 0,
      background: active ? "var(--sidebar-selection)" : "transparent",
      color: active ? "var(--accent)" : "var(--primary-text)",
      fontWeight: active ? 500 : 400,
      fontSize: tagRow ? 12.5 : subRow ? 14 : 15,
      transition: "background 100ms",
    }}
    onMouseEnter={(e) => {
      if (!active) e.currentTarget.style.background = "var(--hover-fill)";
    }}
    onMouseLeave={(e) => {
      if (!active) e.currentTarget.style.background = "transparent";
    }}
  >
    <span style={{ display: "flex", alignItems: "center", gap: 10, minWidth: 0 }}>
      <span style={{ color: active ? "var(--accent)" : "var(--secondary-text)", display: "flex", width: 18, justifyContent: "center" }}>
        {icon}
      </span>
      <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{label}</span>
    </span>
    {badge !== undefined && (
      <span style={{ fontSize: 11, fontWeight: 500, color: "var(--muted-text)", fontVariantNumeric: "tabular-nums" }}>
        {badge}
      </span>
    )}
  </button>
);

const DocumentCard: React.FC<{
  doc: AexusDocument;
  coverUrl?: string;
  mdPreview?: { title: string; body: string };
  folderName?: string;
  selectMode: boolean;
  selected: boolean;
  menuOpen: boolean;
  onToggleMenu: () => void;
  onToggleSelect: () => void;
  onOpen: () => void;
  onOpenNewStudy: () => void;
  onRename: () => void;
  onDelete: () => void;
}> = ({
  doc,
  coverUrl,
  mdPreview,
  folderName,
  selectMode,
  selected,
  menuOpen,
  onToggleMenu,
  onToggleSelect,
  onOpen,
  onOpenNewStudy,
  onRename,
  onDelete,
}) => {
  const badgeColor =
    doc.format === "pdf"
      ? "#D94842"
      : doc.format === "epub"
        ? "#9C78C8"
        : doc.format === "markdown"
          ? "#458FF4"
          : doc.format === "media"
            ? "#E6833A"
            : "#299657";
  const badgeLabel = doc.format === "markdown" ? "MD" : doc.format.toUpperCase();

  return (
    <div
      onClick={(e) => {
        if (selectMode || e.metaKey || e.ctrlKey) {
          onToggleSelect();
        } else {
          onOpen();
        }
      }}
      onContextMenu={(e) => {
        e.preventDefault();
        onToggleMenu();
      }}
      style={{
        width: 160,
        height: 200,
        background: "var(--card-bg)",
        border: selected ? "1.75px solid var(--accent)" : "0.5px solid var(--card-border)",
        borderRadius: 2,
        cursor: "pointer",
        boxShadow: "var(--shadow-card)",
        display: "flex",
        flexDirection: "column",
        position: "relative",
        transition: "border-color 120ms ease",
      }}
    >
      {/* Top 140px Stage (LibraryCardTokens: 92x120 portrait page centered with 10px top pad + overlay badges) */}
      <div
        style={{
          height: 140,
          position: "relative",
          display: "flex",
          alignItems: "flex-start",
          justifyContent: "center",
          paddingTop: 10,
        }}
      >
        {/* Top overlay bar: selection circle in batch mode OR format badge left, page count right */}
        <div
          style={{
            position: "absolute",
            top: 8,
            left: 6,
            right: 6,
            display: "flex",
            justifyContent: "space-between",
            alignItems: "center",
            pointerEvents: "none",
          }}
        >
          {selectMode || selected ? (
            <span
              style={{
                width: 18,
                height: 18,
                borderRadius: "50%",
                background: selected ? "var(--accent)" : "rgba(255,255,255,0.88)",
                border: selected ? "none" : "1.2px solid var(--divider)",
                display: "inline-flex",
                alignItems: "center",
                justifyContent: "center",
              }}
            >
              {selected && <Check size={11} color="#FFFFFF" strokeWidth={2.6} />}
            </span>
          ) : (
            <span style={{ fontSize: 9, fontWeight: 600, color: badgeColor, letterSpacing: "0.02em" }}>
              {badgeLabel}
            </span>
          )}
          {doc.pageCount > 0 && doc.format !== "image" && (
            <span style={{ fontSize: 10, fontWeight: 600, color: "var(--muted-text)", fontVariantNumeric: "tabular-nums" }}>
              {doc.pageCount}
            </span>
          )}
        </div>

        {/* 92 x 120px Portrait A4 Miniature Page (exact LibraryCardTokens.documentCoverWidth x Height) */}
        <div
          style={{
            width: 92,
            height: 120,
            borderRadius: 1,
            background: "#FFFFFF",
            border: "0.5px solid rgba(0, 0, 0, 0.14)",
            boxShadow: "0 1px 3px rgba(0, 0, 0, 0.08)",
            overflow: "hidden",
            display: "flex",
            flexDirection: "column",
            position: "relative",
          }}
        >
          {coverUrl ? (
            <img
              src={coverUrl}
              alt={doc.title}
              style={{ width: "100%", height: "100%", objectFit: "cover", objectPosition: "top" }}
            />
          ) : doc.format === "markdown" ? (
            <div
              style={{
                width: "100%",
                height: "100%",
                padding: "9px 8px 6px",
                background: "#FFFFFF",
                color: "#1C1D20",
                display: "flex",
                flexDirection: "column",
                overflow: "hidden",
                textAlign: "left",
              }}
            >
              <div
                style={{
                  fontSize: 6.2,
                  fontWeight: 700,
                  lineHeight: 1.35,
                  color: "#1C1D20",
                  marginBottom: 4,
                  overflow: "hidden",
                  display: "-webkit-box",
                  WebkitLineClamp: 2,
                  WebkitBoxOrient: "vertical",
                }}
              >
                {mdPreview?.title || doc.title}
              </div>
              <div style={{ height: 0.5, background: "#E4E4E4", marginBottom: 4, flexShrink: 0 }} />
              <div
                style={{
                  fontSize: 4.7,
                  lineHeight: 1.5,
                  color: "#606367",
                  overflow: "hidden",
                  flex: 1,
                  wordBreak: "break-word",
                }}
              >
                {mdPreview?.body || "正在加载正文微缩预览..."}
              </div>
              <div style={{ fontSize: 4.5, color: "#747378", opacity: 0.65, textAlign: "center", marginTop: 2 }}>
                1
              </div>
            </div>
          ) : (
            <div style={{ width: "100%", height: "100%", display: "flex", background: "#F7F8FA" }}>
              <div style={{ width: 14, background: "#DCE3EE", height: "100%" }} />
              <div style={{ flex: 1, padding: "10px 6px", display: "flex", flexDirection: "column", gap: 4 }}>
                <div style={{ fontSize: 6.2, fontWeight: 700, color: "#1C1D20", lineHeight: 1.3 }}>
                  {doc.title}
                </div>
                <div style={{ height: 1.5, width: 18, background: badgeColor }} />
              </div>
              <div style={{ width: 5, background: badgeColor, height: "100%", opacity: 0.85 }} />
            </div>
          )}
        </div>
      </div>

      {/* Title (38px height, centered, 13px regular matching LibraryDocumentGridCard) */}
      <div
        style={{
          height: 38,
          padding: "0 9px",
          fontSize: 13,
          fontWeight: 400,
          lineHeight: 1.32,
          textAlign: "center",
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
          color: "var(--primary-text)",
        }}
      >
        <span style={{ overflow: "hidden", textOverflow: "ellipsis", display: "-webkit-box", WebkitLineClamp: 2, WebkitBoxOrient: "vertical" }}>
          {doc.title}
        </span>
      </div>

      {/* Footer (22px height, category left + ellipsis popover menu right) */}
      <div
        style={{
          height: 22,
          paddingLeft: 8,
          paddingRight: 4,
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          fontSize: 10,
          color: "var(--secondary-text)",
          position: "relative",
        }}
      >
        <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
          {folderName ?? doc.tags[0] ?? "资料库"}
        </span>
        <button
          className="icon-btn"
          style={{ width: 24, height: 20 }}
          title="文档操作"
          onClick={(e) => {
            e.stopPropagation();
            onToggleMenu();
          }}
        >
          <MoreHorizontal size={14} />
        </button>

        {menuOpen && (
          <div
            onClick={(e) => e.stopPropagation()}
            style={{
              position: "absolute",
              bottom: 24,
              right: 4,
              width: 168,
              background: "var(--card-elevated)",
              border: "0.5px solid var(--card-border)",
              borderRadius: 8,
              boxShadow: "var(--shadow-popover)",
              padding: 5,
              zIndex: 500,
            }}
          >
            <button
              onClick={() => {
                onToggleMenu();
                onOpen();
              }}
              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
            >
              打开阅读
            </button>
            <button
              onClick={onOpenNewStudy}
              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
            >
              在新学习集中打开…
            </button>
            <button
              onClick={onRename}
              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12 }}
            >
              重命名…
            </button>
            <div style={{ height: 0.5, background: "var(--divider)", margin: "4px 2px" }} />
            <button
              onClick={onDelete}
              style={{ width: "100%", textAlign: "left", padding: "6px 8px", borderRadius: 5, fontSize: 12, color: "var(--status-danger)" }}
            >
              移入回收站
            </button>
          </div>
        )}
      </div>
    </div>
  );
};
