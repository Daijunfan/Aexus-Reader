import { useEffect, useMemo, useRef, useState } from "react";
import { Check, MessageSquare, Pencil, Plus, Trash2, X } from "lucide-react";
import { confirmAction } from "../../api/confirmAction";
import { useAiAgentStore } from "../../store/useAiAgentStore";
import { useText } from "../../store/i18n";
import { hasOpenFloatingOverlay, isInsideFloatingOverlay } from "../common/AxSelect";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import { formatSessionTimestamp, formatSessionTitle } from "./aiDisplayFormat";
import type { AiSession } from "../../types/aiAgent";

interface AiSessionPopoverProps {
  onClose: () => void;
  onFocusComposer?: () => void;
  restoreFocusTo?: HTMLElement | null;
}

export function AiSessionPopover({ onClose, onFocusComposer, restoreFocusTo }: AiSessionPopoverProps) {
  const t = useText();
  const sessions = useAiAgentStore(s => s.sessions);
  const engines = useAiAgentStore(s => s.engines);
  const messagesBySession = useAiAgentStore(s => s.messagesBySession);
  const activeSessionId = useAiAgentStore(s => s.activeSessionId);
  const runningSessionIds = useAiAgentStore(s => s.runningSessionIds);
  const liveContext = useAiAgentStore(s => s.liveContext);
  const selectSession = useAiAgentStore(s => s.selectSession);
  const createSession = useAiAgentStore(s => s.createSession);
  const updateSession = useAiAgentStore(s => s.updateSession);
  const deleteSession = useAiAgentStore(s => s.deleteSession);

  const [editingId, setEditingId] = useState<string | null>(null);
  const [draftTitle, setDraftTitle] = useState("");
  const panelRef = useRef<HTMLDivElement>(null);
  const onCloseRef = useRef(onClose);
  onCloseRef.current = onClose;
  const restoreRef = useRef(restoreFocusTo);
  restoreRef.current = restoreFocusTo;
  const editingIdRef = useRef(editingId);
  editingIdRef.current = editingId;

  const closeWithRestore = () => {
    onCloseRef.current();
    if (restoreRef.current?.isConnected) restoreRef.current.focus({ preventScroll: true });
  };
  const ime = useDialogImeGuard(closeWithRestore);
  const imeRef = useRef(ime);
  imeRef.current = ime;

  useEffect(() => {
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target instanceof Element ? event.target : null;
      if (!target) return;
      if (panelRef.current?.contains(target)) return;
      if (target.closest("[data-ai-popover-trigger='session']")) return;
      if (isInsideFloatingOverlay(target)) return;
      onCloseRef.current();
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== "Escape" || event.defaultPrevented || imeRef.current.isImeActive(event)) return;
      if (hasOpenFloatingOverlay() || isInsideFloatingOverlay(event.target) || document.querySelector("dialog[open]")) return;
      event.preventDefault();
      event.stopPropagation();
      if (editingIdRef.current) {
        setEditingId(null);
      } else {
        closeWithRestore();
      }
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown, true);
    return () => {
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("keydown", onKeyDown, true);
    };
  }, []);

  const engineNameById = useMemo(
    () => new Map(engines.map(e => [e.id, e.name] as const)),
    [engines],
  );

  const { contextSessions, globalSessions, otherSessions } = useMemo(() => {
    const docId = liveContext.documentId;
    const studyId = liveContext.studySetId;
    const hasScopedWorkspace = Boolean(studyId || docId);
    const matchesContext = (s: AiSession) =>
      (studyId && s.scopeKind === "study" && s.scopeId === studyId)
      || (docId && s.scopeKind === "document" && s.scopeId === docId);

    const ctx: AiSession[] = [];
    const global: AiSession[] = [];
    const rest: AiSession[] = [];
    for (const s of sessions) {
      if (matchesContext(s)) {
        ctx.push(s);
      } else if (s.scopeKind === "global") {
        if (!hasScopedWorkspace) ctx.push(s);
        else global.push(s);
      } else {
        rest.push(s);
      }
    }
    return { contextSessions: ctx, globalSessions: global, otherSessions: rest };
  }, [sessions, liveContext.documentId, liveContext.studySetId]);

  const commitRename = async (session: AiSession) => {
    const trimmed = draftTitle.trim();
    setEditingId(null);
    if (!trimmed || trimmed === session.title || trimmed === formatSessionTitle(session.title, t)) return;
    await updateSession(session.id, { title: trimmed });
  };

  const handleDelete = async (session: AiSession) => {
    const displayTitle = formatSessionTitle(session.title, t);
    const ok = await confirmAction({
      title: t("删除对话", "Delete conversation"),
      message: t(`确定要删除「${displayTitle}」及其全部消息记录吗？此操作无法撤销。`, `Delete "${displayTitle}" and all its messages? This cannot be undone.`),
      okLabel: t("删除", "Delete"),
      cancelLabel: t("取消", "Cancel"),
      kind: "warning",
    });
    if (!ok) return;
    await deleteSession(session.id);
  };

  const handleSelectSession = (sessionId: string) => {
    void selectSession(sessionId).then(() => {
      onFocusComposer?.();
    });
  };

  const handleCreateSession = () => {
    void createSession().then(() => {
      onFocusComposer?.();
    });
  };

  const renderRow = (session: AiSession) => {
    const isActive = session.id === activeSessionId;
    const isRunning = Boolean(runningSessionIds[session.id]);
    const isEditing = editingId === session.id;
    const engineLabel = engineNameById.get(session.engineId) ?? session.engineId;
    const timestamp = formatSessionTimestamp(session.updatedAt || session.createdAt, t);
    const loadedMessages = messagesBySession[session.id];
    const metaItems = [
      engineLabel,
      ...(timestamp ? [timestamp] : []),
      ...(loadedMessages !== undefined ? [t(`${loadedMessages.length} 条消息`, `${loadedMessages.length} msgs`)] : []),
    ];

    if (isEditing) {
      return (
        <div key={session.id} className="ai-session-row is-editing">
          <input
            type="text"
            autoFocus
            className="ai-session-rename-input"
            aria-label={t("重命名对话", "Rename conversation")}
            value={draftTitle}
            onChange={e => setDraftTitle(e.target.value)}
            onKeyDown={e => {
              if (ime.isImeActive(e)) return;
              if (e.key === "Enter") {
                e.preventDefault();
                void commitRename(session);
              } else if (e.key === "Escape") {
                e.preventDefault();
                e.stopPropagation();
                setEditingId(null);
              }
            }}
          />
          <button
            type="button"
            className="ai-icon-btn"
            aria-label={t("保存标题", "Save title")}
            onClick={() => void commitRename(session)}
          >
            <Check size={13} />
          </button>
          <button
            type="button"
            className="ai-icon-btn"
            aria-label={t("取消重命名", "Cancel rename")}
            onClick={() => setEditingId(null)}
          >
            <X size={13} />
          </button>
        </div>
      );
    }

    const displayTitle = formatSessionTitle(session.title, t);
    return (
      <div key={session.id} className={`ai-session-row${isActive ? " is-active" : ""}`}>
        <button
          type="button"
          className="ai-session-select-btn"
          aria-current={isActive ? "true" : undefined}
          onClick={() => handleSelectSession(session.id)}
        >
          <MessageSquare size={13} className="ai-session-icon" aria-hidden="true" />
          <span className="ai-session-text">
            <span className="ai-session-title">{displayTitle}</span>
            <span className="ai-session-meta">{metaItems.join(" · ")}</span>
          </span>
          {isRunning && <span className="ai-session-running-dot" aria-label={t("运行中", "Running")} />}
        </button>
        <div className="ai-session-row-actions">
          <button
            type="button"
            className="ai-icon-btn"
            title={t("重命名", "Rename")}
            aria-label={t("重命名", "Rename")}
            onClick={() => {
              setEditingId(session.id);
              setDraftTitle(displayTitle);
            }}
          >
            <Pencil size={12} />
          </button>
          <button
            type="button"
            className="ai-icon-btn is-danger"
            title={t("删除", "Delete")}
            aria-label={t("删除", "Delete")}
            onClick={() => void handleDelete(session)}
          >
            <Trash2 size={12} />
          </button>
        </div>
      </div>
    );
  };

  return (
    <div
      ref={panelRef}
      className="ai-popover ai-session-popover"
      role="dialog"
      aria-modal="false"
      aria-label={t("切换 AI 对话", "Switch AI conversation")}
      onCompositionStartCapture={ime.onCompositionStart}
      onCompositionEndCapture={ime.onCompositionEnd}
    >
      <div className="ai-popover-head">
        <strong>{t("对话列表", "Conversations")}</strong>
        <button
          type="button"
          className="ai-popover-new-btn"
          onClick={handleCreateSession}
        >
          <Plus size={13} />
          <span>{t("新对话", "New chat")}</span>
        </button>
      </div>
      <div className="ai-session-list">
        {contextSessions.length > 0 && (
          <div className="ai-session-group" data-ai-session-group="context">
            <div className="ai-session-group-label">{t("当前上下文", "Current context")}</div>
            {contextSessions.map(renderRow)}
          </div>
        )}
        {globalSessions.length > 0 && (
          <div className="ai-session-group" data-ai-session-group="global">
            <div className="ai-session-group-label">{t("全局会话", "Global conversations")}</div>
            {globalSessions.map(renderRow)}
          </div>
        )}
        {otherSessions.length > 0 && (
          <div className="ai-session-group" data-ai-session-group="other">
            <div className="ai-session-group-label">
              {contextSessions.length > 0 || globalSessions.length > 0
                ? t("其他会话", "Other conversations")
                : t("会话记录", "Conversations")}
            </div>
            {otherSessions.map(renderRow)}
          </div>
        )}
        {contextSessions.length === 0 && globalSessions.length === 0 && otherSessions.length === 0 && (
          <div className="ai-session-empty">{t("暂无历史会话", "No conversations yet")}</div>
        )}
      </div>
    </div>
  );
}
