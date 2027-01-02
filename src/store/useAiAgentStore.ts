import { create } from "zustand";
import { isTauri } from "@tauri-apps/api/core";
import { aiAgentApi } from "../api/aiAgent";
import {
  DEFAULT_AI_PERMISSION_POLICY,
  type AiCreateSessionInput,
  type AiCustomEngineProfile,
  type AiEngineInfo,
  type AiLiveContext,
  type AiMessage,
  type AiPermissionPolicy,
  type AiSession,
  type AiStreamEvent,
  type AiUpdateSessionPatch,
} from "../types/aiAgent";
import { useAexusStore } from "./useAexusStore";
import { reduceAiStreamEvent } from "./aiAgentStreamReducer";

export { navigateAiDeepLink } from "./aiAgentStreamReducer";

export const AI_SIDEBAR_DEFAULT_WIDTH = 380;
export const AI_SIDEBAR_MIN_WIDTH = 300;
export const AI_SIDEBAR_MAX_WIDTH = 720;

export function clampSidebarWidth(width: number): number {
  const viewportCap = typeof window !== "undefined" && window.innerWidth >= 900
    ? Math.max(AI_SIDEBAR_MIN_WIDTH, Math.floor(window.innerWidth * 0.48))
    : AI_SIDEBAR_MAX_WIDTH;
  const maxWidth = Math.min(AI_SIDEBAR_MAX_WIDTH, viewportCap);
  return Math.max(AI_SIDEBAR_MIN_WIDTH, Math.min(maxWidth, Math.round(width)));
}

function persistPreference(key: string, value: string) {
  if (isTauri()) {
    void useAexusStore.getState().setSetting(key, value).catch(() => {});
  } else if (typeof window !== "undefined") {
    try {
      window.localStorage.setItem(`aexus.${key}`, value);
    } catch {
      // Ignore storage errors in sandboxed contexts.
    }
  }
}

function readStoredPreference(key: string): string | undefined {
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

export type AiSidebarPopover = "session" | "permission" | "customEngine" | null;

interface AiAgentStore {
  open: boolean;
  width: number;
  initialized: boolean;
  loading: boolean;
  engines: AiEngineInfo[];
  enginesLoading: boolean;
  testingEngineId: string | null;
  sessions: AiSession[];
  activeSessionId: string | null;
  messagesBySession: Record<string, AiMessage[]>;
  runningSessionIds: Record<string, string>;
  lastSeqByRun: Record<string, number>;
  liveContext: AiLiveContext;
  attachContext: boolean;
  draftPrompt: string;
  popover: AiSidebarPopover;
  error: string | null;
  priorFocus: HTMLElement | null;

  initialize: () => Promise<void>;
  setOpen: (open: boolean, options?: { restoreFocus?: boolean }) => void;
  toggleOpen: () => void;
  setWidth: (width: number, persist?: boolean) => void;
  resetWidth: () => void;
  setPopover: (popover: AiSidebarPopover) => void;
  setAttachContext: (attach: boolean) => void;
  setDraftPrompt: (prompt: string) => void;
  setLiveContext: (patch: Partial<AiLiveContext>) => void;
  replaceLiveContext: (context: AiLiveContext) => void;
  clearPinnedSelection: () => void;
  clearError: () => void;

  refreshEngines: (refresh?: boolean) => Promise<AiEngineInfo[]>;
  testEngine: (engineId: string) => Promise<AiEngineInfo>;
  saveCustomEngine: (profile: AiCustomEngineProfile) => Promise<AiEngineInfo[]>;
  deleteCustomEngine: (id: string) => Promise<AiEngineInfo[]>;

  loadSessions: () => Promise<void>;
  selectSession: (sessionId: string) => Promise<void>;
  createSession: (input?: AiCreateSessionInput) => Promise<AiSession>;
  updateSession: (id: string, patch: AiUpdateSessionPatch) => Promise<AiSession>;
  deleteSession: (id: string) => Promise<void>;
  updateActivePolicy: (policy: AiPermissionPolicy) => Promise<void>;
  updateActiveEngine: (engineId: string, model?: string | null) => Promise<void>;

  sendMessage: (prompt: string, options?: { quickAction?: string | null; attachContext?: boolean }) => Promise<void>;
  cancelRun: (sessionId?: string) => Promise<void>;
  applyStreamEvent: (event: AiStreamEvent) => void;
  openWithPrompt: (prompt?: string) => void;
}

const INITIAL_CONTEXT: AiLiveContext = {
  workspace: "library",
  documentId: null,
  documentTitle: null,
  documentFormat: null,
  pageIndex: null,
  pageCount: null,
  selectionText: null,
  activeExcerptId: null,
  activeExcerptText: null,
  studySetId: null,
  studySetTitle: null,
  selectedNodeIds: [],
  selectedNodeTitles: [],
};

let initPromise: Promise<void> | null = null;

function restoreCapturedFocus(prior: HTMLElement | null) {
  if (prior && prior.isConnected && typeof prior.focus === "function") {
    prior.focus({ preventScroll: true });
  }
}

export const useAiAgentStore = create<AiAgentStore>((set, get) => ({
  open: false,
  width: AI_SIDEBAR_DEFAULT_WIDTH,
  initialized: false,
  loading: false,
  engines: [],
  enginesLoading: false,
  testingEngineId: null,
  sessions: [],
  activeSessionId: null,
  messagesBySession: {},
  runningSessionIds: {},
  lastSeqByRun: {},
  liveContext: { ...INITIAL_CONTEXT },
  attachContext: true,
  draftPrompt: "",
  popover: null,
  error: null,
  priorFocus: null,

  initialize: async () => {
    if (get().initialized) return;
    if (initPromise) return initPromise;
    initPromise = (async () => {
      set({ loading: true, error: null });
      const storedWidth = Number(readStoredPreference("ai.sidebar-width"));
      if (Number.isFinite(storedWidth) && storedWidth >= AI_SIDEBAR_MIN_WIDTH) {
        set({ width: clampSidebarWidth(storedWidth) });
      }
      if (readStoredPreference("ai.sidebar-open") === "true" && !get().open) {
        set({ open: true });
      }
      try {
        const [engines, sessions] = await Promise.all([
          aiAgentApi.listEngines(false),
          aiAgentApi.listSessions(),
        ]);
        let nextSessions = sessions;
        if (nextSessions.length === 0) {
          const defaultEngine = readStoredPreference("ai.default-engine")
            || engines.find(e => e.status === "ready")?.id
            || engines[0]?.id
            || "claude";
          const created = await aiAgentApi.createSession({
            engineId: defaultEngine,
            model: readStoredPreference("ai.default-model") || null,
            permission: DEFAULT_AI_PERMISSION_POLICY,
          });
          nextSessions = [created];
        }
        const activeId = get().activeSessionId && nextSessions.some(s => s.id === get().activeSessionId)
          ? get().activeSessionId!
          : nextSessions[0].id;
        const messages = await aiAgentApi.getMessages(activeId).catch(() => []);
        set(state => ({
          engines,
          sessions: nextSessions,
          activeSessionId: activeId,
          messagesBySession: { ...state.messagesBySession, [activeId]: messages },
          initialized: true,
          loading: false,
        }));
      } catch (err) {
        set({
          initialized: true,
          loading: false,
          error: err instanceof Error ? err.message : String(err),
        });
      } finally {
        initPromise = null;
      }
    })();
    return initPromise;
  },

  setOpen: (open, options) => {
    if (open === get().open) return;
    if (open) {
      const active = document.activeElement instanceof HTMLElement ? document.activeElement : null;
      const captured = active && !active.closest(".ai-sidebar") ? active : get().priorFocus;
      set({ open: true, priorFocus: captured, popover: null });
      persistPreference("ai.sidebar-open", "true");
      if (typeof window !== "undefined" && window.innerWidth < 1280) {
        if (useAexusStore.getState().settings["reader.inspector-visible"] === "true") {
          void useAexusStore.getState().setSetting("reader.inspector-visible", "false").catch(() => {});
        }
        window.dispatchEvent(new CustomEvent("aexus-ai-sidebar-opened"));
      }
      if (!get().initialized) void get().initialize();
    } else {
      const prior = get().priorFocus;
      set({ open: false, popover: null, priorFocus: null });
      persistPreference("ai.sidebar-open", "false");
      if (options?.restoreFocus !== false) restoreCapturedFocus(prior);
    }
  },

  toggleOpen: () => get().setOpen(!get().open, { restoreFocus: true }),

  setWidth: (width, persist = false) => {
    const clamped = clampSidebarWidth(width);
    set({ width: clamped });
    if (persist) persistPreference("ai.sidebar-width", String(clamped));
  },

  resetWidth: () => {
    const clamped = clampSidebarWidth(AI_SIDEBAR_DEFAULT_WIDTH);
    set({ width: clamped });
    persistPreference("ai.sidebar-width", String(clamped));
  },

  setPopover: popover => set({ popover }),
  setAttachContext: attachContext => set({ attachContext }),
  setDraftPrompt: draftPrompt => set({ draftPrompt }),
  clearError: () => set({ error: null }),
  setLiveContext: patch => set(state => ({ liveContext: { ...state.liveContext, ...patch } })),
  replaceLiveContext: context => set({ liveContext: context }),
  clearPinnedSelection: () => set(state => ({ liveContext: { ...state.liveContext, selectionText: null } })),

  refreshEngines: async (refresh = true) => {
    set({ enginesLoading: true, error: null });
    try {
      const engines = await aiAgentApi.listEngines(refresh);
      set({ engines, enginesLoading: false });
      return engines;
    } catch (err) {
      set({ enginesLoading: false, error: err instanceof Error ? err.message : String(err) });
      return get().engines;
    }
  },

  testEngine: async engineId => {
    set({ testingEngineId: engineId, error: null });
    try {
      const updated = await aiAgentApi.testEngine(engineId);
      set(state => ({
        testingEngineId: null,
        engines: state.engines.some(e => e.id === updated.id)
          ? state.engines.map(e => (e.id === updated.id ? updated : e))
          : [...state.engines, updated],
      }));
      return updated;
    } catch (err) {
      set({ testingEngineId: null, error: err instanceof Error ? err.message : String(err) });
      throw err;
    }
  },

  saveCustomEngine: async profile => {
    set({ error: null });
    const engines = await aiAgentApi.saveCustomEngine(profile);
    set({ engines });
    return engines;
  },

  deleteCustomEngine: async id => {
    set({ error: null });
    const engines = await aiAgentApi.deleteCustomEngine(id);
    set({ engines });
    return engines;
  },

  loadSessions: async () => {
    const sessions = await aiAgentApi.listSessions();
    set(state => ({
      sessions,
      activeSessionId: state.activeSessionId && sessions.some(s => s.id === state.activeSessionId)
        ? state.activeSessionId
        : sessions[0]?.id ?? null,
    }));
  },

  selectSession: async sessionId => {
    set({ activeSessionId: sessionId, popover: null, error: null });
    try {
      const messages = await aiAgentApi.getMessages(sessionId);
      set(state => ({ messagesBySession: { ...state.messagesBySession, [sessionId]: messages } }));
    } catch (err) {
      set({ error: err instanceof Error ? err.message : String(err) });
    }
  },

  createSession: async (input = {}) => {
    const { liveContext, engines, sessions, activeSessionId } = get();
    const active = sessions.find(s => s.id === activeSessionId);
    const scopeKind = input.scopeKind
      ?? (liveContext.workspace === "study" && liveContext.studySetId
        ? "study"
        : liveContext.documentId
          ? "document"
          : "global");
    const scopeId = input.scopeId !== undefined
      ? input.scopeId
      : scopeKind === "study"
        ? liveContext.studySetId ?? null
        : scopeKind === "document"
          ? liveContext.documentId ?? null
          : null;
    const engineId = input.engineId
      ?? active?.engineId
      ?? readStoredPreference("ai.default-engine")
      ?? engines.find(e => e.status === "ready")?.id
      ?? "claude";
    const created = await aiAgentApi.createSession({
      ...input,
      scopeKind,
      scopeId,
      engineId,
      model: input.model !== undefined ? input.model : active?.model ?? null,
      permission: input.permission ?? DEFAULT_AI_PERMISSION_POLICY,
    });
    set(state => ({
      sessions: [created, ...state.sessions.filter(s => s.id !== created.id)],
      activeSessionId: created.id,
      messagesBySession: { ...state.messagesBySession, [created.id]: [] },
      popover: null,
      error: null,
    }));
    return created;
  },

  updateSession: async (id, patch) => {
    const updated = await aiAgentApi.updateSession(id, patch);
    set(state => ({ sessions: state.sessions.map(s => (s.id === id ? updated : s)) }));
    return updated;
  },

  deleteSession: async id => {
    await aiAgentApi.deleteSession(id);
    const remaining = get().sessions.filter(s => s.id !== id);
    const nextMessages = { ...get().messagesBySession };
    delete nextMessages[id];
    const nextRunning = { ...get().runningSessionIds };
    delete nextRunning[id];
    if (remaining.length === 0) {
      set({ sessions: [], activeSessionId: null, messagesBySession: nextMessages, runningSessionIds: nextRunning });
      await get().createSession();
      return;
    }
    const nextActive = get().activeSessionId === id ? remaining[0].id : get().activeSessionId;
    set({ sessions: remaining, activeSessionId: nextActive, messagesBySession: nextMessages, runningSessionIds: nextRunning });
    if (nextActive && !nextMessages[nextActive]) {
      const msgs = await aiAgentApi.getMessages(nextActive).catch(() => []);
      set(state => ({ messagesBySession: { ...state.messagesBySession, [nextActive]: msgs } }));
    }
  },

  updateActivePolicy: async policy => {
    const sessionId = get().activeSessionId;
    if (!sessionId) {
      await get().createSession({ permission: policy });
      return;
    }
    await get().updateSession(sessionId, { permission: policy });
  },

  updateActiveEngine: async (engineId, model) => {
    persistPreference("ai.default-engine", engineId);
    if (model !== undefined) persistPreference("ai.default-model", model ?? "");
    const sessionId = get().activeSessionId;
    if (!sessionId) {
      await get().createSession({ engineId, model: model ?? null });
      return;
    }
    await get().updateSession(sessionId, { engineId, ...(model !== undefined ? { model } : {}) });
  },

  sendMessage: async (prompt, options) => {
    const trimmed = prompt.trim();
    if (!trimmed) return;
    if (!get().initialized) await get().initialize();
    let sessionId = get().activeSessionId;
    if (!sessionId) {
      const created = await get().createSession();
      sessionId = created.id;
    }
    if (get().runningSessionIds[sessionId]) return;

    const attachContext = options?.attachContext ?? get().attachContext;
    const context = attachContext ? { ...get().liveContext } : null;
    set({ error: null, draftPrompt: "" });

    try {
      const response = await aiAgentApi.sendMessage({
        sessionId,
        prompt: trimmed,
        context,
        quickAction: options?.quickAction ?? null,
        attachContext,
      });
      set(state => {
        const prev = state.messagesBySession[sessionId!] ?? [];
        const deduped = prev.filter(m => m.id !== response.userMessage.id && m.id !== response.assistantMessage.id);
        const nextSessions = state.sessions.map(s => {
          if (s.id !== sessionId) return s;
          const autoTitle = (s.title === "新对话" || s.title === "New Chat") ? trimmed.slice(0, 28) : s.title;
          return { ...s, title: autoTitle, updatedAt: response.userMessage.createdAt };
        });
        return {
          sessions: nextSessions,
          messagesBySession: { ...state.messagesBySession, [sessionId!]: [...deduped, response.userMessage, response.assistantMessage] },
          runningSessionIds: { ...state.runningSessionIds, [sessionId!]: response.runId },
        };
      });
    } catch (err) {
      set({ draftPrompt: trimmed, error: err instanceof Error ? err.message : String(err) });
    }
  },

  cancelRun: async sessionId => {
    const targetId = sessionId ?? get().activeSessionId;
    if (!targetId) return;
    try {
      await aiAgentApi.cancelRun(targetId);
    } finally {
      set(state => {
        const nextRunning = { ...state.runningSessionIds };
        delete nextRunning[targetId];
        return { runningSessionIds: nextRunning };
      });
    }
  },

  applyStreamEvent: event => {
    set(state => reduceAiStreamEvent(state, event) ?? state);
  },

  openWithPrompt: prompt => {
    get().setOpen(true);
    if (prompt !== undefined) set({ draftPrompt: prompt });
  },
}));
