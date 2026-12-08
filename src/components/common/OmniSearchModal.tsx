import React, { useEffect, useRef, useState } from "react";
import { Search, FileText, Network, Layers, Highlighter, X } from "lucide-react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { SearchHit } from "../../types/aexus";

export const OmniSearchModal: React.FC = () => {
  const { showOmniSearch, setShowOmniSearch, setRoute } = useAexusStore();
  const [query, setQuery] = useState("");
  const [hits, setHits] = useState<SearchHit[]>([]);
  const [loading, setLoading] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    if (showOmniSearch) {
      setTimeout(() => inputRef.current?.focus(), 30);
    }
  }, [showOmniSearch]);

  useEffect(() => {
    const trimmed = query.trim();
    if (!trimmed) {
      setHits([]);
      return;
    }
    const timer = window.setTimeout(async () => {
      setLoading(true);
      try {
        const res = await api.searchLibrary(trimmed, 30);
        setHits(res);
      } catch {
        setHits([]);
      } finally {
        setLoading(false);
      }
    }, 150);
    return () => window.clearTimeout(timer);
  }, [query]);

  if (!showOmniSearch) return null;

  const openHit = (hit: SearchHit) => {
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

  return (
    <div className="modal-backdrop" onClick={() => setShowOmniSearch(false)}>
      <div
        className="modal-card"
        style={{ width: 640, maxHeight: "72vh" }}
        onClick={(e) => e.stopPropagation()}
      >
        <div
          style={{
            display: "flex",
            alignItems: "center",
            gap: 10,
            padding: "12px 16px",
            borderBottom: "1px solid var(--divider)",
          }}
        >
          <Search size={16} color="var(--accent)" />
          <input
            ref={inputRef}
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="全文闪搜：支持 AND / OR / NOT / file:文件名，检索原文、摘录、脑图与闪卡..."
            style={{
              flex: 1,
              border: "none",
              background: "transparent",
              color: "var(--primary-text)",
              fontSize: 14,
              outline: "none",
            }}
          />
          <button className="icon-btn" onClick={() => setShowOmniSearch(false)}>
            <X size={15} />
          </button>
        </div>

        <div style={{ flex: 1, overflowY: "auto", padding: 8 }}>
          {!query.trim() && (
            <div style={{ padding: 28, textAlign: "center", color: "var(--muted-text)", fontSize: 12.5 }}>
              输入关键词即时搜索 SQLite FTS5 全文索引 · 例如 <code>FSRS AND 记忆</code> 或 <code>file:指南</code>
            </div>
          )}
          {loading && (
            <div style={{ padding: 20, textAlign: "center", color: "var(--muted-text)" }}>正在检索...</div>
          )}
          {!loading && query.trim() && hits.length === 0 && (
            <div style={{ padding: 28, textAlign: "center", color: "var(--muted-text)" }}>未找到匹配结果</div>
          )}
          {hits.map((hit) => (
            <button
              key={hit.id}
              onClick={() => openHit(hit)}
              style={{
                width: "100%",
                textAlign: "left",
                padding: "10px 12px",
                borderRadius: 8,
                display: "flex",
                alignItems: "flex-start",
                gap: 10,
                transition: "background 100ms",
              }}
              onMouseEnter={(e) => (e.currentTarget.style.background = "var(--hover-fill)")}
              onMouseLeave={(e) => (e.currentTarget.style.background = "transparent")}
            >
              <span style={{ marginTop: 2, color: "var(--accent)" }}>
                {hit.kind === "mindMapNode" ? (
                  <Network size={15} />
                ) : hit.kind === "flashcard" ? (
                  <Layers size={15} />
                ) : hit.kind === "excerpt" ? (
                  <Highlighter size={15} />
                ) : (
                  <FileText size={15} />
                )}
              </span>
              <div style={{ flex: 1, minWidth: 0 }}>
                <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                  <span style={{ fontWeight: 600, fontSize: 13, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                    {hit.title}
                  </span>
                  {hit.pageIndex !== undefined && hit.pageIndex !== null && (
                    <span style={{ fontSize: 11, color: "var(--muted-text)" }}>P.{hit.pageIndex + 1}</span>
                  )}
                </div>
                <div
                  style={{
                    fontSize: 12,
                    color: "var(--secondary-text)",
                    marginTop: 2,
                    overflow: "hidden",
                    textOverflow: "ellipsis",
                    display: "-webkit-box",
                    WebkitLineClamp: 2,
                    WebkitBoxOrient: "vertical",
                  }}
                >
                  {hit.snippet}
                </div>
              </div>
            </button>
          ))}
        </div>
      </div>
    </div>
  );
};
