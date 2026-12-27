import { useLayoutEffect, useRef } from "react";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";

interface Props {
  value: string;
  savedValue: string;
  saving: boolean;
  fontFamily?: string;
  fontSize: number;
  lineHeight: number;
  maxWidth?: string;
  onChange: (next: string) => void;
  onSave: () => Promise<boolean>;
  onRevert: () => void;
  onClose: () => void;
}

export function MarkdownSourceEditor({
  value,
  savedValue,
  saving,
  fontFamily,
  fontSize,
  lineHeight,
  maxWidth,
  onChange,
  onSave,
  onRevert,
  onClose,
}: Props) {
  const t = useText();
  const platform = useAexusStore(s => s.platform);
  const dirty = value !== savedValue;
  const inputRef = useRef<HTMLTextAreaElement>(null);

  useLayoutEffect(() => {
    const el = inputRef.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = Math.max(420, el.scrollHeight + 48) + "px";
  }, [value, fontSize, lineHeight, maxWidth]);

  return (
    <div className="ar-md-editor" style={maxWidth ? { maxWidth } : undefined}>
      <div className="ar-md-editor-bar">
        <span className="ar-md-editor-status" data-dirty={dirty || undefined}>
          {saving ? t("正在保存…", "Saving…") : dirty ? t("有未保存修改", "Unsaved changes") : t("已保存", "Saved")}
        </span>
        <div className="ar-md-editor-actions">
          {dirty && (
            <button type="button" disabled={saving} onClick={onRevert}>
              {t("还原", "Revert")}
            </button>
          )}
          <button
            type="button"
            className="ar-md-editor-save"
            disabled={!dirty || saving}
            onClick={() => void onSave()}
          >
            {t("保存", "Save")} ({platform === "macos" ? "⌘S" : "Ctrl+S"})
          </button>
          <button type="button" disabled={saving} onClick={onClose}>
            {t("预览", "Preview")}
          </button>
        </div>
      </div>
      <textarea
        ref={inputRef}
        className="ar-md-editor-input"
        aria-label={t("Markdown 源代码编辑器", "Markdown source editor")}
        spellCheck={false}
        disabled={saving}
        value={value}
        style={{ fontFamily, fontSize, lineHeight }}
        onChange={e => onChange(e.currentTarget.value)}
        onKeyDown={e => {
          const mod = platform === "macos" ? e.metaKey && !e.ctrlKey : e.ctrlKey && !e.metaKey;
          if (mod && !e.altKey && !e.shiftKey && e.key.toLowerCase() === "s") {
            e.preventDefault();
            e.stopPropagation();
            if (dirty && !saving) void onSave();
            return;
          }
          if (mod && !e.altKey && !e.shiftKey && e.key.toLowerCase() === "a") {
            e.stopPropagation();
            return;
          }
          if (e.key === "Tab" && !e.ctrlKey && !e.metaKey && !e.altKey && !e.shiftKey) {
            e.preventDefault();
            const el = e.currentTarget;
            const start = el.selectionStart;
            const end = el.selectionEnd;
            const next = value.slice(0, start) + "  " + value.slice(end);
            onChange(next);
            requestAnimationFrame(() => {
              el.selectionStart = el.selectionEnd = start + 2;
            });
          }
        }}
      />
    </div>
  );
}
