import { create } from "zustand";
import { aiAgentApi } from "../api/aiAgent";
import {
  DEFAULT_AI_PERMISSION_POLICY,
  type AiCreateSessionInput, type AiCustomEngineProfile, type AiEngineInfo, type AiLiveContext,
  type AiMessage, type AiPermissionPolicy, type AiSession, type AiStreamEvent, type AiUpdateSessionPatch,
} from "../types/aiAgent";
import { useAexusStore } from "./useAexusStore";
import { isDefaultSessionTitle } from "../components/ai/aiDisplayFormat";
import { draftKeyForSession, hydrateCustomProfiles, isLiveContextEqual, resolvePreferredEngine, restoreCapturedFocus } from "../components/ai/aiContextEquality";
import {
  AI_SIDEBAR_DEFAULT_WIDTH, AI_SIDEBAR_MIN_WIDTH, INITIAL_AI_LIVE_CONTEXT,
  clampSidebarWidth, mergeAssistantWithStreamed, mergeFetchedWithStreaming,
  persistAiPreference as persistPreference, readAiPreference as readStoredPreference,
  reduceAiStreamBatch, reduceAiStreamEvent,
} from "./aiAgentStreamReducer";

export { AI_SIDEBAR_DEFAULT_WIDTH, AI_SIDEBAR_MAX_WIDTH, AI_SIDEBAR_MIN_WIDTH, clampSidebarWidth, navigateAiDeepLink } from "./aiAgentStreamReducer";
export { draftKeyForSession, isLiveContextEqual } from "../components/ai/aiContextEquality";

function errMsg(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

export type AiSidebarPopover = "session" | "permission" | "customEngine" | null;

interface AiAgentStore {
  open: boolean;
  width: number;
  initialized: boolean;
  loading: boolean;
  engines: AiEngineInfo[];
  customProfilesById: Record<string, AiCustomEngineProfile>;
  enginesLoading: boolean;
  testingEngineId: string | null;
  sessions: AiSession[];
  activeSessionId: string | null;
  messagesBySession: Record<string, AiMessage[]>;
  runningSessionIds: Record<string, string>;
  lastSeqByRun: Record<string, number>;
  liveContext: AiLiveContext;
  attachContext: boolean;
  draftBySession: Record<string, string>;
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
  setDraftPrompt: (prompt: string, sessionId?: string | null) => void;
  setLiveContext: (patch: Partial<AiLiveContext>) => void;
  replaceLiveContext: (context: AiLiveContext) => void;
  clearPinnedSelection: () => void;
  clearError: () => void;

  refreshEngines: (refresh?: boolean) => Promise<AiEngineInfo[]>;
  testEngine: (engineId: string) => Promise<AiEngineInfo | null>;
  saveCustomEngine: (profile: AiCustomEngineProfile) => Promise<AiEngineInfo[]>;
  deleteCustomEngine: (id: string) => Promise<AiEngineInfo[]>;

  loadSessions: () => Promise<void>;
  selectSession: (sessionId: string) => Promise<void>;
  createSession: (input?: AiCreateSessionInput) => Promise<AiSession | null>;
  updateSession: (id: string, patch: AiUpdateSessionPatch) => Promise<AiSession | null>;
  saveSessionModel: (id: string, model: string | null) => Promise<AiSession | null>;
  deleteSession: (id: string) => Promise<void>;
  updateActivePolicy: (policy: AiPermissionPolicy) => Promise<void>;
  updateActiveEngine: (engineId: string, model?: string | null) => Promise<void>;

  sendMessage: (
    prompt: string,
    options?: {
      sessionId?: string | null;
      quickAction?: string | null;
      attachContext?: boolean;
      context?: AiLiveContext | null;
      model?: string | null;
      hasModelOverride?: boolean;
    },
  ) => Promise<void>;
  cancelRun: (sessionId?: string) => Promise<void>;
  resetAfterLibraryRestore: (mode?: "merge" | "replace" | string) => Promise<void>;
  applyStreamEvent: (event: AiStreamEvent) => void;
  applyStreamBatch: (events: AiStreamEvent[]) => void;
  openWithPrompt: (prompt?: string) => void;
}

let initPromise: Promise<void> | null = null;
let lifecycleEpoch = 0;
let selectSessionReqSeq = 0;
let sendTokenSeq = 0;
const pendingSendRunBySession = new Map<string, string>();
const dispatchedRunIds = new Set<string>();
const cancelledRunIds = new Set<string>();
const modelWriteTailBySession = new Map<string, Promise<void>>();

function createClientRunId(): string {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID();
  }
  return `run-${Date.now().toString(36)}-${++sendTokenSeq}`;
}

function enqueueSessionMutation<T>(id: string, task: () => Promise<T>): Promise<T> {
  const prev = modelWriteTailBySession.get(id) ?? Promise.resolve();
  const run = prev.catch(() => {}).then(task);
  const tail = run.then(
    () => undefined,
    () => undefined,
  ).finally(() => {
    if (modelWriteTailBySession.get(id) === tail) {
      modelWriteTailBySession.delete(id);
    }
  });
  modelWriteTailBySession.set(id, tail);
  return run;
}

export function hasPendingModelWrite(sessionId: string): boolean {
  return modelWriteTailBySession.has(sessionId);
}

export const useAiAgentStore = create<AiAgentStore>((set, get) => ({
  open: false,
  width: AI_SIDEBAR_DEFAULT_WIDTH,
  initialized: false,
  loading: false,
  engines: [],
  customProfilesById: {},
  enginesLoading: false,
  testingEngineId: null,
  sessions: [],
  activeSessionId: null,
  messagesBySession: {},
  runningSessionIds: {},
  lastSeqByRun: {},
  liveContext: { ...INITIAL_AI_LIVE_CONTEXT },
  attachContext: true,
  draftBySession: {},
  popover: null,
  error: null,
  priorFocus: null,

  initialize: async () => {
    if (get().initialized) return;
    if (initPromise) return initPromise;
    const epoch = lifecycleEpoch;
    let run: Promise<void> | null = null;
    run = (async () => {
      set({ loading: true, error: null });
      const storedWidth = Number(readStoredPreference("ai.sidebar-width"));
      if (Number.isFinite(storedWidth) && storedWidth >= AI_SIDEBAR_MIN_WIDTH) set({ width: clampSidebarWidth(storedWidth) });
      if (readStoredPreference("ai.sidebar-open") === "true" && !get().open) set({ open: true });
      try {
        const [engines, sessions] = await Promise.all([aiAgentApi.listEngines(false), aiAgentApi.listSessions()]);
        if (epoch !== lifecycleEpoch) return;
        let nextSessions = sessions;
        const preferredEngine = resolvePreferredEngine(engines, readStoredPreference("ai.default-engine"));
        if (nextSessions.length === 0) {
          const created = await aiAgentApi.createSession({
            engineId: preferredEngine,
            model: readStoredPreference("ai.default-model") || null,
            permission: DEFAULT_AI_PERMISSION_POLICY,
          });
          if (epoch !== lifecycleEpoch) return;
          nextSessions = [created];
        } else if (engines.length > 0) {
          nextSessions = nextSessions.map(s => (engines.some(e => e.id === s.engineId) ? s : { ...s, engineId: preferredEngine }));
        }
        const activeId = get().activeSessionId && nextSessions.some(s => s.id === get().activeSessionId)
          ? get().activeSessionId!
          : nextSessions[0].id;
        const messages = await aiAgentApi.getMessages(activeId).catch(() => []);
        if (epoch !== lifecycleEpoch) return;
        set(state => ({
          engines,
          customProfilesById: hydrateCustomProfiles(state.customProfilesById, engines),
          sessions: nextSessions,
          activeSessionId: activeId,
          messagesBySession: {
            ...state.messagesBySession,
            [activeId]: state.runningSessionIds[activeId]
              ? mergeFetchedWithStreaming(messages, state.messagesBySession[activeId] ?? [])
              : messages,
          },
          initialized: true,
          loading: false,
        }));
      } catch (err) {
        if (epoch === lifecycleEpoch) set({ initialized: false, loading: false, error: errMsg(err) });
      } finally {
        if (initPromise === run) initPromise = null;
      }
    })();
    initPromise = run;
    return run;
  },

  setOpen: (open, options) => {
    if (open === get().open) return;
    if (open) {
      const active = document.activeElement instanceof HTMLElement ? document.activeElement : null;
      const captured = active && !active.closest(".ai-sidebar") ? active : get().priorFocus;
      set({ open: true, priorFocus: captured, popover: null });
      persistPreference("ai.sidebar-open", "true");
      if (typeof window !== "undefined") {
        const narrow = window.innerWidth < 1280;
        if (narrow && useAexusStore.getState().settings["reader.inspector-visible"] === "true") {
          void useAexusStore.getState().setSetting("reader.inspector-visible", "false").catch(() => {});
        }
        window.dispatchEvent(new CustomEvent("aexus-ai-sidebar-opened", { detail: { narrow } }));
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
  setDraftPrompt: (draftPrompt, sessionId) => set(state => ({
    draftBySession: {
      ...state.draftBySession,
      [draftKeyForSession(sessionId !== undefined ? sessionId : state.activeSessionId)]: draftPrompt,
    },
  })),
  clearError: () => set({ error: null }),
  setLiveContext: patch => set(state => {
    const next: AiLiveContext = { ...state.liveContext, ...patch };
    return isLiveContextEqual(state.liveContext, next) ? state : { liveContext: next };
  }),
  replaceLiveContext: context => set(state => (
    isLiveContextEqual(state.liveContext, context) ? state : { liveContext: context }
  )),
  clearPinnedSelection: () => set(state => {
    if (
      state.liveContext.selectionText == null
      && state.liveContext.selectionDocumentId == null
      && state.liveContext.selectionPageIndex == null
    ) {
      return state;
    }
    return {
      liveContext: {
        ...state.liveContext,
        selectionText: null,
        selectionDocumentId: null,
        selectionPageIndex: null,
      },
    };
  }),

  refreshEngines: async (refresh = true) => {
    set({ enginesLoading: true, error: null });
    try {
      const engines = await aiAgentApi.listEngines(refresh);
      set(state => ({
        engines,
        customProfilesById: hydrateCustomProfiles(state.customProfilesById, engines),
        enginesLoading: false,
      }));
      return engines;
    } catch (err) {
      set({ enginesLoading: false, error: errMsg(err) });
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
      set({ testingEngineId: null, error: errMsg(err) });
      return null;
    }
  },

  saveCustomEngine: async profile => {
    set({ error: null });
    const engines = await aiAgentApi.saveCustomEngine(profile);
    set(state => ({
      engines,
      customProfilesById: { ...state.customProfilesById, [profile.id]: profile },
    }));
    return engines;
  },

  deleteCustomEngine: async id => {
    set({ error: null });
    try {
      const engines = await aiAgentApi.deleteCustomEngine(id);
      const fallbackId = engines.find(e => e.status === "ready")?.id ?? engines[0]?.id;
      const active = get().sessions.find(s => s.id === get().activeSessionId);
      set(state => {
        const nextProfiles = { ...state.customProfilesById };
        delete nextProfiles[id];
        return { engines, customProfilesById: nextProfiles };
      });
      if (active && active.engineId === id && fallbackId) {
        await get().updateActiveEngine(fallbackId, null);
      }
      return engines;
    } catch (err) {
      set({ error: errMsg(err) });
      return get().engines;
    }
  },

  loadSessions: async () => {
    try {
      const sessions = await aiAgentApi.listSessions();
      set(state => ({
        sessions,
        activeSessionId: state.activeSessionId && sessions.some(s => s.id === state.activeSessionId)
          ? state.activeSessionId
          : sessions[0]?.id ?? null,
      }));
    } catch (err) {
      set({ error: errMsg(err) });
    }
  },

  selectSession: async sessionId => {
    const reqSeq = ++selectSessionReqSeq;
    set({ activeSessionId: sessionId, popover: null, error: null });
    try {
      const fetched = await aiAgentApi.getMessages(sessionId);
      if (reqSeq !== selectSessionReqSeq) return;
      set(state => {
        if (!state.sessions.some(s => s.id === sessionId)) return state;
        const existing = state.messagesBySession[sessionId] ?? [];
        const nextMessages = state.runningSessionIds[sessionId]
          ? mergeFetchedWithStreaming(fetched, existing)
          : fetched;
        return { messagesBySession: { ...state.messagesBySession, [sessionId]: nextMessages } };
      });
    } catch (err) {
      if (reqSeq === selectSessionReqSeq) set({ error: errMsg(err) });
    }
  },

  createSession: async (input = {}) => {
    try {
      const { liveContext, engines, sessions, activeSessionId } = get();
      const active = sessions.find(s => s.id === activeSessionId);
      const isStudyScope = (liveContext.workspace === "study" || liveContext.workspace === "review")
        && Boolean(liveContext.studySetId);
      const scopeKind = input.scopeKind ?? (isStudyScope ? "study" : liveContext.documentId ? "document" : "global");
      const scopeId = input.scopeId !== undefined ? input.scopeId : scopeKind === "study" ? liveContext.studySetId ?? null : scopeKind === "document" ? liveContext.documentId ?? null : null;
      const engineId = input.engineId ?? active?.engineId ?? readStoredPreference("ai.default-engine") ?? engines.find(e => e.status === "ready")?.id ?? "claude";
      const created = await aiAgentApi.createSession({
        ...input, scopeKind, scopeId, engineId,
        model: input.model !== undefined ? input.model : active?.model ?? null,
        permission: input.permission ?? DEFAULT_AI_PERMISSION_POLICY,
      });
      set(state => ({
        sessions: [created, ...state.sessions.filter(s => s.id !== created.id)],
        activeSessionId: created.id,
        messagesBySession: { ...state.messagesBySession, [created.id]: [] },
        popover: null, error: null,
      }));
      return created;
    } catch (err) {
      set({ error: errMsg(err) });
      return null;
    }
  },

  updateSession: async (id, patch) => {
    try {
      const updated = await aiAgentApi.updateSession(id, patch);
      set(state => ({ error: null, sessions: state.sessions.map(s => (s.id === id ? updated : s)) }));
      return updated;
    } catch (err) {
      set({ error: errMsg(err) });
      return null;
    }
  },

  saveSessionModel: async (id, model) => enqueueSessionMutation(id, async () => {
    if (!get().sessions.some(s => s.id === id)) return null;
    return await get().updateSession(id, { model });
  }),

  deleteSession: async id => {
    try {
      await aiAgentApi.deleteSession(id);
      const pendingRunId = pendingSendRunBySession.get(id);
      if (pendingRunId) {
        cancelledRunIds.add(pendingRunId);
        pendingSendRunBySession.delete(id);
        dispatchedRunIds.delete(pendingRunId);
      }
      modelWriteTailBySession.delete(id);
      const remaining = get().sessions.filter(s => s.id !== id);
      const nextMessages = { ...get().messagesBySession };
      delete nextMessages[id];
      const nextDrafts = { ...get().draftBySession };
      delete nextDrafts[id];
      const nextRunning = { ...get().runningSessionIds };
      const runId = nextRunning[id];
      delete nextRunning[id];
      const nextLastSeq = { ...get().lastSeqByRun };
      if (runId) delete nextLastSeq[runId];

      if (remaining.length === 0) {
        set({
          sessions: [], activeSessionId: null, draftBySession: nextDrafts,
          messagesBySession: nextMessages, runningSessionIds: nextRunning, lastSeqByRun: nextLastSeq,
        });
        await get().createSession();
        return;
      }
      const nextActive = get().activeSessionId === id ? remaining[0].id : get().activeSessionId;
      set({
        sessions: remaining, activeSessionId: nextActive, draftBySession: nextDrafts,
        messagesBySession: nextMessages, runningSessionIds: nextRunning, lastSeqByRun: nextLastSeq,
      });
      if (nextActive && !nextMessages[nextActive]) {
        const msgs = await aiAgentApi.getMessages(nextActive).catch(() => []);
        set(state => (
          state.sessions.some(s => s.id === nextActive)
            ? { messagesBySession: { ...state.messagesBySession, [nextActive]: msgs } }
            : state
        ));
      }
    } catch (err) {
      set({ error: errMsg(err) });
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
    await enqueueSessionMutation(sessionId, async () => {
      if (!get().sessions.some(s => s.id === sessionId)) return;
      await get().updateSession(sessionId, { engineId, ...(model !== undefined ? { model } : {}) });
    });
  },

  sendMessage: async (prompt, options) => {
    const trimmed = prompt.trim();
    if (!trimmed) return;
    // Capture immutable submission snapshot synchronously before any await.
    const requestedSessionId = options?.sessionId !== undefined ? options.sessionId : get().activeSessionId;
    const attachContext = options?.attachContext ?? get().attachContext;
    const context = options?.context !== undefined ? options.context : (attachContext ? { ...get().liveContext } : null);
    const hasModelOverride = Boolean(options?.hasModelOverride);
    const modelSnapshot = hasModelOverride ? (options?.model?.trim() ? options.model.trim() : null) : undefined;
    const initialDraftKey = draftKeyForSession(requestedSessionId);

    if (requestedSessionId && (pendingSendRunBySession.has(requestedSessionId) || get().runningSessionIds[requestedSessionId])) {
      return;
    }
    const clientRunId = createClientRunId();
    let boundSessionId: string | null = requestedSessionId ?? null;
    let handedOffToStream = false;
    let prevTitle: string | undefined;
    let autoTitle: string | null = null;
    const restoreSessionDraft = (key: string) => (drafts: Record<string, string>) => (
      drafts[key]?.trim() ? drafts : { ...drafts, [key]: trimmed }
    );
    const isCancelled = () => cancelledRunIds.has(clientRunId);

    const runQueuedTurn = (sessionId: string) => enqueueSessionMutation(sessionId, async () => {
      if (isCancelled() || !get().sessions.some(s => s.id === sessionId)) return;

      if (hasModelOverride) {
        const currentStoredModel = get().sessions.find(s => s.id === sessionId)?.model ?? null;
        if (currentStoredModel !== (modelSnapshot ?? null)) {
          try {
            const updated = await aiAgentApi.updateSession(sessionId, { model: modelSnapshot ?? null });
            if (isCancelled()) {
              set(state => ({ sessions: state.sessions.map(s => (s.id === sessionId ? updated : s)) }));
              return;
            }
            set(state => ({
              error: null,
              sessions: state.sessions.map(s => (s.id === sessionId ? updated : s)),
            }));
          } catch (err) {
            if (isCancelled()) return;
            set(state => {
              const nextRunning = { ...state.runningSessionIds };
              if (nextRunning[sessionId] === clientRunId) delete nextRunning[sessionId];
              return {
                error: errMsg(err),
                draftBySession: restoreSessionDraft(sessionId)(state.draftBySession),
                runningSessionIds: nextRunning,
              };
            });
            return;
          }
        }
      }

      if (isCancelled() || !get().sessions.some(s => s.id === sessionId)) return;

      prevTitle = get().sessions.find(s => s.id === sessionId)?.title;
      autoTitle = isDefaultSessionTitle(prevTitle) ? trimmed.replace(/\s+/g, " ").slice(0, 28) : null;
      if (autoTitle) {
        set(state => ({
          sessions: state.sessions.map(s => (s.id === sessionId && isDefaultSessionTitle(s.title) ? { ...s, title: autoTitle! } : s)),
        }));
      }

      dispatchedRunIds.add(clientRunId);
      const response = await aiAgentApi.sendMessage({
        sessionId,
        prompt: trimmed,
        context,
        quickAction: options?.quickAction ?? null,
        attachContext,
        clientRunId,
        ...(hasModelOverride ? { model: modelSnapshot ?? null } : {}),
      });
      if (isCancelled()) {
        void aiAgentApi.cancelRun(sessionId, response.runId).catch(() => {});
      }
      set(state => {
        if (!state.sessions.some(s => s.id === sessionId)) {
          const cleaned = { ...state.runningSessionIds };
          if (cleaned[sessionId] === clientRunId || cleaned[sessionId] === response.runId) delete cleaned[sessionId];
          return { runningSessionIds: cleaned };
        }
        const prev = state.messagesBySession[sessionId] ?? [];
        const mergedAssistant = mergeAssistantWithStreamed(response.assistantMessage, prev.find(m => m.id === response.assistantMessage.id));
        const deduped = prev.filter(m => m.id !== response.userMessage.id && m.id !== response.assistantMessage.id);
        const nextSessions = state.sessions.map(s =>
          s.id !== sessionId ? s : {
            ...s,
            title: response.sessionTitle?.trim()
              || (isDefaultSessionTitle(s.title) ? trimmed.replace(/\s+/g, " ").slice(0, 28) : s.title),
            ...(response.sessionModel !== undefined ? { model: response.sessionModel } : hasModelOverride ? { model: modelSnapshot ?? null } : {}),
            updatedAt: response.userMessage.createdAt,
          },
        );
        const nextRunning = { ...state.runningSessionIds };
        const ownsSlot = nextRunning[sessionId] === clientRunId || nextRunning[sessionId] === response.runId || !nextRunning[sessionId];
        if (mergedAssistant.status === "streaming" && !isCancelled()) {
          if (ownsSlot) {
            nextRunning[sessionId] = response.runId;
            handedOffToStream = true;
          }
        } else if (nextRunning[sessionId] === clientRunId || nextRunning[sessionId] === response.runId) {
          delete nextRunning[sessionId];
        }
        return {
          sessions: nextSessions,
          messagesBySession: { ...state.messagesBySession, [sessionId]: [...deduped, response.userMessage, mergedAssistant] },
          runningSessionIds: nextRunning,
        };
      });
    });

    if (requestedSessionId) {
      pendingSendRunBySession.set(requestedSessionId, clientRunId);
      set(state => ({
        error: null,
        draftBySession: { ...state.draftBySession, [initialDraftKey]: "" },
        runningSessionIds: { ...state.runningSessionIds, [requestedSessionId]: clientRunId },
      }));
    }

    // When sessionId is already known, chain onto the per-session FIFO queue synchronously
    // at click time so any subsequent model edit ("later") is strictly ordered AFTER this send.
    const prequeued = requestedSessionId ? runQueuedTurn(requestedSessionId) : null;

    try {
      if (prequeued) {
        await prequeued;
      } else {
        if (!get().initialized) await get().initialize();
        let sessionId = get().activeSessionId;
        if (!sessionId) {
          const created = await get().createSession();
          if (!created) return;
          sessionId = created.id;
        }
        if (pendingSendRunBySession.has(sessionId) || get().runningSessionIds[sessionId]) return;
        pendingSendRunBySession.set(sessionId, clientRunId);
        boundSessionId = sessionId;
        set(state => ({
          error: null,
          draftBySession: { ...state.draftBySession, [initialDraftKey]: "", [sessionId!]: "" },
          runningSessionIds: { ...state.runningSessionIds, [sessionId!]: clientRunId },
        }));
        await runQueuedTurn(sessionId);
      }
    } catch (err) {
      if (isCancelled()) return;
      const rollbackTitle = prevTitle;
      const rollbackAuto = autoTitle;
      const rollbackId = boundSessionId;
      set(state => {
        const nextRunning = { ...state.runningSessionIds };
        if (rollbackId && nextRunning[rollbackId] === clientRunId) delete nextRunning[rollbackId];
        const nextSessions = rollbackId && rollbackAuto && rollbackTitle !== undefined
          ? state.sessions.map(s => (s.id === rollbackId && s.title === rollbackAuto ? { ...s, title: rollbackTitle } : s))
          : state.sessions;
        const restoreKey = rollbackId ?? initialDraftKey;
        return {
          draftBySession: restoreSessionDraft(restoreKey)(state.draftBySession),
          error: errMsg(err),
          sessions: nextSessions,
          runningSessionIds: nextRunning,
        };
      });
    } finally {
      cancelledRunIds.delete(clientRunId);
      dispatchedRunIds.delete(clientRunId);
      if (boundSessionId) {
        if (pendingSendRunBySession.get(boundSessionId) === clientRunId) {
          pendingSendRunBySession.delete(boundSessionId);
        }
        // Only clear runningSessionIds on pre-handoff abort/failure; once handed off to the
        // live stream, terminal stream events or explicit cancelRun own clearing the slot.
        if (!handedOffToStream && get().runningSessionIds[boundSessionId] === clientRunId) {
          set(state => {
            const nextRunning = { ...state.runningSessionIds };
            if (nextRunning[boundSessionId!] === clientRunId) delete nextRunning[boundSessionId!];
            return { runningSessionIds: nextRunning };
          });
        }
      }
    }
  },

  cancelRun: async sessionId => {
    const targetId = sessionId ?? get().activeSessionId;
    if (!targetId) return;
    const currentRunId = get().runningSessionIds[targetId];
    const pendingRunId = pendingSendRunBySession.get(targetId);
    const shouldSkipBackend = Boolean(
      pendingRunId && pendingRunId === currentRunId && !dispatchedRunIds.has(pendingRunId),
    );
    if (pendingRunId) {
      cancelledRunIds.add(pendingRunId);
      pendingSendRunBySession.delete(targetId);
    }
    set(state => {
      const nextRunning = { ...state.runningSessionIds };
      delete nextRunning[targetId];
      return { runningSessionIds: nextRunning };
    });
    if (shouldSkipBackend) return;
    try {
      await aiAgentApi.cancelRun(targetId, currentRunId ?? null);
    } catch (err) {
      set({ error: errMsg(err) });
    }
  },

  resetAfterLibraryRestore: async (mode = "replace") => {
    const epoch = ++lifecycleEpoch;
    const isMerge = mode === "merge";
    const wasInitialized = get().initialized;
    const wasOpen = get().open;
    initPromise = null;
    if (!isMerge) {
      const runningEntries = Object.entries(get().runningSessionIds);
      for (const [, pendingRunId] of pendingSendRunBySession.entries()) {
        cancelledRunIds.add(pendingRunId);
        dispatchedRunIds.delete(pendingRunId);
      }
      pendingSendRunBySession.clear();
      modelWriteTailBySession.clear();
      selectSessionReqSeq += 1;
      set({
        sessions: [], activeSessionId: null, messagesBySession: {}, runningSessionIds: {},
        lastSeqByRun: {}, draftBySession: {}, customProfilesById: {}, popover: null, error: null,
        initialized: false, loading: true,
      });
      await Promise.allSettled(runningEntries.map(([sid, runId]) => aiAgentApi.cancelRun(sid, runId ?? null)));
      if (epoch !== lifecycleEpoch) return;
    }
    const preMergeSessionIds = isMerge ? new Set(get().sessions.map(s => s.id)) : null;
    try {
      const [engines, sessions] = await Promise.all([
        wasInitialized || wasOpen ? aiAgentApi.listEngines(false) : Promise.resolve(get().engines),
        aiAgentApi.listSessions(),
      ]);
      if (epoch !== lifecycleEpoch) return;
      let nextSessions = sessions;
      if (nextSessions.length === 0 && (wasInitialized || wasOpen)) {
        nextSessions = [await aiAgentApi.createSession({
          engineId: resolvePreferredEngine(engines, readStoredPreference("ai.default-engine")),
          model: readStoredPreference("ai.default-model") || null,
          permission: DEFAULT_AI_PERMISSION_POLICY,
        })];
        if (epoch !== lifecycleEpoch) return;
      }
      const curActive = get().activeSessionId;
      const nextActiveId = isMerge && curActive && nextSessions.some(s => s.id === curActive) ? curActive : nextSessions[0]?.id ?? null;
      const messages = nextActiveId ? await aiAgentApi.getMessages(nextActiveId).catch(() => []) : [];
      if (epoch !== lifecycleEpoch) return;
      set(state => {
        const fetchedIds = new Set(nextSessions.map(s => s.id));
        const newlyCreated = isMerge && preMergeSessionIds
          ? state.sessions.filter(s => !preMergeSessionIds.has(s.id) && !fetchedIds.has(s.id))
          : [];
        const finalSessions = newlyCreated.length > 0 ? [...newlyCreated, ...nextSessions] : nextSessions;
        const preserveNewerSelection = isMerge
          && state.activeSessionId
          && state.activeSessionId !== curActive
          && finalSessions.some(s => s.id === state.activeSessionId);
        const finalActiveId = preserveNewerSelection ? state.activeSessionId : nextActiveId;
        return {
          engines, customProfilesById: hydrateCustomProfiles(isMerge ? state.customProfilesById : {}, engines),
          sessions: finalSessions, activeSessionId: finalActiveId,
          messagesBySession: isMerge
            ? (nextActiveId ? { ...state.messagesBySession, [nextActiveId]: state.runningSessionIds[nextActiveId] ? mergeFetchedWithStreaming(messages, state.messagesBySession[nextActiveId] ?? []) : messages } : state.messagesBySession)
            : (nextActiveId ? { [nextActiveId]: messages } : {}),
          initialized: isMerge ? (wasInitialized || wasOpen || state.initialized) : (wasInitialized || wasOpen),
          loading: false,
        };
      });
    } catch (err) {
      if (epoch === lifecycleEpoch) set(isMerge ? { loading: false, error: errMsg(err) } : { initialized: false, loading: false, error: errMsg(err) });
    }
  },

  applyStreamEvent: event => {
    set(state => reduceAiStreamEvent(state, event) ?? state);
  },

  applyStreamBatch: events => {
    if (events.length === 0) return;
    set(state => reduceAiStreamBatch(state, events) ?? state);
  },

  openWithPrompt: prompt => {
    get().setOpen(true);
    if (prompt !== undefined) get().setDraftPrompt(prompt);
  },
}));

let libraryRestoreListenerAttached = false;
if (typeof window !== "undefined" && !libraryRestoreListenerAttached) {
  libraryRestoreListenerAttached = true;
  window.addEventListener("aexus:library-restored", event => {
    const mode = (event as CustomEvent<{ mode?: string }>).detail?.mode;
    void useAiAgentStore.getState().resetAfterLibraryRestore(mode);
  });
}
