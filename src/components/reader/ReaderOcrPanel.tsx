import { useEffect, useRef } from "react";
import { RotateCw, ScanText, Square, X } from "lucide-react";
import { useText } from "../../store/i18n";
import type { OcrLanguageOption } from "../../types/ocr";
import { OCR_LANGUAGE_PRESETS } from "./ocrTextCleanup";
import type { useReaderOcr } from "./useReaderOcr";
import "./ReaderOcrPanel.css";

function missingPresetTags(
  presetTags: readonly string[],
  installed: readonly OcrLanguageOption[],
): string[] {
  if (presetTags.length === 0 || installed.length === 0) return [];
  const normalized = installed.flatMap((item) =>
    item.tag.toLowerCase().split(/[+,]/).map((part) => part.trim()).filter(Boolean),
  );
  return presetTags.filter((tag) => {
    const lower = tag.toLowerCase();
    return !normalized.some(
      (inst) => inst === lower || inst.startsWith(`${lower}-`) || lower.startsWith(`${inst}-`),
    );
  });
}

export interface ReaderOcrPanelProps {
  ocr: ReturnType<typeof useReaderOcr>;
  page: number;
  onClose: () => void;
}

export interface ReaderOcrProgressPillProps {
  ocr: ReturnType<typeof useReaderOcr>;
}

export function ReaderOcrPanel({ ocr, page, onClose }: ReaderOcrPanelProps) {
  const t = useText();
  const rootRef = useRef<HTMLElement>(null);
  const closeRef = useRef(onClose);
  closeRef.current = onClose;

  useEffect(() => {
    ocr.ensureLoaded?.();
  }, [ocr.ensureLoaded]);

  useEffect(() => {
    const onPointerDown = (event: PointerEvent) => {
      if (
        event.target instanceof Element &&
        (rootRef.current?.contains(event.target) ||
          event.target.closest('.ar-menu-trigger,[data-control-id="reader.ocr.progressPill"],[data-control-id="reader.ocr.openPanel"]'))
      ) {
        return;
      }
      if (event.target instanceof Node && !rootRef.current?.contains(event.target)) {
        closeRef.current();
      }
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (
        event.key !== "Escape" ||
        event.defaultPrevented ||
        event.isComposing ||
        event.keyCode === 229 ||
        event.repeat ||
        event.metaKey ||
        event.ctrlKey ||
        event.altKey ||
        event.shiftKey ||
        document.querySelector('dialog[open],[aria-modal="true"]')
      ) {
        return;
      }
      event.preventDefault();
      event.stopPropagation();
      closeRef.current();
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown, true);
    return () => {
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("keydown", onKeyDown, true);
    };
  }, []);

  const isRunning = ocr.busy || ocr.batch?.status === "running";
  const indexedCount = ocr.status?.indexedOcrPages ?? 0;
  const totalPages = ocr.status?.totalPages ?? ocr.totalPages ?? 0;

  return (
    <section
      ref={rootRef}
      className="ar-reader-pop ar-ocr-panel"
      role="dialog"
      aria-label={t("离线 OCR 设置", "Offline OCR settings")}
      data-control-id="reader.ocr.panel"
      data-reader-ocr-panel="true"
    >
      <header className="ar-ocr-panel-head">
        <strong className="ar-ocr-panel-title">
          <ScanText size={14} aria-hidden="true" />
          <span>{t("离线 OCR 设置", "Offline OCR")}</span>
        </strong>
        <button
          type="button"
          className="ar-ocr-panel-close"
          aria-label={t("关闭", "Close")}
          onClick={onClose}
        >
          <X size={14} aria-hidden="true" />
        </button>
      </header>

      <div className="ar-ocr-section">
        <span className="ar-ocr-label">{t("识别语言", "Recognition languages")}</span>
        <div
          className="ar-ocr-chips"
          role="group"
          aria-label={t("识别语言", "Recognition languages")}
          data-control-id="reader.ocr.language"
        >
          {OCR_LANGUAGE_PRESETS.map((preset) => {
            const missing = missingPresetTags(preset.tags, ocr.languages);
            const missingTitle = missing.length > 0
              ? t(
                  `系统未检测到离线 OCR 语言包（${missing.join(", ")}），识别时将回退系统默认语言`,
                  `Offline OCR language pack not detected (${missing.join(", ")}); will fall back to system default`,
                )
              : undefined;
            return (
              <button
                key={preset.id}
                type="button"
                className="ar-ocr-chip"
                data-ocr-lang={preset.id}
                data-missing-lang={missing.length > 0 ? "true" : undefined}
                title={missingTitle}
                aria-pressed={ocr.selectedLanguage === preset.id}
                onClick={() => ocr.setLanguagePreset(preset.id)}
              >
                {t(preset.labelZh, preset.labelEn)}
              </button>
            );
          })}
        </div>
        {(() => {
          const activePreset = OCR_LANGUAGE_PRESETS.find((item) => item.id === ocr.selectedLanguage);
          const missing = activePreset ? missingPresetTags(activePreset.tags, ocr.languages) : [];
          return missing.length > 0 ? (
            <p className="ar-ocr-lang-hint" role="note">
              {t(
                `系统未检测到 ${missing.join(" / ")} 语言包，识别时将自动回退默认语言。`,
                `Language pack (${missing.join(" / ")}) not detected on this system; recognition will fall back to default languages.`,
              )}
            </p>
          ) : null;
        })()}
      </div>

      <div className="ar-ocr-section">
        <span className="ar-ocr-label">{t("识别精度", "Recognition quality")}</span>
        <div
          className="ar-ocr-segmented"
          role="group"
          aria-label={t("识别精度", "Recognition quality")}
          data-control-id="reader.ocr.quality"
        >
          <button
            type="button"
            className="ar-ocr-segment"
            data-ocr-mode="accurate"
            aria-pressed={ocr.mode === "accurate"}
            onClick={() => ocr.setMode("accurate")}
          >
            {t("精准模式", "Accurate")}
          </button>
          <button
            type="button"
            className="ar-ocr-segment"
            data-ocr-mode="fast"
            aria-pressed={ocr.mode === "fast"}
            onClick={() => ocr.setMode("fast")}
          >
            {t("快速模式", "Fast")}
          </button>
        </div>
      </div>

      <label className="ar-ocr-switch-row">
        <span>{t("智能合并断行与连字符", "Smart-merge wrapped lines & hyphens")}</span>
        <input
          type="checkbox"
          data-control-id="reader.ocr.mergeLines"
          checked={ocr.mergeLines}
          onChange={(event) => ocr.setMergeLines(event.currentTarget.checked)}
        />
      </label>

      <div className="ar-ocr-status" role="status">
        <span>
          {t(
            `已索引 ${indexedCount} / ${totalPages} 页`,
            `${indexedCount} / ${totalPages} pages indexed`,
          )}
        </span>
        {ocr.progress ? <span className="ar-ocr-status-progress">{ocr.progress}</span> : null}
      </div>

      <div className="ar-ocr-actions">
        <button
          type="button"
          className="ar-ocr-action ar-ocr-action-primary"
          data-control-id="reader.ocr.scanCurrentPage"
          disabled={!ocr.available || isRunning}
          onClick={() => void ocr.start(false)}
        >
          <ScanText size={13} aria-hidden="true" />
          <span>
            {t(`识别当前页 (P.${page + 1})`, `Scan current page (P.${page + 1})`)}
          </span>
        </button>
        <button
          type="button"
          className="ar-ocr-action"
          data-control-id="reader.ocr.rescanCurrentPage"
          disabled={!ocr.available || isRunning}
          onClick={() => void ocr.start(false, { forceReocr: true })}
        >
          <RotateCw size={13} aria-hidden="true" />
          <span>{t("重新识别当前页", "Re-scan current page")}</span>
        </button>
        <button
          type="button"
          className="ar-ocr-action"
          data-control-id="reader.ocr.scanDocument"
          disabled={!ocr.available || isRunning}
          onClick={() => void ocr.start(true)}
        >
          <span>{t("识别整本（跳过已缓存）", "Scan document (skip cached)")}</span>
        </button>
        {isRunning ? (
          <button
            type="button"
            className="ar-ocr-action ar-ocr-action-danger"
            data-control-id="reader.ocr.cancel"
            onClick={ocr.cancel}
          >
            <Square size={12} aria-hidden="true" />
            <span>{t("停止", "Stop")}</span>
          </button>
        ) : null}
      </div>
    </section>
  );
}

export function ReaderOcrProgressPill({ ocr }: ReaderOcrProgressPillProps) {
  const t = useText();
  const visible = ocr.batch?.status === "running" || ocr.busy;
  if (!visible) return null;

  const total = ocr.batch?.totalPages ?? 0;
  const completed = ocr.batch?.completed ?? 0;
  const skipped = ocr.batch?.skipped ?? 0;
  const pct = total > 0 ? Math.min(100, Math.round((completed / total) * 100)) : 0;

  const summaryText = ocr.batch
    ? t(
        `OCR 识别中 · ${completed} / ${total} 页（已跳过 ${skipped} 页）`,
        `OCR scanning · ${completed} / ${total} pages (${skipped} skipped)`,
      )
    : t(
        `OCR 识别中 · ${ocr.progress || "…"}`,
        `OCR scanning · ${ocr.progress || "…"}`,
      );

  return (
    <div
      className="ar-ocr-progress-pill"
      data-control-id="reader.ocr.progressPill"
      role="status"
      aria-live="polite"
    >
      <div className="ar-ocr-progress-top">
        <span className="ar-ocr-progress-text">
          <ScanText size={13} aria-hidden="true" />
          <span>{summaryText}</span>
        </span>
        <button
          type="button"
          className="ar-ocr-progress-stop"
          data-control-id="reader.ocr.stopBatch"
          onClick={ocr.cancel}
        >
          {t("停止", "Stop")}
        </button>
      </div>
      <div
        className="ar-ocr-progress-track"
        role="progressbar"
        aria-valuemin={0}
        aria-valuemax={Math.max(1, total)}
        aria-valuenow={completed}
      >
        <div className="ar-ocr-progress-bar" style={{ width: `${pct}%` }} />
      </div>
    </div>
  );
}
