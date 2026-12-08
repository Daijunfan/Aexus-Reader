import React, { useMemo, useState } from "react";
import {
  AlignCenter,
  AlignLeft,
  AlignRight,
  Bold,
  Check,
  Italic,
  RotateCcw,
  Search,
  Strikethrough,
  Underline,
} from "lucide-react";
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
  { id: "rounded", label: "圆角矩形", svg: <rect x="3" y="5" width="18" height="10" rx="3" fill="none" stroke="currentColor" strokeWidth="1.4" /> },
  { id: "rectangle", label: "矩形", svg: <rect x="3" y="5" width="18" height="10" rx="0.5" fill="none" stroke="currentColor" strokeWidth="1.4" /> },
  { id: "ellipse", label: "椭圆", svg: <ellipse cx="12" cy="10" rx="9" ry="5" fill="none" stroke="currentColor" strokeWidth="1.4" /> },
  { id: "diamond", label: "菱形", svg: <polygon points="12,4 21,10 12,16 3,10" fill="none" stroke="currentColor" strokeWidth="1.4" /> },
  { id: "pill", label: "胶囊", svg: <rect x="3" y="5" width="18" height="10" rx="5" fill="none" stroke="currentColor" strokeWidth="1.4" /> },
  { id: "parallelogram", label: "平行四边形", svg: <polygon points="6,5 21,5 18,15 3,15" fill="none" stroke="currentColor" strokeWidth="1.4" /> },
  { id: "hexagon", label: "六边形", svg: <polygon points="6,5 18,5 21,10 18,15 6,15 3,10" fill="none" stroke="currentColor" strokeWidth="1.4" /> },
  { id: "cloud", label: "云朵", svg: <path d="M6.5 14.5H17.5A3 3 0 0 0 18 8.7A4.2 4.2 0 0 0 10.2 6.8A3.2 3.2 0 0 0 6.5 14.5Z" fill="none" stroke="currentColor" strokeWidth="1.35" /> },
  { id: "bracket", label: "括号", svg: <path d="M8 5H5V15H8M16 5H19V15H16" fill="none" stroke="currentColor" strokeWidth="1.4" /> },
  { id: "callout", label: "对话框", svg: <path d="M4 5H20V13H11L7.5 16V13H4Z" fill="none" stroke="currentColor" strokeWidth="1.35" /> },
  { id: "underline", label: "下划线", svg: <><line x1="7" y1="9" x2="17" y2="9" stroke="currentColor" strokeWidth="1.2" opacity="0.55" /><line x1="4" y1="14" x2="20" y2="14" stroke="currentColor" strokeWidth="1.5" /></> },
  { id: "none", label: "无边框", svg: <><line x1="6" y1="8.5" x2="18" y2="8.5" stroke="currentColor" strokeWidth="1.3" /><line x1="8" y1="12" x2="16" y2="12" stroke="currentColor" strokeWidth="1.3" opacity="0.6" /></> },
];

const MAP_THEMES = [
  { id: "classic", name: "经典蓝韵", bg: "#F5F6F8", root: "#1E304B", branches: ["#E06C75", "#458FF4", "#3BB273"] },
  { id: "aurora", name: "极光青蓝", bg: "#F2F7FA", root: "#0F3D5E", branches: ["#0EA5E9", "#14B8A6", "#6366F1"] },
  { id: "forest", name: "松林护眼", bg: "#EEF5EC", root: "#1E4620", branches: ["#2E7D32", "#558B2F", "#00796B"] },
  { id: "business", name: "商务石墨", bg: "#F4F4F5", root: "#27272A", branches: ["#52525B", "#6366F1", "#0F766E"] },
  { id: "warm", name: "暖纸书卷", bg: "#FAF4E8", root: "#5C3D2E", branches: ["#C85A32", "#B7791F", "#744210"] },
];

function skeletonCategory(key: string): string {
  if (key.includes("fishbone")) return "因果鱼骨";
  if (key.includes("timeline")) return "时间轴";
  if (key.includes("matrix") || key.includes("table")) return "矩阵表格";
  if (key.includes("org") || key.includes("tree") || key.includes("bracket") || key.includes("logic")) return "层级结构";
  return "思维导图";
}

function renderSkeletonDiagram(key: string): React.ReactNode {
  if (key.includes("org")) {
    return (
      <svg width="46" height="28" viewBox="0 0 46 28">
        <rect x="17" y="2" width="12" height="6" rx="1.5" fill="currentColor" opacity="0.85" />
        <path d="M23 8 V13 M9 13 H37 M9 13 V18 M23 13 V18 M37 13 V18" stroke="currentColor" strokeWidth="1.1" fill="none" opacity="0.55" />
        <rect x="4" y="18" width="10" height="6" rx="1.5" fill="currentColor" opacity="0.4" />
        <rect x="18" y="18" width="10" height="6" rx="1.5" fill="currentColor" opacity="0.4" />
        <rect x="32" y="18" width="10" height="6" rx="1.5" fill="currentColor" opacity="0.4" />
      </svg>
    );
  }
  if (key.includes("fishbone")) {
    return (
      <svg width="46" height="28" viewBox="0 0 46 28">
        <line x1="6" y1="14" x2="36" y2="14" stroke="currentColor" strokeWidth="1.4" opacity="0.8" />
        <polygon points="36,10 43,14 36,18" fill="currentColor" opacity="0.85" />
        <line x1="16" y1="14" x2="11" y2="5" stroke="currentColor" strokeWidth="1.1" opacity="0.55" />
        <line x1="27" y1="14" x2="22" y2="5" stroke="currentColor" strokeWidth="1.1" opacity="0.55" />
        <line x1="16" y1="14" x2="11" y2="23" stroke="currentColor" strokeWidth="1.1" opacity="0.55" />
        <line x1="27" y1="14" x2="22" y2="23" stroke="currentColor" strokeWidth="1.1" opacity="0.55" />
      </svg>
    );
  }
  if (key.includes("timeline")) {
    return (
      <svg width="46" height="28" viewBox="0 0 46 28">
        <line x1="4" y1="14" x2="42" y2="14" stroke="currentColor" strokeWidth="1.3" opacity="0.7" />
        <circle cx="11" cy="14" r="2.2" fill="currentColor" />
        <circle cx="23" cy="14" r="2.2" fill="currentColor" />
        <circle cx="35" cy="14" r="2.2" fill="currentColor" />
        <rect x="7" y="4" width="8" height="5" rx="1" fill="currentColor" opacity="0.4" />
        <rect x="19" y="19" width="8" height="5" rx="1" fill="currentColor" opacity="0.4" />
        <rect x="31" y="4" width="8" height="5" rx="1" fill="currentColor" opacity="0.4" />
      </svg>
    );
  }
  if (key.includes("matrix") || key.includes("table")) {
    return (
      <svg width="46" height="28" viewBox="0 0 46 28">
        <rect x="5" y="4" width="36" height="20" rx="2" fill="none" stroke="currentColor" strokeWidth="1.1" opacity="0.7" />
        <line x1="5" y1="10" x2="41" y2="10" stroke="currentColor" strokeWidth="1" opacity="0.5" />
        <line x1="5" y1="17" x2="41" y2="17" stroke="currentColor" strokeWidth="1" opacity="0.4" />
        <line x1="17" y1="4" x2="17" y2="24" stroke="currentColor" strokeWidth="1" opacity="0.5" />
        <line x1="29" y1="4" x2="29" y2="24" stroke="currentColor" strokeWidth="1" opacity="0.4" />
      </svg>
    );
  }
  if (key.includes("tree") || key.includes("logic") || key.includes("bracket")) {
    return (
      <svg width="46" height="28" viewBox="0 0 46 28">
        <rect x="4" y="10" width="11" height="8" rx="2" fill="currentColor" opacity="0.85" />
        <path d="M15 14 H22 M22 6 V22 M22 6 H28 M22 14 H28 M22 22 H28" stroke="currentColor" strokeWidth="1.1" fill="none" opacity="0.55" />
        <rect x="28" y="3.5" width="13" height="5" rx="1.5" fill="currentColor" opacity="0.4" />
        <rect x="28" y="11.5" width="13" height="5" rx="1.5" fill="currentColor" opacity="0.4" />
        <rect x="28" y="19.5" width="13" height="5" rx="1.5" fill="currentColor" opacity="0.4" />
      </svg>
    );
  }
  return (
    <svg width="46" height="28" viewBox="0 0 46 28">
      <rect x="17" y="10" width="12" height="8" rx="2.5" fill="currentColor" opacity="0.85" />
      <path d="M17 14 C13 14 13 7 9 7 M17 14 C13 14 13 21 9 21 M29 14 C33 14 33 7 37 7 M29 14 C33 14 33 21 37 21" stroke="currentColor" strokeWidth="1.1" fill="none" opacity="0.55" />
      <rect x="2" y="4.5" width="8" height="5" rx="1.5" fill="currentColor" opacity="0.4" />
      <rect x="2" y="18.5" width="8" height="5" rx="1.5" fill="currentColor" opacity="0.4" />
      <rect x="36" y="4.5" width="8" height="5" rx="1.5" fill="currentColor" opacity="0.4" />
      <rect x="36" y="18.5" width="8" height="5" rx="1.5" fill="currentColor" opacity="0.4" />
    </svg>
  );
}

export const FormatInspector: React.FC<Props> = ({
  sheet,
  selectedTopic,
  onUpdateTopic,
  onUpdateTopicStyle,
  onUpdateSheet,
}) => {
  const { skeletons, showToast } = useAexusStore();
  const [tab, setTab] = useState<"style" | "map" | "structure">("style");
  const [structureScope, setStructureScope] = useState<"map" | "branch">("map");
  const [structureSearch, setStructureSearch] = useState("");
  const [copiedStyle, setCopiedStyle] = useState<TopicStyle | null>(null);
  const [textCase, setTextCase] = useState<"normal" | "upper" | "lower">("normal");
  const target = selectedTopic ?? sheet.root;

  const applyQuickStyle = (preset: "veryImportant" | "important" | "crossOut" | "default") => {
    if (preset === "veryImportant") {
      onUpdateTopicStyle(target.id, { fill: "#E64733", border: "#C93524", textColor: "#FFFFFF", bold: true, strikethrough: false });
    } else if (preset === "important") {
      onUpdateTopicStyle(target.id, { fill: "#F59E0A", border: "#D98600", textColor: "#17171C", bold: true, strikethrough: false });
    } else if (preset === "crossOut") {
      onUpdateTopicStyle(target.id, { fill: "#E5E7EB", border: "#9CA3AF", textColor: "#6B7280", strikethrough: true });
    } else {
      onUpdateTopicStyle(target.id, { fill: null, border: null, textColor: null, bold: null, italic: null, underline: null, strikethrough: null, lineStyle: "curve", tapered: false, handDrawn: false });
    }
  };

  const groupedSkeletons = useMemo(() => {
    const q = structureSearch.trim().toLowerCase();
    const groups = new Map<string, typeof skeletons>();
    ["思维导图", "层级结构", "时间轴", "因果鱼骨", "矩阵表格"].forEach((g) => groups.set(g, []));
    skeletons
      .filter((sk) => !q || sk.title.toLowerCase().includes(q) || sk.key.toLowerCase().includes(q))
      .forEach((sk) => {
        const g = skeletonCategory(sk.key);
        groups.get(g)?.push(sk);
      });
    return Array.from(groups.entries()).filter(([, list]) => list.length > 0);
  }, [skeletons, structureSearch]);

  const inputStyle: React.CSSProperties = {
    height: 24,
    borderRadius: 6,
    border: "0.5px solid var(--card-border)",
    background: "var(--subtle-surface)",
    color: "var(--primary-text)",
    fontSize: 11.5,
    padding: "0 6px",
  };

  return (
    <aside
      style={{
        position: "absolute",
        top: 10,
        right: 10,
        bottom: 52,
        width: 264,
        background: "var(--card-elevated)",
        border: "0.5px solid var(--card-border)",
        borderRadius: 12,
        boxShadow: "var(--shadow-popover)",
        display: "flex",
        flexDirection: "column",
        overflow: "hidden",
        zIndex: 30,
      }}
      onMouseDown={(e) => e.stopPropagation()}
    >
      {/* Top 3-Segment Control: 样式 | 导图 | 结构 (exact match with mindmap-inspector.png) */}
      <div style={{ padding: "10px 12px 8px", borderBottom: "0.5px solid var(--divider)" }}>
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

      <div style={{ flex: 1, overflowY: "auto", padding: "12px 13px 16px" }}>
        {tab === "style" && (
          <div style={{ display: "flex", flexDirection: "column", gap: 13 }}>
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
              <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 5 }}>
                <button onClick={() => applyQuickStyle("veryImportant")} style={{ height: 26, borderRadius: 6, background: "#E64733", color: "#FFF", fontSize: 11.5, fontWeight: 600 }}>
                  紧急
                </button>
                <button onClick={() => applyQuickStyle("important")} style={{ height: 26, borderRadius: 6, background: "#F59E0A", color: "#17171C", fontSize: 11.5, fontWeight: 600 }}>
                  重要
                </button>
                <button onClick={() => applyQuickStyle("crossOut")} style={{ height: 26, borderRadius: 6, background: "var(--subtle-surface)", color: "var(--muted-text)", fontSize: 11, textDecoration: "line-through", border: "0.5px solid var(--divider)" }}>
                  删除线
                </button>
                <button onClick={() => applyQuickStyle("default")} style={{ height: 26, borderRadius: 6, background: "var(--selection-fill)", color: "var(--accent)", fontSize: 11.5, fontWeight: 600, border: "1px solid var(--accent)" }}>
                  默认
                </button>
              </div>
            </div>

            {/* 12 Shapes 4x3 Vector Grid */}
            <div>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 6 }}>形状</div>
              <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 5 }}>
                {SHAPES.map((s) => {
                  const active = (target.style.shape || "rounded") === s.id;
                  return (
                    <button
                      key={s.id}
                      title={s.label}
                      onClick={() => onUpdateTopicStyle(target.id, { shape: s.id })}
                      style={{
                        height: 28,
                        borderRadius: 6,
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "center",
                        background: active ? "var(--selection-fill)" : "var(--subtle-surface)",
                        border: active ? "1.5px solid var(--accent)" : "0.5px solid var(--divider)",
                        color: active ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      <svg width="24" height="20" viewBox="0 0 24 20">{s.svg}</svg>
                    </button>
                  );
                })}
              </div>
            </div>

            {/* Fill, Opacity, Border, Width, Dash */}
            <div style={{ display: "flex", flexDirection: "column", gap: 7 }}>
              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>填充</span>
                <div style={{ display: "flex", alignItems: "center", gap: 5 }}>
                  <input type="color" value={target.style.fill || "#1E304B"} onChange={(e) => onUpdateTopicStyle(target.id, { fill: e.target.value })} style={{ width: 58, height: 23, border: "0.5px solid var(--divider)", borderRadius: 5, background: "transparent", cursor: "pointer", padding: 1 }} />
                  <button className="icon-btn" style={{ width: 20, height: 20 }} title="重置填充" onClick={() => onUpdateTopicStyle(target.id, { fill: null })}><RotateCcw size={11.5} /></button>
                </div>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>不透明度</span>
                <select value={target.style.fillOpacity ?? ""} onChange={(e) => onUpdateTopicStyle(target.id, { fillOpacity: e.target.value ? Number(e.target.value) : null })} style={{ ...inputStyle, width: 88 }}>
                  <option value="">自动</option>
                  <option value="1">100%</option>
                  <option value="0.85">85%</option>
                  <option value="0.65">65%</option>
                  <option value="0.4">40%</option>
                </select>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>边框</span>
                <div style={{ display: "flex", alignItems: "center", gap: 5 }}>
                  <input type="color" value={target.style.border || "#458FF4"} onChange={(e) => onUpdateTopicStyle(target.id, { border: e.target.value })} style={{ width: 58, height: 23, border: "0.5px solid var(--divider)", borderRadius: 5, background: "transparent", cursor: "pointer", padding: 1 }} />
                  <button className="icon-btn" style={{ width: 20, height: 20 }} title="重置边框" onClick={() => onUpdateTopicStyle(target.id, { border: null })}><RotateCcw size={11.5} /></button>
                </div>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>线宽</span>
                <select value={target.style.borderWidth ?? ""} onChange={(e) => onUpdateTopicStyle(target.id, { borderWidth: e.target.value ? Number(e.target.value) : null })} style={{ ...inputStyle, width: 88 }}>
                  <option value="">自动</option>
                  <option value="1">1 pt</option>
                  <option value="2">2 pt</option>
                  <option value="3">3 pt</option>
                  <option value="4">4 pt</option>
                </select>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>线型</span>
                <select value={target.style.borderDash ?? ""} onChange={(e) => onUpdateTopicStyle(target.id, { borderDash: e.target.value || null })} style={{ ...inputStyle, width: 88 }}>
                  <option value="">自动</option>
                  <option value="solid">实线</option>
                  <option value="dashed">虚线</option>
                  <option value="dotted">点线</option>
                </select>
              </div>
            </div>

            <div style={{ height: 0.5, background: "var(--divider)" }} />

            {/* Typography Section (exact 1:1 with mindmap-inspector.png!) */}
            <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)" }}>文字</div>
              <div style={{ display: "grid", gridTemplateColumns: "1fr 74px", gap: 6 }}>
                <select value={target.style.fontName ?? ""} onChange={(e) => onUpdateTopicStyle(target.id, { fontName: e.target.value || null })} style={inputStyle}>
                  <option value="">系统默认</option>
                  <option value="PingFang SC">苹方黑体</option>
                  <option value="Songti SC">宋体衬线</option>
                  <option value="Menlo">等宽代码</option>
                </select>
                <select value={target.style.fontSize ?? ""} onChange={(e) => onUpdateTopicStyle(target.id, { fontSize: e.target.value ? Number(e.target.value) : null })} style={inputStyle}>
                  <option value="">自动</option>
                  {[11, 12, 13, 14, 16, 18, 20, 24, 28].map((sz) => (
                    <option key={sz} value={sz}>{sz} pt</option>
                  ))}
                </select>
              </div>

              <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 5 }}>
                <button className={`icon-btn ${target.style.bold ? "active" : ""}`} style={{ height: 28, border: "0.5px solid var(--divider)" }} onClick={() => onUpdateTopicStyle(target.id, { bold: !target.style.bold })}><Bold size={13} /></button>
                <button className={`icon-btn ${target.style.italic ? "active" : ""}`} style={{ height: 28, border: "0.5px solid var(--divider)" }} onClick={() => onUpdateTopicStyle(target.id, { italic: !target.style.italic })}><Italic size={13} /></button>
                <button className={`icon-btn ${target.style.underline ? "active" : ""}`} style={{ height: 28, border: "0.5px solid var(--divider)" }} onClick={() => onUpdateTopicStyle(target.id, { underline: !target.style.underline })}><Underline size={13} /></button>
                <button className={`icon-btn ${target.style.strikethrough ? "active" : ""}`} style={{ height: 28, border: "0.5px solid var(--divider)" }} onClick={() => onUpdateTopicStyle(target.id, { strikethrough: !target.style.strikethrough })}><Strikethrough size={13} /></button>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>对齐</span>
                <div style={{ display: "grid", gridTemplateColumns: "repeat(3, 30px)", gap: 4 }}>
                  {(["left", "center", "right"] as const).map((al) => (
                    <button key={al} className={`icon-btn ${(target.style.textAlignment ?? "left") === al ? "active" : ""}`} style={{ height: 26, border: "0.5px solid var(--divider)" }} onClick={() => onUpdateTopicStyle(target.id, { textAlignment: al })}>
                      {al === "left" ? <AlignLeft size={12.5} /> : al === "center" ? <AlignCenter size={12.5} /> : <AlignRight size={12.5} />}
                    </button>
                  ))}
                </div>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>大小写</span>
                <div style={{ display: "grid", gridTemplateColumns: "repeat(3, 30px)", gap: 4 }}>
                  {(
                    [
                      ["normal", "Aa"],
                      ["upper", "AA"],
                      ["lower", "aa"],
                    ] as const
                  ).map(([c, lbl]) => (
                    <button
                      key={c}
                      onClick={() => {
                        setTextCase(c);
                        if (c === "upper") onUpdateTopic(target.id, { title: target.title.toUpperCase() });
                        else if (c === "lower") onUpdateTopic(target.id, { title: target.title.toLowerCase() });
                      }}
                      style={{
                        height: 26,
                        borderRadius: 5,
                        fontSize: 11,
                        border: textCase === c ? "1px solid var(--accent)" : "0.5px solid var(--divider)",
                        background: textCase === c ? "var(--selection-fill)" : "var(--subtle-surface)",
                        color: textCase === c ? "var(--accent)" : "var(--primary-text)",
                      }}
                    >
                      {lbl}
                    </button>
                  ))}
                </div>
              </div>

              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>文字颜色</span>
                <div style={{ display: "flex", alignItems: "center", gap: 5 }}>
                  <input type="color" value={target.style.textColor || "#1C1C1E"} onChange={(e) => onUpdateTopicStyle(target.id, { textColor: e.target.value })} style={{ width: 58, height: 23, border: "0.5px solid var(--divider)", borderRadius: 5, background: "transparent", cursor: "pointer", padding: 1 }} />
                  <button className="icon-btn" style={{ width: 20, height: 20 }} title="重置文字色" onClick={() => onUpdateTopicStyle(target.id, { textColor: null })}><RotateCcw size={11.5} /></button>
                </div>
              </div>
            </div>

            <div style={{ height: 0.5, background: "var(--divider)" }} />

            {/* Branch Section (`分支` from Inspector.swift:406-447!) */}
            <div style={{ display: "flex", flexDirection: "column", gap: 7 }}>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)" }}>分支</div>
              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>连线形状</span>
                <select value={target.style.lineStyle || "curve"} onChange={(e) => onUpdateTopicStyle(target.id, { lineStyle: e.target.value })} style={{ ...inputStyle, width: 88 }}>
                  <option value="curve">平滑曲线</option>
                  <option value="elbow">直角折线</option>
                  <option value="straight">直线</option>
                </select>
              </div>
              <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12 }}>
                <span>分支线宽</span>
                <select value={target.style.lineWidth ?? 2} onChange={(e) => onUpdateTopicStyle(target.id, { lineWidth: Number(e.target.value) })} style={{ ...inputStyle, width: 88 }}>
                  <option value="1">1 pt</option>
                  <option value="2">2 pt</option>
                  <option value="3">3 pt</option>
                  <option value="4">4 pt</option>
                </select>
              </div>
              <label style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12, cursor: "pointer" }}>
                <span>渐细分支</span>
                <input type="checkbox" checked={Boolean(target.style.tapered)} onChange={(e) => onUpdateTopicStyle(target.id, { tapered: e.target.checked })} />
              </label>
              <label style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 12, cursor: "pointer" }}>
                <span>手绘风格</span>
                <input type="checkbox" checked={Boolean(target.style.handDrawn)} onChange={(e) => onUpdateTopicStyle(target.id, { handDrawn: e.target.checked })} />
              </label>
            </div>

            <div style={{ height: 0.5, background: "var(--divider)" }} />

            {/* Details: Notes & Style Clipboard Actions */}
            <div>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 4 }}>卡片批注 / 摘录正文</div>
              <textarea
                value={target.notes}
                onChange={(e) => onUpdateTopic(target.id, { notes: e.target.value })}
                rows={3}
                placeholder="输入批注、挖空 {{c1::关键词}} 或公式..."
                style={{ width: "100%", borderRadius: 6, border: "0.5px solid var(--card-border)", background: "var(--subtle-surface)", color: "var(--primary-text)", padding: 7, fontSize: 12, resize: "vertical" }}
              />
            </div>

            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 6 }}>
              <button
                className="pill-btn subtle"
                style={{ height: 26, fontSize: 11.5, justifyContent: "center" }}
                onClick={() => {
                  setCopiedStyle({ ...target.style });
                  showToast("已复制当前主题样式");
                }}
              >
                复制样式
              </button>
              <button
                disabled={!copiedStyle}
                className="pill-btn subtle"
                style={{ height: 26, fontSize: 11.5, justifyContent: "center" }}
                onClick={() => {
                  if (!copiedStyle) return;
                  onUpdateTopicStyle(target.id, copiedStyle);
                  showToast("已粘贴样式");
                }}
              >
                粘贴样式
              </button>
            </div>
            <button
              className="pill-btn subtle"
              style={{ height: 26, fontSize: 11.5, justifyContent: "center", width: "100%" }}
              onClick={() => applyQuickStyle("default")}
            >
              重置默认样式
            </button>
          </div>
        )}

        {tab === "map" && (
          <div style={{ display: "flex", flexDirection: "column", gap: 13 }}>
            <div>
              <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 8 }}>导图配色方案</div>
              <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 8 }}>
                {MAP_THEMES.map((t) => {
                  const active = sheet.theme === t.id;
                  return (
                    <button
                      key={t.id}
                      onClick={() => onUpdateSheet({ theme: t.id })}
                      style={{
                        borderRadius: 8,
                        overflow: "hidden",
                        border: active ? "1.5px solid var(--accent)" : "0.5px solid var(--divider)",
                        background: "var(--subtle-surface)",
                        padding: 0,
                        position: "relative",
                      }}
                    >
                      <div style={{ height: 48, background: t.bg, display: "flex", alignItems: "center", justifyContent: "center" }}>
                        <svg width="86" height="38" viewBox="0 0 86 38">
                          <rect x="6" y="13" width="24" height="12" rx="3" fill={t.root} />
                          <path d="M30 19 C40 19 40 7 50 7" stroke={t.branches[0]} strokeWidth="1.5" fill="none" />
                          <path d="M30 19 H50" stroke={t.branches[1]} strokeWidth="1.5" fill="none" />
                          <path d="M30 19 C40 19 40 31 50 31" stroke={t.branches[2]} strokeWidth="1.5" fill="none" />
                          <rect x="50" y="3" width="28" height="8" rx="2" fill={t.branches[0]} opacity="0.88" />
                          <rect x="50" y="15" width="28" height="8" rx="2" fill={t.branches[1]} opacity="0.88" />
                          <rect x="50" y="27" width="28" height="8" rx="2" fill={t.branches[2]} opacity="0.88" />
                        </svg>
                      </div>
                      <div style={{ padding: "5px 6px", fontSize: 11, fontWeight: active ? 600 : 400, color: active ? "var(--accent)" : "var(--primary-text)", display: "flex", alignItems: "center", justifyContent: "space-between" }}>
                        <span>{t.name}</span>
                        {active && <Check size={11} color="var(--accent)" />}
                      </div>
                    </button>
                  );
                })}
              </div>
            </div>

            <div style={{ height: 0.5, background: "var(--divider)" }} />

            <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
              <label style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12, cursor: "pointer" }}>
                <span>彩虹分支配色</span>
                <input type="checkbox" checked={sheet.options.rainbow} onChange={(e) => onUpdateSheet({ options: { ...sheet.options, rainbow: e.target.checked } })} />
              </label>
              <label style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12, cursor: "pointer" }}>
                <span>自动平衡布局</span>
                <input type="checkbox" checked={sheet.options.autoBalance} onChange={(e) => onUpdateSheet({ options: { ...sheet.options, autoBalance: e.target.checked } })} />
              </label>
              <label style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12, cursor: "pointer" }}>
                <span>紧凑间距导图</span>
                <input type="checkbox" checked={sheet.options.compact} onChange={(e) => onUpdateSheet({ options: { ...sheet.options, compact: e.target.checked } })} />
              </label>
              <label style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12, cursor: "pointer" }}>
                <span>渐细锥形分支</span>
                <input type="checkbox" checked={sheet.taperedDefault} onChange={(e) => onUpdateSheet({ taperedDefault: e.target.checked })} />
              </label>
              <label style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12, cursor: "pointer" }}>
                <span>自动层级编号</span>
                <input type="checkbox" checked={sheet.options.numbering} onChange={(e) => onUpdateSheet({ options: { ...sheet.options, numbering: e.target.checked } })} />
              </label>
              <label style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 12, cursor: "pointer" }}>
                <span>允许主题重叠</span>
                <input type="checkbox" checked={sheet.allowOverlap} onChange={(e) => onUpdateSheet({ allowOverlap: e.target.checked })} />
              </label>
            </div>

            <div style={{ height: 0.5, background: "var(--divider)" }} />

            <div>
              <div style={{ fontSize: 11, color: "var(--muted-text)", marginBottom: 4 }}>画布名称</div>
              <input
                value={sheet.title}
                onChange={(e) => onUpdateSheet({ title: e.target.value })}
                style={{ ...inputStyle, width: "100%", height: 28 }}
              />
            </div>
          </div>
        )}

        {tab === "structure" && (
          <div style={{ display: "flex", flexDirection: "column", gap: 10 }}>
            {/* Scope Segmented Toggle: 全图 | 当前分支 (`Inspector.swift:1374-1544`) */}
            <div className="segmented" style={{ width: "100%", display: "grid", gridTemplateColumns: "1fr 1fr" }}>
              <button className={structureScope === "map" ? "active" : ""} onClick={() => setStructureScope("map")}>
                全图骨架
              </button>
              <button
                className={structureScope === "branch" ? "active" : ""}
                disabled={!selectedTopic || selectedTopic.id === sheet.root.id}
                onClick={() => setStructureScope("branch")}
              >
                当前分支
              </button>
            </div>

            {/* Search Skeletons */}
            <div style={{ display: "flex", alignItems: "center", gap: 6, height: 26, padding: "0 8px", borderRadius: 6, background: "var(--subtle-surface)", border: "0.5px solid var(--divider)" }}>
              <Search size={12} color="var(--muted-text)" />
              <input
                value={structureSearch}
                onChange={(e) => setStructureSearch(e.target.value)}
                placeholder="搜索 23 种结构…"
                style={{ flex: 1, border: "none", background: "transparent", outline: "none", fontSize: 11.5, color: "var(--primary-text)" }}
              />
            </div>

            {structureScope === "branch" && selectedTopic && selectedTopic.id !== sheet.root.id && (
              <button
                className="pill-btn subtle"
                style={{ height: 26, fontSize: 11.5, justifyContent: "center" }}
                onClick={() => onUpdateTopic(selectedTopic.id, { skeleton: null })}
              >
                继承父级骨架
              </button>
            )}

            {/* 5 Grouped Categories with 2-Column Visual Schematic Thumbnails! */}
            {groupedSkeletons.map(([cat, list]) => (
              <div key={cat}>
                <div style={{ fontSize: 11, fontWeight: 600, color: "var(--muted-text)", marginBottom: 5 }}>
                  {cat}
                </div>
                <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 6 }}>
                  {list.map((sk) => {
                    const active =
                      structureScope === "branch" && selectedTopic
                        ? selectedTopic.skeleton === sk.key
                        : sheet.skeleton === sk.key;
                    return (
                      <button
                        key={sk.key}
                        onClick={() => {
                          if (structureScope === "branch" && selectedTopic && selectedTopic.id !== sheet.root.id) {
                            onUpdateTopic(selectedTopic.id, { skeleton: sk.key as SkeletonKey });
                          } else {
                            onUpdateSheet({ skeleton: sk.key as SkeletonKey });
                          }
                        }}
                        style={{
                          padding: "6px 5px",
                          borderRadius: 7,
                          display: "flex",
                          flexDirection: "column",
                          alignItems: "center",
                          gap: 4,
                          background: active ? "var(--selection-fill)" : "var(--subtle-surface)",
                          border: active ? "1.5px solid var(--accent)" : "0.5px solid var(--divider)",
                          color: active ? "var(--accent)" : "var(--primary-text)",
                        }}
                      >
                        {renderSkeletonDiagram(sk.key)}
                        <span style={{ fontSize: 10.5, fontWeight: active ? 600 : 400, textAlign: "center", lineHeight: 1.2 }}>
                          {sk.title}
                        </span>
                      </button>
                    );
                  })}
                </div>
              </div>
            ))}
          </div>
        )}
      </div>
    </aside>
  );
};
