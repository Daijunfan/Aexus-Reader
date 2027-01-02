import {
  DEFAULT_AI_PERMISSION_POLICY,
  type AiCreateSessionInput,
  type AiCustomEngineProfile,
  type AiEngineInfo,
  type AiMessage,
  type AiPageScopeValidation,
  type AiSendMessageRequest,
  type AiSendMessageResponse,
  type AiSession,
  type AiStreamEvent,
  type AiUpdateSessionPatch,
} from "../types/aiAgent";
import { parsePageRanges } from "../components/ai/aiPageRange";

interface MockAiState {
  engines: AiEngineInfo[];
  customProfiles: AiCustomEngineProfile[];
  sessions: AiSession[];
  messages: Map<string, AiMessage[]>;
  activeTimers: Map<string, number[]>;
  activeRunIds: Map<string, string>;
}

const DEFAULT_MOCK_ENGINES: AiEngineInfo[] = [
  {
    id: "claude", name: "Claude Code", kind: "claude", binaryPath: "/usr/local/bin/claude",
    status: "ready", version: "2.1.335", healthError: null, supportsResume: true, supportsStreaming: true, isCustom: false,
    defaultModels: ["sonnet", "opus", "haiku"],
  },
  {
    id: "codex", name: "Codex CLI", kind: "codex", binaryPath: "/usr/local/bin/codex",
    status: "ready", version: "0.177.3", healthError: null, supportsResume: true, supportsStreaming: true, isCustom: false,
    defaultModels: ["gpt-5.4", "o3"],
  },
  {
    id: "agy", name: "Antigravity (agy)", kind: "agy", binaryPath: "/usr/local/bin/agy",
    status: "ready", version: "1.6.3", healthError: null, supportsResume: true, supportsStreaming: true, isCustom: false,
    defaultModels: [],
  },
  {
    id: "deepseekharness", name: "DeepSeek Harness", kind: "deepseekharness", binaryPath: "~/.npm-global/bin/dsh",
    status: "broken", version: null, healthError: "dsh binary symlink target missing (dsh-app-boot not found)",
    supportsResume: true, supportsStreaming: true, isCustom: false, defaultModels: [],
  },
  {
    id: "pi", name: "Pi", kind: "pi", binaryPath: "/usr/local/bin/pi",
    status: "ready", version: "0.87.1", healthError: null, supportsResume: true, supportsStreaming: true, isCustom: false,
    defaultModels: [],
  },
  {
    id: "cline", name: "Cline CLI", kind: "cline", binaryPath: null,
    status: "missing", version: null, healthError: null, supportsResume: true, supportsStreaming: true, isCustom: false,
    defaultModels: [],
  },
  {
    id: "kilocode", name: "Kilo Code", kind: "kilocode", binaryPath: null,
    status: "missing", version: null, healthError: null, supportsResume: true, supportsStreaming: true, isCustom: false,
    defaultModels: [],
  },
];

let mockState: MockAiState | null = null;

function makeId(prefix: string): string {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return `${prefix}-${crypto.randomUUID().slice(0, 8)}`;
  }
  return `${prefix}-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 6)}`;
}

function clonePolicy(policy = DEFAULT_AI_PERMISSION_POLICY) {
  return {
    preset: policy.preset,
    pageScope: { ...policy.pageScope },
    capabilities: { ...policy.capabilities },
  };
}

function ensureMockState(): MockAiState {
  if (!mockState) {
    const now = new Date().toISOString();
    const initialSession: AiSession = {
      id: "mock-session-1",
      title: "新对话",
      scopeKind: "global",
      scopeId: null,
      engineId: "claude",
      model: null,
      nativeSessionId: null,
      permission: clonePolicy(),
      createdAt: now,
      updatedAt: now,
    };
    mockState = {
      engines: DEFAULT_MOCK_ENGINES.map(e => ({ ...e, defaultModels: [...e.defaultModels] })),
      customProfiles: [],
      sessions: [initialSession],
      messages: new Map([[initialSession.id, []]]),
      activeTimers: new Map(),
      activeRunIds: new Map(),
    };
  }
  return mockState;
}

function emitBrowserStream(streamEventName: string, event: AiStreamEvent) {
  if (typeof window === "undefined") return;
  window.dispatchEvent(new CustomEvent<AiStreamEvent>(streamEventName, { detail: event }));
}

function clearMockRun(sessionId: string, expectedRunId?: string | null): string | null {
  const state = ensureMockState();
  const activeRunId = state.activeRunIds.get(sessionId) ?? null;
  if (expectedRunId && activeRunId !== expectedRunId) return null;
  const timers = state.activeTimers.get(sessionId);
  if (!timers?.length) {
    if (!expectedRunId) state.activeRunIds.delete(sessionId);
    return null;
  }
  for (const id of timers) window.clearTimeout(id);
  state.activeTimers.delete(sessionId);
  state.activeRunIds.delete(sessionId);
  return activeRunId ?? expectedRunId ?? "mock-cancel";
}

export function createMockAiAgentApi(streamEventName: string) {
  const cancelActiveMockRun = (sessionId: string, runId?: string | null): boolean => {
    const cancelledRunId = clearMockRun(sessionId, runId);
    if (!cancelledRunId) return false;
    const list = ensureMockState().messages.get(sessionId) ?? [];
    for (let i = list.length - 1; i >= 0; i--) {
      const msg = list[i];
      if (msg.role === "assistant" && msg.status === "streaming") {
        msg.status = "cancelled";
        emitBrowserStream(streamEventName, {
          runId: cancelledRunId, sessionId, messageId: msg.id, seq: 9999, kind: "turnCancelled",
        });
        break;
      }
    }
    return true;
  };

  return {
    listEngines(): AiEngineInfo[] {
      return ensureMockState().engines.map(e => ({ ...e, defaultModels: [...e.defaultModels] }));
    },

    testEngine(engineId: string): AiEngineInfo {
      const found = ensureMockState().engines.find(e => e.id === engineId);
      if (!found) {
        return {
          id: engineId, name: engineId, kind: "custom", binaryPath: null, status: "missing",
          version: null, healthError: "Engine not found", supportsResume: false, supportsStreaming: false,
          isCustom: true, defaultModels: [],
        };
      }
      return { ...found, defaultModels: [...found.defaultModels] };
    },

    saveCustomEngine(profile: AiCustomEngineProfile): AiEngineInfo[] {
      const state = ensureMockState();
      const id = profile.id.trim() || makeId("custom");
      const nextProfile: AiCustomEngineProfile = { ...profile, id };
      state.customProfiles = [...state.customProfiles.filter(p => p.id !== id), nextProfile];
      const info: AiEngineInfo = {
        id, name: nextProfile.name, kind: "custom", binaryPath: nextProfile.command,
        status: nextProfile.command.trim() ? "ready" : "missing", version: "custom", healthError: null,
        supportsResume: false, supportsStreaming: true, isCustom: true, defaultModels: [],
      };
      state.engines = [...state.engines.filter(e => e.id !== id), info];
      return state.engines.map(e => ({ ...e, defaultModels: [...e.defaultModels] }));
    },

    deleteCustomEngine(id: string): AiEngineInfo[] {
      const state = ensureMockState();
      state.customProfiles = state.customProfiles.filter(p => p.id !== id);
      state.engines = state.engines.filter(e => e.id !== id);
      return state.engines.map(e => ({ ...e, defaultModels: [...e.defaultModels] }));
    },

    listSessions(scopeKind?: "global" | "document" | "study" | null, scopeId?: string | null): AiSession[] {
      return ensureMockState().sessions
        .filter(s => (!scopeKind || s.scopeKind === scopeKind) && (!scopeId || s.scopeId === scopeId))
        .map(s => ({ ...s, permission: clonePolicy(s.permission) }));
    },

    createSession(input: AiCreateSessionInput = {}): AiSession {
      const state = ensureMockState();
      const now = new Date().toISOString();
      const firstReady = state.engines.find(e => e.status === "ready")?.id ?? "claude";
      const session: AiSession = {
        id: makeId("session"),
        title: input.title?.trim() || "新对话",
        scopeKind: input.scopeKind ?? "global",
        scopeId: input.scopeId ?? null,
        engineId: input.engineId ?? firstReady,
        model: input.model ?? null,
        nativeSessionId: null,
        permission: clonePolicy(input.permission),
        createdAt: now,
        updatedAt: now,
      };
      state.sessions = [session, ...state.sessions];
      state.messages.set(session.id, []);
      return session;
    },

    updateSession(id: string, patch: AiUpdateSessionPatch): AiSession {
      const state = ensureMockState();
      const idx = state.sessions.findIndex(s => s.id === id);
      if (idx < 0) throw new Error(`Session not found: ${id}`);
      const prev = state.sessions[idx];
      const engineChanged = patch.engineId !== undefined && patch.engineId !== prev.engineId;
      const updated: AiSession = {
        ...prev,
        ...(patch.title !== undefined ? { title: patch.title } : {}),
        ...(patch.scopeKind !== undefined ? { scopeKind: patch.scopeKind } : {}),
        ...(patch.scopeId !== undefined ? { scopeId: patch.scopeId } : {}),
        ...(patch.engineId !== undefined ? { engineId: patch.engineId } : {}),
        ...(patch.model !== undefined ? { model: patch.model } : {}),
        ...(patch.permission !== undefined ? { permission: clonePolicy(patch.permission) } : {}),
        nativeSessionId: engineChanged ? null : prev.nativeSessionId,
        updatedAt: new Date().toISOString(),
      };
      state.sessions[idx] = updated;
      return updated;
    },

    deleteSession(id: string): void {
      clearMockRun(id);
      const state = ensureMockState();
      state.sessions = state.sessions.filter(s => s.id !== id);
      state.messages.delete(id);
    },

    getMessages(sessionId: string): AiMessage[] {
      return (ensureMockState().messages.get(sessionId) ?? []).map(m => ({
        ...m,
        toolCalls: m.toolCalls.map(tc => ({ ...tc })),
        deepLinks: m.deepLinks.map(dl => ({ ...dl })),
      }));
    },

    sendMessage(request: AiSendMessageRequest): AiSendMessageResponse {
      const state = ensureMockState();
      cancelActiveMockRun(request.sessionId);
      const now = new Date().toISOString();
      const runId = request.clientRunId?.trim() || makeId("run");
      const userMessage: AiMessage = {
        id: makeId("msg-u"), sessionId: request.sessionId, role: "user", content: request.prompt,
        reasoning: null, status: "completed", error: null,
        contextSnapshot: request.attachContext ? request.context ?? null : null,
        toolCalls: [], deepLinks: [], createdAt: now,
      };
      const assistantMessage: AiMessage = {
        id: makeId("msg-a"), sessionId: request.sessionId, role: "assistant", content: "",
        reasoning: null, status: "streaming", error: null, contextSnapshot: null,
        toolCalls: [], deepLinks: [], createdAt: now,
      };
      const list = state.messages.get(request.sessionId) ?? [];
      list.push(userMessage, assistantMessage);
      state.messages.set(request.sessionId, list);

      const session = state.sessions.find(s => s.id === request.sessionId);
      if (session) {
        session.updatedAt = now;
        if (request.model !== undefined) {
          session.model = request.model?.trim() ? request.model.trim() : null;
        }
        if (session.title === "新对话" && request.prompt.trim()) {
          session.title = request.prompt.trim().slice(0, 24);
        }
      }

      if (typeof window !== "undefined") {
        const timers: number[] = [];
        let seq = 1;
        const schedule = (ms: number, fn: () => void) => { timers.push(window.setTimeout(fn, ms)); };
        const toolId = makeId("tool");
        schedule(20, () => emitBrowserStream(streamEventName, {
          runId, sessionId: request.sessionId, messageId: assistantMessage.id, seq: seq++, kind: "turnStarted",
        }));
        schedule(50, () => emitBrowserStream(streamEventName, {
          runId, sessionId: request.sessionId, messageId: assistantMessage.id, seq: seq++, kind: "reasoningDelta",
          text: "检查当前工作区上下文与权限策略…",
        }));
        schedule(90, () => emitBrowserStream(streamEventName, {
          runId, sessionId: request.sessionId, messageId: assistantMessage.id, seq: seq++, kind: "toolStarted",
          toolId, toolName: "doc.page-text",
          toolSummary: request.context?.pageIndex != null ? `读取第 ${request.context.pageIndex + 1} 页` : "检索当前上下文",
          command: "aexus-reader doc page-text",
        }));
        schedule(140, () => {
          const denied = Boolean(session && !session.permission.capabilities.read);
          emitBrowserStream(streamEventName, {
            runId, sessionId: request.sessionId, messageId: assistantMessage.id, seq: seq++, kind: "toolCompleted",
            toolId, toolName: "doc.page-text",
            toolSummary: denied ? "已由权限策略拦截" : "读取完成",
            status: denied ? "denied" : "success",
            output: denied ? "POLICY_DENIED: read capability disabled" : "OK",
            deepLinks: request.context?.documentId
              ? [{ kind: "document", label: `跳至 P.${(request.context.pageIndex ?? 0) + 1}`, documentId: request.context.documentId, pageIndex: request.context.pageIndex ?? 0 }]
              : null,
          });
        });
        schedule(190, () => {
          const reply = `已收到请求：**${request.prompt.trim().slice(0, 60)}**`;
          assistantMessage.content = reply;
          assistantMessage.status = "completed";
          emitBrowserStream(streamEventName, {
            runId, sessionId: request.sessionId, messageId: assistantMessage.id, seq: seq++, kind: "textDelta", text: reply,
          });
          emitBrowserStream(streamEventName, {
            runId, sessionId: request.sessionId, messageId: assistantMessage.id, seq: seq++, kind: "turnCompleted",
          });
          state.activeTimers.delete(request.sessionId);
          if (state.activeRunIds.get(request.sessionId) === runId) {
            state.activeRunIds.delete(request.sessionId);
          }
        });
        state.activeTimers.set(request.sessionId, timers);
        state.activeRunIds.set(request.sessionId, runId);
      }

      return {
        runId,
        sessionId: request.sessionId,
        sessionTitle: session?.title ?? null,
        sessionModel: session?.model ?? null,
        userMessage,
        assistantMessage,
      };
    },

    cancelRun(sessionId: string, runId?: string | null): boolean {
      return cancelActiveMockRun(sessionId, runId);
    },

    validatePageScope(ranges: string, totalPages?: number | null): AiPageScopeValidation {
      const parsed = parsePageRanges(ranges, totalPages);
      return { valid: parsed.valid, normalized: parsed.normalized, pageCount: parsed.pageCount, error: parsed.error };
    },
  };
}
