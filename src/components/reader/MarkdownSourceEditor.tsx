import { useEffect, useLayoutEffect, useRef, useState } from "react";
import type { RefObject } from "react";
import { api } from "../../api/tauri";
import type { AexusDocument } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";

export function useMarkdownSourceEditor(args: {
  doc: AexusDocument;
  source: string;
  setSource: (value: string) => void;
  alive: RefObject<boolean>;
  onDocumentUpdated?: (doc: AexusDocument) => void;
  onBeforeEnter: () => void;
  report: (cause: unknown) => void;
}) {
  const { doc, source, setSource, alive, onDocumentUpdated, onBeforeEnter, report } = args;
  const t = useText();
  const toast = useAexusStore(s => s.showToast);
  const [open, setOpen] = useState(false);
  const [draft, setDraft] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  useEffect(() => { setOpen(false); setDraft(null); }, [doc.id]);

  const isPlainTxt = doc.format === "markdown" && /\.txt$/i.test(doc.filePath);
  const isEditable = doc.format === "markdown" && /\.(?:md|markdown|txt)$/i.test(doc.filePath);
  const active = doc.format === "markdown" && !isPlainTxt && open;
  const dirty = active && isEditable && draft !== null && draft !== source;

  async function save(): Promise<boolean> {
    if (!isEditable || draft === null || saving) return true;
    if (draft === source) return true;
    const text = draft;
    setSaving(true);
    try {
      const updated = await api.saveMarkdownContent(doc.id, text);
      if (!alive.current) return false;
      setSource(text);
      setDraft(text);
      onDocumentUpdated?.(updated);
      toast(t("已保存 Markdown 文档", "Saved Markdown document"));
      return true;
    } catch (cause) {
      report(cause);
      return false;
    } finally {
      if (alive.current) setSaving(false);
    }
  }

  function toggle() {
    if (saving) return;
    if (!open) {
      onBeforeEnter();
      setDraft(source);
      setOpen(true);
      return;
    }
    if (dirty) {
      void save().then(ok => { if (ok && alive.current) { setOpen(false); setDraft(null); } });
      return;
    }
    setOpen(false);
    setDraft(null);
  }

  return {
    isPlainTxt,
    isEditable,
    active,
    draft,
    saving,
    dirty,
    setDraft,
    revert: () => setDraft(source),
    save,
    toggle,
  };
}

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
