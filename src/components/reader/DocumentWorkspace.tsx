import React, { useMemo, useState } from "react";
import {
  Eraser,
  Hand,
  Highlighter,
  Home,
  Menu,
  MessageSquarePlus,
  Network,
  PenTool,
  ScanText,
  Search,
  SquareDashed,
  Type,
} from "lucide-react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { ReaderToolMode } from "../../types/aexus";
import { DocumentReaderPane } from "./DocumentReaderPane";
import { ThemePopover } from "../common/ThemePopover";

export const DocumentWorkspace: React.FC<{ documentId: string; initialPage?: number }> = ({
  documentId,
  initialPage,
}) => {
  const { documents, setRoute, refreshLibrary, setShowOmniSearch, showToast, platform } =
    useAexusStore();
  const doc = useMemo(() => documents.find((d) => d.id === documentId) ?? null, [documents, documentId]);
  const [toolMode, setToolMode] = useState<ReaderToolMode>("selectText");
  const [activeColorIndex, setActiveColorIndex] = useState(1);
  const [showThemeMenu, setShowThemeMenu] = useState(false);

  if (!doc) {
    return (
      <div style={{ padding: 48, textAlign: "center" }}>
        <div style={{ marginBottom: 12 }}>未找到该文档</div>
        <button className="pill-btn primary" onClick={() => setRoute({ kind: "library", section: "documents" })}>
          返回资料库
        </button>
      </div>
    );
  }

  return (
    <div
      style={{ display: "flex", flexDirection: "column", width: "100%", height: "100%", background: "var(--window-bg)" }}
      onClick={() => showThemeMenu && setShowThemeMenu(false)}
    >
      {showThemeMenu && <ThemePopover onClose={() => setShowThemeMenu(false)} />}

      <header
        data-tauri-drag-region
        style={{
          height: 40,
          paddingLeft: platform === "macos" ? 76 : 12,
          paddingRight: 12,
          background: "var(--toolbar-bg)",
          borderBottom: "1px solid var(--divider)",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          gap: 8,
          flexShrink: 0,
        }}
      >
        <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
          <button
            className="icon-btn"
            title="返回资料库"
            onClick={() => setRoute({ kind: "library", section: "documents" })}
          >
            <Home size={15} />
          </button>
          <button
            className="icon-btn"
            title="五套护眼主题"
            onClick={(e) => {
              e.stopPropagation();
              setShowThemeMenu((v) => !v);
            }}
          >
            <Menu size={15} />
          </button>
          <div style={{ width: 1, height: 16, background: "var(--divider)", margin: "0 4px" }} />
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
          ).map(([id, IconComp, title]) => (
            <button
              key={id}
              className={`icon-btn ${toolMode === id ? "active" : ""}`}
              title={title}
              onClick={() => setToolMode(id)}
            >
              <IconComp size={14} />
            </button>
          ))}
        </div>

        <div style={{ fontSize: 13, fontWeight: 600, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
          {doc.title}
        </div>

        <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
          <button
            className="pill-btn subtle"
            onClick={async () => {
              const st = await api.createStudySet(`${doc.title} · 精读学习集`, [doc.id], doc.folderID);
              await refreshLibrary();
              showToast("已创建学习集并进入分屏精读");
              setRoute({ kind: "study", studySetId: st.id });
            }}
          >
            <Network size={13} /> 转为分屏学习集
          </button>
          <button className="icon-btn" title="全局搜索" onClick={() => setShowOmniSearch(true)}>
            <Search size={15} />
          </button>
        </div>
      </header>

      <div style={{ flex: 1, minHeight: 0 }}>
        <DocumentReaderPane
          document={doc}
          studySetId=""
          toolMode={toolMode}
          activeColorIndex={activeColorIndex}
          initialPage={initialPage}
          onSelectColor={setActiveColorIndex}
          onDocumentUpdated={() => refreshLibrary()}
        />
      </div>
    </div>
  );
};
