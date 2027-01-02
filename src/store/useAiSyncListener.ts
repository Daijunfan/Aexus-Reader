import { useEffect } from "react";
import { subscribeAiDataChanged, subscribeAiStream } from "../api/aiAgent";
import type { AiDataChangedEvent } from "../types/aiAgent";
import { useAiAgentStore } from "./useAiAgentStore";
import { useAexusStore } from "./useAexusStore";
import { dispatchLiveCommand } from "./liveCommands";
import { studySession } from "../components/mindmap/WorkbookSession";
import { textFor } from "./i18n";

const READER_DOMAINS = new Set(["excerpts", "toc", "annotations", "notes"]);
const STRUCTURAL_LIBRARY_DOMAINS = new Set(["library", "review"]);

/**
 * Global non-disruptive AI sync bridge mounted once in App.tsx.
 * Listens to `aexus://ai-stream` and `aexus://data-changed` without throwing
 * on open modals, sidebars, or unsaved drafts.
 */
export function useAiSyncListener(enabled: boolean) {
  useEffect(() => {
    if (!enabled) return;
    let active = true;
    let unsubStream: (() => void) | null = null;
    let unsubData: (() => void) | null = null;
    let libraryTimer: number | undefined;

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

      const hasReaderDomain = event.domains.some(domain => READER_DOMAINS.has(domain));
      if (hasReaderDomain && (appState.route.kind === "document" || appState.route.kind === "study")) {
        const activeDocId = appState.route.kind === "document"
          ? appState.route.documentId
          : useAiAgentStore.getState().liveContext.documentId ?? undefined;
        const targetDocId = event.documentId ?? activeDocId;
        if (targetDocId && (!event.documentId || !activeDocId || event.documentId === activeDocId)) {
          void dispatchLiveCommand({
            id: crypto.randomUUID(),
            command: "reader.reload-data",
            documentID: targetDocId,
            studySetID: appState.route.kind === "study" ? appState.route.studySetId : undefined,
            args: {},
          }).catch(err => {
            useAexusStore.getState().showToast(err instanceof Error ? err.message : String(err));
          });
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
              t("AI 已更新思维导图，当前有未保存编辑，保存后自动同步。", "AI updated the mind map; your unsaved draft will sync once saved."),
            );
          }
        }
      }

      window.dispatchEvent(new CustomEvent<AiDataChangedEvent>("aexus-ai-data-changed", { detail: event }));
    };

    void subscribeAiStream(event => {
      if (active) useAiAgentStore.getState().applyStreamEvent(event);
    }).then(stop => {
      if (active) unsubStream = stop;
      else stop();
    });

    void subscribeAiDataChanged(handleDataChanged).then(stop => {
      if (active) unsubData = stop;
      else stop();
    });

    return () => {
      active = false;
      window.clearTimeout(libraryTimer);
      unsubStream?.();
      unsubData?.();
    };
  }, [enabled]);
}
