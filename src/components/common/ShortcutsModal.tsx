import { Fragment, useRef, useState } from "react";
import { ReaderGlyph } from "./ReaderGlyph";
import { useAexusStore, useAexusFields } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { CommonDialog } from "./CommonDialog";
import { isImeKeyEvent } from "./useDialogImeGuard";
import { SHORTCUT_GROUPS, shortcutKeyLabel } from "./ShortcutCatalog";
import "./ShortcutsModal.css";

export function ShortcutsModal() {
  const open = useAexusStore(state => state.showShortcuts);
  return open ? <ShortcutPanel/> : null;
}

function ShortcutPanel() {
  const { platform, setShowShortcuts, setShowOmniSearch } = useAexusFields("platform", "setShowShortcuts", "setShowOmniSearch");
  const t = useText();
  const input = useRef<HTMLInputElement>(null);
  const [query, setQuery] = useState("");
  const [category, setCategory] = useState<string | null>(null);
  const mac = platform === "macos" || platform === "darwin";
  const close = () => setShowShortcuts(false);
  const keyLabel = (keys: string) => shortcutKeyLabel(keys, mac);
  const needle = query.trim().toLocaleLowerCase();
  const visible = SHORTCUT_GROUPS.filter(group => category === null || category === group.id).map(group => ({
    ...group,
    entries: group.entries.map(entry => ({
      ...entry,
      detail: !mac && entry.windowsDetail ? entry.windowsDetail : entry.detail,
    })).filter(entry => [entry.title, entry.detail, group.title, entry.keys, keyLabel(entry.keys)]
      .flat().join(" ").toLocaleLowerCase().includes(needle)),
  })).filter(group => group.entries.length);
  const total = SHORTCUT_GROUPS.reduce((sum, group) => sum + group.entries.length, 0);
  const clear = () => { setQuery(""); input.current?.focus(); };

  return <CommonDialog variant="shortcuts" title={t("快捷键指南", "Keyboard shortcuts")} onDismiss={close}
    onKeyDown={event => {
      if (event.defaultPrevented || isImeKeyEvent(event)) return;
      if (event.key === "Escape") { event.preventDefault(); close(); return; }
      const modifier = mac ? event.metaKey && !event.ctrlKey : event.ctrlKey && !event.metaKey;
      const key = event.key.toLowerCase();
      if (!modifier || event.altKey || !(!event.shiftKey && (key === "/" || key === "k") || event.shiftKey && key === "f")) return;
      event.preventDefault();
      if (event.repeat) return;
      if (key === "/") close(); else setShowOmniSearch(true);
    }}>
    <header className="ax-head">
      <ReaderGlyph kind="command" size={18}/>
      <h2>{t("快捷键", "Keyboard shortcuts")}</h2>
      <label className="ax-shortcut-search">
        <ReaderGlyph kind="search" size={14.5}/>
        <input ref={input} autoFocus type="search" value={query}
          aria-label={t("搜索快捷键", "Search shortcuts")}
          placeholder={t("搜索快捷键…", "Search shortcuts…")}
          onChange={event => setQuery(event.target.value)}/>
        {query && <button type="button" className="ax-shortcut-clear" aria-label={t("清空搜索", "Clear search")} onClick={clear}>
          <ReaderGlyph kind="close" size={10.5}/>
        </button>}
      </label>
      <button className="ax-icon ax-shortcut-close" aria-label={t("关闭快捷键指南", "Close keyboard shortcuts")} onClick={close}>
        <ReaderGlyph kind="close" size={13.5}/>
      </button>
    </header>
    <div className="ax-filters">
      <div className="ax-pills" role="group" aria-label={t("快捷键分类", "Shortcut categories")}>
        <button aria-pressed={category === null} onClick={() => setCategory(null)}>{t("全部", "All")}</button>
        {SHORTCUT_GROUPS.map(group => <button aria-pressed={category === group.id} key={group.id}
          onClick={() => setCategory(group.id)}
          onFocus={event => event.currentTarget.scrollIntoView({ block: "nearest", inline: "nearest" })}>
          {t(...group.title)}
        </button>)}
      </div>
    </div>
    <div className="ax-shortcuts-body">
      <div className="ax-results ax-shortcut-list">
        {visible.map(group => <section key={group.id} aria-labelledby={"shortcut-group-" + group.id}>
          <h3 id={"shortcut-group-" + group.id}>{t(...group.title)}<small>{group.entries.length}</small></h3>
          {group.entries.map(entry => <div className="ax-shortcut-row" key={entry.id}>
            <div className="ax-shortcut-copy">
              <strong title={t(...entry.title)}>{t(...entry.title)}</strong>
              <p>{t(...entry.detail)}</p>
            </div>
            <span className="ax-shortcut-keys">
              {entry.keys.split(" / ").map((keys, index) => <Fragment key={keys}>
                {index > 0 && <span aria-hidden="true">/</span>}
                <kbd>{keyLabel(keys)}</kbd>
              </Fragment>)}
            </span>
          </div>)}
        </section>)}
        {!visible.length && <div className="ax-empty">
          <ReaderGlyph kind="search" size={22}/>
          <strong>{t("未找到匹配的快捷键", "No matching shortcuts")}</strong>
          <p>{t("可尝试输入功能名称（如“摘录”、“折叠”）或按键符号", "Try an action such as excerpt or collapse, or a key symbol")}</p>
          <button className="ax-link" onClick={() => { setCategory(null); clear(); }}>{t("重置筛选", "Clear filters")}</button>
        </div>}
      </div>
    </div>
    <footer className="ax-foot">
      <span className="ax-shortcut-hint"><kbd>{keyLabel("Mod+/")}</kbd><span>{t("打开或收起指南", "Open or close guide")}</span></span>
      <span className="ax-shortcut-hint"><kbd>ESC</kbd><span>{t("关闭面板", "Close panel")}</span></span>
      <span className="ax-shortcut-total">{total} {t("项", "shortcuts")}</span>
    </footer>
  </CommonDialog>;
}
