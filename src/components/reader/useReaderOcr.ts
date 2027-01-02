import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { isTauri } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument } from "../../types/aexus";
import type {
  DocumentOcrStatus,
  OcrLanguageOption,
  OcrProgressEvent,
  OcrRecognitionMode,
} from "../../types/ocr";
import {
  parseOcrLanguageSetting,
  presetToOcrLanguageSetting,
  resolveOcrLanguagePreset,
} from "./ocrTextCleanup";

export const OCR_UPDATED_EVENT = "aexus-ocr-updated";

const SETTING_LANGUAGES = "reader.ocr-languages";
const SETTING_MODE = "reader.ocr-mode";
const SETTING_MERGE_LINES = "reader.ocr-merge-lines";

interface ExtendedBatchBreakdown {
  skippedCached?: number;
  skippedEmbedded?: number;
  emptyPages?: number;
}

function readBatchBreakdown(summary: unknown): ExtendedBatchBreakdown {
  if (!summary || typeof summary !== "object") return {};
  const obj = summary as Record<string, unknown>;
  return {
    skippedCached: typeof obj.skippedCached === "number" ? obj.skippedCached : undefined,
    skippedEmbedded: typeof obj.skippedEmbedded === "number" ? obj.skippedEmbedded : undefined,
    emptyPages: typeof obj.emptyPages === "number" ? obj.emptyPages : undefined,
  };
}

function isEmptyOcrReason(reason: unknown): boolean {
  const raw = reason instanceof Error ? reason.message : String(reason ?? "");
  return /ocr returned no text|no readable text|no text (?:was )?found|empty ocr/i.test(raw);
}

function formatOcrReason(reason: unknown, t: (zh: string, en: string) => string): string {
  if (isEmptyOcrReason(reason)) {
    return t("当前页未识别到文字", "No readable text detected on this page");
  }
  return reason instanceof Error ? reason.message : String(reason ?? "");
}

export function useReaderOcr(
  doc: AexusDocument,
  page: number,
  options?: { onOcrUpdated?: () => void },
) {
  const db = useAexusStore((s) => s.dbPath);
  const toast = useAexusStore((s) => s.showToast);
  const setSetting = useAexusStore((s) => s.setSetting);
  const rawLanguages = useAexusStore((s) => s.settings[SETTING_LANGUAGES]);
  const rawMode = useAexusStore((s) => s.settings[SETTING_MODE]);
  const rawMergeLines = useAexusStore((s) => s.settings[SETTING_MERGE_LINES]);
  const t = useText();

  const [progress, setProgress] = useState("");
  const [busy, setBusy] = useState(false);
  const [batch, setBatch] = useState<OcrProgressEvent | null>(null);
  const [status, setStatus] = useState<DocumentOcrStatus | null>(null);
  const [languages, setLanguages] = useState<OcrLanguageOption[]>([]);
  const [metadataRequested, setMetadataRequested] = useState(false);
  const [statusVersion, setStatusVersion] = useState(0);

  const job = useRef<AbortController | null>(null);
  const batchActive = useRef(false);
  const onOcrUpdatedRef = useRef(options?.onOcrUpdated);
  onOcrUpdatedRef.current = options?.onOcrUpdated;

  const available =
    !doc.virtualPDF &&
    Boolean(doc.filePath) &&
    doc.pageCount > 0 &&
    (doc.format === "pdf" || doc.format === "image");

  const selectedLanguage = resolveOcrLanguagePreset(rawLanguages);
  const mode: OcrRecognitionMode = rawMode === "fast" ? "fast" : "accurate";
  const mergeLines = rawMergeLines !== "false";

  const notifyOcrUpdated = useCallback((documentId: string) => {
    if (typeof window !== "undefined") {
      window.dispatchEvent(new CustomEvent(OCR_UPDATED_EVENT, { detail: { documentId } }));
    }
    onOcrUpdatedRef.current?.();
  }, []);

  const refreshStatus = useCallback(() => {
    setMetadataRequested(true);
    setStatusVersion((v) => v + 1);
  }, []);

  const ensureLoaded = useCallback(() => {
    setMetadataRequested(true);
  }, []);

  useLayoutEffect(() => {
    setProgress("");
    setBusy(false);
    setBatch(null);
    setStatus(null);
    setMetadataRequested(false);
    batchActive.current = false;
    return () => {
      if (job.current || batchActive.current) {
        job.current?.abort();
        job.current = null;
        batchActive.current = false;
        void Promise.resolve().then(() => api.cancelDocumentOcr(doc.id)).catch(() => undefined);
      }
    };
  }, [db, doc.id, doc.filePath, doc.fileSize, doc.pageCount, available]);

  useEffect(() => {
    if (!available || !metadataRequested) return;
    let alive = true;
    void Promise.resolve().then(() => api.listOcrLanguages())
      .then((list) => { if (alive && Array.isArray(list)) setLanguages(list); })
      .catch(() => undefined);
    return () => { alive = false; };
  }, [available, metadataRequested]);

  useEffect(() => {
    if (!available || !metadataRequested) { if (!available) setStatus(null); return; }
    let alive = true;
    void Promise.resolve().then(() => api.getDocumentOcrStatus(doc.id))
      .then((next) => { if (alive && next) setStatus(next); })
      .catch(() => { if (alive) setStatus(null); });
    return () => { alive = false; };
  }, [available, metadataRequested, db, doc.id, doc.format, statusVersion]);

  useEffect(() => {
    if (!available) return;
    let unlisten: (() => void) | null = null;
    let disposed = false;
    try {
      if (!isTauri()) return;
      void listen<OcrProgressEvent>("aexus-ocr-progress", ({ payload }) => {
        if (!payload || payload.documentId !== doc.id) return;
        setBatch(payload);
        if (payload.status === "running") {
          setProgress(`${payload.completed}/${payload.totalPages}`);
        } else if (!batchActive.current) {
          setProgress("");
          if (payload.indexed > 0) { refreshStatus(); notifyOcrUpdated(doc.id); }
        }
      }).then((fn) => { if (disposed) fn(); else unlisten = fn; }).catch(() => undefined);
    } catch { return; }
    return () => { disposed = true; unlisten?.(); };
  }, [available, doc.id, notifyOcrUpdated, refreshStatus]);

  const setLanguagePreset = useCallback(
    (preset: string) => { void setSetting(SETTING_LANGUAGES, presetToOcrLanguageSetting(preset)); },
    [setSetting],
  );
  const setMode = useCallback(
    (next: OcrRecognitionMode) => { void setSetting(SETTING_MODE, next); },
    [setSetting],
  );
  const setMergeLines = useCallback(
    (enabled: boolean) => { void setSetting(SETTING_MERGE_LINES, String(enabled)); },
    [setSetting],
  );
  const dismissScannedBanner = useCallback(() => undefined, []);

  const cancel = useCallback(() => {
    const active = job.current;
    if (batchActive.current || batch?.status === "running") {
      setProgress(t("正在停止…", "Stopping…"));
      void Promise.resolve().then(() => api.cancelDocumentOcr(doc.id)).catch(() => undefined);
    } else if (active) {
      active.abort();
      setProgress(t("正在停止…", "Stopping…"));
      void Promise.resolve().then(() => api.cancelDocumentOcr(doc.id)).catch(() => undefined);
    }
  }, [batch?.status, doc.id, t]);

  const start = useCallback(
    async (all: boolean, opts?: { forceReocr?: boolean }) => {
      if (!available || job.current) return;
      const active = new AbortController();
      job.current = active;
      setBusy(true);
      const parsedLangs = parseOcrLanguageSetting(rawLanguages);
      const langParam = parsedLangs.length > 0 ? parsedLangs : undefined;
      const forceReocr = Boolean(opts?.forceReocr);
      try {
        if (!all) {
          setProgress(`P.${page + 1}…`);
          await api.indexOcrPage(doc.id, page, {
            languages: langParam, mode, joinParagraphs: mergeLines, forceReocr,
          });
          if (active.signal.aborted || job.current !== active || useAexusStore.getState().dbPath !== db) return;
          refreshStatus();
          notifyOcrUpdated(doc.id);
          toast(`${t("离线 OCR 完成", "Offline OCR finished")} · P.${page + 1}`);
          return;
        }
        batchActive.current = true;
        setProgress(`0/${doc.pageCount}`);
        setBatch({
          documentId: doc.id, currentPage: 0, totalPages: doc.pageCount,
          completed: 0, indexed: 0, skipped: 0, failed: 0, status: "running",
        });
        const summary = await api.startDocumentOcr(doc.id, {
          skipPagesWithText: true, forceReocr, languages: langParam, mode, joinParagraphs: mergeLines,
        });
        if (job.current !== active || useAexusStore.getState().dbPath !== db) return;
        const localizedErr = summary.lastError ? formatOcrReason(summary.lastError, t) : null;
        setBatch({
          documentId: doc.id, currentPage: summary.completed, totalPages: summary.totalPages,
          completed: summary.completed,
          indexed: summary.indexed, skipped: summary.skipped, failed: summary.failed,
          status: summary.status,
          lastError: localizedErr,
        });
        if (summary.indexed > 0) { refreshStatus(); notifyOcrUpdated(doc.id); }
        const label = summary.status === "cancelled"
          ? t("已停止离线 OCR", "Offline OCR stopped")
          : summary.status === "failed"
            ? t("离线 OCR 失败", "Offline OCR failed")
            : t("离线 OCR 完成", "Offline OCR finished");
        const breakdown = readBatchBreakdown(summary);
        const skippedCached = breakdown.skippedCached ?? summary.skipped;
        const skippedEmbedded = breakdown.skippedEmbedded ?? 0;
        const emptyPages = breakdown.emptyPages ?? 0;
        const parts = [t(`本次识别 ${summary.indexed} 页`, `Recognized ${summary.indexed}`)];
        if (skippedCached > 0) parts.push(t(`已缓存跳过 ${skippedCached} 页`, `${skippedCached} cached skipped`));
        if (skippedEmbedded > 0) parts.push(t(`已有文字跳过 ${skippedEmbedded} 页`, `${skippedEmbedded} embedded text skipped`));
        if (emptyPages > 0) parts.push(t(`空白无字 ${emptyPages} 页`, `${emptyPages} blank`));
        const detail = `${parts.join("，")}（${t(`共 ${summary.totalPages} 页`, `${summary.totalPages} total`)}）`;
        toast(
          `${label} · ${detail}` +
            (summary.failed > 0 ? ` · ${t("失败 ", "Failed ")}${summary.failed}` : "") +
            (localizedErr ? ` · ${localizedErr}` : ""),
        );
      } catch (reason) {
        if (active.signal.aborted || job.current !== active || useAexusStore.getState().dbPath !== db) return;
        const msg = formatOcrReason(reason, t);
        if (all) setBatch((prev) => (prev ? { ...prev, status: "failed", lastError: msg } : null));
        toast(
          isEmptyOcrReason(reason) && !all
            ? `${msg} · P.${page + 1}`
            : `${t("离线 OCR 失败", "Offline OCR failed")} · ${msg}`,
        );
      } finally {
        batchActive.current = false;
        if (job.current === active) { job.current = null; setBusy(false); setProgress(""); }
      }
    },
    [available, db, doc.id, doc.pageCount, mergeLines, mode, notifyOcrUpdated, page, rawLanguages, refreshStatus, t, toast],
  );

  return {
    available, progress, busy, batch, status, totalPages: status?.totalPages ?? doc.pageCount, languages, selectedLanguage, mode, mergeLines,
    scannedBannerVisible: false, dismissScannedBanner, setLanguagePreset, setMode, setMergeLines,
    start, cancel, refreshStatus, ensureLoaded,
  };
}
