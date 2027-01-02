import { useEffect } from "react";
import { subscribeAiDataChanged, subscribeAiStream } from "../api/aiAgent";
import type { AiDataChangedEvent, AiStreamEvent } from "../types/aiAgent";
import { useAiAgentStore } from "./useAiAgentStore";
import { useAexusStore } from "./useAexusStore";
import { dispatchLiveCommand } from "./liveCommands";
import { studySession } from "../components/mindmap/WorkbookSession";
import { textFor } from "./i18n";

const READER_DOMAINS = new Set(["excerpts", "toc", "annotations", "notes"]);
const STRUCTURAL_LIBRARY_DOMAINS = new Set(["library", "review"]);
const READER_BUSY_RE = /Reader is applying another edit/i;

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

    const reloadReaderWithRetry = (targetDocId: string, studySetID?: string, attempt = 0) => {
      if (!active) return;
      void dispatchLiveCommand({
        id: crypto.randomUUID(),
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
            reloadReaderWithRetry(targetDocId, studySetID, 1);
          }, 260);
          retryTimers.add(timer);
          return;
        }
        useAexusStore.getState().showToast(msg);
      });
    };

    const handleDataChanged = (event: AiDataChangedEvent) => {
      if (!active || !Array.isArray(event.domains) || event.domains.length === 0) return;

      const domains = new Set(event.domains);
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

      const hasReaderDomain = event.domains.some(domain => READER_DOMAINS.has(domain));
      if (hasReaderDomain && (appState.route.kind === "document" || appState.route.kind === "study")) {
        const activeDocId = appState.route.kind === "document"
          ? appState.route.documentId
          : useAiAgentStore.getState().liveContext.documentId ?? undefined;
        const targetDocId = event.documentId ?? activeDocId;
        if (targetDocId && (!event.documentId || !activeDocId || event.documentId === activeDocId)) {
          reloadReaderWithRetry(
            targetDocId,
            appState.route.kind === "study" ? appState.route.studySetId : undefined,
          );
        }
      }

      if (domains.has("mindmap") && appState.route.kind === "study") {
        const activeStudyId = appState.route.studySetId;
        if (!event.studySetId || event.studySetId === activeStudyId) {
          const session = studySession(activeStudyId);
          const snap = session.snapshot();
          if (!snap.dirty && !snap.saving && !snap.conflict && !snap.blocked) {
            void session.load().catch(err => {
              useAexusStore.getState().showToast(err instanceof Error ? err.message : String(err));
            });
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
