import React, { useEffect, useMemo, useState } from "react";
import {
  BookOpen,
  ChevronDown,
  Clock,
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
  Plus,
  RefreshCw,
  RotateCcw,
  Search,
  ShieldCheck,
  Sparkles,
  Trash2,
  Upload,
} from "lucide-react";
import { open as openDialog, save as saveDialog } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type {
  AexusDocument,
  BackupManifest,
  BackupScheduleConfig,
  NotebookVersionInfo,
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
  } = useAexusStore();

  const section = route.kind === "library" ? route.section : "documents";
  const [sidebarOpen, setSidebarOpen] = useState(true);
  const [showThemeMenu, setShowThemeMenu] = useState(false);
  const [searchText, setSearchText] = useState("");
  const [formatFilter, setFormatFilter] = useState<string>("all");
  const [selectMode, setSelectMode] = useState(false);
  const [selectedDocIds, setSelectedDocIds] = useState<Set<string>>(new Set());
  const [coverDataUrls, setCoverDataUrls] = useState<Record<string, string>>({});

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

  // Load real cover PNG previews lazily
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
        })
        .catch(() => {});
    } else if (section === "backup") {
      Promise.all([api.getBackupSchedule(), api.listBackups()])
        .then(([cfg, hist]) => {
          setBackupSchedule(cfg);
          setBackupHistory(hist);
        })
        .catch(() => {});
    }
  }, [section]);

  const filteredDocs = useMemo(() => {
    return activeDocs.filter((d) => {
      if (activeFolderId && d.folderID !== activeFolderId) return false;
      if (activeTag && !d.tags.includes(activeTag)) return false;
      if (formatFilter !== "all" && d.format !== formatFilter) return false;
      if (searchText.trim()) {
        const q = searchText.trim().toLowerCase();
        if (!d.title.toLowerCase().includes(q) && !d.tags.some((t) => t.toLowerCase().includes(q))) {
          return false;
        }
      }
      return true;
    });
  }, [activeDocs, activeFolderId, activeTag, formatFilter, searchText]);

  const folderNameMap = useMemo(() => {
    const m: Record<string, string> = {};
    folders.forEach((f) => (m[f.id] = f.name));
    return m;
  }, [folders]);

  const sortedTags = useMemo(() => {
    const entries = Object.entries(stats?.tagCounts ?? {});
    return entries.sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
  }, [stats]);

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

  return (
    <div style={{ display: "flex", width: "100%", height: "100%", background: "var(--shelf-bg)" }} onClick={() => showThemeMenu && setShowThemeMenu(false)}>
      {showThemeMenu && <ThemePopover onClose={() => setShowThemeMenu(false)} />}

      {/* Left Sidebar (256px, exact match with library-home.png) */}
      {sidebarOpen && (
        <aside
          style={{
            width: 256,
            flexShrink: 0,
            background: "var(--sidebar-bg)",
            borderRight: "1px solid var(--divider)",
            display: "flex",
            flexDirection: "column",
            height: "100%",
          }}
        >
          {/* Top macOS traffic-light clearance + sidebar controls */}
          <div
            data-tauri-drag-region
            style={{
              height: isMac ? 42 : 38,
              paddingTop: isMac ? 10 : 0,
              paddingLeft: isMac ? 76 : 12,
              paddingRight: 12,
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              flexShrink: 0,
            }}
          >
            <button
              className="icon-btn"
              title="收起侧栏"
              onClick={() => setSidebarOpen(false)}
            >
              <PanelLeft size={16} />
            </button>
            <button
              className="icon-btn"
              title="护眼主题与设置"
              onClick={(e) => {
                e.stopPropagation();
                setShowThemeMenu((v) => !v);
              }}
            >
              <Menu size={16} />
            </button>
          </div>

          {/* Scrollable navigation sections */}
          <div style={{ flex: 1, overflowY: "auto", padding: "6px 10px 16px" }}>
            <SidebarSectionLabel label="学习集" />
            <SidebarItem
              icon={<Network size={15} />}
              label="学习集库"
              badge={activeStudies.length}
              active={section === "studySets"}
              onClick={() => {
                setActiveFolderId(null);
                setActiveTag(null);
                setRoute({ kind: "library", section: "studySets" });
              }}
            />

            <div style={{ marginTop: 6, marginBottom: 10 }}>
              <div style={{ fontSize: 11, color: "var(--muted-text)", padding: "4px 10px", display: "flex", alignItems: "center", gap: 4 }}>
                <ChevronDown size={11} /> 最近
              </div>
              {activeStudies.slice(0, 4).map((st) => (
                <button
                  key={st.id}
                  onClick={() => setRoute({ kind: "study", studySetId: st.id })}
                  style={{
                    width: "100%",
                    display: "flex",
                    alignItems: "center",
                    gap: 8,
                    padding: "6px 12px",
                    borderRadius: 7,
                    fontSize: 12.5,
                    color: "var(--primary-text)",
                    textAlign: "left",
                  }}
                  onMouseEnter={(e) => (e.currentTarget.style.background = "var(--hover-fill)")}
                  onMouseLeave={(e) => (e.currentTarget.style.background = "transparent")}
                >
                  <BookOpen size={13} color="var(--secondary-text)" style={{ flexShrink: 0 }} />
                  <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                    {st.title}
                  </span>
                </button>
              ))}
            </div>

            <SidebarSectionLabel label="文档" />
            <SidebarItem
              icon={<BookOpen size={15} />}
              label="分类"
              badge={activeDocs.length}
              active={section === "documents" && !activeFolderId && !activeTag}
              onClick={() => {
                setActiveFolderId(null);
                setActiveTag(null);
                setRoute({ kind: "library", section: "documents" });
              }}
            />

            <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", padding: "8px 10px 4px" }}>
              <span style={{ fontSize: 11.5, color: "var(--secondary-text)", fontWeight: 500, display: "flex", alignItems: "center", gap: 4 }}>
                <ChevronDown size={11} /> 文件夹
              </span>
              <button
                className="icon-btn"
                style={{ width: 22, height: 22 }}
                title="新建文件夹"
                onClick={() => setShowNewFolder(true)}
              >
                <Plus size={13} />
              </button>
            </div>
            {folders.map((f) => (
              <SidebarItem
                key={f.id}
                icon={<Folder size={14} />}
                label={f.name}
                active={section === "documents" && activeFolderId === f.id}
                onClick={() => {
                  setActiveFolderId(f.id);
                  setRoute({ kind: "library", section: "documents" });
                }}
              />
            ))}

            <SidebarSectionLabel label="复习" style={{ marginTop: 12 }} />
            <SidebarItem
              icon={<Layers size={15} />}
              label="复习卡片组"
              badge={stats?.dueFlashcardCount}
              active={section === "review"}
              onClick={() => setRoute({ kind: "library", section: "review" })}
            />

            <div style={{ height: 1, background: "var(--divider)", margin: "10px 8px" }} />

            <SidebarItem
              icon={<History size={15} />}
              label="版本库"
              badge={stats?.versionCount}
              active={section === "versions"}
              onClick={() => setRoute({ kind: "library", section: "versions" })}
            />
            <SidebarItem
              icon={<HardDriveDownload size={15} />}
              label="备份与恢复"
              active={section === "backup"}
              onClick={() => setRoute({ kind: "library", section: "backup" })}
            />
            <SidebarItem
              icon={<Trash2 size={15} />}
              label="回收站"
              badge={trashedDocs.length > 0 ? trashedDocs.length : undefined}
              active={section === "trash"}
              onClick={() => setRoute({ kind: "library", section: "trash" })}
            />

            {/* Tags section */}
            <div style={{ marginTop: 14 }}>
              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", padding: "4px 10px" }}>
                <span style={{ fontSize: 11.5, color: "var(--muted-text)", fontWeight: 500 }}>标签</span>
              </div>
              {sortedTags.map(([tag, count]) => (
                <SidebarItem
                  key={tag}
                  icon={<Hash size={13} />}
                  label={tag}
                  badge={count}
                  active={section === "documents" && activeTag === tag}
                  onClick={() => {
                    setActiveTag(tag);
                    setRoute({ kind: "library", section: "documents" });
                  }}
                />
              ))}
            </div>
          </div>
        </aside>
      )}

      {/* Main Content Stage */}
      <main style={{ flex: 1, display: "flex", flexDirection: "column", minWidth: 0, height: "100%" }}>
        {/* Row 1: Window Header */}
        <header
          data-tauri-drag-region
          style={{
            height: 44,
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            padding: "0 20px",
            flexShrink: 0,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 6, width: 120 }}>
            {!sidebarOpen && (
              <>
                <button className="icon-btn" onClick={() => setSidebarOpen(true)} title="展开侧栏">
                  <PanelLeft size={16} />
                </button>
                <button
                  className="icon-btn"
                  onClick={(e) => {
                    e.stopPropagation();
                    setShowThemeMenu((v) => !v);
                  }}
                  title="护眼主题"
                >
                  <Menu size={16} />
                </button>
              </>
            )}
          </div>
          <div style={{ fontSize: 15, fontWeight: 600, letterSpacing: "0.01em" }}>{sectionTitle}</div>
          <div style={{ display: "flex", alignItems: "center", gap: 6, width: 120, justifyContent: "flex-end" }}>
            <button className="icon-btn" title="全局闪搜 (⌘K / Ctrl+K)" onClick={() => setShowOmniSearch(true)}>
              <Search size={15} />
            </button>
            <button className="icon-btn" title="快捷键指南 (⌘/ / Ctrl+/)" onClick={() => setShowShortcuts(true)}>
              <HelpCircle size={15} />
            </button>
          </div>
        </header>

        {/* Row 2: Action & Filter Bar (only for documents / studySets) */}
        {(section === "documents" || section === "studySets") && (
          <div
            style={{
              height: 44,
              padding: "0 28px",
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              gap: 12,
              flexShrink: 0,
            }}
          >
            <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
              {section === "documents" && (
                <button
                  className="pill-btn subtle"
                  onClick={() => {
                    setSelectMode((v) => !v);
                    setSelectedDocIds(new Set());
                  }}
                >
                  {selectMode ? "取消选择" : "选择"}
                </button>
              )}
              {selectMode && selectedDocIds.size > 0 && (
                <button className="pill-btn primary" onClick={handleCreateStudyFromSelected}>
                  <Network size={13} /> 用所选建学习集 ({selectedDocIds.size})
                </button>
              )}
              {showInlineSearch || searchText ? (
                <div
                  style={{
                    display: "flex",
                    alignItems: "center",
                    gap: 6,
                    background: "var(--card-bg)",
                    border: "1px solid var(--divider)",
                    borderRadius: 7,
                    padding: "0 10px",
                    height: 28,
                    width: 200,
                  }}
                >
                  <Search size={13} color="var(--muted-text)" />
                  <input
                    autoFocus
                    value={searchText}
                    onChange={(e) => setSearchText(e.target.value)}
                    onBlur={() => {
                      if (!searchText) setShowInlineSearch(false);
                    }}
                    placeholder="筛选标题或标签..."
                    style={{
                      border: "none",
                      background: "transparent",
                      outline: "none",
                      fontSize: 12,
                      color: "var(--primary-text)",
                      width: "100%",
                    }}
                  />
                </div>
              ) : (
                <button
                  className="icon-btn"
                  title="筛选文档或标签"
                  onClick={() => setShowInlineSearch(true)}
                >
                  <Search size={15} />
                </button>
              )}
            </div>

            {section === "documents" && (
              <select
                value={formatFilter}
                onChange={(e) => setFormatFilter(e.target.value)}
                style={{
                  background: "transparent",
                  border: "none",
                  color: "var(--primary-text)",
                  fontSize: 12.5,
                  fontWeight: 500,
                  cursor: "pointer",
                }}
              >
                <option value="all">全部</option>
                <option value="pdf">PDF</option>
                <option value="epub">EPUB</option>
                <option value="markdown">Markdown / Office</option>
                <option value="image">图片</option>
                <option value="media">音视频</option>
              </select>
            )}

            <div style={{ display: "flex", alignItems: "center", gap: 6, position: "relative" }}>
              <button
                className="icon-btn"
                title="新建学习集 / 空白笔记本"
                onClick={(e) => {
                  e.stopPropagation();
                  setShowCreateMenu((v) => !v);
                }}
              >
                <MoreHorizontal size={15} />
              </button>
              <button
                className="pill-btn primary"
                style={{ height: 30, padding: "0 16px", borderRadius: 8, fontWeight: 600 }}
                onClick={handleImportFile}
              >
                <Plus size={14} /> 导入
              </button>

              {showCreateMenu && (
                <div
                  onClick={(e) => e.stopPropagation()}
                  style={{
                    position: "absolute",
                    top: 36,
                    right: 0,
                    width: 190,
                    background: "var(--card-elevated)",
                    border: "1px solid var(--card-border)",
                    borderRadius: 10,
                    boxShadow: "var(--shadow-popover)",
                    padding: 6,
                    zIndex: 600,
                  }}
                >
                  <button
                    onClick={() => {
                      setShowCreateMenu(false);
                      setNewStudyTitle("");
                      setNewStudyDocIds(activeDocs.slice(0, 1).map((d) => d.id));
                      setShowNewStudy(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12, display: "flex", alignItems: "center", gap: 7 }}
                  >
                    <Network size={13} color="var(--accent)" /> 新建分屏学习集
                  </button>
                  <button
                    onClick={() => {
                      setShowCreateMenu(false);
                      setShowNewNotebook(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12, display: "flex", alignItems: "center", gap: 7 }}
                  >
                    <Sparkles size={13} color="var(--accent)" /> 新建空白笔记本
                  </button>
                  <button
                    onClick={() => {
                      setShowCreateMenu(false);
                      setShowNewFolder(true);
                    }}
                    style={{ width: "100%", textAlign: "left", padding: "7px 10px", borderRadius: 6, fontSize: 12, display: "flex", alignItems: "center", gap: 7 }}
                  >
                    <FolderPlus size={13} color="var(--accent)" /> 新建分类文件夹
                  </button>
                </div>
              )}
            </div>
          </div>
        )}

        {/* Main Scrollable Area */}
        <div style={{ flex: 1, overflowY: "auto", padding: "12px 28px 36px" }}>
          {/* SECTION 1: DOCUMENTS */}
          {section === "documents" && (
            <>
              {!activeFolderId && !activeTag && folders.length > 0 && (
                <section style={{ marginBottom: 24 }}>
                  <div style={{ fontSize: 12, color: "var(--secondary-text)", marginBottom: 12, fontWeight: 500 }}>
                    文件夹 · {folders.length}
                  </div>
                  <div style={{ display: "flex", flexWrap: "wrap", gap: 18 }}>
                    {folders.map((folder) => (
                      <div
                        key={folder.id}
                        onClick={() => setActiveFolderId(folder.id)}
                        style={{
                          width: 162,
                          background: "var(--card-bg)",
                          border: "1px solid var(--divider)",
                          borderRadius: 8,
                          padding: "18px 14px 12px",
                          cursor: "pointer",
                          boxShadow: "var(--shadow-card)",
                          display: "flex",
                          flexDirection: "column",
                          alignItems: "center",
                          transition: "transform 120ms ease, box-shadow 120ms ease",
                        }}
                        onMouseEnter={(e) => (e.currentTarget.style.transform = "translateY(-1px)")}
                        onMouseLeave={(e) => (e.currentTarget.style.transform = "none")}
                      >
                        {/* Layered blue-gray folder with peeking white pages (exact match with library-home.png) */}
                        <svg width="82" height="72" viewBox="0 0 82 72" style={{ marginBottom: 12 }}>
                          <rect x="11" y="4" width="60" height="34" rx="2.5" fill="var(--folder-back)" opacity="0.82" />
                          <rect x="15" y="10" width="52" height="24" rx="1.5" fill="#FFFFFF" opacity="0.96" />
                          <path
                            d="M6 19H28L33 24H76L73 64C72.8 66.2 71 68 68.8 68H13.2C11 68 9.2 66.2 9 64L6 19Z"
                            fill="var(--folder-front-top)"
                          />
                          <path
                            d="M7 24H75L73 64C72.8 66.2 71 68 68.8 68H13.2C11 68 9.2 66.2 9 64L7 24Z"
                            fill="var(--folder-front-bottom)"
                            opacity="0.35"
                          />
                        </svg>
                        <div style={{ fontSize: 12.5, fontWeight: 500, textAlign: "center", marginBottom: 8 }}>
                          {folder.name}
                        </div>
                        <div style={{ width: "100%", display: "flex", justifyContent: "flex-end" }}>
                          <button
                            className="icon-btn"
                            style={{ width: 22, height: 22 }}
                            title="删除文件夹"
                            onClick={async (e) => {
                              e.stopPropagation();
                              await api.deleteFolder(folder.id);
                              await refreshLibrary();
                              showToast(`已删除文件夹「${folder.name}」`);
                            }}
                          >
                            <MoreHorizontal size={13} />
                          </button>
                        </div>
                      </div>
                    ))}
                  </div>
                </section>
              )}

              <section>
                <div style={{ fontSize: 12, color: "var(--secondary-text)", marginBottom: 12, fontWeight: 500 }}>
                  全部 · {filteredDocs.length} 个文档
                </div>
                <div style={{ display: "flex", flexWrap: "wrap", gap: 18 }}>
                  {filteredDocs.map((doc) => (
                    <DocumentCard
                      key={doc.id}
                      doc={doc}
                      coverUrl={coverDataUrls[doc.id]}
                      folderName={doc.folderID ? folderNameMap[doc.folderID] : undefined}
                      selectMode={selectMode}
                      selected={selectedDocIds.has(doc.id)}
                      onToggleSelect={() => {
                        setSelectedDocIds((prev) => {
                          const next = new Set(prev);
                          if (next.has(doc.id)) next.delete(doc.id);
                          else next.add(doc.id);
                          return next;
                        });
                      }}
                      onOpen={() => setRoute({ kind: "document", documentId: doc.id })}
                      onDelete={async () => {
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
              </section>
            </>
          )}

          {/* SECTION 2: STUDY SETS */}
          {section === "studySets" && (
            <div style={{ display: "flex", flexWrap: "wrap", gap: 20 }}>
              {activeStudies.map((study) => (
                <div
                  key={study.id}
                  onClick={() => setRoute({ kind: "study", studySetId: study.id })}
                  style={{
                    width: 248,
                    background: "var(--card-bg)",
                    border: "1px solid var(--divider)",
                    borderRadius: 10,
                    padding: 16,
                    cursor: "pointer",
                    boxShadow: "var(--shadow-card)",
                    display: "flex",
                    flexDirection: "column",
                    gap: 10,
                  }}
                >
                  <div
                    style={{
                      height: 98,
                      borderRadius: 7,
                      background: "linear-gradient(135deg, rgba(69,143,244,0.16), rgba(156,120,200,0.14))",
                      border: "1px solid var(--divider)",
                      display: "flex",
                      alignItems: "center",
                      justifyContent: "center",
                      gap: 10,
                    }}
                  >
                    <Network size={28} color="var(--accent)" />
                    <div style={{ fontSize: 12, color: "var(--secondary-text)" }}>
                      {study.documentIDs.length} 份关联文档
                    </div>
                  </div>
                  <div style={{ fontWeight: 600, fontSize: 13.5 }}>{study.title}</div>
                  <div style={{ display: "flex", flexWrap: "wrap", gap: 4 }}>
                    {study.tags.map((t) => (
                      <span
                        key={t}
                        style={{
                          fontSize: 11,
                          padding: "1px 6px",
                          borderRadius: 4,
                          background: "var(--subtle-surface)",
                          color: "var(--secondary-text)",
                        }}
                      >
                        #{t}
                      </span>
                    ))}
                  </div>
                  <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginTop: "auto", paddingTop: 4 }}>
                    <span style={{ fontSize: 11, color: "var(--muted-text)" }}>
                      分屏 · {study.splitOrientation}
                    </span>
                    <button
                      className="icon-btn"
                      title="移入回收站"
                      onClick={async (e) => {
                        e.stopPropagation();
                        await api.deleteStudySet(study.id, false);
                        await refreshLibrary();
                        showToast(`已移除学习集「${study.title}」`);
                      }}
                    >
                      <Trash2 size={13} />
                    </button>
                  </div>
                </div>
              ))}
            </div>
          )}

          {/* SECTION 3: REVIEW DECKS */}
          {section === "review" && (
            <div>
              <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 16 }}>
                <div style={{ color: "var(--secondary-text)", fontSize: 12.5 }}>
                  基于 FSRS v5 幂律遗忘曲线与 SM-2 双引擎调度 · 共 {stats?.flashcardCount ?? 0} 张卡片（待复习 {stats?.dueFlashcardCount ?? 0} 张）
                </div>
                <button
                  className="pill-btn primary"
                  onClick={() => setRoute({ kind: "review", studySetId: null })}
                >
                  开始全部到期复习
                </button>
              </div>
              <div style={{ display: "flex", flexWrap: "wrap", gap: 18 }}>
                {activeStudies.map((study) => (
                  <div
                    key={study.id}
                    onClick={() => setRoute({ kind: "review", studySetId: study.id })}
                    style={{
                      width: 230,
                      background: "var(--card-bg)",
                      border: "1px solid var(--divider)",
                      borderRadius: 10,
                      padding: 16,
                      cursor: "pointer",
                      boxShadow: "var(--shadow-card)",
                    }}
                  >
                    <div style={{ display: "flex", alignItems: "center", gap: 8, marginBottom: 10 }}>
                      <Layers size={18} color="var(--accent)" />
                      <span style={{ fontWeight: 600, fontSize: 13.5 }}>{study.title}</span>
                    </div>
                    <div style={{ fontSize: 12, color: "var(--secondary-text)", marginBottom: 12 }}>
                      点击进入 FSRS v5 科学复习与原文对照
                    </div>
                    <button
                      className="pill-btn subtle"
                      style={{ width: "100%", justifyContent: "center" }}
                      onClick={async (e) => {
                        e.stopPropagation();
                        const n = await api.syncStudyFlashcards(study.id);
                        await refreshLibrary();
                        showToast(`已从脑图同步 ${n} 张卡片`);
                      }}
                    >
                      <RefreshCw size={12} /> 从脑图同步卡片
                    </button>
                  </div>
                ))}
              </div>
            </div>
          )}

          {/* SECTION 4: NOTEBOOK VERSIONS */}
          {section === "versions" && (
            <div style={{ maxWidth: 880 }}>
              <div
                style={{
                  display: "flex",
                  justifyContent: "space-between",
                  alignItems: "center",
                  background: "var(--card-bg)",
                  border: "1px solid var(--divider)",
                  borderRadius: 10,
                  padding: 16,
                  marginBottom: 16,
                }}
              >
                <div>
                  <div style={{ fontWeight: 600, fontSize: 14 }}>笔记本级本地版本库（SHA-256 去重对象池）</div>
                  <div style={{ fontSize: 12, color: "var(--secondary-text)", marginTop: 4 }}>
                    当前快照：{versionStorage?.versionCount ?? 0} 个 · 去重对象：{versionStorage?.uniqueObjectCount ?? 0} 个 · 占用空间：{((versionStorage?.dedupedBytes ?? 0) / 1024).toFixed(1)} KB
                  </div>
                </div>
                <div style={{ display: "flex", gap: 8, alignItems: "center" }}>
                  {activeStudies.length > 0 && (
                    <>
                      <select
                        value={versionStudyId || activeStudies[0].id}
                        onChange={(e) => setVersionStudyId(e.target.value)}
                        style={{
                          height: 28,
                          borderRadius: 6,
                          border: "1px solid var(--card-border)",
                          background: "var(--subtle-surface)",
                          color: "var(--primary-text)",
                          fontSize: 12,
                          padding: "0 8px",
                          maxWidth: 180,
                        }}
                      >
                        {activeStudies.map((s) => (
                          <option key={s.id} value={s.id}>
                            {s.title}
                          </option>
                        ))}
                      </select>
                      <button
                        className="pill-btn primary"
                        onClick={async () => {
                          const targetId = versionStudyId || activeStudies[0].id;
                          await api.saveVersion(targetId, "手动留档快照");
                          const [v, s] = await Promise.all([api.listVersions(), api.getVersionStorage()]);
                          setVersions(v);
                          setVersionStorage(s);
                          await refreshLibrary();
                          showToast("已保存新版本快照");
                        }}
                      >
                        <Plus size={13} /> 立即留档
                      </button>
                    </>
                  )}
                  <button
                    className="pill-btn subtle"
                    onClick={async () => {
                      const s = await api.compactVersions();
                      setVersionStorage(s);
                      showToast("已完成对象去重与 SQLite VACUUM 整理");
                    }}
                  >
                    整理空间
                  </button>
                </div>
              </div>

              <div style={{ display: "flex", flexDirection: "column", gap: 10 }}>
                {versions.map((v) => (
                  <div
                    key={v.id}
                    style={{
                      background: "var(--card-bg)",
                      border: "1px solid var(--divider)",
                      borderRadius: 9,
                      padding: "12px 16px",
                      display: "flex",
                      alignItems: "center",
                      justifyContent: "space-between",
                    }}
                  >
                    <div>
                      <div style={{ fontWeight: 600, fontSize: 13 }}>
                        {v.ownerTitle}
                        <span
                          style={{
                            marginLeft: 8,
                            fontSize: 11,
                            fontWeight: 500,
                            padding: "1px 6px",
                            borderRadius: 4,
                            background: "var(--selection-fill)",
                            color: "var(--accent)",
                          }}
                        >
                          {v.reason}
                        </span>
                      </div>
                      <div style={{ fontSize: 12, color: "var(--secondary-text)", marginTop: 3 }}>
                        {v.note} · {new Date(v.createdAt).toLocaleString()} · {v.recordCount} 条记录 · {(v.sizeBytes / 1024).toFixed(1)} KB
                      </div>
                    </div>
                    <div style={{ display: "flex", gap: 8 }}>
                      <button
                        className="pill-btn subtle"
                        onClick={async () => {
                          const diff = await api.previewVersion(v.id);
                          showToast(`差异预览：${diff.summary}`);
                        }}
                      >
                        差异预览
                      </button>
                      <button
                        className="pill-btn primary"
                        onClick={async () => {
                          await api.restoreVersion(v.id);
                          const list = await api.listVersions();
                          setVersions(list);
                          await refreshLibrary();
                          showToast("已安全回滚至所选版本（自动保留回滚前保护快照）");
                        }}
                      >
                        <RotateCcw size={12} /> 回滚
                      </button>
                      <button
                        className="icon-btn"
                        onClick={async () => {
                          await api.deleteVersion(v.id);
                          const [list, st] = await Promise.all([api.listVersions(), api.getVersionStorage()]);
                          setVersions(list);
                          setVersionStorage(st);
                        }}
                      >
                        <Trash2 size={14} />
                      </button>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}

          {/* SECTION 5: BACKUP & RESTORE */}
          {section === "backup" && backupSchedule && (
            <div style={{ maxWidth: 880, display: "flex", flexDirection: "column", gap: 16 }}>
              <div
                style={{
                  background: "var(--card-bg)",
                  border: "1px solid var(--divider)",
                  borderRadius: 10,
                  padding: 18,
                }}
              >
                <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 14 }}>
                  <div>
                    <div style={{ fontWeight: 600, fontSize: 14.5 }}>.aexusbackup 整库定时增量备份</div>
                    <div style={{ fontSize: 12, color: "var(--secondary-text)", marginTop: 2 }}>
                      macOS 与 Windows 100% 跨端互通，全量 SHA-256 校验，可随时恢复至独立资料库
                    </div>
                  </div>
                  <div style={{ display: "flex", gap: 8 }}>
                    <button
                      className="pill-btn subtle"
                      disabled={backupBusy}
                      onClick={async () => {
                        const bundle = await openDialog({ directory: true, title: "选择 .aexusbackup 备份包" });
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
                      <RotateCcw size={13} /> 恢复备份包...
                    </button>
                    <button className="pill-btn subtle" disabled={backupBusy} onClick={handleCustomBackupExport}>
                      <Upload size={13} /> 另存备份包...
                    </button>
                    <button className="pill-btn primary" disabled={backupBusy} onClick={handleBackupNow}>
                      <HardDriveDownload size={13} /> {backupBusy ? "备份中..." : "立即备份"}
                    </button>
                  </div>
                </div>

                <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 12 }}>
                  <label style={{ fontSize: 12 }}>
                    <div style={{ color: "var(--secondary-text)", marginBottom: 4 }}>备份模式</div>
                    <select
                      value={backupSchedule.mode}
                      onChange={async (e) => {
                        const next = { ...backupSchedule, mode: e.target.value as BackupScheduleConfig["mode"] };
                        setBackupSchedule(await api.saveBackupSchedule(next));
                      }}
                      style={{
                        width: "100%",
                        height: 32,
                        borderRadius: 6,
                        border: "1px solid var(--card-border)",
                        background: "var(--subtle-surface)",
                        color: "var(--primary-text)",
                        padding: "0 8px",
                      }}
                    >
                      <option value="full">完整文库（全部原文 + 笔记 + 版本历史）</option>
                      <option value="studyDocuments">学习集原文 + 笔记</option>
                      <option value="notesAndHistory">笔记与历史版本（不含原文）</option>
                      <option value="notesOnly">仅笔记与脑图</option>
                    </select>
                  </label>

                  <label style={{ fontSize: 12 }}>
                    <div style={{ color: "var(--secondary-text)", marginBottom: 4 }}>定时备份频率</div>
                    <select
                      value={backupSchedule.frequency}
                      onChange={async (e) => {
                        const next = { ...backupSchedule, frequency: e.target.value as BackupScheduleConfig["frequency"] };
                        setBackupSchedule(await api.saveBackupSchedule(next));
                      }}
                      style={{
                        width: "100%",
                        height: 32,
                        borderRadius: 6,
                        border: "1px solid var(--card-border)",
                        background: "var(--subtle-surface)",
                        color: "var(--primary-text)",
                        padding: "0 8px",
                      }}
                    >
                      <option value="manual">仅手动</option>
                      <option value="hourly">每小时</option>
                      <option value="6h">每 6 小时</option>
                      <option value="12h">每 12 小时</option>
                      <option value="daily">每日</option>
                      <option value="weekly">每周</option>
                    </select>
                  </label>
                </div>

                <div style={{ marginTop: 12, fontSize: 12, color: "var(--muted-text)" }}>
                  本地备份目录：<code>{backupSchedule.folder}</code>
                </div>
              </div>

              <div
                style={{
                  background: "var(--card-bg)",
                  border: "1px solid var(--divider)",
                  borderRadius: 10,
                  padding: 16,
                }}
              >
                <div style={{ fontWeight: 600, fontSize: 13, marginBottom: 10 }}>
                  备份历史（{backupHistory.length}）
                </div>
                {backupHistory.length === 0 ? (
                  <div style={{ fontSize: 12, color: "var(--muted-text)", padding: 14 }}>
                    暂无本地备份记录，点击右上角「立即备份」生成首个带 SHA-256 校验的 .aexusbackup 快照。
                  </div>
                ) : (
                  <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
                    {backupHistory.map((item) => (
                      <div
                        key={item.manifest.snapshotId}
                        style={{
                          display: "flex",
                          alignItems: "center",
                          justifyContent: "space-between",
                          padding: "10px 12px",
                          borderRadius: 8,
                          background: "var(--subtle-surface)",
                        }}
                      >
                        <div>
                          <div style={{ fontSize: 12.5, fontWeight: 600, display: "flex", alignItems: "center", gap: 6 }}>
                            <ShieldCheck size={14} color="var(--status-success)" />
                            {new Date(item.manifest.createdAt).toLocaleString()} · {item.manifest.mode}
                          </div>
                          <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginTop: 2 }}>
                            {item.manifest.entries.length} 个校验文件 · {item.path}
                          </div>
                        </div>
                        <button
                          className="pill-btn subtle"
                          onClick={async () => {
                            try {
                              await api.inspectBackup(item.path);
                              showToast("SHA-256 全量完整性校验通过");
                            } catch (e) {
                              showToast(`校验失败：${String(e)}`);
                            }
                          }}
                        >
                          校验完整性
                        </button>
                      </div>
                    ))}
                  </div>
                )}
              </div>
            </div>
          )}

          {/* SECTION 6: TRASH */}
          {section === "trash" && (
            <div style={{ display: "flex", flexDirection: "column", gap: 10, maxWidth: 760 }}>
              {trashedDocs.length === 0 && trashedStudies.length === 0 ? (
                <div style={{ padding: 36, color: "var(--muted-text)" }}>回收站为空</div>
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
                        border: "1px solid var(--divider)",
                        borderRadius: 8,
                        padding: "10px 14px",
                      }}
                    >
                      <div>
                        <div style={{ fontWeight: 600 }}>[学习集] {st.title}</div>
                        <div style={{ fontSize: 11.5, color: "var(--muted-text)" }}>
                          含 {st.documentIDs.length} 份关联文档与脑图工作簿
                        </div>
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
                        border: "1px solid var(--divider)",
                        borderRadius: 8,
                        padding: "10px 14px",
                      }}
                    >
                      <div>
                        <div style={{ fontWeight: 600 }}>{doc.title}</div>
                        <div style={{ fontSize: 11.5, color: "var(--muted-text)" }}>
                          彻底删除仅清理托管副本，绝不删除磁盘原文件
                        </div>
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
    </div>
  );
};

const SidebarSectionLabel: React.FC<{ label: string; style?: React.CSSProperties }> = ({ label, style }) => (
  <div
    style={{
      fontSize: 11,
      fontWeight: 600,
      color: "var(--muted-text)",
      padding: "6px 10px 4px",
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
  onClick: () => void;
}> = ({ icon, label, badge, active, onClick }) => (
  <button
    onClick={onClick}
    style={{
      width: "100%",
      display: "flex",
      alignItems: "center",
      justifyContent: "space-between",
      padding: "7px 10px",
      borderRadius: 7,
      background: active ? "var(--sidebar-selection)" : "transparent",
      color: active ? "var(--accent)" : "var(--primary-text)",
      fontWeight: active ? 600 : 400,
      fontSize: 13,
      marginBottom: 2,
      transition: "background 100ms",
    }}
    onMouseEnter={(e) => {
      if (!active) e.currentTarget.style.background = "var(--hover-fill)";
    }}
    onMouseLeave={(e) => {
      if (!active) e.currentTarget.style.background = "transparent";
    }}
  >
    <span style={{ display: "flex", alignItems: "center", gap: 8, minWidth: 0 }}>
      <span style={{ color: active ? "var(--accent)" : "var(--secondary-text)", display: "flex" }}>{icon}</span>
      <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{label}</span>
    </span>
    {badge !== undefined && badge > 0 && (
      <span style={{ fontSize: 11, color: "var(--muted-text)", fontVariantNumeric: "tabular-nums" }}>
        {badge}
      </span>
    )}
  </button>
);

const DocumentCard: React.FC<{
  doc: AexusDocument;
  coverUrl?: string;
  folderName?: string;
  selectMode: boolean;
  selected: boolean;
  onToggleSelect: () => void;
  onOpen: () => void;
  onDelete: () => void;
}> = ({ doc, coverUrl, folderName, selectMode, selected, onToggleSelect, onOpen, onDelete }) => {
  const badgeColor =
    doc.format === "pdf"
      ? "#D94842"
      : doc.format === "epub"
        ? "#8B5CF6"
        : doc.format === "markdown"
          ? "#458FF4"
          : doc.format === "media"
            ? "#E6833A"
            : "#299657";
  const badgeLabel = doc.format === "markdown" ? "MD" : doc.format.toUpperCase();

  return (
    <div
      onClick={() => (selectMode ? onToggleSelect() : onOpen())}
      style={{
        width: 162,
        background: "var(--card-bg)",
        border: selected ? "2px solid var(--accent)" : "1px solid var(--divider)",
        borderRadius: 8,
        padding: "10px 12px 10px",
        cursor: "pointer",
        boxShadow: "var(--shadow-card)",
        display: "flex",
        flexDirection: "column",
        position: "relative",
        transition: "transform 120ms ease",
      }}
      onMouseEnter={(e) => (e.currentTarget.style.transform = "translateY(-1px)")}
      onMouseLeave={(e) => (e.currentTarget.style.transform = "none")}
    >
      <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 6 }}>
        <span style={{ fontSize: 10, fontWeight: 700, color: badgeColor, letterSpacing: "0.03em" }}>
          {badgeLabel}
        </span>
        <span style={{ fontSize: 10.5, color: "var(--muted-text)", fontVariantNumeric: "tabular-nums" }}>
          {doc.pageCount}
        </span>
      </div>

      {/* Cover Thumbnail */}
      <div
        style={{
          height: 112,
          borderRadius: 4,
          background: "var(--reader-paper-bg)",
          border: "1px solid var(--divider)",
          overflow: "hidden",
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
          marginBottom: 10,
        }}
      >
        {coverUrl ? (
          <img
            src={coverUrl}
            alt={doc.title}
            style={{ width: "100%", height: "100%", objectFit: "cover", objectPosition: "top" }}
          />
        ) : (
          <div style={{ padding: 10, color: "var(--secondary-text)", fontSize: 10, textAlign: "left", width: "100%", height: "100%", background: "var(--reader-paper-bg)" }}>
            <div style={{ fontWeight: 700, fontSize: 10.5, marginBottom: 4, color: "var(--reader-paper-ink)", overflow: "hidden", textOverflow: "ellipsis", display: "-webkit-box", WebkitLineClamp: 2, WebkitBoxOrient: "vertical" }}>
              {doc.title}
            </div>
            <div style={{ height: 2, width: 28, background: badgeColor, marginBottom: 6 }} />
            <div style={{ height: 4, background: "var(--divider)", borderRadius: 2, marginBottom: 4 }} />
            <div style={{ height: 4, background: "var(--divider)", borderRadius: 2, width: "80%", marginBottom: 4 }} />
            <div style={{ height: 4, background: "var(--divider)", borderRadius: 2, width: "65%" }} />
          </div>
        )}
      </div>

      <div
        style={{
          fontSize: 12.5,
          fontWeight: 500,
          lineHeight: 1.35,
          textAlign: "center",
          minHeight: 34,
          overflow: "hidden",
          textOverflow: "ellipsis",
          display: "-webkit-box",
          WebkitLineClamp: 2,
          WebkitBoxOrient: "vertical",
        }}
      >
        {doc.title}
      </div>

      <div
        style={{
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          marginTop: 8,
          fontSize: 10.5,
          color: "var(--muted-text)",
        }}
      >
        <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
          {folderName ?? doc.tags[0] ?? "资料库"}
        </span>
        <button
          className="icon-btn"
          style={{ width: 20, height: 20 }}
          title="移入回收站"
          onClick={(e) => {
            e.stopPropagation();
            onDelete();
          }}
        >
          <MoreHorizontal size={13} />
        </button>
      </div>
    </div>
  );
};
