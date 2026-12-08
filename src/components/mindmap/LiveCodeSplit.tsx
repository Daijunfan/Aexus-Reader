import React, { useEffect, useRef, useState } from "react";
import { Copy, Download, FileCode2, Image as ImageIcon } from "lucide-react";
import { api } from "../../api/tauri";
import type { Sheet } from "../../types/aexus";
import { useAexusStore } from "../../store/useAexusStore";

interface Props {
  sheet: Sheet;
  onSheetFromCode: (next: Sheet) => void;
  onCopyPng: () => void;
  onExportCode: (format: "markdown" | "mermaid") => void;
}

export const LiveCodeSplit: React.FC<Props> = ({
  sheet,
  onSheetFromCode,
  onCopyPng,
  onExportCode,
}) => {
  const { showToast } = useAexusStore();
  const [format, setFormat] = useState<"markdown" | "mermaid">("markdown");
  const [code, setCode] = useState("");
  const [synced, setSynced] = useState(true);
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

          <select
            value=""
            onChange={(e) => {
              const tpl = templates.find((t) => t.id === e.target.value);
              if (tpl) {
                setFormat(tpl.format);
                handleCodeChange(tpl.code);
              }
            }}
            style={{
              background: "transparent",
              border: "none",
              color: "var(--secondary-text)",
              fontSize: 11.5,
              cursor: "pointer",
              maxWidth: 74,
            }}
          >
            <option value="">示例</option>
            {templates.map((t) => (
              <option key={t.id} value={t.id}>
                {t.name}
              </option>
            ))}
          </select>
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

      {/* Line-numbered Code Editor */}
      <div style={{ flex: 1, display: "flex", overflow: "hidden", position: "relative" }}>
        <div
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
        <textarea
          value={code}
          onChange={(e) => handleCodeChange(e.target.value)}
          spellCheck={false}
          style={{
            flex: 1,
            padding: "10px 10px",
            border: "none",
            outline: "none",
            resize: "none",
            background: "transparent",
            color: "var(--primary-text)",
            fontSize: 12,
            lineHeight: "20px",
            fontFamily: 'ui-monospace, "SF Mono", Menlo, Consolas, monospace',
            whiteSpace: "pre",
            overflow: "auto",
          }}
        />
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
