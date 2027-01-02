import { isTauri } from "@tauri-apps/api/core";
import type {
  AiDeepLink,
  AiLiveContext,
  AiMessage,
  AiSession,
  AiStreamEvent,
  AiToolCall,
  AiToolCallStatus,
} from "../types/aiAgent";
import { useAexusStore } from "./useAexusStore";
import { dispatchLiveCommand, type LiveRequest } from "./liveCommands";
import { navigateThen } from "./workspaceNavigation";
import { textFor } from "./i18n";

export const AI_SIDEBAR_DEFAULT_WIDTH = 380;
export const AI_SIDEBAR_MIN_WIDTH = 300;
export const AI_SIDEBAR_MAX_WIDTH = 720;

export const INITIAL_AI_LIVE_CONTEXT: AiLiveContext = {
  workspace: "library",
  librarySection: "documents",
  folderId: null,
  folderName: null,
  activeTag: null,
  selectedItems: [],
  documentId: null,
  documentTitle: null,
  documentFormat: null,
  pageIndex: null,
  pageCount: null,
  selectionText: null,
  selectionDocumentId: null,
  selectionPageIndex: null,
  activeExcerptId: null,
  activeExcerptText: null,
  studySetId: null,
  studySetTitle: null,
  selectedNodeIds: [],
  selectedNodeTitles: [],
  reviewDeckName: null,
  activeCard: null,
  workbookPath: null,
};

export function clampSidebarWidth(width: number): number {
  const viewportCap = typeof window !== "undefined"
    ? (window.innerWidth >= 900
        ? Math.max(AI_SIDEBAR_MIN_WIDTH, Math.floor(window.innerWidth * 0.48))
        : Math.max(AI_SIDEBAR_MIN_WIDTH, window.innerWidth - 24))
    : AI_SIDEBAR_MAX_WIDTH;
  const maxWidth = Math.min(AI_SIDEBAR_MAX_WIDTH, viewportCap);
  return Math.max(AI_SIDEBAR_MIN_WIDTH, Math.min(maxWidth, Math.round(width)));
}

export function persistAiPreference(key: string, value: string) {
  if (isTauri()) {
    void useAexusStore.getState().setSetting(key, value).catch(err => {
      useAexusStore.getState().showToast(err instanceof Error ? err.message : String(err));
    });
  } else if (typeof window !== "undefined") {
    try {
      window.localStorage.setItem(`aexus.${key}`, value);
    } catch {
      // Ignore storage errors in sandboxed contexts.
    }
  }
}

export function readAiPreference(key: string): string | undefined {
  const fromStore = useAexusStore.getState().settings[key];
  if (fromStore !== undefined) return fromStore;
  if (!isTauri() && typeof window !== "undefined") {
    try {
      return window.localStorage.getItem(`aexus.${key}`) ?? undefined;
    } catch {
      return undefined;
    }
  }
  return undefined;
}

export function mergeAssistantWithStreamed(initial: AiMessage, existing?: AiMessage): AiMessage {
  if (!existing) return initial;
  return {
    ...initial,
    ...existing,
    content: existing.content || initial.content,
    reasoning: existing.reasoning ?? initial.reasoning,
    toolCalls: existing.toolCalls.length > 0 ? existing.toolCalls : initial.toolCalls,
    deepLinks: existing.deepLinks.length > 0 ? existing.deepLinks : initial.deepLinks,
  };
}

export function mergeFetchedWithStreaming(fetched: AiMessage[], inMemory: AiMessage[]): AiMessage[] {
  if (inMemory.length === 0) return fetched;
  const memById = new Map(inMemory.map(m => [m.id, m] as const));
  const merged = fetched.map(dbMsg => {
    const live = memById.get(dbMsg.id);
    if (!live) return dbMsg;
    memById.delete(dbMsg.id);
    return live.status === "streaming" || live.content.length >= dbMsg.content.length
      ? mergeAssistantWithStreamed(dbMsg, live)
      : dbMsg;
  });
  for (const extra of memById.values()) merged.push(extra);
  return merged;
}

export interface AiStreamSlice {
  sessions: AiSession[];
  messagesBySession: Record<string, AiMessage[]>;
  runningSessionIds: Record<string, string>;
  lastSeqByRun: Record<string, number>;
}

function normalizeToolStatus(status?: string | null): AiToolCallStatus {
  if (status === "denied") return "denied";
  if (status === "error" || status === "failed") return "error";
  if (status === "running") return "running";
  return "success";
}

function mergeDeepLinks(existing: AiDeepLink[], incoming?: AiDeepLink[] | null): AiDeepLink[] {
  if (!incoming?.length) return existing;
  const keyOf = (l: AiDeepLink) =>
    `${l.kind}|${l.label}|${l.documentId ?? ""}|${l.pageIndex ?? ""}|${l.studySetId ?? ""}|${l.nodeId ?? ""}`;
  const seen = new Set(existing.map(keyOf));
  const next = existing.slice();
  for (const link of incoming) {
    const key = keyOf(link);
    if (!seen.has(key)) {
      seen.add(key);
      next.push(link);
    }
  }
  return next;
}

export function reduceAiStreamEvent<T extends AiStreamSlice>(state: T, event: AiStreamEvent): Partial<T> | null {
  // Never resurrect deleted or unknown sessions from trailing stream events.
  if (!state.sessions.some(s => s.id === event.sessionId)) {
    return null;
  }

  const lastSeq = state.lastSeqByRun[event.runId] ?? 0;
  if (event.seq > 0 && event.seq <= lastSeq && event.kind !== "turnCancelled") {
    return null;
  }

  const list = state.messagesBySession[event.sessionId] ?? [];
  let foundIndex = list.findIndex(m => m.id === event.messageId);
  const nextList = list.slice();
  if (foundIndex < 0) {
    nextList.push({
      id: event.messageId,
      sessionId: event.sessionId,
      role: "assistant",
      content: "",
      reasoning: null,
      status: "streaming",
      error: null,
      contextSnapshot: null,
      toolCalls: [],
      deepLinks: [],
      createdAt: new Date().toISOString(),
    });
    foundIndex = nextList.length - 1;
  }

  const current = nextList[foundIndex];
  if (current.status === "completed" || current.status === "error" || current.status === "cancelled") {
    return null;
  }
  let updated: AiMessage = current;
  const nextRunning = { ...state.runningSessionIds };
  const nextLastSeq = { ...state.lastSeqByRun };
  let nextSessions = state.sessions;
  let terminal = false;

  switch (event.kind) {
    case "turnStarted": {
      const currentRun = nextRunning[event.sessionId];
      if (!currentRun || currentRun === event.runId) {
        nextRunning[event.sessionId] = event.runId;
      }
      updated = { ...current, status: "streaming" };
      break;
    }
    case "textDelta":
      updated = { ...current, content: current.content + (event.text ?? "") };
      break;
    case "reasoningDelta":
      updated = { ...current, reasoning: (current.reasoning ?? "") + (event.text ?? "") };
      break;
    case "toolStarted": {
      const toolId = event.toolId || `tool-${event.seq}`;
      const existingIdx = current.toolCalls.findIndex(tc => tc.id === toolId);
      const record: AiToolCall = {
        id: toolId,
        name: event.toolName || "aexus-reader",
        summary: event.toolSummary || event.toolName || "执行命令",
        command: event.command ?? null,
        output: null,
        status: "running",
      };
      const toolCalls = existingIdx >= 0
        ? current.toolCalls.map((tc, i) => (i === existingIdx ? { ...tc, ...record } : tc))
        : [...current.toolCalls, record];
      updated = { ...current, toolCalls };
      break;
    }
    case "toolCompleted": {
      const toolId = event.toolId || current.toolCalls[current.toolCalls.length - 1]?.id || `tool-${event.seq}`;
      const status = normalizeToolStatus(event.status);
      const existingIdx = current.toolCalls.findIndex(tc => tc.id === toolId);
      const record: AiToolCall = {
        id: toolId,
        name: event.toolName || current.toolCalls[existingIdx]?.name || "aexus-reader",
        summary: event.toolSummary || current.toolCalls[existingIdx]?.summary || event.toolName || "",
        command: event.command ?? current.toolCalls[existingIdx]?.command ?? null,
        output: event.output ?? null,
        status,
      };
      const toolCalls = existingIdx >= 0
        ? current.toolCalls.map((tc, i) => (i === existingIdx ? record : tc))
        : [...current.toolCalls, record];
      updated = { ...current, toolCalls, deepLinks: mergeDeepLinks(current.deepLinks, event.deepLinks) };
      break;
    }
    case "turnCompleted":
      terminal = true;
      if (nextRunning[event.sessionId] === event.runId) delete nextRunning[event.sessionId];
      updated = { ...current, status: "completed", deepLinks: mergeDeepLinks(current.deepLinks, event.deepLinks) };
      if (event.nativeSessionId) {
        nextSessions = state.sessions.map(s =>
          s.id === event.sessionId ? { ...s, nativeSessionId: event.nativeSessionId ?? s.nativeSessionId } : s,
        );
      }
      break;
    case "turnError":
      terminal = true;
      if (nextRunning[event.sessionId] === event.runId) delete nextRunning[event.sessionId];
      updated = { ...current, status: "error", error: event.error || event.text || "执行失败" };
      break;
    case "turnCancelled":
      terminal = true;
      if (nextRunning[event.sessionId] === event.runId) delete nextRunning[event.sessionId];
      updated = { ...current, status: "cancelled" };
      break;
  }

  if (terminal) {
    delete nextLastSeq[event.runId];
  } else if (event.seq > 0) {
    nextLastSeq[event.runId] = event.seq;
  }

  nextList[foundIndex] = updated;
  return {
    sessions: nextSessions,
    messagesBySession: { ...state.messagesBySession, [event.sessionId]: nextList },
    runningSessionIds: nextRunning,
    lastSeqByRun: nextLastSeq,
  } as Partial<T>;
}

export function reduceAiStreamBatch<T extends AiStreamSlice>(
  state: T,
  events: readonly AiStreamEvent[],
): Partial<T> | null {
  let working = state;
  let changed = false;
  for (const event of events) {
    const patch = reduceAiStreamEvent(working, event);
    if (patch) {
      working = { ...working, ...patch };
      changed = true;
    }
  }
  if (!changed) return null;
  return {
    sessions: working.sessions,
    messagesBySession: working.messagesBySession,
    runningSessionIds: working.runningSessionIds,
    lastSeqByRun: working.lastSeqByRun,
  } as Partial<T>;
}

const TRANSIENT_LIVE_ERROR_RE = /No mounted workspace handles|has not mounted|is still opening/i;
const DEEP_LINK_RETRY_DELAYS_MS = [60, 100, 140, 180, 220, 260, 300, 340, 400, 500];

export interface DeepLinkRetryOptions {
  dispatch?: typeof dispatchLiveCommand;
  delaysMs?: readonly number[];
  isStillRelevant?: () => boolean;
}

export async function dispatchLiveCommandWithRetry(
  makeRequest: () => LiveRequest,
  options: DeepLinkRetryOptions = {},
): Promise<boolean> {
  const dispatch = options.dispatch ?? dispatchLiveCommand;
  const delays = options.delaysMs ?? DEEP_LINK_RETRY_DELAYS_MS;
  for (let attempt = 0; attempt <= delays.length; attempt++) {
    if (options.isStillRelevant && !options.isStillRelevant()) return false;
    try {
      await dispatch(makeRequest());
      return true;
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      if (!TRANSIENT_LIVE_ERROR_RE.test(msg) || attempt === delays.length) {
        throw err;
      }
      await new Promise<void>(resolve => setTimeout(resolve, delays[attempt]));
    }
  }
  return false;
}

function localizedDeepLinkError(kind: AiDeepLink["kind"]): string {
  const settings = useAexusStore.getState().settings;
  const t = textFor(settings.language ?? settings["ui.language"]);
  if (kind === "mindmap") return t("未能定位到对应思维导图节点，请确认导图已加载。", "Could not locate that mind map node yet.");
  if (kind === "toc") return t("未能打开文档目录，请稍后重试。", "Could not open the document table of contents.");
  return t("未能跳转到目标页面，请稍后重试。", "Could not jump to the target page.");
}

export async function navigateAiDeepLink(
  link: AiDeepLink,
  options: Pick<DeepLinkRetryOptions, "dispatch" | "delaysMs"> = {},
): Promise<void> {
  const store = useAexusStore.getState();
  const page = typeof link.pageIndex === "number" && link.pageIndex >= 0 ? link.pageIndex : undefined;
  const makeId = () => (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function"
    ? crypto.randomUUID()
    : `dl-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 6)}`);

  if (link.kind === "study" && link.studySetId) {
    if (store.route.kind === "study" && store.route.studySetId === link.studySetId && link.documentId && page !== undefined) {
      await dispatchLiveCommandWithRetry(
        () => ({
          id: makeId(),
          command: "reader.page",
          documentID: link.documentId,
          studySetID: link.studySetId,
          args: { value: String(page) },
        }),
        {
          ...options,
          isStillRelevant: () => {
            const r = useAexusStore.getState().route;
            return r.kind === "study" && r.studySetId === link.studySetId;
          },
        },
      ).catch(() => {
        store.setRoute({
          kind: "study",
          studySetId: link.studySetId!,
          initialDocId: link.documentId ?? undefined,
          initialPage: page,
        });
      });
      return;
    }
    store.setRoute({
      kind: "study",
      studySetId: link.studySetId,
      initialDocId: link.documentId ?? undefined,
      initialPage: page,
    });
    return;
  }

  if (link.kind === "mindmap" && link.studySetId) {
    const targetStudyId = link.studySetId;
    const selectNode = () => {
      if (!link.nodeId) return;
      void dispatchLiveCommandWithRetry(
        () => ({
          id: makeId(),
          command: "mind.select",
          studySetID: targetStudyId,
          nodeID: link.nodeId,
          args: {},
        }),
        {
          ...options,
          isStillRelevant: () => {
            const r = useAexusStore.getState().route;
            return r.kind === "study" && r.studySetId === targetStudyId;
          },
        },
      ).catch(() => {
        useAexusStore.getState().showToast(localizedDeepLinkError("mindmap"));
      });
    };
    if (store.route.kind === "study" && store.route.studySetId === targetStudyId) {
      selectNode();
    } else {
      navigateThen(
        { kind: "study", studySetId: targetStudyId, initialDocId: link.documentId ?? undefined, initialPage: page },
        selectNode,
      );
    }
    return;
  }

  if (link.kind === "toc" && link.documentId) {
    const targetDocId = link.documentId;
    const openToc = (studySetID?: string) => {
      void dispatchLiveCommandWithRetry(
        () => ({
          id: makeId(),
          command: "reader.sidebar",
          documentID: targetDocId,
          studySetID,
          args: { value: "toc" },
        }),
        {
          ...options,
          isStillRelevant: () => {
            const r = useAexusStore.getState().route;
            return studySetID
              ? r.kind === "study" && r.studySetId === studySetID
              : r.kind === "document" && r.documentId === targetDocId;
          },
        },
      ).catch(() => {
        useAexusStore.getState().showToast(localizedDeepLinkError("toc"));
      });
    };
    if (store.route.kind === "study" && (!link.studySetId || store.route.studySetId === link.studySetId)) {
      const activeStudyId = store.route.studySetId;
      const study = store.studySets.find(s => s.id === activeStudyId && !s.isTrashed);
      if (study?.documentIDs.includes(targetDocId)) {
        openToc(activeStudyId);
        return;
      }
    }
    if (store.route.kind === "document" && store.route.documentId === targetDocId) {
      openToc();
    } else {
      navigateThen({ kind: "document", documentId: targetDocId, initialPage: page }, () => openToc());
    }
    return;
  }

  if (link.documentId) {
    const targetDocId = link.documentId;
    if (store.route.kind === "document" && store.route.documentId === targetDocId && page !== undefined) {
      await dispatchLiveCommandWithRetry(
        () => ({
          id: makeId(),
          command: "reader.page",
          documentID: targetDocId,
          args: { value: String(page) },
        }),
        {
          ...options,
          isStillRelevant: () => {
            const r = useAexusStore.getState().route;
            return r.kind === "document" && r.documentId === targetDocId;
          },
        },
      ).catch(() => {
        store.setRoute({ kind: "document", documentId: targetDocId, initialPage: page });
      });
      return;
    }
    if (store.route.kind === "study" && (!link.studySetId || store.route.studySetId === link.studySetId) && page !== undefined) {
      const studyId = store.route.studySetId;
      await dispatchLiveCommandWithRetry(
        () => ({
          id: makeId(),
          command: "reader.page",
          documentID: targetDocId,
          studySetID: studyId,
          args: { value: String(page) },
        }),
        {
          ...options,
          isStillRelevant: () => {
            const r = useAexusStore.getState().route;
            return r.kind === "study" && r.studySetId === studyId;
          },
        },
      ).catch(() => {
        store.setRoute({ kind: "document", documentId: targetDocId, initialPage: page });
      });
      return;
    }
    store.setRoute({ kind: "document", documentId: targetDocId, initialPage: page });
  }
}
