import { invoke, isTauri } from "@tauri-apps/api/core";
import { listen, type UnlistenFn } from "@tauri-apps/api/event";
import type {
  AiCreateSessionInput,
  AiCustomEngineProfile,
  AiDataChangedEvent,
  AiEngineInfo,
  AiMessage,
  AiPageScopeValidation,
  AiSendMessageRequest,
  AiSendMessageResponse,
  AiSession,
  AiStreamEvent,
  AiUpdateSessionPatch,
} from "../types/aiAgent";
import { createMockAiAgentApi } from "./aiAgentMock";

export const AI_STREAM_EVENT = "aexus://ai-stream";
export const AI_DATA_CHANGED_EVENT = "aexus://data-changed";

const mockApi = createMockAiAgentApi(AI_STREAM_EVENT);

export const aiAgentApi = {
  async listEngines(refresh = false): Promise<AiEngineInfo[]> {
    return isTauri() ? invoke<AiEngineInfo[]>("ai_list_engines", { refresh }) : mockApi.listEngines();
  },

  async testEngine(engineId: string): Promise<AiEngineInfo> {
    return isTauri() ? invoke<AiEngineInfo>("ai_test_engine", { engineId }) : mockApi.testEngine(engineId);
  },

  async saveCustomEngine(profile: AiCustomEngineProfile): Promise<AiEngineInfo[]> {
    return isTauri() ? invoke<AiEngineInfo[]>("ai_save_custom_engine", { profile }) : mockApi.saveCustomEngine(profile);
  },

  async deleteCustomEngine(id: string): Promise<AiEngineInfo[]> {
    return isTauri() ? invoke<AiEngineInfo[]>("ai_delete_custom_engine", { id }) : mockApi.deleteCustomEngine(id);
  },

  async listSessions(scopeKind?: "global" | "document" | "study" | null, scopeId?: string | null): Promise<AiSession[]> {
    return isTauri()
      ? invoke<AiSession[]>("ai_list_sessions", { scopeKind: scopeKind ?? null, scopeId: scopeId ?? null })
      : mockApi.listSessions(scopeKind, scopeId);
  },

  async createSession(input: AiCreateSessionInput = {}): Promise<AiSession> {
    return isTauri() ? invoke<AiSession>("ai_create_session", { input }) : mockApi.createSession(input);
  },

  async updateSession(id: string, patch: AiUpdateSessionPatch): Promise<AiSession> {
    return isTauri() ? invoke<AiSession>("ai_update_session", { id, patch }) : mockApi.updateSession(id, patch);
  },

  async deleteSession(id: string): Promise<void> {
    if (isTauri()) {
      await invoke<void>("ai_delete_session", { id });
      return;
    }
    mockApi.deleteSession(id);
  },

  async getMessages(sessionId: string): Promise<AiMessage[]> {
    return isTauri() ? invoke<AiMessage[]>("ai_get_messages", { sessionId }) : mockApi.getMessages(sessionId);
  },

  async sendMessage(request: AiSendMessageRequest): Promise<AiSendMessageResponse> {
    return isTauri() ? invoke<AiSendMessageResponse>("ai_send_message", { request }) : mockApi.sendMessage(request);
  },

  async cancelRun(sessionId: string, runId?: string | null): Promise<boolean> {
    return isTauri()
      ? invoke<boolean>("ai_cancel_run", { sessionId, runId: runId ?? null })
      : mockApi.cancelRun(sessionId, runId ?? null);
  },

  async validatePageScope(ranges: string, totalPages?: number | null): Promise<AiPageScopeValidation> {
    return isTauri()
      ? invoke<AiPageScopeValidation>("ai_validate_page_scope", { ranges, totalPages: totalPages ?? null })
      : mockApi.validatePageScope(ranges, totalPages);
  },
};

export async function subscribeAiStream(handler: (event: AiStreamEvent) => void): Promise<() => void> {
  if (isTauri()) {
    const unlisten: UnlistenFn = await listen<AiStreamEvent>(AI_STREAM_EVENT, ({ payload }) => {
      if (payload && typeof payload === "object") handler(payload);
    });
    return unlisten;
  }
  const listener = (event: Event) => {
    const detail = (event as CustomEvent<AiStreamEvent>).detail;
    if (detail && typeof detail === "object") handler(detail);
  };
  window.addEventListener(AI_STREAM_EVENT, listener);
  return () => window.removeEventListener(AI_STREAM_EVENT, listener);
}

export async function subscribeAiDataChanged(handler: (event: AiDataChangedEvent) => void): Promise<() => void> {
  if (isTauri()) {
    const unlisten: UnlistenFn = await listen<AiDataChangedEvent>(AI_DATA_CHANGED_EVENT, ({ payload }) => {
      if (payload && typeof payload === "object") handler(payload);
    });
    return unlisten;
  }
  const listener = (event: Event) => {
    const detail = (event as CustomEvent<AiDataChangedEvent>).detail;
    if (detail && typeof detail === "object") handler(detail);
  };
  window.addEventListener(AI_DATA_CHANGED_EVENT, listener);
  return () => window.removeEventListener(AI_DATA_CHANGED_EVENT, listener);
}
