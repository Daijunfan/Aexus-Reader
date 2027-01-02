import { useEffect, useLayoutEffect, useRef, useState, type CSSProperties } from "react";
import { Braces, ChevronDown, Combine, GraduationCap, SquareDashed, Tag, X } from "lucide-react";
import { HIGHLIGHT_PALETTE } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import "./MindMapSelectionBar.css";

const QUICK_COLOR_INDICES = [0, 1, 2, 3, 15] as const;

export interface MindMapSelectionBarProps {
  selectedCount: number;
  visible: boolean;
  rightInset?: number;
  minimapOpen?: boolean;
  studyMode: boolean;
  canMerge: boolean;
  onRecolor: (colorIndex: number) => void;
  onMerge?: () => void;
  onBatchAddTag: (tag: string) => void;
  onAddToReview?: () => void;
  onBoundary: () => void;
  onSummary: () => void;
  onRestoreCanvasFocus: () => void;
}

export function MindMapSelectionBar({
  selectedCount, visible, rightInset = 0, minimapOpen = false, studyMode, canMerge,
  onRecolor, onMerge, onBatchAddTag, onAddToReview, onBoundary, onSummary, onRestoreCanvasFocus,
}: MindMapSelectionBarProps) {
  const t = useText();
  const [paletteOpen, setPaletteOpen] = useState(false);
  const [tagOpen, setTagOpen] = useState(false);
  const [tagDraft, setTagDraft] = useState("");
  const [surfaceWidth, setSurfaceWidth] = useState(0);
  const hostRef = useRef<HTMLDivElement>(null);
  const tagInputRef = useRef<HTMLInputElement>(null);

  const closeTagPopover = () => { setTagOpen(false); setTagDraft(""); onRestoreCanvasFocus(); };
  const ime = useDialogImeGuard(closeTagPopover);

  useLayoutEffect(() => {
    if (!visible || selectedCount < 2) return;
    const parent = hostRef.current?.parentElement;
    if (!parent) return;
    const measure = () => {
      const next = Math.round(parent.clientWidth);
      setSurfaceWidth(prev => (prev === next ? prev : next));
    };
    measure();
    const ro = typeof ResizeObserver === "function" ? new ResizeObserver(measure) : null;
    ro?.observe(parent);
    return () => { ro?.disconnect(); };
  }, [visible, selectedCount]);

  useEffect(() => {
    if (!visible || selectedCount < 2) { setPaletteOpen(false); setTagOpen(false); setTagDraft(""); }
  }, [visible, selectedCount]);

  useEffect(() => {
    if (tagOpen) tagInputRef.current?.focus({ preventScroll: true });
  }, [tagOpen]);

  useEffect(() => {
    if (!paletteOpen && !tagOpen) return;
    const onPointerDown = (event: PointerEvent) => {
      if (event.target instanceof Node && hostRef.current?.contains(event.target)) return;
      setPaletteOpen(false);
      if (tagOpen) { setTagOpen(false); setTagDraft(""); }
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    return () => window.removeEventListener("pointerdown", onPointerDown, true);
  }, [paletteOpen, tagOpen]);

  if (!visible || selectedCount < 2) return null;

  const usableWidth = surfaceWidth > 0 ? Math.max(0, surfaceWidth - rightInset) : 0;
  const anchorTop = minimapOpen || (usableWidth > 0 && usableWidth < 520);

  const runDirect = (fn: () => void) => {
    setPaletteOpen(false);
    setTagOpen(false);
    fn();
    onRestoreCanvasFocus();
  };

  const handleSubmitTag = () => {
    const trimmed = tagDraft.trim();
    if (!trimmed) return;
    onBatchAddTag(trimmed);
    setTagDraft("");
    setTagOpen(false);
    onRestoreCanvasFocus();
  };

  return (
    <div
      ref={hostRef}
      className="mm-sel-bar"
      role="toolbar"
      aria-label={t("多选操作栏", "Multi-selection actions")}
      data-control-id="mindmap.selectionBar"
      data-anchor={anchorTop ? "top" : "bottom"}
      style={{ "--mm-sel-right-inset": `${rightInset}px` } as CSSProperties}
      onPointerDown={event => event.stopPropagation()}
      onMouseDown={event => {
        if (!(event.target instanceof Element && event.target.closest("input,textarea"))) event.preventDefault();
      }}
    >
      <span className="mm-sel-count" data-control-id="mindmap.selection.count">
        {t(`已选 ${selectedCount} 项`, `${selectedCount} selected`)}
      </span>
      <span className="mm-sel-sep" aria-hidden="true" />

      <div className="mm-sel-colors" role="group" aria-label={t("快速改色", "Quick recolor")}>
        {QUICK_COLOR_INDICES.map(idx => {
          const sw = HIGHLIGHT_PALETTE[idx];
          return (
            <button
              key={idx} type="button" className="mm-sel-dot"
              data-control-id={`mindmap.selection.color.${idx}`}
              aria-label={t(`改为${sw.name}`, `Color ${sw.name}`)} title={sw.name}
              onClick={() => runDirect(() => onRecolor(idx))}
            >
              <span style={{ backgroundColor: sw.cardHeader }} />
            </button>
          );
        })}
        <button
          type="button" className="mm-sel-icon-btn"
          data-control-id="mindmap.selection.colorExpand"
          aria-expanded={paletteOpen}
          aria-label={t("更多颜色", "More colors")} title={t("更多颜色", "More colors")}
          onClick={() => { setTagOpen(false); setPaletteOpen(prev => !prev); }}
        >
          <ChevronDown size={13} />
        </button>
      </div>

      <span className="mm-sel-sep" aria-hidden="true" />

      <button
        type="button" className="mm-sel-btn"
        data-control-id="mindmap.selection.merge"
        disabled={!canMerge || !onMerge}
        onClick={() => { if (canMerge && onMerge) runDirect(onMerge); }}
      >
        <Combine size={14} /><span>{t("合并卡片", "Merge cards")}</span>
      </button>

      <button
        type="button" className="mm-sel-btn"
        data-control-id="mindmap.selection.tags"
        aria-expanded={tagOpen}
        onClick={() => { setPaletteOpen(false); setTagOpen(prev => !prev); }}
      >
        <Tag size={14} /><span>{t("批量标签", "Batch tags")}</span>
      </button>

      {studyMode && onAddToReview && (
        <button
          type="button" className="mm-sel-btn"
          data-control-id="mindmap.selection.addToReview"
          onClick={() => runDirect(onAddToReview)}
        >
          <GraduationCap size={14} /><span>{t("加入复习", "Add to review")}</span>
        </button>
      )}

      <span className="mm-sel-sep" aria-hidden="true" />

      <button
        type="button" className="mm-sel-icon-btn"
        data-control-id="mindmap.selection.boundary"
        aria-label={t("外框", "Boundary")} title={t("外框", "Boundary")}
        onClick={() => runDirect(onBoundary)}
      >
        <SquareDashed size={15} />
      </button>

      <button
        type="button" className="mm-sel-icon-btn"
        data-control-id="mindmap.selection.summary"
        aria-label={t("概要", "Summary")} title={t("概要", "Summary")}
        onClick={() => runDirect(onSummary)}
      >
        <Braces size={15} />
      </button>

      {paletteOpen && (
        <div
          className="mm-sel-popover mm-sel-palette-grid"
          role="group" aria-label={t("全部颜色", "All colors")}
          data-control-id="mindmap.selection.colorGrid"
        >
          {HIGHLIGHT_PALETTE.map(sw => (
            <button
              key={sw.index} type="button" className="mm-sel-dot"
              data-control-id={`mindmap.selection.color.grid.${sw.index}`}
              aria-label={t(`改为${sw.name}`, `Color ${sw.name}`)} title={sw.name}
              onClick={() => runDirect(() => onRecolor(sw.index))}
            >
              <span style={{ backgroundColor: sw.cardHeader }} />
            </button>
          ))}
        </div>
      )}

      {tagOpen && (
        <div
          className="mm-sel-popover mm-sel-tag-dialog"
          role="dialog" aria-modal="true"
          aria-label={t("批量添加标签", "Batch add tag")}
          data-control-id="mindmap.selection.tagPopover"
          onCompositionStartCapture={ime.onCompositionStart}
          onCompositionEndCapture={ime.onCompositionEnd}
          onKeyDownCapture={event => {
            if (event.key === "Escape" && !ime.isImeActive(event)) {
              event.preventDefault();
              event.stopPropagation();
              closeTagPopover();
            }
          }}
          onKeyDown={event => event.stopPropagation()}
        >
          <input
            ref={tagInputRef} type="text" className="mm-sel-tag-input"
            value={tagDraft}
            placeholder={t("输入标签名…", "Enter tag…")}
            aria-label={t("标签名", "Tag name")}
            onChange={event => setTagDraft(event.target.value)}
            onKeyDown={event => {
              if (event.key === "Enter" && !ime.isImeActive(event)) {
                event.preventDefault();
                handleSubmitTag();
              }
            }}
          />
          <button type="button" className="mm-sel-tag-submit" disabled={!tagDraft.trim()} onClick={handleSubmitTag}>
            {t("添加", "Add")}
          </button>
          <button type="button" className="mm-sel-icon-btn" aria-label={t("关闭", "Close")} onClick={closeTagPopover}>
            <X size={13} />
          </button>
        </div>
      )}
    </div>
  );
}
