import { useEffect, useLayoutEffect, useMemo, useRef, useState, type RefObject } from "react";
import {
  AlertTriangle,
  ArrowUp,
  BookOpen,
  Brain,
  ChevronDown,
  FileText,
  Folder,
  Layers,
  Lock,
  Paperclip,
  RefreshCw,
  Scissors,
  Square,
  Tag,
  Terminal,
  Trash2,
  X,
} from "lucide-react";
import { draftKeyForSession, useAiAgentStore } from "../../store/useAiAgentStore";
import { AiEngineGlyph } from "./AexusAgentIcon";
import { useText } from "../../store/i18n";
import { AxSelect, type AxSelectOption } from "../common/AxSelect";
import { splitClozes, type ClozePart } from "../common/clozeText";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import { formatEngineVersion, formatLibrarySectionLabel } from "./aiDisplayFormat";
import { isZeroBasedPageAllowed } from "./aiPageRange";
import { getComposerPlaceholder, resolveQuickActions } from "./aiQuickActions";
import type { AiActiveReviewCard, AiEngineInfo, AiPermissionPolicy } from "../../types/aiAgent";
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

function maskParts(parts: readonly ClozePart[]): string {
  return parts
    .map(part => (part.group === undefined ? part.text : part.hint ? `[${part.hint}]` : "[…]"))
    .join("")
    .trim();
}

function normCardHeading(text: string): string {
  return text
    .trim()
    .replace(/\s*\(\d+\/\d+\)\s*$/u, "")
    .replace(/(?:(?:\.\.\.|…)\s*)+$/u, "")
    .replace(/\s+/gu, " ")
    .toLocaleLowerCase();
}

function isAsciiAlnum(ch: string | undefined): boolean {
  if (!ch) return false;
  const code = ch.charCodeAt(0);
  return (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

function countTokenMatches(haystack: string, needle: string): number {
  if (!needle) return 0;
  const boundStart = isAsciiAlnum(needle[0]);
  const boundEnd = isAsciiAlnum(needle[needle.length - 1]);
  let count = 0;
  let pos = 0;
  while (pos <= haystack.length - needle.length) {
    const idx = haystack.indexOf(needle, pos);
    if (idx < 0) break;
    if ((!boundStart || !isAsciiAlnum(haystack[idx - 1])) && (!boundEnd || !isAsciiAlnum(haystack[idx + needle.length]))) {
      count += 1;
    }
    pos = idx + needle.length;
  }
  return count;
}

function safeActiveCardLabel(card: AiActiveReviewCard | null | undefined): string {
  if (!card) return "";
  if (card.flipped) return card.frontTitle?.trim() || card.frontPrompt?.trim() || "";
  const titleParts = splitClozes(card.frontTitle ?? "");
  const titleHasMarkup = titleParts.some(p => p.group !== undefined);
  const candidate = titleHasMarkup ? maskParts(titleParts) : (card.frontTitle ?? "").trim();
  const clozeSources = [card.clozeMarkup ?? "", card.frontPrompt ?? ""]
    .filter(Boolean)
    .map(src => splitClozes(src))
    .filter(parts => parts.some(p => p.group !== undefined));
  const placeholderOnly = (s: string) => !s.replace(/\[\.\.\.\]|\[…\]|\s+/g, "");
  if (clozeSources.length === 0) {
    if (candidate && !(titleHasMarkup && placeholderOnly(candidate))) return candidate;
    const promptParts = splitClozes(card.frontPrompt ?? "");
    const maskedPrompt = maskParts(promptParts);
    return placeholderOnly(maskedPrompt) ? "" : maskedPrompt;
  }
  const primaryMasked = maskParts(clozeSources[0]).split(/\r?\n/).map(l => l.trim()).find(Boolean) ?? "";
  const summary = !primaryMasked || placeholderOnly(primaryMasked)
    ? ""
    : primaryMasked.length > 60
      ? `${primaryMasked.slice(0, 60).trimEnd()}…`
      : primaryMasked;
  if (!candidate || (titleHasMarkup && placeholderOnly(candidate))) return summary;
  const candidateLower = candidate.toLocaleLowerCase();
  const normCandidate = normCardHeading(candidate);
  for (const parts of clozeSources) {
    const revealed = parts.map(p => p.text).join("").trim();
    const masked = maskParts(parts);
    const normRevealed = normCardHeading(revealed);
    const normMasked = normCardHeading(masked);
    if (normCandidate && normRevealed && (normCandidate === normRevealed || (normRevealed.startsWith(normCandidate) && !normMasked.startsWith(normCandidate)))) {
      return summary;
    }
    const maskedLower = masked.toLocaleLowerCase();
    if (parts.some(p => p.group !== undefined && p.text.trim() && countTokenMatches(candidateLower, p.text.trim().toLocaleLowerCase()) > countTokenMatches(maskedLower, p.text.trim().toLocaleLowerCase()))) {
      return summary;
    }
  }
  return candidate;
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
  const refreshEngines = useAiAgentStore(s => s.refreshEngines);
  const noop = useRef(() => {});
  const ime = useDialogImeGuard(noop.current);

  const [modelMenuOpen, setModelMenuOpen] = useState(false);
  const [activeModelIndex, setActiveModelIndex] = useState(0);
  const modelComboRef = useRef<HTMLDivElement>(null);
  const modelPickerBtnRef = useRef<HTMLButtonElement>(null);
  const modelOptionRefs = useRef<Array<HTMLButtonElement | null>>([]);
  const activeModelIndexRef = useRef(activeModelIndex);
  activeModelIndexRef.current = activeModelIndex;

  useLayoutEffect(() => {
    const el = textareaRef.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${Math.min(Math.max(el.scrollHeight, 36), 144)}px`;
  }, [draftPrompt, textareaRef]);

  const resolvedEngineId = engines.some(e => e.id === engineId)
    ? engineId
    : (engines.find(e => e.status === "ready")?.id ?? engines[0]?.id ?? "");
  const activeEngine = engines.find(e => e.id === resolvedEngineId);
  const engineUnhealthy = Boolean(activeEngine && activeEngine.status !== "ready");
  const defaultModels = useMemo(() => activeEngine?.defaultModels ?? [], [activeEngine]);
  const modelMenuOptions = useMemo(
    () => [
      { value: null as string | null, label: t("默认模型", "Default model") },
      ...defaultModels.map(preset => ({ value: preset as string | null, label: preset })),
    ],
    [defaultModels, t],
  );
  const modelMenuOptionsRef = useRef(modelMenuOptions);
  modelMenuOptionsRef.current = modelMenuOptions;
  const onChangeModelRef = useRef(onChangeModel);
  onChangeModelRef.current = onChangeModel;
  const imeRef = useRef(ime);
  imeRef.current = ime;

  const closeModelMenu = (restoreFocus: boolean) => {
    setModelMenuOpen(false);
    if (restoreFocus && modelPickerBtnRef.current?.isConnected) {
      modelPickerBtnRef.current.focus({ preventScroll: true });
    }
  };

  const openModelMenu = (initialIndex?: number) => {
    const selectedIdx = model ? modelMenuOptions.findIndex(opt => opt.value === model) : 0;
    const targetIdx = initialIndex !== undefined
      ? Math.max(0, Math.min(modelMenuOptions.length - 1, initialIndex))
      : (selectedIdx >= 0 ? selectedIdx : 0);
    setActiveModelIndex(targetIdx);
    setModelMenuOpen(true);
  };

  useEffect(() => {
    if (!modelMenuOpen) return;
    const btn = modelOptionRefs.current[activeModelIndex];
    if (btn && document.activeElement !== btn) {
      btn.focus({ preventScroll: true });
    }
  }, [modelMenuOpen, activeModelIndex]);

  useEffect(() => {
    if (!modelMenuOpen) return;
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target instanceof Element ? event.target : null;
      if (target && modelComboRef.current?.contains(target)) return;
      setModelMenuOpen(false);
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.isComposing || event.keyCode === 229 || imeRef.current.isImeActive(event)) return;
      const options = modelMenuOptionsRef.current;
      if (options.length === 0) return;
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        closeModelMenu(true);
        return;
      }
      if (event.key === "ArrowDown") {
        event.preventDefault();
        event.stopPropagation();
        setActiveModelIndex(idx => (idx + 1) % options.length);
        return;
      }
      if (event.key === "ArrowUp") {
        event.preventDefault();
        event.stopPropagation();
        setActiveModelIndex(idx => (idx - 1 + options.length) % options.length);
        return;
      }
      if (event.key === "Home") {
        event.preventDefault();
        event.stopPropagation();
        setActiveModelIndex(0);
        return;
      }
      if (event.key === "End") {
        event.preventDefault();
        event.stopPropagation();
        setActiveModelIndex(options.length - 1);
        return;
      }
      if (event.key === "Enter") {
        event.preventDefault();
        event.stopPropagation();
        const chosen = options[activeModelIndexRef.current];
        if (chosen) onChangeModelRef.current(chosen.value);
        closeModelMenu(true);
        return;
      }
      if (event.key === "Tab") {
        setModelMenuOpen(false);
      }
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown, true);
    return () => {
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("keydown", onKeyDown, true);
    };
  }, [modelMenuOpen]);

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

  const canSend = !isRunning && !engineUnhealthy && draftPrompt.trim().length > 0;
  const placeholder = getComposerPlaceholder(liveContext, t);

  const submitCurrent = () => {
    if (!canSend) return;
    onSend(draftPrompt);
  };

  const activeCardLabel = safeActiveCardLabel(liveContext.activeCard);
  const reviewDeckLabel = liveContext.reviewDeckName || (liveContext.workspace === "review" ? liveContext.studySetTitle : null);
  const selectedLibraryItems = liveContext.selectedItems ?? [];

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

        {attachContext && liveContext.workspace === "library" && (
          <span
            className="ai-ctx-pill"
            data-ai-library-section={liveContext.librarySection ?? "documents"}
            title={formatLibrarySectionLabel(liveContext.librarySection, t)}
          >
            {liveContext.librarySection === "trash"
              ? <Trash2 size={11} aria-hidden="true" />
              : <Layers size={11} aria-hidden="true" />}
            <span className="ai-ctx-ellipsis">
              {t("文库", "Library")} · {formatLibrarySectionLabel(liveContext.librarySection, t)}
            </span>
          </span>
        )}

        {attachContext && liveContext.workspace === "library" && liveContext.folderName && (
          <span className="ai-ctx-pill" data-ai-library-folder="true" title={liveContext.folderName}>
            <Folder size={11} aria-hidden="true" />
            <span className="ai-ctx-ellipsis">{liveContext.folderName}</span>
          </span>
        )}

        {attachContext && liveContext.workspace === "library" && liveContext.activeTag && (
          <span className="ai-ctx-pill" data-ai-library-tag="true" title={`#${liveContext.activeTag}`}>
            <Tag size={11} aria-hidden="true" />
            <span className="ai-ctx-ellipsis">#{liveContext.activeTag}</span>
          </span>
        )}

        {attachContext && liveContext.workspace === "library" && selectedLibraryItems.length > 0 && (
          <span
            className="ai-ctx-pill"
            data-ai-library-selection="true"
            title={selectedLibraryItems.map(item => item.title).join(", ")}
          >
            <span className="ai-ctx-ellipsis">
              {selectedLibraryItems.length === 1
                ? selectedLibraryItems[0].title
                : t(`已选 ${selectedLibraryItems.length} 项`, `${selectedLibraryItems.length} selected`)}
            </span>
          </span>
        )}

        {attachContext && liveContext.workspace === "review" && reviewDeckLabel && (
          <span className="ai-ctx-pill" data-ai-review-deck="true" title={reviewDeckLabel}>
            <BookOpen size={11} aria-hidden="true" />
            <span className="ai-ctx-ellipsis">{reviewDeckLabel}</span>
          </span>
        )}

        {attachContext && liveContext.workspace === "review" && liveContext.activeCard && (
          <span className="ai-ctx-pill is-selection" data-ai-review-card="true" title={activeCardLabel}>
            <Layers size={11} aria-hidden="true" />
            <span className="ai-ctx-ellipsis">
              {activeCardLabel
                ? t(`卡片：${activeCardLabel}`, `Card: ${activeCardLabel}`)
                : t("当前复习卡", "Active card")}
            </span>
          </span>
        )}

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
            <span className="ai-ctx-ellipsis">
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

        {attachContext && liveContext.workspace !== "review" && liveContext.studySetTitle && (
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

      {engineUnhealthy && activeEngine && (
        <div className="ai-engine-inline-warn" role="status" data-ai-engine-unhealthy={activeEngine.status}>
          <AlertTriangle size={13} aria-hidden="true" />
          <div className="ai-engine-inline-text">
            <strong>
              {activeEngine.status === "missing"
                ? t(`${activeEngine.name} 未安装`, `${activeEngine.name} is not installed`)
                : t(`${activeEngine.name} 状态异常`, `${activeEngine.name} is unhealthy`)}
            </strong>
            <span>
              {activeEngine.healthError || (activeEngine.status === "missing"
                ? t("未在 PATH 中找到可执行文件，请安装或切换其他可用 CLI。", "Executable not found in PATH. Install it or switch to another CLI.")
                : t("CLI 健康检查失败，请排查后重新检测。", "CLI health check failed. Re-scan after fixing."))}
            </span>
          </div>
          <button
            type="button"
            className="ai-engine-rescan-btn"
            data-control-id="ai.rescan_clis"
            disabled={enginesLoading}
            onClick={() => void refreshEngines(true)}
          >
            <RefreshCw size={11} className={enginesLoading ? "ax-spin" : undefined} aria-hidden="true" />
            <span>{t("重新检测本机 CLI", "Re-scan CLIs")}</span>
          </button>
        </div>
      )}

      {quickActions.length > 0 && (
        <div className="ai-quick-row" role="toolbar" aria-label={t("快捷指令", "Quick actions")}>
          {quickActions.map(action => (
            <button
              key={action.id}
              type="button"
              data-ai-quick-action={action.id}
              className="ai-quick-chip"
              disabled={!action.enabled || isRunning || engineUnhealthy}
              title={
                engineUnhealthy
                  ? t("当前引擎不可用，请切换或重新检测 CLI", "Selected engine is unavailable")
                  : action.enabled
                    ? t(action.promptZh, action.promptEn)
                    : t(action.disabledReasonZh ?? "", action.disabledReasonEn ?? "")
              }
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
          placeholder={placeholder}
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
            <span className="ai-composer-engine-mark" aria-hidden="true">
              <AiEngineGlyph engineId={resolvedEngineId} engineKind={activeEngine?.kind} size={13} />
            </span>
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
                setModelMenuOpen(false);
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
            <div ref={modelComboRef} className="ai-model-combo">
              <input
                type="text"
                className="ai-model-input"
                data-control-id="ai.model_input"
                aria-label={t("指定模型（可选）", "Model override (optional)")}
                placeholder={defaultModels[0] ? t(`模型 (${defaultModels[0]})`, `Model (${defaultModels[0]})`) : t("默认模型", "Default model")}
                value={model ?? ""}
                onChange={e => onChangeModel(e.target.value.trim() ? e.target.value : null)}
              />
              {defaultModels.length > 0 && (
                <>
                  <button
                    ref={modelPickerBtnRef}
                    type="button"
                    className="ai-model-picker-btn"
                    data-control-id="ai.model_presets"
                    aria-haspopup="listbox"
                    aria-expanded={modelMenuOpen}
                    aria-label={t("选择推荐模型", "Choose preset model")}
                    title={t("选择推荐模型", "Choose preset model")}
                    onClick={() => {
                      if (modelMenuOpen) closeModelMenu(true);
                      else openModelMenu();
                    }}
                    onKeyDown={e => {
                      if (e.nativeEvent.isComposing || e.keyCode === 229 || ime.isImeActive(e)) return;
                      if (!modelMenuOpen && e.key === "ArrowDown") {
                        e.preventDefault();
                        openModelMenu();
                      } else if (!modelMenuOpen && e.key === "ArrowUp") {
                        e.preventDefault();
                        openModelMenu(modelMenuOptions.length - 1);
                      }
                    }}
                  >
                    <ChevronDown size={11} aria-hidden="true" />
                  </button>
                  {modelMenuOpen && (
                    <div className="ai-model-menu" role="listbox" aria-label={t("推荐模型列表", "Preset models")}>
                      {modelMenuOptions.map((option, index) => {
                        const isSelected = option.value === null ? !model : model === option.value;
                        const isActive = index === activeModelIndex;
                        return (
                          <button
                            key={option.value ?? "__default__"}
                            ref={el => { modelOptionRefs.current[index] = el; }}
                            type="button"
                            role="option"
                            aria-selected={isSelected}
                            data-active={isActive ? "true" : undefined}
                            tabIndex={isActive ? 0 : -1}
                            className={`ai-model-menu-item${isSelected ? " is-selected" : ""}`}
                            onMouseEnter={() => setActiveModelIndex(index)}
                            onClick={() => {
                              onChangeModel(option.value);
                              closeModelMenu(true);
                            }}
                          >
                            {option.label}
                          </button>
                        );
                      })}
                    </div>
                  )}
                </>
              )}
            </div>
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
              title={engineUnhealthy ? t("当前引擎不可用", "Selected engine unavailable") : t("发送 (Enter)", "Send (Enter)")}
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
