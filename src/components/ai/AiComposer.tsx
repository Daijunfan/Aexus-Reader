import { useLayoutEffect, useMemo, useRef, type RefObject } from "react";
import { ArrowUp, BookOpen, Brain, FileText, Lock, Paperclip, Scissors, Square, Terminal, X } from "lucide-react";
import { draftKeyForSession, useAiAgentStore } from "../../store/useAiAgentStore";
import { useText } from "../../store/i18n";
import { AxSelect, type AxSelectOption } from "../common/AxSelect";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import { formatEngineVersion } from "./aiDisplayFormat";
import { isZeroBasedPageAllowed } from "./aiPageRange";
import { resolveQuickActions } from "./aiQuickActions";
import type { AiEngineInfo, AiPermissionPolicy } from "../../types/aiAgent";
import "./AiComposer.css";

const CUSTOM_ENGINE_OPTION = "__custom_engine__";

interface AiComposerProps {
  textareaRef: RefObject<HTMLTextAreaElement | null>;
  sessionId: string | null;
  engines: AiEngineInfo[];
  engineId: string;
  model: string | null;
  policy: AiPermissionPolicy;
  isRunning: boolean;
  onSend: (prompt: string, quickActionId?: string) => void;
  onStop: () => void;
  onSelectEngine: (engineId: string) => void;
  onChangeModel: (model: string | null) => void;
  onOpenCustomEngine: () => void;
}

function engineSwatch(status: AiEngineInfo["status"]): string {
  if (status === "ready") return "var(--status-success)";
  if (status === "broken") return "var(--status-warning)";
  return "var(--muted-text)";
}

export function AiComposer({
  textareaRef,
  sessionId,
  engines,
  engineId,
  model,
  policy,
  isRunning,
  onSend,
  onStop,
  onSelectEngine,
  onChangeModel,
  onOpenCustomEngine,
}: AiComposerProps) {
  const t = useText();
  const enginesLoading = useAiAgentStore(s => s.enginesLoading);
  const liveContext = useAiAgentStore(s => s.liveContext);
  const attachContext = useAiAgentStore(s => s.attachContext);
  const setAttachContext = useAiAgentStore(s => s.setAttachContext);
  const draftKey = draftKeyForSession(sessionId);
  const draftPrompt = useAiAgentStore(s => s.draftBySession[draftKey] ?? "");
  const setDraftPrompt = useAiAgentStore(s => s.setDraftPrompt);
  const clearPinnedSelection = useAiAgentStore(s => s.clearPinnedSelection);
  const noop = useRef(() => {});
  const ime = useDialogImeGuard(noop.current);

  useLayoutEffect(() => {
    const el = textareaRef.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${Math.min(Math.max(el.scrollHeight, 36), 144)}px`;
  }, [draftPrompt, textareaRef]);

  const pageAccess = isZeroBasedPageAllowed(
    policy,
    liveContext.pageIndex,
    liveContext.documentId,
    liveContext.pageCount,
  );
  const selectionMatchesDoc = !liveContext.selectionDocumentId
    || !liveContext.documentId
    || liveContext.selectionDocumentId === liveContext.documentId;
  const selectionAccess = selectionMatchesDoc
    ? isZeroBasedPageAllowed(
        policy,
        liveContext.selectionPageIndex ?? liveContext.pageIndex,
        liveContext.selectionDocumentId ?? liveContext.documentId,
        liveContext.pageCount,
      )
    : { allowed: false, reason: "other_document" as const, pageNumber: null };
  const currentOneBasedPage = liveContext.pageIndex != null ? liveContext.pageIndex + 1 : null;
  const quickActions = useMemo(() => resolveQuickActions(liveContext, policy), [liveContext, policy]);

  const engineOptions = useMemo<AxSelectOption[]>(() => {
    const list: AxSelectOption[] = engines.map(eng => {
      const formattedVer = formatEngineVersion(eng.version);
      const suffix = eng.status === "ready"
        ? (formattedVer ? ` · ${formattedVer}` : "")
        : eng.status === "broken"
          ? t(" · 异常", " · Broken")
          : t(" · 未安装", " · Missing");
      return {
        value: eng.id,
        label: `${eng.name}${suffix}`,
        swatch: engineSwatch(eng.status),
        group: eng.isCustom ? t("自定义 CLI", "Custom CLI") : t("本机 AI CLI", "Local AI CLIs"),
      };
    });
    list.push({
      value: CUSTOM_ENGINE_OPTION,
      label: t("配置自定义 CLI…", "Configure Custom CLI…"),
      group: t("更多", "More"),
    });
    return list;
  }, [engines, t]);

  const resolvedEngineId = engines.some(e => e.id === engineId)
    ? engineId
    : (engines.find(e => e.status === "ready")?.id ?? engines[0]?.id ?? "");
  const activeEngine = engines.find(e => e.id === resolvedEngineId);
  const canSend = !isRunning && draftPrompt.trim().length > 0;

  const submitCurrent = () => {
    if (!canSend) return;
    onSend(draftPrompt);
  };

  return (
    <div
      className="ai-composer-shell"
      onCompositionStartCapture={ime.onCompositionStart}
      onCompositionEndCapture={ime.onCompositionEnd}
    >
      <div className="ai-context-strip" role="region" aria-label={t("当前实时上下文", "Live workspace context")}>
        <button
          type="button"
          className={`ai-ctx-pill ai-ctx-toggle${attachContext ? " is-active" : ""}`}
          aria-pressed={attachContext}
          title={attachContext ? t("点击暂停附带当前上下文", "Click to detach live context") : t("点击附带当前上下文", "Click to attach live context")}
          onClick={() => setAttachContext(!attachContext)}
        >
          <Paperclip size={11} aria-hidden="true" />
          <span>{attachContext ? t("已关联上下文", "Context on") : t("未附带上下文", "Context off")}</span>
        </button>

        {attachContext && liveContext.documentTitle && (
          <span className="ai-ctx-pill" title={liveContext.documentTitle}>
            <FileText size={11} aria-hidden="true" />
            <span className="ai-ctx-ellipsis">{liveContext.documentTitle}</span>
            {currentOneBasedPage !== null && (
              <span className="ai-ctx-page">
                P.{currentOneBasedPage}{liveContext.pageCount ? `/${liveContext.pageCount}` : ""}
              </span>
            )}
          </span>
        )}

        {attachContext && liveContext.documentId && !pageAccess.allowed && (
          <span
            className="ai-ctx-pill is-blocked"
            data-ai-page-blocked="true"
            role="status"
            title={t("该页处于权限屏蔽范围，不会将页面正文发送给 AI", "This page is restricted by policy and will not be sent to AI")}
          >
            <Lock size={11} aria-hidden="true" />
            <span>
              {pageAccess.reason === "read_disabled"
                ? t("已禁止读取 · 不发送正文", "Read disabled · withheld")
                : pageAccess.reason === "other_document"
                  ? t("当前文档不在允许范围 · 不发送正文", "Document outside allowed scope · withheld")
                  : pageAccess.reason === "invalid_range"
                    ? t("页码范围无效 · 暂不发送正文", "Invalid page scope · withheld")
                    : t(
                        `P.${pageAccess.pageNumber ?? currentOneBasedPage ?? 1} 已屏蔽 · 不发送给 AI`,
                        `P.${pageAccess.pageNumber ?? currentOneBasedPage ?? 1} blocked · withheld`,
                      )}
            </span>
          </span>
        )}

        {attachContext && liveContext.selectionText && pageAccess.allowed && selectionAccess.allowed && (
          <span className="ai-ctx-pill is-selection" data-ai-selection-pill="true" title={liveContext.selectionText}>
            <Scissors size={11} aria-hidden="true" />
            <span className="ai-ctx-ellipsis">
              {t(
                `选区 “${liveContext.selectionText.slice(0, 18)}${liveContext.selectionText.length > 18 ? "…" : ""}”`,
                `Selection "${liveContext.selectionText.slice(0, 18)}${liveContext.selectionText.length > 18 ? "…" : ""}"`,
              )}
            </span>
            <button
              type="button"
              className="ai-ctx-remove"
              aria-label={t("移除选中文本", "Clear pinned selection")}
              onClick={clearPinnedSelection}
            >
              <X size={10} />
            </button>
          </span>
        )}

        {attachContext && liveContext.studySetTitle && (
          <span className="ai-ctx-pill" title={liveContext.studySetTitle}>
            <BookOpen size={11} aria-hidden="true" />
            <span className="ai-ctx-ellipsis">{liveContext.studySetTitle}</span>
          </span>
        )}

        {attachContext && (liveContext.selectedNodeTitles?.length ?? 0) > 0 && (
          <span
            className="ai-ctx-pill"
            title={liveContext.selectedNodeTitles?.join(", ")}
          >
            <Brain size={11} aria-hidden="true" />
            <span className="ai-ctx-ellipsis">
              {liveContext.selectedNodeTitles!.length === 1
                ? liveContext.selectedNodeTitles![0]
                : t(`已选 ${liveContext.selectedNodeTitles!.length} 个节点`, `${liveContext.selectedNodeTitles!.length} nodes`)}
            </span>
          </span>
        )}
      </div>

      {quickActions.length > 0 && (
        <div className="ai-quick-row" role="toolbar" aria-label={t("快捷指令", "Quick actions")}>
          {quickActions.map(action => (
            <button
              key={action.id}
              type="button"
              data-ai-quick-action={action.id}
              className="ai-quick-chip"
              disabled={!action.enabled || isRunning}
              title={action.enabled ? t(action.promptZh, action.promptEn) : t(action.disabledReasonZh ?? "", action.disabledReasonEn ?? "")}
              onClick={() => onSend(t(action.promptZh, action.promptEn), action.id)}
            >
              {t(action.labelZh, action.labelEn)}
            </button>
          ))}
        </div>
      )}

      <div className="ai-composer-box">
        <textarea
          ref={textareaRef}
          className="ai-composer-input"
          data-control-id="ai.composer_input"
          rows={1}
          aria-label={t("向 AI 助手提问或下达操作指令", "Ask AI assistant or issue an action")}
          placeholder={t("向 AI 提问，或输入指令（如：把本章导成脑图）…", "Ask AI or give a command (e.g. turn this chapter into a mind map)…")}
          value={draftPrompt}
          onChange={e => setDraftPrompt(e.target.value, sessionId)}
          onKeyDown={e => {
            if (ime.isImeActive(e)) return;
            if (e.key === "Enter" && !e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey) {
              e.preventDefault();
              submitCurrent();
            }
          }}
        />

        <div className="ai-composer-footer">
          <div className="ai-composer-engine-group">
            <AxSelect
              size="sm"
              className="ai-engine-select"
              data-control-id="ai.engine_select"
              aria-label={t("选择 AI CLI 引擎", "Select AI CLI engine")}
              placeholder={enginesLoading || engines.length === 0 ? t("检测引擎中…", "Detecting CLIs…") : t("选择引擎", "Select CLI")}
              value={resolvedEngineId}
              options={engineOptions}
              onChange={next => {
                if (next === CUSTOM_ENGINE_OPTION) {
                  onOpenCustomEngine();
                  return;
                }
                onSelectEngine(next);
              }}
            />
            <button
              type="button"
              className="ai-custom-cli-btn"
              data-control-id="ai.manage_custom_cli"
              aria-label={t("管理自定义 CLI", "Manage custom CLIs")}
              title={t("管理自定义 CLI", "Manage custom CLIs")}
              onClick={onOpenCustomEngine}
            >
              <Terminal size={12} aria-hidden="true" />
            </button>
            <input
              type="text"
              className="ai-model-input"
              data-control-id="ai.model_input"
              aria-label={t("指定模型（可选）", "Model override (optional)")}
              placeholder={activeEngine?.defaultModels[0] ? t(`模型 (${activeEngine.defaultModels[0]})`, `Model (${activeEngine.defaultModels[0]})`) : t("默认模型", "Default model")}
              value={model ?? ""}
              onChange={e => onChangeModel(e.target.value.trim() ? e.target.value : null)}
            />
          </div>

          {isRunning ? (
            <button
              type="button"
              className="ai-send-btn is-stop"
              data-control-id="ai.stop_run"
              aria-label={t("停止生成", "Stop generation")}
              title={t("停止生成", "Stop generation")}
              onClick={onStop}
            >
              <Square size={12} fill="currentColor" />
            </button>
          ) : (
            <button
              type="button"
              className="ai-send-btn"
              data-control-id="ai.send_message"
              disabled={!canSend}
              aria-label={t("发送 (Enter)", "Send (Enter)")}
              title={t("发送 (Enter)", "Send (Enter)")}
              onClick={submitCurrent}
            >
              <ArrowUp size={14} strokeWidth={2.3} />
            </button>
          )}
        </div>
      </div>
    </div>
  );
}
