import React from "react";
import { X, Keyboard } from "lucide-react";
import { useAexusStore } from "../../store/useAexusStore";

export const ShortcutsModal: React.FC = () => {
  const { showShortcuts, setShowShortcuts, platform } = useAexusStore();
  if (!showShortcuts) return null;

  const mod = platform === "macos" ? "⌘" : "Ctrl+";
  const rows = [
    { group: "全局与资料库", keys: `${mod}K`, desc: "全局全文闪搜（文档 / 摘录 / 脑图 / 闪卡）" },
    { group: "全局与资料库", keys: `${mod}1 / 2 / 3`, desc: "切换文档库 / 学习集库 / 复习卡片组" },
    { group: "全局与资料库", keys: `${mod}/`, desc: "打开或关闭快捷键速查浮层" },
    { group: "全局与资料库", keys: `${mod}Shift+T`, desc: "循环切换 5 套护眼阅读主题" },
    { group: "多骨架脑图画布", keys: "Return", desc: "新增同级兄弟主题" },
    { group: "多骨架脑图画布", keys: "Tab", desc: "新增下级子主题" },
    { group: "多骨架脑图画布", keys: "Delete / Backspace", desc: "删除当前选中主题" },
    { group: "多骨架脑图画布", keys: `${mod}I`, desc: "展开 / 收起悬浮样式与骨架检查器" },
    { group: "多骨架脑图画布", keys: `${mod}Z / ${mod}Shift+Z`, desc: "撤销 / 重做脑图操作" },
    { group: "精读与摘录", keys: "滚轮 / Ctrl+滚轮", desc: "平滑翻页 / 画布与文档缩放" },
    { group: "FSRS v5 科学复习", keys: "Space", desc: "逐个揭示挖空 / 翻转卡片答案" },
    { group: "FSRS v5 科学复习", keys: "1 / 2 / 3 / 4", desc: "记忆评分：重来 / 困难 / 良好 / 简单" },
  ];

  return (
    <div className="modal-backdrop" onClick={() => setShowShortcuts(false)}>
      <div className="modal-card" style={{ width: 560 }} onClick={(e) => e.stopPropagation()}>
        <div
          style={{
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            padding: "14px 18px",
            borderBottom: "1px solid var(--divider)",
          }}
        >
          <span style={{ display: "flex", alignItems: "center", gap: 8, fontWeight: 600, fontSize: 14 }}>
            <Keyboard size={16} color="var(--accent)" />
            Aexus Reader 快捷键指南
          </span>
          <button className="icon-btn" onClick={() => setShowShortcuts(false)}>
            <X size={15} />
          </button>
        </div>
        <div style={{ padding: "12px 18px", overflowY: "auto", maxHeight: "65vh" }}>
          {rows.map((r, i) => (
            <div
              key={i}
              style={{
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                padding: "7px 4px",
                borderBottom: i === rows.length - 1 ? "none" : "1px solid var(--divider)",
              }}
            >
              <div>
                <span style={{ fontSize: 11, color: "var(--muted-text)", marginRight: 8 }}>{r.group}</span>
                <span style={{ fontSize: 12.5 }}>{r.desc}</span>
              </div>
              <kbd
                style={{
                  fontSize: 11,
                  fontWeight: 600,
                  padding: "2px 8px",
                  borderRadius: 5,
                  background: "var(--subtle-surface)",
                  border: "1px solid var(--card-border)",
                  fontFamily: "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace",
                }}
              >
                {r.keys}
              </kbd>
            </div>
          ))}
        </div>
      </div>
    </div>
  );
};
