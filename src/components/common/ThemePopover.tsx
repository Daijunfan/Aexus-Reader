import { useEffect, useState } from "react";
import { BookText, Check, Globe, HardDrive, Settings, Type, X } from "lucide-react";
import { useAexusStore, useAexusFields } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { THEME_OPTIONS } from "../../types/aexus";
import { listSystemFonts } from "../../api/systemFonts";
import {
  CJK_FONT_PRESETS,
  CODE_FONT_PRESETS,
  FALLBACK_FONT_PRESETS,
  isCjkPreset,
  isCodePreset,
  isLatinPreset,
  LATIN_FONT_PRESETS,
  MARKDOWN_CJK_FONT_KEY,
  MARKDOWN_CODE_FONT_KEY,
  MARKDOWN_FALLBACK_FONT_KEY,
  MARKDOWN_LATIN_FONT_KEY,
  readMarkdownTypography,
  readUiTypography,
  sanitizeFontName,
  UI_CJK_FONT_KEY,
  UI_LATIN_FONT_KEY,
  type FontPresetOption,
} from "../reader/markdownTypography";
import { CommonDialog } from "./CommonDialog";
import { AppUpdateControl } from "./AppUpdatePanel";
import { ReadingAppearancePanel, type ReadingAppearanceBindings } from "./ReadingAppearancePanel";

export interface LibrarySettingsOptions {
  showTags: boolean;
  onToggleTags: () => void;
  onOpenBackup: () => void;
}

interface Props {
  onClose: () => void;
  anchor?: "left" | "right";
  reading?: ReadingAppearanceBindings;
  libraryOptions?: LibrarySettingsOptions;
}

export function ThemePopover(props: Props) {
  const route = useAexusStore(state => state.route.kind);
  if (route === "study" || route === "document") return <ReadingAppearancePanel reading={props.reading} onClose={props.onClose}/>;
  return <LibrarySettings {...props}/>;
}

export function PreferencesModal() {
  const { showPreferences, setShowPreferences } = useAexusFields("showPreferences", "setShowPreferences");
  if (!showPreferences) return null;
  return <LibrarySettings anchor="left" onClose={() => setShowPreferences(false)} />;
}

function FontSelectorRow({
  id,
  label,
  value,
  presets,
  systemFonts,
  isPreset,
  placeholder,
  disabled,
  onCommit,
}: {
  id: string;
  label: string;
  value: string;
  presets: readonly FontPresetOption[];
  systemFonts: readonly string[];
  isPreset: (v: string) => boolean;
  placeholder: string;
  disabled: boolean;
  onCommit: (next: string) => void;
}) {
  const t = useText();
  const inKnownList = isPreset(value) || systemFonts.includes(value);
  const [customMode, setCustomMode] = useState(!inKnownList);
  const [draft, setDraft] = useState(!inKnownList ? value : "");
  useEffect(() => {
    const known = isPreset(value) || systemFonts.includes(value);
    setCustomMode(!known);
    setDraft(!known ? value : "");
  }, [value, isPreset, systemFonts]);
  const selectValue = customMode ? "__custom__" : value;
  const commitCustom = () => {
    const cleaned = sanitizeFontName(draft);
    onCommit(cleaned);
  };
  return <div className="ax-font-row">
    <div className="ax-settings-inline-row">
      <label className="ax-settings-inline-label" htmlFor={id}>{label}</label>
      <select
        id={id}
        className="ax-font-select"
        aria-label={label}
        disabled={disabled}
        value={selectValue}
        onChange={e => {
          const next = e.currentTarget.value;
          if (next === "__custom__") {
            setCustomMode(true);
            return;
          }
          setCustomMode(false);
          setDraft("");
          onCommit(next);
        }}
      >
        <optgroup label={t("推荐预设", "Presets")}>
          {presets.map(option => <option key={option.id} value={option.id}>{t(option.zh, option.en)}</option>)}
        </optgroup>
        {systemFonts.length > 0 && <optgroup label={t(`系统已安装字体 (${systemFonts.length})`, `System fonts (${systemFonts.length})`)}>
          {systemFonts.map(font => <option key={font} value={font}>{font}</option>)}
        </optgroup>}
        <option value="__custom__">{t("手动输入字体名…", "Enter font name…")}</option>
      </select>
    </div>
    {customMode && <div className="ax-font-custom">
      <input
        type="text"
        value={draft}
        disabled={disabled}
        placeholder={placeholder}
        aria-label={label}
        onChange={e => setDraft(e.currentTarget.value)}
        onKeyDown={e => { if (e.key === "Enter") { e.preventDefault(); commitCustom(); } }}
        onBlur={commitCustom}
      />
      <button type="button" disabled={disabled} onClick={commitCustom}>{t("应用", "Apply")}</button>
    </div>}
  </div>;
}

function LibrarySettings({ onClose, anchor = "left", libraryOptions }: Props) {
  const { theme, settings, setTheme, setSetting, setShowShortcuts, platform } = useAexusFields("theme", "settings", "setTheme", "setSetting", "setShowShortcuts", "platform");
  const t = useText();
  const [error, setError] = useState("");
  const [pending, setPending] = useState(false);
  const [installing, setInstalling] = useState(false);
  const [systemFonts, setSystemFonts] = useState<string[]>([]);

  useEffect(() => {
    let alive = true;
    void listSystemFonts().then(fonts => {
      if (alive) setSystemFonts(fonts);
    });
    return () => { alive = false; };
  }, []);

  const preserve = settings["reader.preserve-image-colors"] !== "false";
  const algorithm = settings["review.algorithm"] || "fsrs";
  const isEnglish = /^en(?:[-_]|$)/i.test(settings.language ?? settings["ui.language"] ?? "");
  const uiTypography = readUiTypography(settings);
  const mdTypography = readMarkdownTypography(settings);
  const locked = pending || installing;
  const dismiss = () => { if (!installing) onClose(); };

  async function save(action: () => Promise<unknown>) {
    if (installing) return;
    setError("");
    setPending(true);
    try {
      const res = await action();
      if (res === false) setError(t("设置保存失败，请重试", "Could not save setting. Please try again."));
    } catch (cause) { setError(String(cause)); }
    finally { setPending(false); }
  }

  return <CommonDialog title={t("设置", "Settings")} variant={anchor === "left" ? "theme-left" : "theme-right"} onDismiss={dismiss}>
    <div className="ax-head">
      <Settings size={15} strokeWidth={1.7} />
      <h2>{t("设置", "Settings")}</h2>
      <button type="button" className="ax-icon" aria-label={t("关闭", "Close")} disabled={installing} onClick={dismiss}>
        <X size={15} />
      </button>
    </div>
    <div className="ax-library-settings" data-control-id="reader.library.settingsPopover">
      <section className="ax-settings-section">
        <h2>{t("外观与语言", "Appearance & language")}</h2>
        <div className="ax-theme-list ax-theme-grid" role="group" aria-label={t("界面主题", "Interface theme")}>
          {THEME_OPTIONS.map(option => {
            const label = t(option.label, option.preset === "lightWhite" ? "White" : option.englishLabel);
            const active = theme === option.preset;
            return <button key={option.preset} type="button" disabled={locked} aria-pressed={active} onClick={() => void save(() => setTheme(option.preset))}>
              <i style={{ background: option.fill, borderColor: active ? "var(--accent)" : option.border }}>
                {active && <Check size={11} strokeWidth={2.2} />}
              </i>
              <span>{label}</span>
            </button>;
          })}
        </div>

        <div className="ax-settings-inline-row">
          <span className="ax-settings-inline-label"><Globe size={14.5} strokeWidth={1.6} />{t("界面语言", "Language")}</span>
          <div className="ax-library-algorithms ax-settings-lang" role="group" aria-label={t("界面语言", "Language")}>
            <button type="button" disabled={locked} aria-pressed={!isEnglish} onClick={() => void save(() => setSetting("language", "zh-CN"))}>简体中文</button>
            <button type="button" disabled={locked} aria-pressed={isEnglish} onClick={() => void save(() => setSetting("language", "en-US"))}>English</button>
          </div>
        </div>

        <button type="button" className="ax-library-setting-row" role="switch" aria-checked={preserve} disabled={locked} onClick={() => void save(() => setSetting("reader.preserve-image-colors", String(!preserve)))}>
          <span>{t("暗黑模式下图片颜色校正", "Correct image colors in dark mode")}</span>
          <svg width="16.5" height="16.5" viewBox="0 0 16.5 16.5" aria-hidden="true" className="ax-setting-check"><circle cx="8.25" cy="8.25" r="7" fill={preserve ? "currentColor" : "none"} stroke="currentColor" strokeWidth="1.1" />{preserve && <path d="m4.4 8.1 2.5 2.6 5.1-5.2" fill="none" stroke="var(--on-accent)" strokeWidth="1.4" strokeLinecap="round" strokeLinejoin="round" />}</svg>
        </button>

        {libraryOptions && <button type="button" className="ax-library-setting-row" role="switch" aria-checked={libraryOptions.showTags} disabled={installing} onClick={libraryOptions.onToggleTags}>
          <span>{t("侧栏显示标签栏", "Show tags in sidebar")}</span>
          <svg width="16.5" height="16.5" viewBox="0 0 16.5 16.5" aria-hidden="true" className="ax-setting-check"><circle cx="8.25" cy="8.25" r="7" fill={libraryOptions.showTags ? "currentColor" : "none"} stroke="currentColor" strokeWidth="1.1" />{libraryOptions.showTags && <path d="m4.4 8.1 2.5 2.6 5.1-5.2" fill="none" stroke="var(--on-accent)" strokeWidth="1.4" strokeLinecap="round" strokeLinejoin="round" />}</svg>
        </button>}
      </section>

      <hr />

      <section className="ax-settings-section">
        <h2>{t("界面字体", "Interface typography")}</h2>
        <FontSelectorRow
          id="ax-ui-latin-font"
          label={t("界面英文字体", "UI Latin font")}
          value={uiTypography.latinFont}
          presets={LATIN_FONT_PRESETS}
          systemFonts={systemFonts}
          isPreset={isLatinPreset}
          placeholder={t("输入系统英文字体名，如 Segoe UI", "Installed Latin font, e.g. Segoe UI")}
          disabled={locked}
          onCommit={next => void save(() => setSetting(UI_LATIN_FONT_KEY, next))}
        />
        <FontSelectorRow
          id="ax-ui-cjk-font"
          label={t("界面中文字体", "UI CJK font")}
          value={uiTypography.cjkFont}
          presets={CJK_FONT_PRESETS}
          systemFonts={systemFonts}
          isPreset={isCjkPreset}
          placeholder={t("输入系统中文字体名，如 微软雅黑", "Installed CJK font, e.g. Microsoft YaHei")}
          disabled={locked}
          onCommit={next => void save(() => setSetting(UI_CJK_FONT_KEY, next))}
        />
      </section>

      <hr />

      <section className="ax-settings-section">
        <h2>{t("Markdown 字体", "Markdown typography")}</h2>
        <FontSelectorRow
          id="ax-md-latin-font"
          label={t("英文字体", "Latin font")}
          value={mdTypography.latinFont}
          presets={LATIN_FONT_PRESETS}
          systemFonts={systemFonts}
          isPreset={isLatinPreset}
          placeholder={t("输入系统英文字体名，如 Inter", "Installed Latin font, e.g. Inter")}
          disabled={locked}
          onCommit={next => void save(() => setSetting(MARKDOWN_LATIN_FONT_KEY, next))}
        />
        <FontSelectorRow
          id="ax-md-cjk-font"
          label={t("中文字体", "CJK font")}
          value={mdTypography.cjkFont}
          presets={CJK_FONT_PRESETS}
          systemFonts={systemFonts}
          isPreset={isCjkPreset}
          placeholder={t("输入系统中文字体名，如 霞鹜文楷", "Installed CJK font, e.g. LXGW WenKai")}
          disabled={locked}
          onCommit={next => void save(() => setSetting(MARKDOWN_CJK_FONT_KEY, next))}
        />
        <FontSelectorRow
          id="ax-md-code-font"
          label={t("代码字体", "Code font")}
          value={mdTypography.codeFont}
          presets={CODE_FONT_PRESETS}
          systemFonts={systemFonts}
          isPreset={isCodePreset}
          placeholder={t("输入等宽字体名，如 JetBrains Mono", "Monospace font, e.g. JetBrains Mono")}
          disabled={locked}
          onCommit={next => void save(() => setSetting(MARKDOWN_CODE_FONT_KEY, next))}
        />
        <div className="ax-settings-inline-row">
          <span className="ax-settings-inline-label"><Type size={14} strokeWidth={1.6} />{t("兜底方案", "Fallback stack")}</span>
          <select
            className="ax-font-select"
            aria-label={t("兜底方案", "Fallback stack")}
            disabled={locked}
            value={mdTypography.fallback}
            onChange={e => void save(() => setSetting(MARKDOWN_FALLBACK_FONT_KEY, e.currentTarget.value))}
          >
            {FALLBACK_FONT_PRESETS.map(option => <option key={option.id} value={option.id}>{t(option.zh, option.en)}</option>)}
          </select>
        </div>
        <div className="ax-font-preview" style={{ fontFamily: mdTypography.fontFamily }}>
          <span>{t("中英文混排 · Markdown 2026", "Mixed CJK & Latin · 中英文混排")}</span>
          <code style={{ fontFamily: mdTypography.codeFontFamily }}>const x = "代码";</code>
        </div>
      </section>

      <hr />

      <section className="ax-settings-section">
        <h2>{t("学习与工具", "Study & tools")}</h2>
        <div className="ax-settings-inline-row">
          <span className="ax-settings-inline-label">{t("复习调度算法", "Review scheduler")}</span>
          <div className="ax-library-algorithms ax-settings-algo" role="group" aria-label={t("间隔复习调度算法", "Spaced repetition scheduler")}>
            {[["fsrs", t("FSRS v5 现代", "FSRS v5")], ["sm2", t("经典 SM-2", "SM-2")]].map(([id, label]) =>
              <button key={id} type="button" disabled={locked} aria-pressed={algorithm === id} onClick={() => void save(() => setSetting("review.algorithm", id))}>{label}</button>
            )}
          </div>
        </div>

        <button type="button" className="ax-library-setting-row" disabled={installing} onClick={() => { if (installing) return; dismiss(); setShowShortcuts(true); }}>
          <BookText size={15} strokeWidth={1.55} />
          <span>{t("快捷键列表", "Keyboard shortcuts")}</span>
          <kbd>{platform === "macos" || platform === "darwin" ? "⌘/" : "Ctrl+/"}</kbd>
        </button>

        {libraryOptions && <button type="button" className="ax-library-setting-row" disabled={installing} onClick={() => { if (!installing) libraryOptions.onOpenBackup(); }}>
          <HardDrive size={15} strokeWidth={1.55} />
          <span>{t("数据备份与恢复", "Backup and restore")}</span>
        </button>}
      </section>

      <hr />

      <section className="ax-settings-update-card">
        <AppUpdateControl compact onInstallingChange={setInstalling} />
      </section>

      {error && <div role="alert" className="ax-error">{t("保存失败", "Could not save")} · {error}</div>}
    </div>
  </CommonDialog>;
}
