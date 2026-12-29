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

const dismissedScannedDocs = new Set<string>();
const pageTextEmptyCache = new Map<string, boolean>();
const sessionIndexedPages = new Map<string, Set<number>>();

function markPageIndexed(docId: string, page: number): void {
  const pages = sessionIndexedPages.get(docId) ?? new Set<number>();
  pages.add(page);
  sessionIndexedPages.set(docId, pages);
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
  const [pageHasNoText, setPageHasNoText] = useState(false);
  const [bannerDismissed, setBannerDismissed] = useState(() => dismissedScannedDocs.has(doc.id));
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

  const refreshStatus = useCallback(() => setStatusVersion((v) => v + 1), []);

  useLayoutEffect(() => {
    setProgress("");
    setBusy(false);
    setBatch(null);
    setStatus(null);
    setBannerDismissed(dismissedScannedDocs.has(doc.id));
    batchActive.current = false;
    return () => {
      job.current?.abort();
      job.current = null;
      batchActive.current = false;
    };
  }, [db, doc.id, doc.filePath, doc.fileSize, doc.pageCount, available]);

  useEffect(() => {
    if (!available) return;
    let alive = true;
    void Promise.resolve().then(() => api.listOcrLanguages())
      .then((list) => { if (alive && Array.isArray(list)) setLanguages(list); })
      .catch(() => undefined);
    return () => { alive = false; };
  }, [available]);

  useEffect(() => {
    if (!available || doc.format !== "pdf") { setStatus(null); return; }
    let alive = true;
    void Promise.resolve().then(() => api.getDocumentOcrStatus(doc.id))
      .then((next) => { if (alive && next) setStatus(next); })
      .catch(() => { if (alive) setStatus(null); });
    return () => { alive = false; };
  }, [available, db, doc.id, doc.format, statusVersion]);

  useEffect(() => {
    if (!available || doc.format !== "pdf" || doc.notebookPaperStyle) { setPageHasNoText(false); return; }
    const key = `${doc.id}:${page}`;
    const cached = pageTextEmptyCache.get(key);
    if (cached !== undefined) { setPageHasNoText(cached); return; }
    let alive = true;
    void Promise.resolve().then(() => api.getPdfPageText(doc.id, page))
      .then((text) => {
        const empty = typeof text === "string" ? text.trim().length === 0 : false;
        pageTextEmptyCache.set(key, empty);
        if (alive) setPageHasNoText(empty);
      })
      .catch(() => { if (alive) setPageHasNoText(false); });
    return () => { alive = false; };
  }, [available, doc.id, doc.format, doc.notebookPaperStyle, page]);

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
  const dismissScannedBanner = useCallback(() => {
    dismissedScannedDocs.add(doc.id);
    setBannerDismissed(true);
  }, [doc.id]);

  const cancel = useCallback(() => {
    job.current?.abort();
    if (batchActive.current || batch?.status === "running") {
      void Promise.resolve().then(() => api.cancelDocumentOcr(doc.id)).catch(() => undefined);
    }
  }, [batch?.status, doc.id]);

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
          if (job.current !== active || useAexusStore.getState().dbPath !== db) return;
          markPageIndexed(doc.id, page);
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
        setBatch({
          documentId: doc.id, currentPage: summary.completed, totalPages: summary.totalPages,
          completed: summary.completed,
          indexed: summary.indexed, skipped: summary.skipped, failed: summary.failed,
          status: summary.status,
          lastError: summary.lastError ?? null,
        });
        if (summary.indexed > 0) { refreshStatus(); notifyOcrUpdated(doc.id); }
        const label = summary.status === "cancelled"
          ? t("已停止离线 OCR", "Offline OCR stopped")
          : summary.status === "failed"
            ? t("离线 OCR 失败", "Offline OCR failed")
            : t("离线 OCR 完成", "Offline OCR finished");
        const detail = summary.skipped > 0 && summary.status !== "failed"
          ? t(
              `本次识别 ${summary.indexed} 页，已缓存跳过 ${summary.skipped} 页（共 ${summary.totalPages} 页）`,
              `Recognized ${summary.indexed}, skipped ${summary.skipped} cached (${summary.totalPages} total)`,
            )
          : `${t("已索引 ", "Indexed ")}${summary.indexed}/${summary.totalPages}` +
            (summary.skipped > 0 ? ` · ${t("已跳过 ", "Skipped ")}${summary.skipped}` : "");
        toast(
          `${label} · ${detail}` +
            (summary.failed > 0 ? ` · ${t("失败 ", "Failed ")}${summary.failed}` : "") +
            (summary.lastError ? ` · ${summary.lastError}` : ""),
        );
      } catch (reason) {
        if (job.current !== active || useAexusStore.getState().dbPath !== db) return;
        if (all) setBatch((prev) => (prev ? { ...prev, status: "failed", lastError: String(reason) } : null));
        toast(`${t("离线 OCR 失败", "Offline OCR failed")} · ${String(reason)}`);
      } finally {
        batchActive.current = false;
        if (job.current === active) { job.current = null; setBusy(false); setProgress(""); }
      }
    },
    [available, db, doc.id, doc.pageCount, mergeLines, mode, notifyOcrUpdated, page, rawLanguages, refreshStatus, t, toast],
  );

  const pageIndexedInSession = sessionIndexedPages.get(doc.id)?.has(page) ?? false;
  const hasUncachedOcr =
    status !== null &&
    (status.indexedOcrPages === 0 ||
      (status.indexedOcrPages < status.totalPages && status.scannedCandidatePages > 0));
  const scannedBannerVisible =
    available && doc.format === "pdf" && !doc.notebookPaperStyle && !bannerDismissed && !pageIndexedInSession && pageHasNoText && hasUncachedOcr;

  return {
    available, progress, busy, batch, status, languages, selectedLanguage, mode, mergeLines,
    scannedBannerVisible, dismissScannedBanner, setLanguagePreset, setMode, setMergeLines,
    start, cancel, refreshStatus,
  };
}
