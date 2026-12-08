import React, { useEffect, useMemo, useRef, useState } from "react";
import { ArrowLeft, ChevronLeft, ChevronRight, FileText, Layers, Network, Search, Sparkles, Tag, X } from "lucide-react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { SearchHit } from "../../types/aexus";

type MatchMode = "fullText" | "nameOnly";
type PrimaryTab = "all" | "documents" | "cards" | "outline";

export const OmniSearchModal: React.FC = () => {
  const { showOmniSearch, setShowOmniSearch, setRoute, documents, studySets } = useAexusStore();
  const [query, setQuery] = useState("");
  const [matchMode, setMatchMode] = useState<MatchMode>("fullText");
  const [primaryTab, setPrimaryTab] = useState<PrimaryTab>("all");
  const [docScope, setDocScope] = useState<string>("all");
  const [kindFilter, setKindFilter] = useState<string>("all");
  const [hits, setHits] = useState<SearchHit[]>([]);
  const [loading, setLoading] = useState(false);
  const [selectedIdx, setSelectedIdx] = useState(0);
  const [previewMode, setPreviewMode] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    if (showOmniSearch) {
      setTimeout(() => inputRef.current?.focus(), 20);
      setPreviewMode(false);
      setSelectedIdx(0);
    }
  }, [showOmniSearch]);

  useEffect(() => {
    if (!showOmniSearch) return;
    const q = query.trim();
    if (!q) {
      // Idle recommendations from recent documents & study sets (matches GlobalOmniSearchOverlayView.swift)
      const idle: SearchHit[] = [
        ...studySets
          .filter((s) => !s.isTrashed)
          .slice(0, 4)
          .map((s) => ({
            id: `idle-study-${s.id}`,
            kind: "mindmap",
            entityID: s.id,
            title: s.title,
            snippet: `学习集 · ${s.documentIDs.length} 份关联文档`,
            studySetID: s.id,
            documentID: s.documentIDs[0] ?? null,
            pageIndex: 0,
            tags: s.tags,
            score: 1,
          })),
        ...documents
          .filter((d) => !d.isTrashed)
          .slice(0, 5)
          .map((d) => ({
            id: `idle-doc-${d.id}`,
            kind: "document",
            entityID: d.id,
            title: d.title,
            snippet: `${d.format.toUpperCase()} · ${d.pageCount} 页${d.tags.length ? " · " + d.tags.map((t) => `#${t}`).join(" ") : ""}`,
            studySetID: null,
            documentID: d.id,
            pageIndex: d.currentPage ?? 0,
            tags: d.tags,
            score: 1,
          })),
      ];
      setHits(idle);
      setSelectedIdx(0);
      return;
    }

    if (matchMode === "nameOnly") {
      const low = q.toLowerCase();
      const matched: SearchHit[] = [
        ...studySets
          .filter((s) => !s.isTrashed && s.title.toLowerCase().includes(low))
          .map((s) => ({
            id: `name-study-${s.id}`,
            kind: "mindmap",
            entityID: s.id,
            title: s.title,
            snippet: `学习集 · ${s.documentIDs.length} 份关联文档`,
            studySetID: s.id,
            documentID: s.documentIDs[0] ?? null,
            pageIndex: 0,
            tags: s.tags,
            score: 2,
          })),
        ...documents
          .filter((d) => !d.isTrashed && (d.title.toLowerCase().includes(low) || d.tags.some((t) => t.toLowerCase().includes(low))))
          .map((d) => ({
            id: `name-doc-${d.id}`,
            kind: "document",
            entityID: d.id,
            title: d.title,
            snippet: `${d.format.toUpperCase()} · ${d.pageCount} 页`,
            studySetID: null,
            documentID: d.id,
            pageIndex: d.currentPage ?? 0,
            tags: d.tags,
            score: 2,
          })),
      ];
      setHits(matched);
      setSelectedIdx(0);
      return;
    }

    const timer = setTimeout(async () => {
      setLoading(true);
      try {
        const res = await api.searchLibrary(q, 50);
        setHits(res);
        setSelectedIdx(0);
      } catch {
        setHits([]);
      } finally {
        setLoading(false);
      }
    }, 100);
    return () => clearTimeout(timer);
  }, [query, showOmniSearch, matchMode, documents, studySets]);

  const filteredHits = useMemo(() => {
    return hits.filter((h) => {
      if (docScope !== "all" && h.documentID !== docScope) return false;
      if (kindFilter !== "all" && h.kind !== kindFilter) return false;
      if (primaryTab === "documents" && h.kind !== "document") return false;
      if (primaryTab === "cards" && !["excerpt", "flashcard", "mindmap"].includes(h.kind)) return false;
      if (primaryTab === "outline" && !["mindmap", "tag"].includes(h.kind)) return false;
      return true;
    });
  }, [hits, docScope, kindFilter, primaryTab]);

  const jumpToHit = (hit: SearchHit) => {
    setShowOmniSearch(false);
    if (hit.kind === "flashcard") {
      setRoute({ kind: "review", studySetId: hit.studySetID ?? null });
    } else if (hit.studySetID) {
      setRoute({
        kind: "study",
        studySetId: hit.studySetID,
        initialDocId: hit.documentID ?? undefined,
        initialPage: hit.pageIndex ?? 0,
      });
    } else if (hit.documentID) {
      setRoute({
        kind: "document",
        documentId: hit.documentID,
        initialPage: hit.pageIndex ?? 0,
      });
    }
  };

  // Keyboard navigation: Up/Down/Enter/Esc/Ctrl+Tab/Cmd+Enter preview
  useEffect(() => {
    if (!showOmniSearch) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.preventDefault();
        if (previewMode) setPreviewMode(false);
        else setShowOmniSearch(false);
      } else if (e.key === "ArrowDown") {
        e.preventDefault();
        setSelectedIdx((i) => Math.min(Math.max(filteredHits.length - 1, 0), i + 1));
      } else if (e.key === "ArrowUp") {
        e.preventDefault();
        setSelectedIdx((i) => Math.max(0, i - 1));
      } else if (e.key === "Enter") {
        const hit = filteredHits[selectedIdx];
        if (!hit) return;
        e.preventDefault();
        if (e.metaKey || e.ctrlKey) {
          setPreviewMode((v) => !v);
        } else {
          jumpToHit(hit);
        }
      } else if (e.ctrlKey && e.key === "Tab") {
        e.preventDefault();
        const order: PrimaryTab[] = ["all", "documents", "cards", "outline"];
        setPrimaryTab((cur) => order[(order.indexOf(cur) + 1) % order.length]);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [showOmniSearch, filteredHits, selectedIdx, previewMode]);

  if (!showOmniSearch) return null;

  const badgeLabel = (t: string) =>
    t === "document"
      ? "文档"
      : t === "excerpt"
        ? "摘录"
        : t === "mindmap"
          ? "脑图"
          : t === "flashcard"
            ? "闪卡"
            : "标签";

  const badgeColor = (t: string) =>
    t === "document"
      ? "#458FF4"
      : t === "excerpt"
        ? "#3BB273"
        : t === "mindmap"
          ? "#9C78C8"
          : "#F0922B";

  const renderIcon = (t: string) => {
    const color = badgeColor(t);
    if (t === "document") return <FileText size={14} color={color} />;
    if (t === "mindmap") return <Network size={14} color={color} />;
    if (t === "flashcard") return <Layers size={14} color={color} />;
    if (t === "tag") return <Tag size={14} color={color} />;
    return <Sparkles size={14} color={color} />;
  };

  const activeHit = filteredHits[selectedIdx] ?? null;

  return (
    <div
      className="modal-backdrop"
      style={{ alignItems: "flex-start", paddingTop: 72 }}
      onClick={() => setShowOmniSearch(false)}
    >
      <div
        className="modal-card"
        style={{
          width: 580,
          height: 520,
          display: "flex",
          flexDirection: "column",
          borderRadius: 12,
          overflow: "hidden",
        }}
        onClick={(e) => e.stopPropagation()}
      >
        {/* Row 1: Input Bar (44px, exact match with GlobalOmniSearchOverlayView.swift) */}
        <div
          style={{
            height: 44,
            display: "flex",
            alignItems: "center",
            gap: 8,
            padding: "0 14px",
            borderBottom: "0.5px solid var(--divider)",
            flexShrink: 0,
          }}
        >
          <Search size={16} color="var(--muted-text)" />
          <input
            ref={inputRef}
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="全库闪搜：文档原文、摘录、脑图节点、复习卡片、#标签..."
            style={{
              flex: 1,
              border: "none",
              outline: "none",
              background: "transparent",
              color: "var(--primary-text)",
              fontSize: 13.5,
            }}
          />
          <div className="segmented" style={{ padding: 2, height: 26 }}>
            <button
              className={matchMode === "fullText" ? "active" : ""}
              style={{ fontSize: 11.5, padding: "0 8px", height: 22 }}
              onClick={() => setMatchMode("fullText")}
            >
              全文
            </button>
            <button
              className={matchMode === "nameOnly" ? "active" : ""}
              style={{ fontSize: 11.5, padding: "0 8px", height: 22 }}
              onClick={() => setMatchMode("nameOnly")}
            >
              名称
            </button>
          </div>
          {query && (
            <button className="icon-btn" style={{ width: 22, height: 22 }} onClick={() => setQuery("")} title="清空">
              <X size={13} />
            </button>
          )}
          <button
            style={{ fontSize: 12, color: "var(--secondary-text)", padding: "0 4px" }}
            onClick={() => setShowOmniSearch(false)}
          >
            取消
          </button>
        </div>

        {/* Row 2: Category Tabs & Filter Bar */}
        <div
          style={{
            padding: "8px 14px",
            borderBottom: "0.5px solid var(--divider)",
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            gap: 8,
            flexShrink: 0,
            background: "var(--subtle-surface)",
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
            {(
              [
                ["all", "全部"],
                ["documents", "文档"],
                ["cards", "卡片"],
                ["outline", "大纲与标签"],
              ] as const
            ).map(([k, lbl]) => (
              <button
                key={k}
                onClick={() => setPrimaryTab(k)}
                style={{
                  height: 24,
                  padding: "0 9px",
                  borderRadius: 5,
                  fontSize: 11.5,
                  fontWeight: primaryTab === k ? 600 : 400,
                  background: primaryTab === k ? "var(--selection-fill)" : "transparent",
                  color: primaryTab === k ? "var(--accent)" : "var(--secondary-text)",
                }}
              >
                {lbl}
              </button>
            ))}
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
            <select
              value={docScope}
              onChange={(e) => setDocScope(e.target.value)}
              style={{
                height: 22,
                fontSize: 11,
                borderRadius: 4,
                border: "0.5px solid var(--divider)",
                background: "var(--card-elevated)",
                color: "var(--secondary-text)",
                maxWidth: 110,
              }}
            >
              <option value="all">所有文档</option>
              {documents
                .filter((d) => !d.isTrashed)
                .map((d) => (
                  <option key={d.id} value={d.id}>
                    {d.title}
                  </option>
                ))}
            </select>
            <select
              value={kindFilter}
              onChange={(e) => setKindFilter(e.target.value)}
              style={{
                height: 22,
                fontSize: 11,
                borderRadius: 4,
                border: "0.5px solid var(--divider)",
                background: "var(--card-elevated)",
                color: "var(--secondary-text)",
              }}
            >
              <option value="all">所有类型</option>
              <option value="document">文档原文</option>
              <option value="excerpt">摘录</option>
              <option value="mindmap">脑图卡片</option>
              <option value="flashcard">复习闪卡</option>
            </select>
            <span style={{ fontSize: 11, color: "var(--muted-text)", fontVariantNumeric: "tabular-nums" }}>
              {filteredHits.length} 项
            </span>
          </div>
        </div>

        {/* Body: Results List OR Inline Live Preview Pane */}
        <div style={{ flex: 1, overflowY: "auto", padding: 8 }}>
          {previewMode && activeHit ? (
            <div style={{ padding: 12, display: "flex", flexDirection: "column", height: "100%", gap: 12 }}>
              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between" }}>
                <button
                  onClick={() => setPreviewMode(false)}
                  style={{ display: "flex", alignItems: "center", gap: 4, fontSize: 12, color: "var(--accent)", fontWeight: 500 }}
                >
                  <ArrowLeft size={13} /> 返回结果
                </button>
                <div style={{ display: "flex", alignItems: "center", gap: 6, fontSize: 11.5, color: "var(--muted-text)" }}>
                  <button
                    className="icon-btn"
                    style={{ width: 22, height: 22 }}
                    disabled={selectedIdx <= 0}
                    onClick={() => setSelectedIdx((i) => Math.max(0, i - 1))}
                  >
                    <ChevronLeft size={13} />
                  </button>
                  <span>
                    {selectedIdx + 1} / {filteredHits.length}
                  </span>
                  <button
                    className="icon-btn"
                    style={{ width: 22, height: 22 }}
                    disabled={selectedIdx >= filteredHits.length - 1}
                    onClick={() => setSelectedIdx((i) => Math.min(filteredHits.length - 1, i + 1))}
                  >
                    <ChevronRight size={13} />
                  </button>
                </div>
              </div>
              <div
                style={{
                  flex: 1,
                  padding: 16,
                  borderRadius: 8,
                  background: "var(--subtle-surface)",
                  borderLeft: `3px solid ${badgeColor(activeHit.kind)}`,
                  display: "flex",
                  flexDirection: "column",
                  gap: 10,
                }}
              >
                <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                  {renderIcon(activeHit.kind)}
                  <span style={{ fontSize: 15, fontWeight: 600 }}>{activeHit.title}</span>
                  {activeHit.pageIndex !== null && activeHit.pageIndex !== undefined && (
                    <span style={{ fontSize: 11, color: "var(--muted-text)", marginLeft: "auto" }}>
                      P.{activeHit.pageIndex + 1}
                    </span>
                  )}
                </div>
                <div style={{ fontSize: 13.5, lineHeight: 1.7, color: "var(--primary-text)", whiteSpace: "pre-wrap" }}>
                  {activeHit.snippet || activeHit.title}
                </div>
              </div>
              <div style={{ display: "flex", justifyContent: "flex-end" }}>
                <button className="pill-btn primary" onClick={() => jumpToHit(activeHit)}>
                  打开所在位置
                </button>
              </div>
            </div>
          ) : loading ? (
            <div style={{ padding: 28, textAlign: "center", fontSize: 12.5, color: "var(--muted-text)" }}>
              FTS5 检索中...
            </div>
          ) : filteredHits.length === 0 ? (
            <div style={{ padding: 40, textAlign: "center", fontSize: 12.5, color: "var(--muted-text)" }}>
              未找到匹配「{query}」的内容，可切换「全文 / 名称」或重置筛选条件。
            </div>
          ) : (
            filteredHits.map((h, i) => {
              const active = i === selectedIdx;
              const studyName = h.studySetID ? studySets.find((s) => s.id === h.studySetID)?.title : null;
              const docName = h.documentID ? documents.find((d) => d.id === h.documentID)?.title : null;
              return (
                <button
                  key={`${h.kind}-${h.entityID}-${i}`}
                  onClick={() => jumpToHit(h)}
                  onMouseEnter={() => setSelectedIdx(i)}
                  style={{
                    width: "100%",
                    textAlign: "left",
                    padding: "9px 12px",
                    borderRadius: 8,
                    display: "flex",
                    alignItems: "flex-start",
                    gap: 10,
                    background: active ? "var(--selection-fill)" : "transparent",
                  }}
                >
                  <div style={{ marginTop: 2, flexShrink: 0 }}>{renderIcon(h.kind)}</div>
                  <div style={{ flex: 1, minWidth: 0 }}>
                    <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                      <span
                        style={{
                          fontSize: 13,
                          fontWeight: 500,
                          color: active ? "var(--accent)" : "var(--primary-text)",
                          overflow: "hidden",
                          textOverflow: "ellipsis",
                          whiteSpace: "nowrap",
                        }}
                      >
                        {h.title}
                      </span>
                      <span
                        style={{
                          fontSize: 10,
                          padding: "0 5px",
                          borderRadius: 4,
                          background: "var(--subtle-surface)",
                          color: badgeColor(h.kind),
                          flexShrink: 0,
                        }}
                      >
                        {badgeLabel(h.kind)}
                      </span>
                      {h.pageIndex !== null && h.pageIndex !== undefined && (
                        <span style={{ fontSize: 10.5, color: "var(--muted-text)", marginLeft: "auto", flexShrink: 0 }}>
                          P.{h.pageIndex + 1}
                        </span>
                      )}
                    </div>
                    {(studyName || docName) && (
                      <div style={{ fontSize: 11, color: "var(--muted-text)", marginTop: 1 }}>
                        {[studyName, docName].filter(Boolean).join(" › ")}
                      </div>
                    )}
                    {h.snippet && (
                      <div
                        style={{
                          fontSize: 11.5,
                          color: "var(--secondary-text)",
                          marginTop: 3,
                          overflow: "hidden",
                          textOverflow: "ellipsis",
                          whiteSpace: "nowrap",
                        }}
                      >
                        {h.snippet}
                      </div>
                    )}
                  </div>
                </button>
              );
            })
          )}
        </div>

        {/* Row 3: Native Footer Hint Bar (30px) */}
        <div
          style={{
            height: 30,
            padding: "0 14px",
            borderTop: "0.5px solid var(--divider)",
            background: "var(--subtle-surface)",
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            fontSize: 11,
            color: "var(--muted-text)",
            flexShrink: 0,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 12 }}>
            <span>↑↓ 选择</span>
            <span>↵ 打开</span>
            <span>⌃⇥ 分类</span>
            <span>ESC 关闭</span>
          </div>
          <button
            disabled={!activeHit}
            onClick={() => setPreviewMode((v) => !v)}
            style={{
              fontSize: 11,
              fontWeight: 500,
              color: previewMode ? "var(--accent)" : "var(--secondary-text)",
            }}
          >
            {previewMode ? "退出预览" : "⌘↵ 预览"}
          </button>
        </div>
      </div>
    </div>
  );
};
