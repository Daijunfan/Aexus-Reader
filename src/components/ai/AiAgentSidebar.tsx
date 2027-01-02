import { useCallback, useEffect, useLayoutEffect, useRef, useState, type CSSProperties } from "react";
import { ChevronDown, Plus, Shield, ShieldAlert, ShieldCheck, X } from "lucide-react";
import {
  AI_SIDEBAR_DEFAULT_WIDTH,
  AI_SIDEBAR_MAX_WIDTH,
  AI_SIDEBAR_MIN_WIDTH,
  clampSidebarWidth,
  hasPendingModelWrite,
  useAiAgentStore,
} from "../../store/useAiAgentStore";
import { readAiPreference } from "../../store/aiAgentStreamReducer";
import { isMacPlatform } from "../../store/desktopCommands";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { DEFAULT_AI_PERMISSION_POLICY } from "../../types/aiAgent";
import { resolveActiveAiEngineId } from "./AexusAgentIcon";
import { formatSessionTitle } from "./aiDisplayFormat";
import { formatPolicyBadge } from "./aiPageRange";
import { AiComposer } from "./AiComposer";
import { AiCustomEngineDialog } from "./AiCustomEngineDialog";
import { AiMessageFeed } from "./AiMessageFeed";
import { AiPermissionPopover } from "./AiPermissionPopover";
import { AiSessionPopover } from "./AiSessionPopover";
import "./AiAgentSidebar.css";

function readMindmapZenState(): boolean {
  if (typeof document === "undefined") return false;
  return document.documentElement.dataset.mindmapZen === "true"
    || Boolean(document.querySelector(".mm-workspace.mm-zen"));
}

export function AiAgentSidebar() {
  const t = useText();
  const open = useAiAgentStore(s => s.open);
  const width = useAiAgentStore(s => s.width);
  const initialized = useAiAgentStore(s => s.initialized);
  const engines = useAiAgentStore(s => s.engines);
  const sessions = useAiAgentStore(s => s.sessions);
  const activeSessionId = useAiAgentStore(s => s.activeSessionId);
  const runningSessionIds = useAiAgentStore(s => s.runningSessionIds);
  const popover = useAiAgentStore(s => s.popover);
  const error = useAiAgentStore(s => s.error);

  const initialize = useAiAgentStore(s => s.initialize);
  const setOpen = useAiAgentStore(s => s.setOpen);
  const setWidth = useAiAgentStore(s => s.setWidth);
  const resetWidth = useAiAgentStore(s => s.resetWidth);
  const setPopover = useAiAgentStore(s => s.setPopover);
  const createSession = useAiAgentStore(s => s.createSession);
  const saveSessionModel = useAiAgentStore(s => s.saveSessionModel);
  const updateActivePolicy = useAiAgentStore(s => s.updateActivePolicy);
  const updateActiveEngine = useAiAgentStore(s => s.updateActiveEngine);
  const sendMessage = useAiAgentStore(s => s.sendMessage);
  const cancelRun = useAiAgentStore(s => s.cancelRun);
  const clearError = useAiAgentStore(s => s.clearError);

  const platform = useAexusStore(s => s.platform);
  const immersive = useAexusStore(s => s.settings["reader.immersive"] === "true");
  const defaultEngineSetting = useAexusStore(s => s.settings["ai.default-engine"]);

  const [narrowViewport, setNarrowViewport] = useState(() =>
    typeof window !== "undefined" ? window.innerWidth < 900 : false,
  );
  const [mindmapZen, setMindmapZen] = useState(readMindmapZenState);
  const [dragging, setDragging] = useState(false);

  const sidebarRef = useRef<HTMLElement>(null);
  const sashRef = useRef<HTMLDivElement>(null);
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const sessionTriggerRef = useRef<HTMLButtonElement>(null);
  const permTriggerRef = useRef<HTMLButtonElement>(null);
  const dragOrigin = useRef<{ startX: number; startWidth: number; pointerId: number; lastWidth: number } | null>(null);
  const dragRafId = useRef<number | null>(null);
  const pendingDragWidth = useRef<number | null>(null);
  const modelDebounceBySession = useRef<Map<string, number>>(new Map());
  const pendingModelValueBySession = useRef<Map<string, string | null>>(new Map());
  const [modelDraftBySession, setModelDraftBySession] = useState<Record<string, string | null>>({});

  const activeSession = sessions.find(s => s.id === activeSessionId) ?? sessions[0] ?? null;
  const effectivePolicy = activeSession?.permission ?? DEFAULT_AI_PERMISSION_POLICY;
  const preferredEngineId = defaultEngineSetting ?? readAiPreference("ai.default-engine");
  const rawEngineId = resolveActiveAiEngineId(sessions, activeSession?.id ?? activeSessionId, engines, preferredEngineId);
  const activeEngineId = engines.length > 0 && !engines.some(e => e.id === rawEngineId)
    ? (engines.find(e => e.status === "ready")?.id ?? engines[0].id)
    : rawEngineId;
  const activeEngine = engines.find(e => e.id === activeEngineId);
  const isRunning = Boolean(activeSession && runningSessionIds[activeSession.id]);
  const activeModelDraft = activeSession && Object.prototype.hasOwnProperty.call(modelDraftBySession, activeSession.id)
    ? modelDraftBySession[activeSession.id]
    : (activeSession?.model ?? null);

  const focusComposer = useCallback(() => {
    const el = textareaRef.current;
    if (!el || document.querySelector("dialog[open]")) return;
    el.focus({ preventScroll: true });
    const end = el.value.length;
    el.setSelectionRange(end, end);
  }, []);

  useEffect(() => {
    const validIds = new Set(sessions.map(s => s.id));
    setModelDraftBySession(prev => {
      let changed = false;
      const next: Record<string, string | null> = {};
      for (const [id, value] of Object.entries(prev)) {
        if (validIds.has(id)) next[id] = value;
        else changed = true;
      }
      return changed ? next : prev;
    });
  }, [sessions]);

  useEffect(() => {
    if (open && !initialized) {
      void initialize();
    }
  }, [open, initialized, initialize]);

  useLayoutEffect(() => {
    if (!open) return;
    focusComposer();
  }, [open, focusComposer]);

  useEffect(() => {
    const onResize = () => {
      const narrow = window.innerWidth < 900;
      setNarrowViewport(narrow);
      if (!narrow) {
        const current = useAiAgentStore.getState().width;
        const clamped = clampSidebarWidth(current);
        if (clamped !== current) setWidth(clamped, false);
      }
    };
    window.addEventListener("resize", onResize);
    return () => window.removeEventListener("resize", onResize);
  }, [setWidth]);

  const flushPendingModelDebounces = useCallback(() => {
    const timers = modelDebounceBySession.current;
    const pendingValues = pendingModelValueBySession.current;
    for (const [sid, timer] of timers.entries()) {
      window.clearTimeout(timer);
      const pendingVal = pendingValues.get(sid);
      pendingValues.delete(sid);
      if (pendingVal !== undefined && useAiAgentStore.getState().sessions.some(s => s.id === sid)) {
        void useAiAgentStore.getState().saveSessionModel(sid, pendingVal);
      }
    }
    timers.clear();
    pendingValues.clear();
  }, []);

  useEffect(() => {
    if (!open) flushPendingModelDebounces();
  }, [open, flushPendingModelDebounces]);

  useEffect(() => {
    const syncZen = (event?: Event) => {
      if (event instanceof CustomEvent) {
        if (typeof event.detail === "boolean") {
          setMindmapZen(event.detail);
          return;
        }
        if (event.detail && typeof event.detail === "object" && "zen" in event.detail) {
          setMindmapZen(Boolean((event.detail as { zen?: unknown }).zen));
          return;
        }
      }
      setMindmapZen(readMindmapZenState());
    };
    syncZen();
    window.addEventListener("aexus:mindmap-zen", syncZen);
    const observer = new MutationObserver(() => syncZen());
    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-mindmap-zen"],
    });
    return () => {
      window.removeEventListener("aexus:mindmap-zen", syncZen);
      observer.disconnect();
    };
  }, []);

  useEffect(() => () => {
    if (dragRafId.current !== null) {
      window.cancelAnimationFrame(dragRafId.current);
      dragRafId.current = null;
    }
    pendingDragWidth.current = null;
    flushPendingModelDebounces();
  }, [flushPendingModelDebounces]);

  const closePopover = useCallback(() => setPopover(null), [setPopover]);

  if (!open) return null;

  const floating = narrowViewport || immersive || mindmapZen;
  const clampedWidth = clampSidebarWidth(width);
  const badge = formatPolicyBadge(effectivePolicy, t);
  const isMac = isMacPlatform(platform);
  const shortcutHint = isMac ? "⌘J" : "Ctrl+J";
  const activeSessionTitle = formatSessionTitle(activeSession?.title, t);

  const handleSashPointerDown = (event: React.PointerEvent<HTMLDivElement>) => {
    if (event.button !== 0) return;
    event.preventDefault();
    event.currentTarget.setPointerCapture(event.pointerId);
    dragOrigin.current = {
      startX: event.clientX,
      startWidth: clampedWidth,
      pointerId: event.pointerId,
      lastWidth: clampedWidth,
    };
    setDragging(true);
  };

  const handleSashPointerMove = (event: React.PointerEvent<HTMLDivElement>) => {
    const origin = dragOrigin.current;
    if (!origin || origin.pointerId !== event.pointerId) return;
    const delta = origin.startX - event.clientX;
    const nextWidth = clampSidebarWidth(origin.startWidth + delta);
    if (nextWidth === origin.lastWidth) return;
    origin.lastWidth = nextWidth;
    pendingDragWidth.current = nextWidth;
    if (dragRafId.current === null) {
      dragRafId.current = window.requestAnimationFrame(() => {
        dragRafId.current = null;
        const applied = pendingDragWidth.current;
        if (applied === null) return;
        sidebarRef.current?.style.setProperty("--ai-sidebar-width", `${applied}px`);
        sashRef.current?.setAttribute("aria-valuenow", String(applied));
      });
    }
  };

  const finishSashDrag = (event: React.PointerEvent<HTMLDivElement>) => {
    const origin = dragOrigin.current;
    if (!origin || origin.pointerId !== event.pointerId) return;
    dragOrigin.current = null;
    if (dragRafId.current !== null) {
      window.cancelAnimationFrame(dragRafId.current);
      dragRafId.current = null;
    }
    pendingDragWidth.current = null;
    setDragging(false);
    try {
      if (event.currentTarget.hasPointerCapture(event.pointerId)) {
        event.currentTarget.releasePointerCapture(event.pointerId);
      }
    } catch {
      // Capture may already have been released.
    }
    const finalWidth = clampSidebarWidth(origin.startWidth + (origin.startX - event.clientX));
    sidebarRef.current?.style.setProperty("--ai-sidebar-width", `${finalWidth}px`);
    sashRef.current?.setAttribute("aria-valuenow", String(finalWidth));
    setWidth(finalWidth, true);
  };

  const handleModelChange = (nextModel: string | null) => {
    const targetSessionId = activeSession?.id;
    if (!targetSessionId) return;
    setModelDraftBySession(prev => ({ ...prev, [targetSessionId]: nextModel }));
    const normalized = nextModel?.trim() ? nextModel.trim() : null;
    const prevTimer = modelDebounceBySession.current.get(targetSessionId);
    if (prevTimer !== undefined) window.clearTimeout(prevTimer);
    pendingModelValueBySession.current.set(targetSessionId, normalized);
    const timer = window.setTimeout(() => {
      modelDebounceBySession.current.delete(targetSessionId);
      pendingModelValueBySession.current.delete(targetSessionId);
      if (!useAiAgentStore.getState().sessions.some(s => s.id === targetSessionId)) return;
      void saveSessionModel(targetSessionId, normalized);
    }, 280);
    modelDebounceBySession.current.set(targetSessionId, timer);
  };

  const handleSend = (prompt: string, quickActionId?: string) => {
    const targetSession = activeSession;
    const targetSessionId = targetSession?.id ?? null;
    const storeState = useAiAgentStore.getState();
    const attachContext = storeState.attachContext;
    const context = attachContext ? { ...storeState.liveContext } : null;
    const draftForSession = targetSessionId && Object.prototype.hasOwnProperty.call(modelDraftBySession, targetSessionId)
      ? modelDraftBySession[targetSessionId]
      : (targetSession?.model ?? null);
    const normalizedDraft = draftForSession?.trim() ? draftForSession.trim() : null;
    const hadTimer = Boolean(targetSessionId && modelDebounceBySession.current.has(targetSessionId));
    if (targetSessionId && hadTimer) {
      window.clearTimeout(modelDebounceBySession.current.get(targetSessionId));
      modelDebounceBySession.current.delete(targetSessionId);
      pendingModelValueBySession.current.delete(targetSessionId);
    }
    const hasModelOverride = Boolean(
      targetSessionId
      && (hadTimer || hasPendingModelWrite(targetSessionId) || normalizedDraft !== (targetSession?.model ?? null)),
    );
    void sendMessage(prompt, {
      sessionId: targetSessionId,
      quickAction: quickActionId,
      attachContext,
      context,
      model: normalizedDraft,
      hasModelOverride,
    });
  };

  const shieldIcon = badge.tone === "full"
    ? <ShieldCheck size={12} aria-hidden="true" />
    : badge.tone === "readonly"
      ? <Shield size={12} aria-hidden="true" />
      : <ShieldAlert size={12} aria-hidden="true" />;

  const activeSidebarWidth = dragging && dragOrigin.current ? dragOrigin.current.lastWidth : clampedWidth;
  const sidebarStyle = {
    "--ai-sidebar-width": `${activeSidebarWidth}px`,
  } as CSSProperties;

  return (
    <aside
      ref={sidebarRef}
      className={`ai-sidebar${floating ? " is-floating" : ""}${dragging ? " is-resizing" : ""}`}
      style={sidebarStyle}
      data-floating={floating ? "true" : "false"}
      data-platform={isMac ? "macos" : platform}
      data-policy-preset={effectivePolicy.preset}
      aria-label={t("AI 助手侧栏", "AI Assistant sidebar")}
    >
      <div
        ref={sashRef}
        className="ai-sash"
        role="separator"
        aria-orientation="vertical"
        aria-label={t("调整 AI 侧栏宽度（双击恢复默认）", "Resize AI sidebar (double-click to reset)")}
        aria-valuemin={AI_SIDEBAR_MIN_WIDTH}
        aria-valuemax={AI_SIDEBAR_MAX_WIDTH}
        aria-valuenow={clampedWidth}
        title={t(`拖拽调整宽度，双击恢复 ${AI_SIDEBAR_DEFAULT_WIDTH}px`, `Drag to resize, double-click to reset to ${AI_SIDEBAR_DEFAULT_WIDTH}px`)}
        onPointerDown={handleSashPointerDown}
        onPointerMove={handleSashPointerMove}
        onPointerUp={finishSashDrag}
        onPointerCancel={finishSashDrag}
        onDoubleClick={resetWidth}
      />

      {isMac && <div className="ai-drag-rail" data-tauri-drag-region aria-hidden="true" />}

      <header className="ai-header" data-tauri-drag-region>
        <button
          ref={sessionTriggerRef}
          type="button"
          className="ai-session-pill"
          data-ai-popover-trigger="session"
          data-control-id="ai.session_switcher"
          aria-haspopup="dialog"
          aria-expanded={popover === "session"}
          title={activeSessionTitle}
          onClick={() => setPopover(popover === "session" ? null : "session")}
        >
          <span className="ai-session-pill-label">{activeSessionTitle}</span>
          <ChevronDown size={12} aria-hidden="true" />
        </button>

        <div className="ai-header-drag-spacer" data-tauri-drag-region aria-hidden="true" />

        <button
          type="button"
          className="ai-icon-btn"
          data-control-id="ai.new_session"
          aria-label={t("新建对话", "New conversation")}
          title={t("新建对话", "New conversation")}
          onClick={() => {
            void createSession().then(() => focusComposer());
          }}
        >
          <Plus size={14} />
        </button>

        <button
          ref={permTriggerRef}
          type="button"
          className={`ai-shield-pill is-${badge.tone}`}
          data-ai-popover-trigger="permission"
          data-control-id="ai.permission_shield"
          data-policy-tone={badge.tone}
          aria-haspopup="dialog"
          aria-expanded={popover === "permission"}
          title={t("设置 AI 权限与页码范围", "Configure AI permissions and page scope")}
          onClick={() => setPopover(popover === "permission" ? null : "permission")}
        >
          {shieldIcon}
          <span>{badge.label}</span>
        </button>

        <button
          type="button"
          className="ai-icon-btn"
          data-control-id="ai.close_sidebar"
          aria-label={t(`关闭 AI 助手 (${shortcutHint})`, `Close AI Assistant (${shortcutHint})`)}
          title={t(`关闭 AI 助手 (${shortcutHint})`, `Close AI Assistant (${shortcutHint})`)}
          onClick={() => setOpen(false, { restoreFocus: true })}
        >
          <X size={14} />
        </button>
      </header>

      {error && (
        <div className="ai-error-banner" role="alert">
          <span>{error}</span>
          <button type="button" className="ai-icon-btn" aria-label={t("关闭错误提示", "Dismiss error")} onClick={clearError}>
            <X size={12} />
          </button>
        </div>
      )}

      <AiMessageFeed
        sessionId={activeSession?.id ?? null}
        engines={engines}
        activeEngine={activeEngine}
        policy={effectivePolicy}
        isRunning={isRunning}
        onRunPrompt={(prompt, quickActionId) => handleSend(prompt, quickActionId)}
        onOpenCustomEngine={() => setPopover("customEngine")}
      />

      <AiComposer
        textareaRef={textareaRef}
        sessionId={activeSession?.id ?? null}
        engines={engines}
        engineId={activeEngineId}
        model={activeModelDraft}
        policy={effectivePolicy}
        isRunning={isRunning}
        onSend={(prompt, quickActionId) => handleSend(prompt, quickActionId)}
        onStop={() => void cancelRun(activeSession?.id)}
        onSelectEngine={nextEngineId => {
          if (activeSession?.id) {
            const timer = modelDebounceBySession.current.get(activeSession.id);
            if (timer !== undefined) {
              window.clearTimeout(timer);
              modelDebounceBySession.current.delete(activeSession.id);
            }
            pendingModelValueBySession.current.delete(activeSession.id);
            setModelDraftBySession(prev => ({ ...prev, [activeSession.id]: null }));
          }
          void updateActiveEngine(nextEngineId, null);
        }}
        onChangeModel={handleModelChange}
        onOpenCustomEngine={() => setPopover("customEngine")}
      />

      {popover === "session" && (
        <AiSessionPopover
          onClose={closePopover}
          onFocusComposer={focusComposer}
          restoreFocusTo={sessionTriggerRef.current}
        />
      )}

      {popover === "permission" && (
        <AiPermissionPopover
          policy={effectivePolicy}
          onChange={next => void updateActivePolicy(next)}
          onClose={closePopover}
          restoreFocusTo={permTriggerRef.current}
        />
      )}

      {popover === "customEngine" && (
        <AiCustomEngineDialog onDismiss={closePopover} />
      )}
    </aside>
  );
}
