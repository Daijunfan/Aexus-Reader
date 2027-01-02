import { useEffect, useMemo, useRef, useState } from "react";
import { Check, MessageSquare, Pencil, Plus, Trash2, X } from "lucide-react";
import { confirmAction } from "../../api/confirmAction";
import { useAiAgentStore } from "../../store/useAiAgentStore";
import { useText } from "../../store/i18n";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import type { AiSession } from "../../types/aiAgent";

const OUTSIDE_EXCLUDE = '.ax-select-menu, [role="listbox"], .ax-ctx-menu, [role="menu"], .ax-confirm-scrim, dialog[open], [role="alertdialog"]';

interface AiSessionPopoverProps {
  onClose: () => void;
  restoreFocusTo?: HTMLElement | null;
}

export function AiSessionPopover({ onClose, restoreFocusTo }: AiSessionPopoverProps) {
  const t = useText();
  const sessions = useAiAgentStore(s => s.sessions);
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
      if (target.closest(OUTSIDE_EXCLUDE)) return;
      onCloseRef.current();
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== "Escape" || event.defaultPrevented || imeRef.current.isImeActive(event)) return;
      const target = event.target instanceof Element ? event.target : null;
      if (target?.closest(OUTSIDE_EXCLUDE)) return;
      if (document.querySelector('dialog[open], [role="alertdialog"]')) return;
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

  const { contextSessions, otherSessions } = useMemo(() => {
    const docId = liveContext.documentId;
    const studyId = liveContext.studySetId;
    const matchesContext = (s: AiSession) =>
      (studyId && s.scopeKind === "study" && s.scopeId === studyId)
      || (docId && s.scopeKind === "document" && s.scopeId === docId);

    const ctx: AiSession[] = [];
    const rest: AiSession[] = [];
    for (const s of sessions) {
      if (matchesContext(s)) ctx.push(s);
      else rest.push(s);
    }
    return { contextSessions: ctx, otherSessions: rest };
  }, [sessions, liveContext.documentId, liveContext.studySetId]);

  const commitRename = async (session: AiSession) => {
    const trimmed = draftTitle.trim();
    setEditingId(null);
    if (!trimmed || trimmed === session.title) return;
    await updateSession(session.id, { title: trimmed });
  };

  const handleDelete = async (session: AiSession) => {
    const ok = await confirmAction({
      title: t("删除对话", "Delete conversation"),
      message: t(`确定要删除「${session.title}」及其全部消息记录吗？此操作无法撤销。`, `Delete "${session.title}" and all its messages? This cannot be undone.`),
      okLabel: t("删除", "Delete"),
      cancelLabel: t("取消", "Cancel"),
      kind: "warning",
    });
    if (!ok) return;
    await deleteSession(session.id);
  };

  const renderRow = (session: AiSession) => {
    const isActive = session.id === activeSessionId;
    const isRunning = Boolean(runningSessionIds[session.id]);
    const isEditing = editingId === session.id;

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

    return (
      <div key={session.id} className={`ai-session-row${isActive ? " is-active" : ""}`}>
        <button
          type="button"
          className="ai-session-select-btn"
          aria-current={isActive ? "true" : undefined}
          onClick={() => void selectSession(session.id)}
        >
          <MessageSquare size={13} className="ai-session-icon" aria-hidden="true" />
          <span className="ai-session-title">{session.title}</span>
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
              setDraftTitle(session.title);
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
          onClick={() => void createSession()}
        >
          <Plus size={13} />
          <span>{t("新对话", "New chat")}</span>
        </button>
      </div>
      <div className="ai-session-list">
        {contextSessions.length > 0 && (
          <div className="ai-session-group">
            <div className="ai-session-group-label">{t("当前上下文", "Current context")}</div>
            {contextSessions.map(renderRow)}
          </div>
        )}
        <div className="ai-session-group">
          <div className="ai-session-group-label">
            {contextSessions.length > 0 ? t("全部会话", "All conversations") : t("会话记录", "Conversations")}
          </div>
          {otherSessions.length > 0
            ? otherSessions.map(renderRow)
            : contextSessions.length === 0 && (
                <div className="ai-session-empty">{t("暂无历史会话", "No conversations yet")}</div>
              )}
        </div>
      </div>
    </div>
  );
}
