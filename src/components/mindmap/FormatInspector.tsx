import React, { useState } from "react";
import { AlignCenter, AlignLeft, AlignRight, Bold, Italic, RotateCcw, Strikethrough, Underline } from "lucide-react";
import { useAexusStore } from "../../store/useAexusStore";
import type { Sheet, SkeletonKey, Topic, TopicStyle } from "../../types/aexus";

interface Props {
  sheet: Sheet;
  selectedTopic: Topic | null;
  onUpdateTopic: (topicId: string, patch: Partial<Topic>) => void;
  onUpdateTopicStyle: (topicId: string, patch: Partial<TopicStyle>) => void;
  onUpdateSheet: (patch: Partial<Sheet>) => void;
}

const SHAPES: { id: string; label: string; svg: React.ReactNode }[] = [
  {
    id: "rounded",
    label: "圆角矩形",
    svg: <rect x="3" y="5" width="18" height="10" rx="3" fill="none" stroke="currentColor" strokeWidth="1.4" />,
  },
  {
    id: "rectangle",
    label: "矩形",
    svg: <rect x="3" y="5" width="18" height="10" rx="0.5" fill="none" stroke="currentColor" strokeWidth="1.4" />,
  },
  {
    id: "ellipse",
    label: "椭圆",
    svg: <ellipse cx="12" cy="10" rx="9" ry="5" fill="none" stroke="currentColor" strokeWidth="1.4" />,
  },
  {
    id: "diamond",
    label: "菱形",
    svg: <polygon points="12,4 21,10 12,16 3,10" fill="none" stroke="currentColor" strokeWidth="1.4" />,
  },
  {
    id: "pill",
    label: "胶囊",
    svg: <rect x="3" y="5" width="18" height="10" rx="5" fill="none" stroke="currentColor" strokeWidth="1.4" />,
  },
  {
    id: "parallelogram",
    label: "平行四边形",
    svg: <polygon points="6,5 21,5 18,15 3,15" fill="none" stroke="currentColor" strokeWidth="1.4" />,
  },
  {
    id: "hexagon",
    label: "六边形",
    svg: <polygon points="6,5 18,5 21,10 18,15 6,15 3,10" fill="none" stroke="currentColor" strokeWidth="1.4" />,
  },
  {
    id: "cloud",
    label: "云朵",
    svg: <path d="M6.5 14.5H17.5A3 3 0 0 0 18 8.7A4.2 4.2 0 0 0 10.2 6.8A3.2 3.2 0 0 0 6.5 14.5Z" fill="none" stroke="currentColor" strokeWidth="1.35" />,
  },
  {
    id: "bracket",
    label: "括号",
    svg: <path d="M8 5H5V15H8M16 5H19V15H16" fill="none" stroke="currentColor" strokeWidth="1.4" />,
  },
  {
    id: "callout",
    label: "对话框",
    svg: <path d="M4 5H20V13H11L7.5 16V13H4Z" fill="none" stroke="currentColor" strokeWidth="1.35" />,
  },
  {
    id: "underline",
    label: "下划线",
    svg: <><line x1="7" y1="9" x2="17" y2="9" stroke="currentColor" strokeWidth="1.2" opacity="0.55" /><line x1="4" y1="14" x2="20" y2="14" stroke="currentColor" strokeWidth="1.5" /></>,
  },
  {
    id: "none",
    label: "无边框",
    svg: <><line x1="6" y1="8.5" x2="18" y2="8.5" stroke="currentColor" strokeWidth="1.3" /><line x1="8" y1="12" x2="16" y2="12" stroke="currentColor" strokeWidth="1.3" opacity="0.6" /></>,
  },
];

const MAP_THEMES = [
  { id: "classic", name: "经典蓝韵", root: "#1E304B", accent: "#458FF4" },
  { id: "aurora", name: "极光青蓝", root: "#1A365D", accent: "#0EA5E9" },
  { id: "forest", name: "松林护眼", root: "#1E4620", accent: "#2E7D32" },
  { id: "business", name: "商务石墨", root: "#27272A", accent: "#6366F1" },
  { id: "warm", name: "暖纸书卷", root: "#5C3D2E", accent: "#C85A32" },
];

export const FormatInspector: React.FC<Props> = ({
  sheet,
  selectedTopic,
  onUpdateTopic,
  onUpdateTopicStyle,
  onUpdateSheet,
}) => {
  const { skeletons } = useAexusStore();
  const [tab, setTab] = useState<"style" | "map" | "structure">("style");
  const target = selectedTopic ?? sheet.root;

  const applyQuickStyle = (preset: "veryImportant" | "important" | "crossOut" | "default") => {
    if (preset === "veryImportant") {
      onUpdateTopicStyle(target.id, {
        fill: "#E64733",
        border: "#C93524",
        textColor: "#FFFFFF",
        bold: true,
        strikethrough: false,
      });
    } else if (preset === "important") {
      onUpdateTopicStyle(target.id, {
        fill: "#F59E0A",
        border: "#D98600",
        textColor: "#17171C",
        bold: true,
        strikethrough: false,
      });
    } else if (preset === "crossOut") {
      onUpdateTopicStyle(target.id, {
        fill: "#E5E7EB",
        border: "#9CA3AF",
        textColor: "#6B7280",
        strikethrough: true,
      });
    } else {
      onUpdateTopicStyle(target.id, {
        fill: null,
        border: null,
        textColor: null,
        bold: null,
        italic: null,
        underline: null,
        strikethrough: null,
      });
    }
  };

  return (
    <aside
      style={{
        position: "absolute",
        top: 12,
        right: 12,
        bottom: 48,
        width: 268,
        background: "var(--card-elevated)",
        border: "1px solid var(--card-border)",
        borderRadius: 14,
        boxShadow: "var(--shadow-popover)",
        display: "flex",
        flexDirection: "column",
        overflow: "hidden",
        zIndex: 30,
      }}
      onMouseDown={(e) => e.stopPropagation()}
    >
      {/* Top 3-Segment Control: 样式 | 导图 | 结构 (matches mindmap-inspector.png) */}
      <div style={{ padding: "10px 12px 8px", borderBottom: "1px solid var(--divider)" }}>
        <div className="segmented" style={{ width: "100%", display: "grid", gridTemplateColumns: "1fr 1fr 1fr" }}>
          <button className={tab === "style" ? "active" : ""} onClick={() => setTab("style")}>
            样式
          </button>
          <button className={tab === "map" ? "active" : ""} onClick={() => setTab("map")}>
            导图
          </button>
          <button className={tab === "structure" ? "active" : ""} onClick={() => setTab("structure")}>
            结构
          </button>
        </div>
      </div>

      <div style={{ flex: 1, overflowY: "auto", padding: "12px 14px 18px" }}>
        {tab === "style" && (
          <div style={{ display: "flex", flexDirection: "column", gap: 14 }}>
            <div>
              <div style={{ fontSize: 11, color: "var(--muted-text)" }}>
                {target.id === sheet.root.id ? "中心主题" : "选中主题"}
              </div>
              <div style={{ fontSize: 13, fontWeight: 600, marginTop: 2, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                {target.title}
              </div>
            </div>

            {/* Quick Styles */}
            <div>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 6 }}>快捷样式</div>
              <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 6 }}>
                <button
                  onClick={() => applyQuickStyle("veryImportant")}
                  style={{ height: 26, borderRadius: 6, background: "#E64733", color: "#FFF", fontSize: 11.5, fontWeight: 600 }}
                >
                  紧急
                </button>
                <button
                  onClick={() => applyQuickStyle("important")}
                  style={{ height: 26, borderRadius: 6, background: "#F59E0A", color: "#17171C", fontSize: 11.5, fontWeight: 600 }}
                >
                  重要
                </button>
                <button
                  onClick={() => applyQuickStyle("crossOut")}
                  style={{ height: 26, borderRadius: 6, background: "var(--subtle-surface)", color: "var(--muted-text)", fontSize: 11, textDecoration: "line-through", border: "1px solid var(--divider)" }}
                >
                  删除线
                </button>
                <button
                  onClick={() => applyQuickStyle("default")}
                  style={{ height: 26, borderRadius: 6, background: "var(--selection-fill)", color: "var(--accent)", fontSize: 11.5, fontWeight: 600, border: "1px solid var(--accent)" }}
                >
                  默认
                </button>
              </div>
            </div>

            {/* 12 Shapes 4x3 Vector Icon Grid (exact match with mindmap-inspector.png) */}
            <div>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 6 }}>形状</div>
              <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 6 }}>
                {SHAPES.map((s) => {
                  const active = (target.style.shape || "rounded") === s.id;
                  return (
                    <button
                      key={s.id}
                      title={s.label}
                      onClick={() => onUpdateTopicStyle(target.id, { shape: s.id })}
                      style={{
                        height: 30,
                        borderRadius: 6,
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "center",
                        background: active ? "var(--selection-fill)" : "var(--subtle-surface)",
                        border: active ? "1.5px solid var(--accent)" : "1px solid var(--divider)",
                        color: active ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      <svg width="24" height="20" viewBox="0 0 24 20">
                        {s.svg}
                      </svg>
                    </button>
                  );
                })}
              </div>
            </div>

            {/* Fill, Opacity, Border, LineWidth, LineStyle (matches mindmap-inspector.png) */}
            <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>填充</span>
                <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                  <input
                    type="color"
                    value={target.style.fill || "#1E304B"}
                    onChange={(e) => onUpdateTopicStyle(target.id, { fill: e.target.value })}
                    style={{ width: 54, height: 24, border: "1px solid var(--divider)", borderRadius: 6, background: "transparent", cursor: "pointer", padding: 1 }}
                  />
                  <button className="icon-btn" title="重置填充" onClick={() => onUpdateTopicStyle(target.id, { fill: null })}>
                    <RotateCcw size={12} />
                  </button>
                </div>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>不透明度</span>
                <select
                  value={target.style.fillOpacity ?? ""}
                  onChange={(e) =>
                    onUpdateTopicStyle(target.id, {
                      fillOpacity: e.target.value ? Number(e.target.value) : null,
                    })
                  }
                  style={{
                    width: 86,
                    height: 24,
                    borderRadius: 6,
                    border: "1px solid var(--card-border)",
                    background: "var(--subtle-surface)",
                    color: "var(--primary-text)",
                    fontSize: 11.5,
                    padding: "0 6px",
                  }}
                >
                  <option value="">自动</option>
                  <option value="1">100%</option>
                  <option value="0.85">85%</option>
                  <option value="0.65">65%</option>
                  <option value="0.4">40%</option>
                </select>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>边框</span>
                <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                  <input
                    type="color"
                    value={target.style.border || "#458FF4"}
                    onChange={(e) => onUpdateTopicStyle(target.id, { border: e.target.value })}
                    style={{ width: 54, height: 24, border: "1px solid var(--divider)", borderRadius: 6, background: "transparent", cursor: "pointer", padding: 1 }}
                  />
                  <button className="icon-btn" title="重置边框" onClick={() => onUpdateTopicStyle(target.id, { border: null })}>
                    <RotateCcw size={12} />
                  </button>
                </div>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>线宽</span>
                <select
                  value={target.style.borderWidth ?? ""}
                  onChange={(e) =>
                    onUpdateTopicStyle(target.id, {
                      borderWidth: e.target.value ? Number(e.target.value) : null,
                    })
                  }
                  style={{
                    width: 86,
                    height: 24,
                    borderRadius: 6,
                    border: "1px solid var(--card-border)",
                    background: "var(--subtle-surface)",
                    color: "var(--primary-text)",
                    fontSize: 11.5,
                    padding: "0 6px",
                  }}
                >
                  <option value="">自动</option>
                  <option value="1">1 pt</option>
                  <option value="2">2 pt</option>
                  <option value="3">3 pt</option>
                  <option value="4">4 pt</option>
                </select>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>线型</span>
                <select
                  value={target.style.borderDash ?? ""}
                  onChange={(e) =>
                    onUpdateTopicStyle(target.id, {
                      borderDash: e.target.value || null,
                    })
                  }
                  style={{
                    width: 86,
                    height: 24,
                    borderRadius: 6,
                    border: "1px solid var(--card-border)",
                    background: "var(--subtle-surface)",
                    color: "var(--primary-text)",
                    fontSize: 11.5,
                    padding: "0 6px",
                  }}
                >
                  <option value="">自动</option>
                  <option value="solid">实线</option>
                  <option value="dashed">虚线</option>
                  <option value="dotted">点线</option>
                </select>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>文字颜色</span>
                <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                  <input
                    type="color"
                    value={target.style.textColor || "#1C1C1E"}
                    onChange={(e) => onUpdateTopicStyle(target.id, { textColor: e.target.value })}
                    style={{ width: 54, height: 24, border: "1px solid var(--divider)", borderRadius: 6, background: "transparent", cursor: "pointer", padding: 1 }}
                  />
                  <button className="icon-btn" title="重置文字色" onClick={() => onUpdateTopicStyle(target.id, { textColor: null })}>
                    <RotateCcw size={12} />
                  </button>
                </div>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>字号</span>
                <input
                  type="number"
                  min={10}
                  max={36}
                  value={Math.round(target.style.fontSize ?? (target.id === sheet.root.id ? 20 : 14))}
                  onChange={(e) => onUpdateTopicStyle(target.id, { fontSize: Number(e.target.value) || 14 })}
                  style={{
                    width: 86,
                    height: 24,
                    borderRadius: 6,
                    border: "1px solid var(--card-border)",
                    background: "var(--subtle-surface)",
                    color: "var(--primary-text)",
                    padding: "0 6px",
                    textAlign: "center",
                    fontSize: 11.5,
                  }}
                />
              </div>
            </div>

            {/* Text Formatting BIUS & Align */}
            <div>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 6 }}>文字排版</div>
              <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 6, marginBottom: 8 }}>
                <button
                  className={`icon-btn ${target.style.bold ? "active" : ""}`}
                  style={{ border: "1px solid var(--divider)" }}
                  onClick={() => onUpdateTopicStyle(target.id, { bold: !target.style.bold })}
                >
                  <Bold size={13} />
                </button>
                <button
                  className={`icon-btn ${target.style.italic ? "active" : ""}`}
                  style={{ border: "1px solid var(--divider)" }}
                  onClick={() => onUpdateTopicStyle(target.id, { italic: !target.style.italic })}
                >
                  <Italic size={13} />
                </button>
                <button
                  className={`icon-btn ${target.style.underline ? "active" : ""}`}
                  style={{ border: "1px solid var(--divider)" }}
                  onClick={() => onUpdateTopicStyle(target.id, { underline: !target.style.underline })}
                >
                  <Underline size={13} />
                </button>
                <button
                  className={`icon-btn ${target.style.strikethrough ? "active" : ""}`}
                  style={{ border: "1px solid var(--divider)" }}
                  onClick={() => onUpdateTopicStyle(target.id, { strikethrough: !target.style.strikethrough })}
                >
                  <Strikethrough size={13} />
                </button>
              </div>
              <div style={{ display: "grid", gridTemplateColumns: "repeat(3, 1fr)", gap: 6 }}>
                {(["left", "center", "right"] as const).map((al) => (
                  <button
                    key={al}
                    className={`icon-btn ${(target.style.textAlignment ?? "left") === al ? "active" : ""}`}
                    style={{ border: "1px solid var(--divider)" }}
                    onClick={() => onUpdateTopicStyle(target.id, { textAlignment: al })}
                  >
                    {al === "left" ? <AlignLeft size={13} /> : al === "center" ? <AlignCenter size={13} /> : <AlignRight size={13} />}
                  </button>
                ))}
              </div>
            </div>

            {/* Topic Notes & Labels Editor */}
            <div>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 4 }}>卡片批注 / 摘录正文</div>
              <textarea
                value={target.notes}
                onChange={(e) => onUpdateTopic(target.id, { notes: e.target.value })}
                rows={4}
                placeholder="输入批注、挖空 {{c1::关键词}} 或公式..."
                style={{
                  width: "100%",
                  borderRadius: 7,
                  border: "1px solid var(--card-border)",
                  background: "var(--subtle-surface)",
                  color: "var(--primary-text)",
                  padding: 8,
                  fontSize: 12,
                  resize: "vertical",
                }}
              />
            </div>
          </div>
        )}

        {tab === "map" && (
          <div style={{ display: "flex", flexDirection: "column", gap: 14 }}>
            <div>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 8 }}>导图配色主题</div>
              <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
                {MAP_THEMES.map((t) => {
                  const active = sheet.theme === t.id;
                  return (
                    <button
                      key={t.id}
                      onClick={() => onUpdateSheet({ theme: t.id })}
                      style={{
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "space-between",
                        padding: "8px 10px",
                        borderRadius: 8,
                        background: active ? "var(--selection-fill)" : "var(--subtle-surface)",
                        border: active ? "1.5px solid var(--accent)" : "1px solid var(--divider)",
                      }}
                    >
                      <span style={{ fontSize: 12.5, fontWeight: active ? 600 : 400 }}>{t.name}</span>
                      <span style={{ display: "flex", gap: 4 }}>
                        <span style={{ width: 14, height: 14, borderRadius: 4, background: t.root }} />
                        <span style={{ width: 14, height: 14, borderRadius: 4, background: t.accent }} />
                      </span>
                    </button>
                  );
                })}
              </div>
            </div>

            <label style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12.5, cursor: "pointer" }}>
              <span>彩虹分支配色</span>
              <input
                type="checkbox"
                checked={sheet.options.rainbow}
                onChange={(e) => onUpdateSheet({ options: { ...sheet.options, rainbow: e.target.checked } })}
              />
            </label>
            <label style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12.5, cursor: "pointer" }}>
              <span>紧凑间距布局</span>
              <input
                type="checkbox"
                checked={sheet.options.compact}
                onChange={(e) => onUpdateSheet({ options: { ...sheet.options, compact: e.target.checked } })}
              />
            </label>
            <label style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12.5, cursor: "pointer" }}>
              <span>渐细锥形分支</span>
              <input
                type="checkbox"
                checked={sheet.taperedDefault}
                onChange={(e) => onUpdateSheet({ taperedDefault: e.target.checked })}
              />
            </label>
          </div>
        )}

        {tab === "structure" && (
          <div style={{ display: "flex", flexDirection: "column", gap: 12 }}>
            <div>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 6 }}>
                全局画布骨架（23 种结构）
              </div>
              <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 6 }}>
                {skeletons.map((sk) => {
                  const active = sheet.skeleton === sk.key;
                  return (
                    <button
                      key={sk.key}
                      onClick={() => onUpdateSheet({ skeleton: sk.key })}
                      style={{
                        padding: "7px 8px",
                        borderRadius: 7,
                        fontSize: 11,
                        textAlign: "left",
                        background: active ? "var(--selection-fill)" : "var(--subtle-surface)",
                        border: active ? "1.5px solid var(--accent)" : "1px solid var(--divider)",
                        color: active ? "var(--accent)" : "var(--primary-text)",
                        fontWeight: active ? 600 : 400,
                      }}
                    >
                      {sk.title}
                    </button>
                  );
                })}
              </div>
            </div>

            {selectedTopic && selectedTopic.id !== sheet.root.id && (
              <div style={{ borderTop: "1px solid var(--divider)", paddingTop: 10 }}>
                <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 6 }}>
                  混排子骨架（仅作用于「{selectedTopic.title.slice(0, 12)}」）
                </div>
                <select
                  value={selectedTopic.skeleton ?? ""}
                  onChange={(e) =>
                    onUpdateTopic(selectedTopic.id, {
                      skeleton: (e.target.value || null) as SkeletonKey | null,
                    })
                  }
                  style={{
                    width: "100%",
                    height: 30,
                    borderRadius: 6,
                    border: "1px solid var(--card-border)",
                    background: "var(--subtle-surface)",
                    color: "var(--primary-text)",
                    padding: "0 8px",
                    fontSize: 12,
                  }}
                >
                  <option value="">继承父级骨架</option>
                  {skeletons.map((sk) => (
                    <option key={sk.key} value={sk.key}>
                      {sk.title}
                    </option>
                  ))}
                </select>
              </div>
            )}
          </div>
        )}
      </div>
    </aside>
  );
};
