import React, { useEffect, useMemo, useState } from "react";
import { Command, Search, X } from "lucide-react";
import { useAexusStore } from "../../store/useAexusStore";

interface ShortcutItem {
  group: "global" | "study" | "excerpt" | "mindmap" | "review";
  groupLabel: string;
  title: string;
  detail: string;
  keys: string[];
}

const SHORTCUTS: ShortcutItem[] = [
  // 全局与导航
  { group: "global", groupLabel: "全局与导航", title: "全库闪搜", detail: "跨文档原文、摘录、脑图与复习卡片实时 FTS5 检索", keys: ["⌘", "K"] },
  { group: "global", groupLabel: "全局与导航", title: "快捷键指南", detail: "随时呼出或收起本快捷键参考面板", keys: ["⌘", "/"] },
  { group: "global", groupLabel: "全局与导航", title: "切换书库视图", detail: "在文档 / 学习集 / 复习卡片组 / 版本库 / 备份间跳转", keys: ["⌘", "1–5"] },
  { group: "global", groupLabel: "全局与导航", title: "显示 / 隐藏左侧栏", detail: "展开或收起资料库左侧导航栏", keys: ["⌘", "\\"] },
  { group: "global", groupLabel: "全局与导航", title: "新建学习集", detail: "创建一个新的分屏精读学习集", keys: ["⌘", "N"] },
  { group: "global", groupLabel: "全局与导航", title: "新建文件夹", detail: "在当前资料库目录下新建分类文件夹", keys: ["⇧", "⌘", "N"] },
  { group: "global", groupLabel: "全局与导航", title: "导入本地文档", detail: "导入 PDF / EPUB / Markdown / Office / 图片 / 音视频", keys: ["⌘", "O"] },
  { group: "global", groupLabel: "全局与导航", title: "轮换五套护眼主题", detail: "在浅白 / 暖纸 / 护眼绿 / 柔灰 / 暗黑间循环切换", keys: ["⇧", "⌘", "T"] },
  { group: "global", groupLabel: "全局与导航", title: "搜索筛选当前书架", detail: "聚焦书架内联搜索框过滤标题与标签", keys: ["⌘", "F"] },
  // 学习工作区
  { group: "study", groupLabel: "学习工作区", title: "撤销 / 重做", detail: "撤销或重做最近一次脑图与标注编辑", keys: ["⌘", "Z", "/", "⇧⌘Z"] },
  { group: "study", groupLabel: "学习工作区", title: "格式与 23 骨架检查器", detail: "呼出右侧悬浮样式、导图主题与 23 种骨架切换器", keys: ["⌘", "I"] },
  { group: "study", groupLabel: "学习工作区", title: "切换分屏视图布局", detail: "在左右/上下四向分屏布局之间轮换", keys: ["⌥", "⌘", "S"] },
  { group: "study", groupLabel: "学习工作区", title: "切换纯文档 / 纯脑图 / 分屏", detail: "专注阅读或专注脑图结构整理", keys: ["⌃", "1–3"] },
  { group: "study", groupLabel: "学习工作区", title: "缩放画布 / 原文", detail: "滚轮或触控板缩放并居中定位主视野", keys: ["⌘", "0"] },
  // 摘录与 OCR
  { group: "excerpt", groupLabel: "摘录与 OCR", title: "划词 / 框选摘录", detail: "拖拽文本或矩形区域，一键 16 色摘录并同步入脑图", keys: ["E"] },
  { group: "excerpt", groupLabel: "摘录与 OCR", title: "离线 OCR 框选识别", detail: "调用系统原生离线 OCR 引擎提取扫描件文字", keys: ["⇧", "⌘", "O"] },
  { group: "excerpt", groupLabel: "摘录与 OCR", title: "页边扩展笔记", detail: "在文档页边空白处添加双向绑定扩展批注", keys: ["⇧", "⌘", "E"] },
  { group: "excerpt", groupLabel: "摘录与 OCR", title: "书页折叠", detail: "折叠当前书页次要段落以聚焦核心公式与结论", keys: ["⌥", "⌘", "F"] },
  // 脑图与大纲
  { group: "mindmap", groupLabel: "脑图与大纲", title: "新增子主题", detail: "在当前选中节点下创建新子主题", keys: ["Tab"] },
  { group: "mindmap", groupLabel: "脑图与大纲", title: "新增同级主题", detail: "在当前选中节点下方插入同级兄弟节点", keys: ["Return"] },
  { group: "mindmap", groupLabel: "脑图与大纲", title: "删除选中节点", detail: "删除选中节点并自动清理关联外框与关系线", keys: ["Delete"] },
  { group: "mindmap", groupLabel: "脑图与大纲", title: "双击节点重命名", detail: "在画布上原位双击编辑节点标题", keys: ["Double Click"] },
  { group: "mindmap", groupLabel: "脑图与大纲", title: "拖拽重组父子结构", detail: "将任意分支拖放至目标节点以重新归属父级", keys: ["Drag"] },
  { group: "mindmap", groupLabel: "脑图与大纲", title: "双向 Live Code 同步", detail: "在导图与 Markdown / Mermaid 源码间实时双向编辑", keys: ["⌘", "M"] },
  // 间隔重复复习
  { group: "review", groupLabel: "间隔重复复习", title: "逐项揭示填空与答案", detail: "按序揭示 Cloze 挖空与公式背面解析", keys: ["Space"] },
  { group: "review", groupLabel: "间隔重复复习", title: "FSRS v5 / SM-2 四档评分", detail: "1 重来 · 2 困难 · 3 良好 · 4 简单，动态校准间隔", keys: ["1", "2", "3", "4"] },
  { group: "review", groupLabel: "间隔重复复习", title: "标记星标重点", detail: "为当前复习卡片切换星标收藏状态", keys: ["S"] },
  { group: "review", groupLabel: "间隔重复复习", title: "原位编辑卡片", detail: "在复习界面直接修改正反面文案与填空标记", keys: ["E"] },
];

const CATEGORIES = [
  ["all", "全部"],
  ["global", "全局与导航"],
  ["study", "学习工作区"],
  ["excerpt", "摘录与 OCR"],
  ["mindmap", "脑图与大纲"],
  ["review", "间隔重复复习"],
] as const;

export const ShortcutsModal: React.FC = () => {
  const { showShortcuts, setShowShortcuts } = useAexusStore();
  const [search, setSearch] = useState("");
  const [category, setCategory] = useState<string>("all");

  useEffect(() => {
    if (!showShortcuts) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.preventDefault();
        setShowShortcuts(false);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [showShortcuts, setShowShortcuts]);

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    return SHORTCUTS.filter((s) => {
      if (category !== "all" && s.group !== category) return false;
      if (!q) return true;
      return (
        s.title.toLowerCase().includes(q) ||
        s.detail.toLowerCase().includes(q) ||
        s.groupLabel.toLowerCase().includes(q) ||
        s.keys.join(" ").toLowerCase().includes(q)
      );
    });
  }, [search, category]);

  const grouped = useMemo(() => {
    const map = new Map<string, ShortcutItem[]>();
    filtered.forEach((item) => {
      const list = map.get(item.groupLabel) ?? [];
      list.push(item);
      map.set(item.groupLabel, list);
    });
    return Array.from(map.entries());
  }, [filtered]);

  if (!showShortcuts) return null;

  return (
    <div className="modal-backdrop" onClick={() => setShowShortcuts(false)}>
      <div
        className="modal-card"
        style={{ width: 720, height: 540, display: "flex", flexDirection: "column", overflow: "hidden" }}
        onClick={(e) => e.stopPropagation()}
      >
        {/* Header with Command icon + search input + close (matches ShortcutCheatSheetHUDView) */}
        <div
          style={{
            height: 48,
            padding: "0 18px",
            borderBottom: "0.5px solid var(--divider)",
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            gap: 12,
            flexShrink: 0,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 8, fontSize: 15, fontWeight: 600 }}>
            <Command size={16} color="var(--accent)" />
            <span>快捷键</span>
          </div>
          <div
            style={{
              display: "flex",
              alignItems: "center",
              gap: 6,
              background: "var(--subtle-surface)",
              border: "0.5px solid var(--divider)",
              borderRadius: 6,
              padding: "0 8px",
              height: 28,
              width: 220,
            }}
          >
            <Search size={13} color="var(--muted-text)" />
            <input
              value={search}
              onChange={(e) => setSearch(e.target.value)}
              placeholder="搜索快捷键…"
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
          <button className="icon-btn" style={{ width: 26, height: 26 }} onClick={() => setShowShortcuts(false)}>
            <X size={15} />
          </button>
        </div>

        {/* 6 Category Filter Pills */}
        <div
          style={{
            padding: "8px 18px",
            borderBottom: "0.5px solid var(--divider)",
            display: "flex",
            alignItems: "center",
            gap: 6,
            flexShrink: 0,
            background: "var(--subtle-surface)",
          }}
        >
          {CATEGORIES.map(([id, label]) => (
            <button
              key={id}
              onClick={() => setCategory(id)}
              style={{
                height: 24,
                padding: "0 10px",
                borderRadius: 99,
                fontSize: 11.5,
                fontWeight: category === id ? 600 : 400,
                background: category === id ? "var(--selection-fill)" : "transparent",
                color: category === id ? "var(--accent)" : "var(--secondary-text)",
              }}
            >
              {label}
            </button>
          ))}
        </div>

        {/* Grouped 2-Line Rows */}
        <div style={{ flex: 1, overflowY: "auto", padding: "12px 18px" }}>
          {grouped.length === 0 ? (
            <div style={{ padding: 40, textAlign: "center", color: "var(--muted-text)", fontSize: 12.5 }}>
              <div style={{ marginBottom: 10 }}>没有匹配的快捷键</div>
              <button
                className="pill-btn subtle"
                onClick={() => {
                  setSearch("");
                  setCategory("all");
                }}
              >
                重置筛选
              </button>
            </div>
          ) : (
            grouped.map(([groupLabel, items]) => (
              <div key={groupLabel} style={{ marginBottom: 18 }}>
                <div
                  style={{
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                    fontSize: 11.5,
                    fontWeight: 600,
                    color: "var(--muted-text)",
                    marginBottom: 6,
                    padding: "0 6px",
                  }}
                >
                  <span>{groupLabel}</span>
                  <span>{items.length}</span>
                </div>
                <div style={{ display: "flex", flexDirection: "column", gap: 2 }}>
                  {items.map((item) => (
                    <div
                      key={`${item.group}-${item.title}`}
                      style={{
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "space-between",
                        padding: "7px 8px",
                        borderRadius: 6,
                      }}
                      onMouseEnter={(e) => (e.currentTarget.style.background = "var(--hover-fill)")}
                      onMouseLeave={(e) => (e.currentTarget.style.background = "transparent")}
                    >
                      <div>
                        <div style={{ fontSize: 13, fontWeight: 500, color: "var(--primary-text)" }}>{item.title}</div>
                        <div style={{ fontSize: 11.5, color: "var(--muted-text)", marginTop: 1 }}>{item.detail}</div>
                      </div>
                      <div style={{ display: "flex", alignItems: "center", gap: 4, flexShrink: 0 }}>
                        {item.keys.map((k, idx) => (
                          <kbd
                            key={idx}
                            style={{
                              fontSize: 11.5,
                              padding: "2px 6px",
                              borderRadius: 5,
                              background: "var(--subtle-surface)",
                              border: "0.5px solid var(--divider)",
                              color: "var(--primary-text)",
                              fontFamily: "var(--font-mono)",
                            }}
                          >
                            {k}
                          </kbd>
                        ))}
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            ))
          )}
        </div>

        {/* Footer Hint Bar (30px) */}
        <div
          style={{
            height: 30,
            padding: "0 18px",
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
          <span>⌘/ 随时呼出或收起 · ESC 关闭面板</span>
          <span>共 {filtered.length} 项</span>
        </div>
      </div>
    </div>
  );
};
