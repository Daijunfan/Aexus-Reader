import type {
  AiDeepLink,
  AiMessage,
  AiSession,
  AiStreamEvent,
  AiToolCall,
  AiToolCallStatus,
} from "../types/aiAgent";
import { useAexusStore } from "./useAexusStore";
import { dispatchLiveCommand } from "./liveCommands";
import { navigateThen } from "./workspaceNavigation";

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
  let updated: AiMessage = current;
  const nextRunning = { ...state.runningSessionIds };
  let nextSessions = state.sessions;

  switch (event.kind) {
    case "turnStarted":
      nextRunning[event.sessionId] = event.runId;
      updated = { ...current, status: "streaming" };
      break;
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
      delete nextRunning[event.sessionId];
      updated = { ...current, status: "completed", deepLinks: mergeDeepLinks(current.deepLinks, event.deepLinks) };
      if (event.nativeSessionId) {
        nextSessions = state.sessions.map(s =>
          s.id === event.sessionId ? { ...s, nativeSessionId: event.nativeSessionId ?? s.nativeSessionId } : s,
        );
      }
      break;
    case "turnError":
      delete nextRunning[event.sessionId];
      updated = { ...current, status: "error", error: event.error || event.text || "执行失败" };
      break;
    case "turnCancelled":
      delete nextRunning[event.sessionId];
      updated = { ...current, status: "cancelled" };
      break;
  }

  nextList[foundIndex] = updated;
  return {
    sessions: nextSessions,
    messagesBySession: { ...state.messagesBySession, [event.sessionId]: nextList },
    runningSessionIds: nextRunning,
    lastSeqByRun: event.seq > 0 ? { ...state.lastSeqByRun, [event.runId]: event.seq } : state.lastSeqByRun,
  } as Partial<T>;
}

export async function navigateAiDeepLink(link: AiDeepLink): Promise<void> {
  const store = useAexusStore.getState();
  const page = typeof link.pageIndex === "number" && link.pageIndex >= 0 ? link.pageIndex : undefined;

  if (link.kind === "study" && link.studySetId) {
    store.setRoute({
      kind: "study",
      studySetId: link.studySetId,
      initialDocId: link.documentId ?? undefined,
      initialPage: page,
    });
    return;
  }

  if (link.kind === "mindmap" && link.studySetId) {
    const selectNode = () => {
      if (!link.nodeId) return;
      void dispatchLiveCommand({
        id: crypto.randomUUID(),
        command: "mind.select",
        studySetID: link.studySetId,
        nodeID: link.nodeId,
        args: {},
      }).catch(() => {});
    };
    if (store.route.kind === "study" && store.route.studySetId === link.studySetId) {
      selectNode();
    } else {
      navigateThen({ kind: "study", studySetId: link.studySetId, initialDocId: link.documentId ?? undefined, initialPage: page }, selectNode);
    }
    return;
  }

  if (link.kind === "toc" && link.documentId) {
    const openToc = () => {
      window.setTimeout(() => {
        window.dispatchEvent(new CustomEvent("aexus-reader-navigator", {
          detail: { documentID: link.documentId, isPresented: true, tab: 0 },
        }));
      }, 60);
    };
    if (store.route.kind === "document" && store.route.documentId === link.documentId) {
      openToc();
    } else {
      navigateThen({ kind: "document", documentId: link.documentId, initialPage: page }, openToc);
    }
    return;
  }

  if (link.documentId) {
    if (store.route.kind === "study" && (!link.studySetId || store.route.studySetId === link.studySetId) && page !== undefined) {
      void dispatchLiveCommand({
        id: crypto.randomUUID(),
        command: "reader.page",
        documentID: link.documentId,
        studySetID: store.route.studySetId,
        args: { value: String(page) },
      }).catch(() => {
        store.setRoute({ kind: "document", documentId: link.documentId!, initialPage: page });
      });
      return;
    }
    store.setRoute({ kind: "document", documentId: link.documentId, initialPage: page });
  }
}
