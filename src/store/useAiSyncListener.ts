import { useEffect } from "react";
import { subscribeAiDataChanged, subscribeAiStream } from "../api/aiAgent";
import type { AiDataChangedEvent, AiStreamEvent } from "../types/aiAgent";
import { useAiAgentStore } from "./useAiAgentStore";
import { useAexusStore } from "./useAexusStore";
import { dispatchLiveCommand } from "./liveCommands";
import { studySession } from "../components/mindmap/WorkbookSession";
import { textFor } from "./i18n";

const READER_DOMAINS = new Set<string>(["excerpts", "toc", "annotations", "notes", "reader", "ocr", "smart-crop"]);
const STRUCTURAL_LIBRARY_DOMAINS = new Set<string>(["library", "review"]);
const READER_BUSY_RE = /Reader is applying another edit/i;
const SILENT_RELOAD_ERROR_RE = /No mounted workspace handles|The requested document has been removed|Reader reload was cancelled/i;
let syncCmdSeq = 0;

function createSyncCommandId(): string {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID();
  }
  return `ai-sync-${Date.now().toString(36)}-${++syncCmdSeq}`;
}

function isBatchableDelta(event: AiStreamEvent): boolean {
  return event.kind === "textDelta" || event.kind === "reasoningDelta";
}

function appendOrCoalesceDelta(queue: AiStreamEvent[], event: AiStreamEvent) {
  const prev = queue[queue.length - 1];
  if (
    prev
    && isBatchableDelta(prev)
    && prev.kind === event.kind
    && prev.runId === event.runId
    && prev.sessionId === event.sessionId
    && prev.messageId === event.messageId
  ) {
    queue[queue.length - 1] = {
      ...prev,
      seq: event.seq > prev.seq ? event.seq : prev.seq,
      text: `${prev.text ?? ""}${event.text ?? ""}`,
    };
    return;
  }
  queue.push(event);
}

function collectMountedStudyReaderDocIds(primaryFallback?: string | null): string[] {
  const ids: string[] = [];
  const push = (id?: string | null) => {
    if (id && !ids.includes(id)) ids.push(id);
  };
  if (typeof document !== "undefined") {
    const primaryReader = document.querySelector<HTMLElement>(
      ".study-shell .study-primary .ar-reader, .study-shell .study-doc .ar-reader",
    );
    push(primaryReader?.dataset.readerDocumentId);
    const refSection = document.querySelector<HTMLElement>(".study-shell .study-reference[data-reference-document-id]");
    push(refSection?.dataset.referenceDocumentId);
    const refReader = document.querySelector<HTMLElement>(".study-shell .study-reference .ar-reader");
    push(refReader?.dataset.readerDocumentId);
  }
  push(primaryFallback);
  return ids;
}

/**
 * Global non-disruptive AI sync bridge mounted once in App.tsx.
 * Listens to `aexus://ai-stream` (with per-rAF delta coalescing) and `aexus://data-changed`
 * without disrupting open modals, sidebars, or unsaved drafts.
 */
export function useAiSyncListener(enabled: boolean) {
  useEffect(() => {
    if (!enabled) return;
    let active = true;
    let unsubStream: (() => void) | null = null;
    let unsubData: (() => void) | null = null;
    let libraryTimer: number | undefined;
    let settingsTimer: number | undefined;
    const retryTimers = new Set<number>();

    const pendingStream: AiStreamEvent[] = [];
    let streamRafId: number | null = null;

    const flushStreamQueue = () => {
      if (streamRafId !== null) {
        window.cancelAnimationFrame(streamRafId);
        streamRafId = null;
      }
      if (!active || pendingStream.length === 0) {
        pendingStream.length = 0;
        return;
      }
      const batch = pendingStream.splice(0, pendingStream.length);
      useAiAgentStore.getState().applyStreamBatch(batch);
    };

    const enqueueStreamEvent = (event: AiStreamEvent) => {
      if (!active) return;
      if (isBatchableDelta(event) && typeof window.requestAnimationFrame === "function") {
        appendOrCoalesceDelta(pendingStream, event);
        if (streamRafId === null) {
          streamRafId = window.requestAnimationFrame(() => {
            streamRafId = null;
            flushStreamQueue();
          });
        }
        return;
      }
      pendingStream.push(event);
      flushStreamQueue();
    };

    const reloadReaderWithRetry = (
      targetDocId: string,
      studySetID?: string,
      attempt = 0,
      silentIfUnavailable = false,
    ) => {
      if (!active) return;
      void dispatchLiveCommand({
        id: createSyncCommandId(),
        command: "reader.reload-data",
        documentID: targetDocId,
        studySetID,
        args: {},
      }).catch(err => {
        if (!active) return;
        const msg = err instanceof Error ? err.message : String(err);
        if (attempt === 0 && READER_BUSY_RE.test(msg)) {
          const timer = window.setTimeout(() => {
            retryTimers.delete(timer);
            reloadReaderWithRetry(targetDocId, studySetID, 1, silentIfUnavailable);
          }, 260);
          retryTimers.add(timer);
          return;
        }
        if (silentIfUnavailable && SILENT_RELOAD_ERROR_RE.test(msg)) {
          return;
        }
        useAexusStore.getState().showToast(msg);
      });
    };

    const handleDataChanged = (event: AiDataChangedEvent) => {
      if (!active || !Array.isArray(event.domains) || event.domains.length === 0) return;

      const domains = new Set<string>(event.domains);
      const appState = useAexusStore.getState();
      const t = textFor(appState.settings.language ?? appState.settings["ui.language"]);

      const needsLibraryRefresh = appState.route.kind === "library"
        || event.domains.some(domain => STRUCTURAL_LIBRARY_DOMAINS.has(domain));
      if (needsLibraryRefresh) {
        window.clearTimeout(libraryTimer);
        libraryTimer = window.setTimeout(() => {
          if (!active) return;
          void useAexusStore.getState().refreshLibrary().catch(err => {
            useAexusStore.getState().showToast(err instanceof Error ? err.message : String(err));
          });
        }, 120);
      }

      if (domains.has("settings")) {
        window.clearTimeout(settingsTimer);
        settingsTimer = window.setTimeout(() => {
          if (!active) return;
          void useAexusStore.getState().reloadWorkspace().catch(err => {
            useAexusStore.getState().showToast(err instanceof Error ? err.message : String(err));
          });
        }, 120);
      }

      if (domains.has("review")) {
        window.dispatchEvent(
          new CustomEvent("aexus-review-membership-changed", {
            detail: { studySetId: event.studySetId ?? null },
          }),
        );
      }

      // Refresh open readers on explicit reader domains AND on document-scoped library
      // mutations such as `doc smart-crop` and `doc ocr`, including dual-doc comparison reference panes.
      const hasReaderDomain = event.domains.some(domain => READER_DOMAINS.has(domain));
      const hasScopedDocLibraryMutation = domains.has("library") && Boolean(event.documentId);
      if ((hasReaderDomain || hasScopedDocLibraryMutation) && (appState.route.kind === "document" || appState.route.kind === "study")) {
        if (appState.route.kind === "document") {
          const activeDocId = appState.route.documentId;
          if (!event.documentId || event.documentId === activeDocId) {
            reloadReaderWithRetry(activeDocId, undefined, 0, !hasReaderDomain);
          }
        } else {
          const mountedDocIds = collectMountedStudyReaderDocIds(useAiAgentStore.getState().liveContext.documentId);
          if (event.documentId) {
            if (mountedDocIds.includes(event.documentId)) {
              reloadReaderWithRetry(event.documentId, appState.route.studySetId, 0, !hasReaderDomain);
            }
          } else if (hasReaderDomain) {
            for (const docId of mountedDocIds) {
              reloadReaderWithRetry(docId, appState.route.studySetId, 0, false);
            }
          }
        }
      }

      const wantsStudyLayoutReload = domains.has("layout")
        || (domains.has("library") && domains.has("mindmap"));
      if ((domains.has("mindmap") || wantsStudyLayoutReload) && appState.route.kind === "study") {
        const activeStudyId = appState.route.studySetId;
        if (!event.studySetId || event.studySetId === activeStudyId) {
          const session = studySession(activeStudyId);
          const snap = session.snapshot();
          if (!snap.dirty && !snap.saving && !snap.conflict && !snap.blocked) {
            if (wantsStudyLayoutReload) {
              void dispatchLiveCommand({
                id: createSyncCommandId(),
                command: "study.reload-layout",
                studySetID: activeStudyId,
                args: { studySetID: activeStudyId },
              }).catch(() => {
                if (!active || !domains.has("mindmap")) return;
                void session.load().catch(err => {
                  useAexusStore.getState().showToast(err instanceof Error ? err.message : String(err));
                });
              });
            } else {
              void session.load().catch(err => {
                useAexusStore.getState().showToast(err instanceof Error ? err.message : String(err));
              });
            }
          } else {
            appState.showToast(
              t(
                "AI 已更新思维导图；你当前有未保存的编辑，请先保存或放弃草稿后再同步最新内容。",
                "AI updated the mind map, but you have unsaved edits. Save or discard your draft to sync the latest changes.",
              ),
            );
          }
        }
      }

      window.dispatchEvent(new CustomEvent<AiDataChangedEvent>("aexus-ai-data-changed", { detail: event }));
    };

    void subscribeAiStream(enqueueStreamEvent).then(stop => {
      if (active) unsubStream = stop;
      else stop();
    });

    void subscribeAiDataChanged(handleDataChanged).then(stop => {
      if (active) unsubData = stop;
      else stop();
    });

    return () => {
      active = false;
      if (streamRafId !== null) window.cancelAnimationFrame(streamRafId);
      pendingStream.length = 0;
      window.clearTimeout(libraryTimer);
      window.clearTimeout(settingsTimer);
      for (const timer of retryTimers) window.clearTimeout(timer);
      retryTimers.clear();
      unsubStream?.();
      unsubData?.();
    };
  }, [enabled]);
}
