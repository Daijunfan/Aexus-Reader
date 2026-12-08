import { useState } from "react";
import { Check, Command } from "lucide-react";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { THEME_OPTIONS } from "../../types/aexus";
import { ReviewRetentionSelect } from "./ReviewRetentionSelect";
import { CommonDialog } from "./CommonDialog";
import { ReadingAppearancePanel, type ReadingAppearanceBindings } from "./ReadingAppearancePanel";

interface Props {
  onClose: () => void;
  anchor?: "left" | "right";
  reading?: ReadingAppearanceBindings;
}

const labels = {
  lightWhite: ["纯白", "Light"], warmParchment: ["暖纸", "Parchment"],
  eyeCareGreen: ["护眼", "Eye care"], softGray: ["柔灰", "Soft gray"], darkBlack: ["暗黑", "Dark"],
} as const;

export function ThemePopover(props: Props) {
  const route = useAexusStore(state => state.route.kind);
  if (route === "study" || route === "document") return <ReadingAppearancePanel reading={props.reading} onClose={props.onClose}/>;
  return <LibrarySettings {...props}/>;
}

function LibrarySettings({ onClose, anchor = "left" }: Props) {
  const { theme, settings, setTheme, setSetting, setShowShortcuts, platform } = useAexusStore();
  const t = useText();
  const [error, setError] = useState("");
  const [pending, setPending] = useState(false);
  const preserve = settings["reader.preserve-image-colors"] !== "false";
  const algorithm = settings["review.algorithm"] || "fsrs";

  async function save(action: () => Promise<void>) {
    setError("");
    setPending(true);
    try { await action(); } catch (cause) { setError(String(cause)); }
    finally { setPending(false); }
  }
  return <CommonDialog title={t("外观与设置", "Appearance & settings")} variant={anchor === "left" ? "theme-left" : "theme-right"} onDismiss={onClose}>
    <header className="ax-head"><h2>{t("外观与设置", "Appearance & settings")}</h2>
      <button className="ax-link" onClick={onClose}>{t("完成", "Done")}</button></header>
    <div className="ax-settings">
      <fieldset disabled={pending}><legend>{t("界面主题", "Theme")}</legend>
        <div className="ax-theme-list">
          {THEME_OPTIONS.map(option => {
            const [zh, en] = labels[option.preset];
            return <button key={option.preset} aria-pressed={theme === option.preset} onClick={() => void save(() => setTheme(option.preset))}>
              <i style={{ background: option.fill, borderColor: option.border }}/><span>{t(zh, en)}</span>
              {theme === option.preset && <Check size={14}/>}
            </button>;
          })}
        </div></fieldset>
      <label className="ax-choice"><span>{t("暗色下保留彩图原色", "Keep image colors in dark mode")}</span>
        <input type="checkbox" checked={preserve} disabled={pending} onChange={e => {
          const value = String(e.target.checked); void save(() => setSetting("reader.preserve-image-colors", value));
        }}/></label>
      <fieldset disabled={pending}><legend>{t("间隔复习算法", "Review scheduler")}</legend>
        <div className="ax-switch ax-stretch">{[["fsrs", "FSRS v5"], ["sm2", "SM-2"]].map(([id, label]) =>
          <button key={id} aria-pressed={algorithm === id} onClick={() => void save(() => setSetting("review.algorithm", id))}>{label}</button>)}</div>
      </fieldset>
      <label className="ax-choice"><span>{t("目标记忆保持率", "Desired retention")}</span>
        <ReviewRetentionSelect value={settings["review.desired-retention"]} disabled={pending || algorithm !== "fsrs"}
          onChange={value => void save(() => setSetting("review.desired-retention", value))}/></label>
      <label className="ax-choice"><span>{t("界面语言", "Language")}</span>
        <select disabled={pending} value={(settings.language ?? settings["ui.language"])?.startsWith("en") ? "en-US" : "zh-CN"} onChange={e => {
          const value = e.target.value; void save(() => setSetting("language", value));
        }}><option value="zh-CN">简体中文</option><option value="en-US">English</option></select></label>
      {error && <div role="alert" className="ax-error">{t("保存失败", "Could not save")} · {error}</div>}
      <button className="ax-shortcut-link" onClick={() => { onClose(); setShowShortcuts(true); }}>
        <Command size={14}/><span>{t("快捷键指南", "Keyboard shortcuts")}</span><kbd>{platform === "macos" || platform === "darwin" ? "⌘/" : "Ctrl+/"}</kbd></button>
    </div>
  </CommonDialog>;
}
