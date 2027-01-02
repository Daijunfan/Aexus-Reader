import { useEffect, useRef, useState } from "react";
import { FileText, Lock, Shield, ShieldAlert, ShieldCheck } from "lucide-react";
import { aiAgentApi } from "../../api/aiAgent";
import { useAiAgentStore } from "../../store/useAiAgentStore";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import {
  createPolicyForPreset,
  inferPolicyPreset,
  type AiCapabilities,
  type AiPageScopeMode,
  type AiPageScopeValidation,
  type AiPermissionPolicy,
  type AiPermissionPreset,
} from "../../types/aiAgent";
import { AxSegmented, hasOpenFloatingOverlay, isInsideFloatingOverlay } from "../common/AxSelect";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import { formatQuickPageRange, parsePageRanges } from "./aiPageRange";
import "./AiPermissionPopover.css";

interface AiPermissionPopoverProps {
  policy: AiPermissionPolicy;
  onChange: (next: AiPermissionPolicy) => void;
  onClose: () => void;
  restoreFocusTo?: HTMLElement | null;
}

const CAPABILITY_ITEMS: ReadonlyArray<{
  key: keyof AiCapabilities;
  zh: string;
  en: string;
  descZh: string;
  descEn: string;
}> = [
  { key: "read", zh: "读取文档与检索", en: "Read & search", descZh: "读取允许页码的文本与搜索结果", descEn: "Read allowed pages and search matches" },
  { key: "excerpt", zh: "摘录与标注", en: "Excerpts & notes", descZh: "创建/修改摘录、高亮批注与笔记", descEn: "Create/edit excerpts, annotations, notes" },
  { key: "outline", zh: "目录大纲", en: "Table of contents", descZh: "生成、优化或替换文档分级目录", descEn: "Generate or replace hierarchical TOC" },
  { key: "mindmap", zh: "思维导图", en: "Mind map", descZh: "创建节点、导入树结构与整理分支", descEn: "Create nodes, import trees, organize branches" },
  {
    key: "studyset",
    zh: "文库与学习集管理",
    en: "Library, study sets & review",
    descZh: "整理文件夹、文档标签与回收站，管理学习集并生成复习卡",
    descEn: "Organize folders, tags & trash, manage study sets and flashcards",
  },
];

export function AiPermissionPopover({
  policy,
  onChange,
  onClose,
  restoreFocusTo,
}: AiPermissionPopoverProps) {
  const t = useText();
  const liveContext = useAiAgentStore(s => s.liveContext);
  const documents = useAexusStore(s => s.documents);
  const panelRef = useRef<HTMLDivElement>(null);
  const rangeFocusedRef = useRef(false);
  const rangeCommitTimer = useRef<number | undefined>(undefined);
  const onCloseRef = useRef(onClose);
  onCloseRef.current = onClose;
  const restoreRef = useRef(restoreFocusTo);
  restoreRef.current = restoreFocusTo;
  const policyRef = useRef(policy);
  policyRef.current = policy;
  const onChangeRef = useRef(onChange);
  onChangeRef.current = onChange;

  const hasActiveDocument = Boolean(liveContext.documentId);
  const currentOneBasedPage = (liveContext.pageIndex ?? 0) + 1;
  const totalPages = liveContext.pageCount ?? null;
  const boundDocId = policy.pageScope.documentId ?? null;
  const boundDoc = boundDocId ? documents.find(d => d.id === boundDocId) : undefined;
  const boundDocTitle = boundDoc?.title || (boundDocId ? boundDocId.slice(0, 12) : null);
  const boundDocPages = boundDoc ? (boundDoc.virtualPDF?.pages.length ?? boundDoc.pageCount) : null;
  const scopeBoundToOtherDoc = Boolean(
    policy.pageScope.mode !== "all"
    && boundDocId
    && liveContext.documentId
    && boundDocId !== liveContext.documentId,
  );
  const validationTotalPages = policy.pageScope.mode !== "all" && boundDocId
    ? (boundDocId === liveContext.documentId ? (boundDocPages ?? totalPages) : boundDocPages)
    : totalPages;
  const validationTotalPagesRef = useRef(validationTotalPages);
  validationTotalPagesRef.current = validationTotalPages;

  const [rangeDraft, setRangeDraft] = useState(policy.pageScope.ranges);
  const [validation, setValidation] = useState<AiPageScopeValidation>(() =>
    parsePageRanges(policy.pageScope.ranges, validationTotalPages),
  );

  const closeWithRestore = () => {
    onCloseRef.current();
    if (restoreRef.current?.isConnected) restoreRef.current.focus({ preventScroll: true });
  };
  const ime = useDialogImeGuard(closeWithRestore);
  const imeRef = useRef(ime);
  imeRef.current = ime;

  useEffect(() => {
    if (!rangeFocusedRef.current) {
      setRangeDraft(policy.pageScope.ranges);
    }
  }, [policy.pageScope.ranges]);

  useEffect(() => () => window.clearTimeout(rangeCommitTimer.current), []);

  useEffect(() => {
    const local = parsePageRanges(rangeDraft, validationTotalPages);
    setValidation({
      valid: local.valid,
      normalized: local.normalized,
      pageCount: local.pageCount,
      error: local.error,
    });
    let cancelled = false;
    const timer = window.setTimeout(() => {
      void aiAgentApi.validatePageScope(rangeDraft, validationTotalPages).then(res => {
        if (!cancelled) setValidation(res);
      }).catch(() => {});
    }, 120);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [rangeDraft, validationTotalPages]);

  useEffect(() => {
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target instanceof Element ? event.target : null;
      if (!target) return;
      if (panelRef.current?.contains(target)) return;
      if (target.closest("[data-ai-popover-trigger='permission']")) return;
      if (isInsideFloatingOverlay(target)) return;
      onCloseRef.current();
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== "Escape" || event.defaultPrevented || imeRef.current.isImeActive(event)) return;
      if (hasOpenFloatingOverlay() || isInsideFloatingOverlay(event.target) || document.querySelector("dialog[open]")) return;
      event.preventDefault();
      event.stopPropagation();
      closeWithRestore();
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown, true);
    return () => {
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("keydown", onKeyDown, true);
    };
  }, []);

  const commitPolicy = (next: AiPermissionPolicy) => {
    onChange({ ...next, preset: next.preset === "custom" ? inferPolicyPreset(next) : next.preset });
  };

  const handlePresetChange = (preset: AiPermissionPreset) => {
    const fallbackRange = formatQuickPageRange("first20", currentOneBasedPage, totalPages);
    const next = createPolicyForPreset(preset, policy, fallbackRange, liveContext.documentId);
    setRangeDraft(next.pageScope.ranges);
    onChange(next);
  };

  const handleScopeModeChange = (mode: AiPageScopeMode) => {
    const nextRanges = mode === "all"
      ? ""
      : (rangeDraft.trim() || formatQuickPageRange("first20", currentOneBasedPage, totalPages));
    setRangeDraft(nextRanges);
    const next: AiPermissionPolicy = {
      ...policy,
      pageScope: {
        mode,
        ranges: nextRanges,
        documentId: mode === "all" ? null : (policy.pageScope.documentId ?? liveContext.documentId ?? null),
      },
    };
    commitPolicy({ ...next, preset: inferPolicyPreset(next) });
  };

  const handleRebindToCurrentDocument = () => {
    if (!liveContext.documentId) return;
    const next: AiPermissionPolicy = {
      ...policy,
      pageScope: {
        ...policy.pageScope,
        documentId: liveContext.documentId,
      },
    };
    onChange({ ...next, preset: inferPolicyPreset(next) });
  };

  const commitRange = (text: string) => {
    window.clearTimeout(rangeCommitTimer.current);
    const current = policyRef.current;
    if (text === current.pageScope.ranges) return;
    if (current.pageScope.mode !== "all" && !parsePageRanges(text, validationTotalPagesRef.current).valid) return;
    const next: AiPermissionPolicy = {
      ...current,
      pageScope: {
        ...current.pageScope,
        ranges: text,
      },
    };
    onChangeRef.current({ ...next, preset: inferPolicyPreset(next) });
  };

  const applyRangeText = (text: string, immediate = false) => {
    setRangeDraft(text);
    window.clearTimeout(rangeCommitTimer.current);
    if (immediate) {
      commitRange(text);
      return;
    }
    rangeCommitTimer.current = window.setTimeout(() => commitRange(text), 220);
  };

  const toggleCapability = (key: keyof AiCapabilities) => {
    const nextCaps: AiCapabilities = { ...policy.capabilities, [key]: !policy.capabilities[key] };
    const next: AiPermissionPolicy = {
      ...policy,
      capabilities: nextCaps,
    };
    onChange({ ...next, preset: inferPolicyPreset(next) });
  };

  const presetIcon = policy.preset === "full"
    ? <ShieldCheck size={14} className="ai-perm-icon-full" />
    : policy.preset === "readOnly"
      ? <Shield size={14} className="ai-perm-icon-readonly" />
      : <ShieldAlert size={14} className="ai-perm-icon-scoped" />;

  return (
    <div
      ref={panelRef}
      className="ai-popover ai-perm-popover"
      role="dialog"
      aria-modal="false"
      aria-label={t("AI 权限与页码范围", "AI permissions and page scope")}
      onCompositionStartCapture={ime.onCompositionStart}
      onCompositionEndCapture={ime.onCompositionEnd}
    >
      <div className="ai-popover-head">
        <span className="ai-perm-title">
          {presetIcon}
          <strong>{t("权限策略", "Permission policy")}</strong>
        </span>
        <span className="ai-perm-scope-tag">
          {policy.preset === "full" ? t("默认全开", "Full default") : t("受控范围", "Restricted")}
        </span>
      </div>

      <div className="ai-perm-section">
        <label className="ai-perm-label">{t("预设模式", "Preset")}</label>
        <AxSegmented<AiPermissionPreset>
          aria-label={t("权限预设", "Permission preset")}
          value={policy.preset}
          onChange={handlePresetChange}
          options={[
            { value: "full", label: t("完全权限", "Full") },
            { value: "scoped", label: t("限定页码", "Scoped") },
            { value: "readOnly", label: t("只读导师", "Read-only") },
            { value: "custom", label: t("自定义", "Custom") },
          ]}
        />
      </div>

      <div className="ai-perm-section">
        <label className="ai-perm-label">{t("页码访问范围", "Page visibility scope")}</label>
        <AxSegmented<AiPageScopeMode>
          aria-label={t("页码访问模式", "Page scope mode")}
          value={policy.pageScope.mode}
          onChange={handleScopeModeChange}
          options={[
            { value: "all", label: t("全部页面", "All pages") },
            { value: "allowOnly", label: t("仅允许指定页", "Allow only") },
            { value: "deny", label: t("屏蔽指定页", "Deny pages") },
          ]}
        />

        {policy.pageScope.mode !== "all" && (
          <div className="ai-perm-range-box">
            {boundDocTitle && (
              <div className={`ai-perm-doc-bind${scopeBoundToOtherDoc ? " is-mismatch" : ""}`}>
                <FileText size={12} aria-hidden="true" />
                <span className="ai-perm-doc-name" title={boundDocTitle}>
                  {t(`已绑定文档：${boundDocTitle}`, `Bound to: ${boundDocTitle}`)}
                </span>
                {scopeBoundToOtherDoc && (
                  <button
                    type="button"
                    className="ai-perm-rebind-btn"
                    data-ai-rebind-doc="true"
                    onClick={handleRebindToCurrentDocument}
                  >
                    {t("切换为当前文档", "Use current doc")}
                  </button>
                )}
              </div>
            )}

            <input
              type="text"
              className={`ai-perm-range-input${validation.valid ? "" : " is-invalid"}`}
              aria-label={t("页码范围表达式", "Page range expression")}
              placeholder={t("例如：1-20, 25", "e.g. 1-20, 25")}
              value={rangeDraft}
              onFocus={() => { rangeFocusedRef.current = true; }}
              onBlur={() => {
                rangeFocusedRef.current = false;
                commitRange(rangeDraft);
              }}
              onKeyDown={e => {
                if (ime.isImeActive(e)) return;
                if (e.key === "Enter") {
                  e.preventDefault();
                  commitRange(rangeDraft);
                }
              }}
              onChange={e => applyRangeText(e.target.value, false)}
            />
            <div className="ai-perm-quick-chips">
              {hasActiveDocument && (
                <>
                  <button
                    type="button"
                    className="ai-perm-chip"
                    data-ai-page-chip="current"
                    onClick={() => applyRangeText(formatQuickPageRange("current", currentOneBasedPage, totalPages), true)}
                  >
                    {t(`仅当前页 (P.${currentOneBasedPage})`, `Current (P.${currentOneBasedPage})`)}
                  </button>
                  <button
                    type="button"
                    className="ai-perm-chip"
                    data-ai-page-chip="around5"
                    onClick={() => applyRangeText(formatQuickPageRange("around5", currentOneBasedPage, totalPages), true)}
                  >
                    {t("当前页 ±5", "Current ±5")}
                  </button>
                </>
              )}
              <button
                type="button"
                className="ai-perm-chip"
                data-ai-page-chip="first20"
                onClick={() => applyRangeText(formatQuickPageRange("first20", currentOneBasedPage, validationTotalPages), true)}
              >
                {t("前 20 页", "First 20")}
              </button>
            </div>
            <div
              className={`ai-perm-validation${validation.valid ? "" : " is-error"}`}
              role={validation.valid ? "status" : "alert"}
            >
              {!validation.valid
                ? validation.error || t("页码范围格式无效", "Invalid page range")
                : validation.pageCount
                  ? policy.pageScope.mode === "allowOnly"
                    ? t(
                        `仅允许 ${validation.pageCount}${validationTotalPages ? ` / ${validationTotalPages}` : ""} 页 (${validation.normalized})`,
                        `Allowing ${validation.pageCount}${validationTotalPages ? ` / ${validationTotalPages}` : ""} pages (${validation.normalized})`,
                      )
                    : t(
                        `已屏蔽 ${validation.pageCount}${validationTotalPages ? ` / ${validationTotalPages}` : ""} 页 (${validation.normalized})`,
                        `Blocking ${validation.pageCount}${validationTotalPages ? ` / ${validationTotalPages}` : ""} pages (${validation.normalized})`,
                      )
                  : t("请输入要限制的页码区间（例如 1-20, 25）", "Enter page ranges (e.g. 1-20, 25)")}
            </div>
          </div>
        )}
      </div>

      <div className="ai-perm-section">
        <label className="ai-perm-label">{t("能力开关", "Capabilities")}</label>
        <div className="ai-perm-cap-list">
          {CAPABILITY_ITEMS.map(item => {
            const checked = policy.capabilities[item.key];
            return (
              <button
                key={item.key}
                type="button"
                role="switch"
                aria-checked={checked}
                data-ai-capability={item.key}
                className="ai-perm-cap-row"
                onClick={() => toggleCapability(item.key)}
              >
                <span className="ai-perm-cap-text">
                  <b>{t(item.zh, item.en)}</b>
                  <small>{t(item.descZh, item.descEn)}</small>
                </span>
                <span className={`ai-switch-pill${checked ? " is-on" : ""}`} aria-hidden="true">
                  <span className="ai-switch-thumb" />
                </span>
              </button>
            );
          })}
        </div>
      </div>

      <div className="ai-perm-trust">
        <Lock size={12} aria-hidden="true" />
        <span>
          {t(
            "权限规则由本机实时生效：受限页面的正文不会发送给 AI，检索结果也会自动隐藏屏蔽页面。",
            "Permissions are enforced locally in real time: restricted pages are never sent to AI and are hidden from search results.",
          )}
        </span>
      </div>
    </div>
  );
}
