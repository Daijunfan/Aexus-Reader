import React, { useEffect, useRef, useState } from "react";
import { ChevronDown, Copy, Download, Image as ImageIcon } from "lucide-react";
import { api } from "../../api/tauri";
import type { Sheet } from "../../types/aexus";
import { useAexusStore } from "../../store/useAexusStore";

interface Props {
  sheet: Sheet;
  onSheetFromCode: (next: Sheet) => void;
  onCopyPng: () => void;
  onExportCode: (format: "markdown" | "mermaid") => void;
  onToggleInspector?: () => void;
}

export const LiveCodeSplit: React.FC<Props> = ({
  sheet,
  onSheetFromCode,
  onCopyPng,
  onExportCode,
  onToggleInspector,
}) => {
  const { showToast } = useAexusStore();
  const [format, setFormat] = useState<"markdown" | "mermaid">("markdown");
  const [code, setCode] = useState("");
  const [synced, setSynced] = useState(true);
  const [showTplMenu, setShowTplMenu] = useState(false);
  const [templates, setTemplates] = useState<
    { id: string; name: string; format: "markdown" | "mermaid"; code: string }[]
  >([]);
  const isEditingRef = useRef(false);
  const debounceRef = useRef<number | null>(null);

  useEffect(() => {
    api
      .getLiveCodeTemplates()
      .then((res) => setTemplates(res.templates))
      .catch(() => {});
  }, []);

  // Serialize canvas -> code whenever sheet or format changes externally
  useEffect(() => {
    if (isEditingRef.current) return;
    api
      .serializeMindmapCode(sheet, format)
      .then((s) => {
        setCode(s);
        setSynced(true);
      })
      .catch(() => {});
  }, [sheet, format]);

  const handleCodeChange = (nextCode: string) => {
    setCode(nextCode);
    setSynced(false);
    isEditingRef.current = true;
    if (debounceRef.current) window.clearTimeout(debounceRef.current);
    debounceRef.current = window.setTimeout(async () => {
      try {
        const res = await api.parseMindmapCode(nextCode, format, sheet);
        onSheetFromCode(res.sheet);
        setSynced(true);
      } catch {
        // wait until valid syntax
      } finally {
        window.setTimeout(() => {
          isEditingRef.current = false;
        }, 120);
      }
    }, 180);
  };

  const lineCount = Math.max(1, code.split("\n").length);

  return (
    <div
      style={{
        width: 310,
        minWidth: 250,
        height: "100%",
        background: "var(--sidebar-bg)",
        borderRight: "1px solid var(--divider)",
        display: "flex",
        flexDirection: "column",
        flexShrink: 0,
      }}
    >
      {/* Top Bar: MD | MMD | 示例 + 已同步 green dot (matches livecode-bidirectional-dark.png) */}
      <div
        style={{
          height: 36,
          padding: "0 10px",
          borderBottom: "1px solid var(--divider)",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          gap: 6,
        }}
      >
        <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
          <div className="segmented">
            <button
              className={format === "markdown" ? "active" : ""}
              style={{ padding: "0 7px", fontSize: 11 }}
              onClick={() => setFormat("markdown")}
            >
              MD
            </button>
            <button
              className={format === "mermaid" ? "active" : ""}
              style={{ padding: "0 7px", fontSize: 11 }}
              onClick={() => setFormat("mermaid")}
            >
              MMD
            </button>
          </div>

          <div style={{ position: "relative" }}>
            <button
              onClick={() => setShowTplMenu((v) => !v)}
              style={{
                height: 22,
                padding: "0 6px",
                borderRadius: 4,
                color: "var(--secondary-text)",
                fontSize: 11.5,
                display: "flex",
                alignItems: "center",
                gap: 3,
              }}
            >
              <span>示例</span>
              <ChevronDown size={10} />
            </button>
            {showTplMenu && (
              <div
                style={{
                  position: "absolute",
                  top: 26,
                  left: 0,
                  width: 156,
                  background: "var(--card-elevated)",
                  border: "0.5px solid var(--card-border)",
                  borderRadius: 8,
                  boxShadow: "var(--shadow-popover)",
                  padding: 5,
                  zIndex: 600,
                }}
              >
                {templates.map((t) => (
                  <button
                    key={t.id}
                    onClick={() => {
                      setShowTplMenu(false);
                      setFormat(t.format);
                      handleCodeChange(t.code);
                    }}
                    style={{
                      width: "100%",
                      textAlign: "left",
                      padding: "6px 8px",
                      borderRadius: 5,
                      fontSize: 11.5,
                      color: "var(--primary-text)",
                    }}
                  >
                    {t.name}
                  </button>
                ))}
              </div>
            )}
          </div>
        </div>

        <span
          style={{
            display: "inline-flex",
            alignItems: "center",
            gap: 5,
            fontSize: 11,
            color: synced ? "var(--status-success)" : "var(--status-warning)",
          }}
        >
          <span
            style={{
              width: 7,
              height: 7,
              borderRadius: "50%",
              background: synced ? "var(--status-success)" : "var(--status-warning)",
            }}
          />
          {synced ? "已同步" : "同步中"}
        </span>
      </div>

      {/* Line-numbered Syntax-Highlighted Code Editor (matches livecode-bidirectional-dark.png) */}
      <div style={{ flex: 1, display: "flex", overflow: "hidden", position: "relative" }}>
        <div
          id="livecode-gutter"
          style={{
            width: 34,
            padding: "10px 6px 10px 0",
            textAlign: "right",
            fontSize: 11.5,
            lineHeight: "20px",
            color: "var(--muted-text)",
            fontFamily: 'ui-monospace, "SF Mono", Menlo, Consolas, monospace',
            borderRight: "1px solid var(--divider)",
            userSelect: "none",
            overflow: "hidden",
          }}
        >
          {Array.from({ length: lineCount }, (_, i) => (
            <div key={i}>{i + 1}</div>
          ))}
        </div>
        <div style={{ flex: 1, position: "relative", overflow: "hidden" }}>
          <pre
            id="livecode-highlight"
            aria-hidden="true"
            style={{
              position: "absolute",
              inset: 0,
              margin: 0,
              padding: "10px 10px",
              fontSize: 12,
              lineHeight: "20px",
              fontFamily: 'ui-monospace, "SF Mono", Menlo, Consolas, monospace',
              whiteSpace: "pre-wrap",
              wordBreak: "break-word",
              overflowWrap: "anywhere",
              overflow: "hidden",
              pointerEvents: "none",
            }}
            dangerouslySetInnerHTML={{ __html: highlightLiveCode(code, format) }}
          />
          <textarea
            value={code}
            onChange={(e) => handleCodeChange(e.target.value)}
            onScroll={(e) => {
              const ta = e.currentTarget;
              const hi = document.getElementById("livecode-highlight");
              const gt = document.getElementById("livecode-gutter");
              if (hi) {
                hi.scrollTop = ta.scrollTop;
                hi.scrollLeft = ta.scrollLeft;
              }
              if (gt) gt.scrollTop = ta.scrollTop;
            }}
            spellCheck={false}
            style={{
              position: "relative",
              width: "100%",
              height: "100%",
              padding: "10px 10px",
              border: "none",
              outline: "none",
              resize: "none",
              background: "transparent",
              color: "transparent",
              caretColor: "var(--accent)",
              fontSize: 12,
              lineHeight: "20px",
              fontFamily: 'ui-monospace, "SF Mono", Menlo, Consolas, monospace',
              whiteSpace: "pre-wrap",
              wordBreak: "break-word",
              overflowWrap: "anywhere",
              overflow: "auto",
            }}
          />
        </div>
      </div>

      {/* Bottom Action Bar: 复制 | PNG | 导出 */}
      <div
        style={{
          height: 36,
          padding: "0 10px",
          borderTop: "1px solid var(--divider)",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          gap: 6,
        }}
      >
        <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
          <button
            className="pill-btn subtle"
            style={{ height: 24, padding: "0 8px", fontSize: 11 }}
            onClick={() => {
              navigator.clipboard?.writeText(code);
              showToast("已复制脑图代码到剪贴板");
            }}
          >
            <Copy size={11} /> 复制
          </button>
          <button
            className="pill-btn primary"
            style={{ height: 24, padding: "0 8px", fontSize: 11 }}
            onClick={onCopyPng}
          >
            <ImageIcon size={11} /> PNG
          </button>
          {onToggleInspector && (
            <button
              className="pill-btn subtle"
              style={{ height: 24, padding: "0 8px", fontSize: 11 }}
              onClick={onToggleInspector}
            >
              格式 <ChevronDown size={10} />
            </button>
          )}
        </div>
        <button
          className="pill-btn subtle"
          style={{ height: 24, padding: "0 8px", fontSize: 11 }}
          onClick={() => onExportCode(format)}
        >
          <Download size={11} /> 导出
        </button>
      </div>
    </div>
  );
};

function escapeHtml(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

function highlightLiveCode(raw: string, format: "markdown" | "mermaid"): string {
  return raw
    .split("\n")
    .map((line) => {
      const esc = escapeHtml(line);
      if (format === "mermaid") {
        if (/^\s*%%/.test(line)) return `<span style="color:#8E95A6;font-style:italic">${esc}</span>`;
        if (/^\s*mindmap\b/.test(line)) return `<span style="color:#C678DD;font-weight:600">${esc}</span>`;
        if (/^\s*root\(\(/.test(line)) return `<span style="color:#E06C75;font-weight:600">${esc}</span>`;
        return `<span style="color:#61AFEF">${esc}</span>`;
      }
      if (/^---\s*$/.test(line)) return `<span style="color:#7F8796">${esc}</span>`;
      if (/^(skeleton|theme|layout|tapered):/.test(line)) {
        const idx = esc.indexOf(":");
        return `<span style="color:#C678DD">${esc.slice(0, idx + 1)}</span><span style="color:#61AFEF">${esc.slice(idx + 1)}</span>`;
      }
      if (/^#\s+/.test(line)) return `<span style="color:#E06C75;font-weight:700">${esc}</span>`;
      if (/^##+\s+/.test(line)) return `<span style="color:#61AFEF;font-weight:600">${esc}</span>`;
      if (/^\s*&gt;/.test(esc)) return `<span style="color:#8E95A6;font-style:italic">${esc}</span>`;
      if (/^\s*-\s+/.test(line)) {
        const tagged = esc.replace(/(\([^()]+\))\s*$/, '<span style="color:#C678DD">$1</span>');
        return `<span style="color:#79C0FF">${tagged}</span>`;
      }
      return `<span style="color:var(--primary-text)">${esc}</span>`;
    })
    .join("\n") + "\n";
}
