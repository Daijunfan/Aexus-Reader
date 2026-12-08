import { useState } from "react";
import { Command, Search, X } from "lucide-react";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { CommonDialog } from "./CommonDialog";

const groups = [
  { title: ["全局与导航", "Navigation"], entries: [
    ["全库闪搜", "Search the library", "Mod+K / Mod+Shift+F"], ["快捷键指南", "Keyboard shortcuts", "Mod+/"],
    ["文档 / 学习集 / 复习", "Documents / study sets / review", "Mod+1–3"],
    ["版本库 / 备份与恢复", "Versions / backups", "Mod+4–5"],
    ["显示或隐藏侧栏", "Toggle sidebar", "Mod+\\"], ["切换界面主题", "Cycle appearance", "Mod+Shift+T"],
    ["新建学习集", "New study set", "Mod+N"], ["新建文件夹", "New folder", "Mod+Shift+N"],
    ["导入文档", "Import documents", "Mod+O"],
  ] },
  { title: ["全库闪搜", "Search"], entries: [
    ["选择上一项 / 下一项", "Select previous / next result", "↑ / ↓"], ["打开选中结果", "Open selected result", "Enter"],
    ["切换结果预览", "Toggle result preview", "Mod+Enter"], ["切换结果分组", "Cycle result categories", "Ctrl+Tab"],
    ["关闭预览或搜索", "Close preview or search", "Esc"],
  ] },
  { title: ["脑图编辑", "Mind map"], entries: [
    ["格式检查器", "Format inspector", "Mod+Alt+I"], ["新增子主题", "Insert child topic", "Tab"], ["新增同级主题", "Insert sibling topic", "Enter"],
    ["撤销编辑", "Undo edit", "Mod+Z"], ["重做编辑", "Redo edit", "Mod+Shift+Z"],
  ] },
  { title: ["复习", "Review"], entries: [
    ["揭示答案", "Reveal answer", "Space"], ["重来 / 困难 / 良好 / 简单", "Again / hard / good / easy", "1–4"],
  ] },
] as const;

export function ShortcutsModal() {
  const open = useAexusStore(state => state.showShortcuts);
  return open ? <ShortcutPanel/> : null;
}

function ShortcutPanel() {
  const { platform, setShowShortcuts } = useAexusStore();
  const t = useText();
  const [query, setQuery] = useState("");
  const [category, setCategory] = useState(-1);
  const mac = platform === "macos" || platform === "darwin";
  const title = t("快捷键指南", "Keyboard shortcuts");
  const keyLabel = (keys: string) => mac ? keys.replace(/Mod\+/g, "⌘").replace(/Shift\+/g, "⇧").replace(/Alt\+/g, "⌥").replace(/Enter/g, "↵") : keys.replace(/Mod/g, "Ctrl");
  const low = query.trim().toLowerCase();
  const visible = groups.map((group, i) => ({
    title: t(group.title[0], group.title[1]),
    items: group.entries.filter(([zh, en, keys]) => (category === -1 || category === i) &&
      [zh, en, keys, keyLabel(keys), ...group.title].join(" ").toLowerCase().includes(low)),
  })).filter(group => group.items.length);
  return <CommonDialog variant="shortcuts" title={title} onDismiss={() => setShowShortcuts(false)}>
    <header className="ax-head"><Command size={17}/><h2>{title}</h2>
      <label className="ax-find"><Search size={14}/><input autoFocus type="search" value={query} aria-label={t("搜索快捷键", "Search shortcuts")}
        placeholder={t("搜索快捷键…", "Search shortcuts…")} onChange={e => setQuery(e.target.value)} /></label>
      <button className="ax-icon" aria-label={t("关闭", "Close")} onClick={() => setShowShortcuts(false)}><X size={15}/></button>
    </header>
    <div className="ax-filters"><div className="ax-pills"><button aria-pressed={category < 0} onClick={() => setCategory(-1)}>{t("全部", "All")}</button>
      {groups.map((g, i) => <button aria-pressed={category === i} key={g.title[1]} onClick={() => setCategory(i)}>{t(g.title[0], g.title[1])}</button>)}
    </div></div>
    <div className="ax-results ax-shortcut-list">
      {visible.map(group => <section key={group.title}><h3>{group.title}<small>{group.items.length}</small></h3>
        {group.items.map(([zh, en, keys]) => <div className="ax-shortcut-row" key={en}><span>{t(zh, en)}</span><kbd>{keyLabel(keys)}</kbd></div>)}
      </section>)}
      {!visible.length && <div className="ax-empty"><Search size={24}/><p>{t("没有匹配的快捷键", "No matching shortcuts")}</p>
        <button className="ax-link" onClick={() => { setQuery(""); setCategory(-1); }}>{t("重置筛选", "Clear filters")}</button></div>}
    </div>
    <footer className="ax-foot"><span>{visible.reduce((sum, group) => sum + group.items.length, 0)} {t("项", "shortcuts")}</span><span>Esc　{t("关闭", "Close")}</span></footer>
  </CommonDialog>;
}
