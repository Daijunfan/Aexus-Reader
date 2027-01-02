import { useEffect, useRef, useState } from "react";
import {
  AlertTriangle,
  ArrowRight,
  Check,
  ChevronDown,
  ChevronRight,
  Copy,
  RefreshCw,
  RotateCcw,
  ShieldAlert,
  Terminal,
  Wrench,
} from "lucide-react";
import { useAiAgentStore, navigateAiDeepLink } from "../../store/useAiAgentStore";
import { readAiPreference } from "../../store/aiAgentStreamReducer";
import { useAexusStore } from "../../store/useAexusStore";
import { AexusAgentIcon } from "./AexusAgentIcon";
import { useText } from "../../store/i18n";
import {
  classifyToolDomain,
  formatContextMetaParts,
  formatEngineVersion,
  sanitizeDeepLinkLabel,
  sanitizeToolSummary,
} from "./aiDisplayFormat";
import { getHeroDescription, resolveQuickActions } from "./aiQuickActions";
import { AiMarkdownContent } from "./AiMarkdownContent";
import type { AiEngineInfo, AiMessage, AiPermissionPolicy, AiToolCall } from "../../types/aiAgent";
import "./AiMessageFeed.css";

const EMPTY_MESSAGES: AiMessage[] = [];

interface AiMessageFeedProps {
  sessionId: string | null;
  messages?: AiMessage[];
  engines: AiEngineInfo[];
  activeEngine?: AiEngineInfo;
  policy: AiPermissionPolicy;
  isRunning: boolean;
  onRunPrompt: (prompt: string, quickActionId?: string) => void;
  onOpenCustomEngine: () => void;
}

function AiToolCallCard({ tool }: { tool: AiToolCall }) {
  const t = useText();
  const [expanded, setExpanded] = useState(tool.status === "denied" || tool.status === "error");
  const { icon, badge } = classifyToolDomain(tool, t);

  useEffect(() => {
    if (tool.status === "denied" || tool.status === "error") {
      setExpanded(true);
    }
  }, [tool.status]);

  const statusLabel = tool.status === "running"
    ? t("执行中…", "Running…")
    : tool.status === "denied"
      ? t("已拦截", "Denied")
      : tool.status === "error"
        ? t("执行失败", "Failed")
        : t("已完成", "Done");
  const displaySummary = sanitizeToolSummary(tool.summary, tool.status, statusLabel, tool.name);

  return (
    <div
      className={`ai-tool-card is-${tool.status}`}
      data-ai-tool-status={tool.status}
      data-ai-tool-name={tool.name}
    >
      <button
        type="button"
        className="ai-tool-head"
        aria-expanded={expanded}
        onClick={() => setExpanded(v => !v)}
      >
        <span className="ai-tool-badge">
          <span aria-hidden="true">{icon}</span>
          <span>{badge}</span>
        </span>
        <span className="ai-tool-summary" title={displaySummary}>{displaySummary}</span>
        <span className={`ai-tool-status is-${tool.status}`}>
          {tool.status === "denied" && <ShieldAlert size={11} aria-hidden="true" />}
          {statusLabel}
        </span>
        {expanded ? <ChevronDown size={12} aria-hidden="true" /> : <ChevronRight size={12} aria-hidden="true" />}
      </button>
      {expanded && (tool.command || tool.output) && (
        <div className="ai-tool-body">
          {tool.command && (
            <div className="ai-tool-cmd">
              <code>$ {tool.command}</code>
            </div>
          )}
          {tool.output && (
            <pre className="ai-tool-output">
              <code>{tool.output}</code>
            </pre>
          )}
        </div>
      )}
    </div>
  );
}

function AiReasoningBlock({ reasoning, streaming }: { reasoning: string; streaming: boolean }) {
  const t = useText();
  const [open, setOpen] = useState(false);

  return (
    <div className="ai-reasoning">
      <button
        type="button"
        className="ai-reasoning-toggle"
        aria-expanded={open}
        onClick={() => setOpen(v => !v)}
      >
        {open ? <ChevronDown size={12} /> : <ChevronRight size={12} />}
        <span>{streaming ? t("思考中…", "Thinking…") : t("思考过程", "Reasoning")}</span>
      </button>
      {open && <div className="ai-reasoning-body">{reasoning}</div>}
    </div>
  );
}

function AiEngineDiagnosticCard({
  engines,
  onOpenCustomEngine,
}: {
  engines: AiEngineInfo[];
  onOpenCustomEngine: () => void;
}) {
  const t = useText();
  const enginesLoading = useAiAgentStore(s => s.enginesLoading);
  const testingEngineId = useAiAgentStore(s => s.testingEngineId);
  const refreshEngines = useAiAgentStore(s => s.refreshEngines);
  const testEngine = useAiAgentStore(s => s.testEngine);

  return (
    <section className="ai-diag-card" aria-label={t("AI 引擎诊断", "AI engine diagnostics")}>
      <div className="ai-diag-head">
        <AlertTriangle size={15} className="ai-diag-warn" aria-hidden="true" />
        <div>
          <strong>{t("未检测到可用的本机 AI CLI 引擎", "No healthy local AI CLI engine detected")}</strong>
          <p>{t("请安装任一受支持的 CLI 工具，或配置自定义可执行命令。", "Install a supported CLI tool or configure a custom executable.")}</p>
        </div>
      </div>

      <div className="ai-diag-list">
        {engines.map(eng => {
          const ver = formatEngineVersion(eng.version);
          return (
            <div key={eng.id} className="ai-diag-row" data-engine-status={eng.status}>
              <span className={`ai-status-dot is-${eng.status}`} aria-hidden="true" />
              <div className="ai-diag-info">
                <div className="ai-diag-name">
                  <span>{eng.name}</span>
                  {ver && <small>{ver}</small>}
                </div>
                {eng.healthError && <div className="ai-diag-error">{eng.healthError}</div>}
                {!eng.healthError && eng.status === "missing" && (
                  <div className="ai-diag-muted">{t("未在 PATH 中找到", "Not found in PATH")}</div>
                )}
              </div>
              <button
                type="button"
                className="ai-diag-test-btn"
                disabled={testingEngineId === eng.id}
                onClick={() => void testEngine(eng.id)}
              >
                {testingEngineId === eng.id ? t("检测中…", "Testing…") : t("检测", "Test")}
              </button>
            </div>
          );
        })}
      </div>

      <div className="ai-diag-actions">
        <button
          type="button"
          className="pill-btn subtle"
          disabled={enginesLoading}
          onClick={() => void refreshEngines(true)}
        >
          <RefreshCw size={12} className={enginesLoading ? "ax-spin" : undefined} />
          <span>{t("重新检测本机 CLI", "Re-scan CLIs")}</span>
        </button>
        <button
          type="button"
          className="pill-btn primary"
          onClick={onOpenCustomEngine}
        >
          <Terminal size={12} />
          <span>{t("自定义 CLI", "Custom CLI")}</span>
        </button>
      </div>
    </section>
  );
}

function findPrecedingUserPrompt(messages: AiMessage[], index: number): string | null {
  for (let i = index - 1; i >= 0; i--) {
    if (messages[i].role === "user" && messages[i].content.trim()) {
      return messages[i].content;
    }
  }
  return null;
}

export function AiMessageFeed({
  sessionId,
  messages: propMessages,
  engines,
  activeEngine,
  policy,
  isRunning,
  onRunPrompt,
  onOpenCustomEngine,
}: AiMessageFeedProps) {
  const t = useText();
  const liveContext = useAiAgentStore(s => s.liveContext);
  const storeMessages = useAiAgentStore(s => (sessionId ? (s.messagesBySession[sessionId] ?? EMPTY_MESSAGES) : EMPTY_MESSAGES));
  const defaultEngineSetting = useAexusStore(s => s.settings["ai.default-engine"]);
  const messages = propMessages ?? storeMessages;
  const scrollRef = useRef<HTMLDivElement>(null);
  const stickToBottom = useRef(true);
  const prevLastUserId = useRef<string | null>(null);
  const copyTimerRef = useRef<number | undefined>(undefined);
  const [copiedId, setCopiedId] = useState<string | null>(null);

  useEffect(() => () => window.clearTimeout(copyTimerRef.current), []);

  const hasHealthyEngine = engines.some(e => e.status === "ready");
  const engineUnhealthy = Boolean(activeEngine && activeEngine.status !== "ready");
  const starterActions = resolveQuickActions(liveContext, policy);
  const heroDesc = getHeroDescription(liveContext, t);

  let lastUserId: string | null = null;
  for (let i = messages.length - 1; i >= 0; i--) {
    if (messages[i].role === "user") {
      lastUserId = messages[i].id;
      break;
    }
  }

  useEffect(() => {
    stickToBottom.current = true;
    prevLastUserId.current = null;
  }, [sessionId]);

  useEffect(() => {
    if (lastUserId && lastUserId !== prevLastUserId.current) {
      stickToBottom.current = true;
      prevLastUserId.current = lastUserId;
    }
  }, [lastUserId]);

  useEffect(() => {
    const el = scrollRef.current;
    if (!el || !stickToBottom.current) return;
    el.scrollTop = el.scrollHeight;
  }, [messages, isRunning, sessionId]);

  const handleScroll = () => {
    const el = scrollRef.current;
    if (!el) return;
    const distanceFromBottom = el.scrollHeight - el.scrollTop - el.clientHeight;
    stickToBottom.current = distanceFromBottom < 48;
  };

  const copyMessage = (msg: AiMessage) => {
    if (!msg.content) return;
    void navigator.clipboard?.writeText(msg.content).then(() => {
      setCopiedId(msg.id);
      window.clearTimeout(copyTimerRef.current);
      copyTimerRef.current = window.setTimeout(() => setCopiedId(cur => (cur === msg.id ? null : cur)), 1600);
    }).catch(() => {});
  };

  if (messages.length === 0) {
    const heroEngineId = activeEngine?.id
      ?? engines.find(e => e.status === "ready")?.id
      ?? defaultEngineSetting
      ?? readAiPreference("ai.default-engine")
      ?? "default";
    return (
      <div ref={scrollRef} className="ai-feed ai-feed-empty" onScroll={handleScroll}>
        <div className="ai-hero">
          <div className="ai-hero-badge">
            <AexusAgentIcon engineId={heroEngineId} engineKind={activeEngine?.kind} size={22} />
            <span>{t("上下文感知 AI 助手", "Context-Aware AI Agent")}</span>
          </div>
          {activeEngine && (
            <div className="ai-hero-engine" data-engine-status={activeEngine.status}>
              <span className={`ai-status-dot is-${activeEngine.status}`} aria-hidden="true" />
              <span>{activeEngine.name}</span>
              {formatEngineVersion(activeEngine.version) && <small>{formatEngineVersion(activeEngine.version)}</small>}
              {activeEngine.status === "broken" && (
                <small className="ai-hero-engine-warn">{t("状态异常", "Broken")}</small>
              )}
              {activeEngine.status === "missing" && (
                <small className="ai-hero-engine-warn">{t("未安装", "Missing")}</small>
              )}
            </div>
          )}
          <p className="ai-hero-desc">{heroDesc}</p>
        </div>

        {!hasHealthyEngine && engines.length > 0 && (
          <AiEngineDiagnosticCard engines={engines} onOpenCustomEngine={onOpenCustomEngine} />
        )}

        {starterActions.length > 0 && (
          <div className="ai-starters" role="list" aria-label={t("推荐快捷任务", "Suggested tasks")}>
            {starterActions.map(action => (
              <button
                key={action.id}
                type="button"
                role="listitem"
                data-ai-starter-action={action.id}
                className="ai-starter-card"
                disabled={!action.enabled || isRunning || engineUnhealthy}
                title={
                  engineUnhealthy
                    ? t("当前引擎不可用，请切换或重新检测 CLI", "Selected engine is unavailable")
                    : action.enabled
                      ? t(action.promptZh, action.promptEn)
                      : t(action.disabledReasonZh ?? "", action.disabledReasonEn ?? "")
                }
                onClick={() => onRunPrompt(t(action.promptZh, action.promptEn), action.id)}
              >
                <span className="ai-starter-title">{t(action.labelZh, action.labelEn)}</span>
                <span className="ai-starter-sub">
                  {action.enabled
                    ? t(action.promptZh, action.promptEn)
                    : t(action.disabledReasonZh ?? "", action.disabledReasonEn ?? "")}
                </span>
              </button>
            ))}
          </div>
        )}
      </div>
    );
  }

  return (
    <div ref={scrollRef} className="ai-feed" onScroll={handleScroll} aria-live="polite">
      {!hasHealthyEngine && engines.length > 0 && (
        <AiEngineDiagnosticCard engines={engines} onOpenCustomEngine={onOpenCustomEngine} />
      )}
      {messages.map((msg, idx) => {
        if (msg.role === "user") {
          const metaParts = formatContextMetaParts(msg.contextSnapshot, t);
          return (
            <article key={msg.id} className="ai-msg ai-msg-user" data-ai-role="user">
              <div className="ai-msg-user-bubble">{msg.content}</div>
              {metaParts.length > 0 && (
                <div className="ai-msg-ctx-meta">{metaParts.join(" · ")}</div>
              )}
            </article>
          );
        }

        const retryPrompt = (msg.status === "error" || msg.status === "cancelled")
          ? findPrecedingUserPrompt(messages, idx)
          : null;
        const showActionBar = (Boolean(msg.content) && msg.status !== "streaming") || Boolean(retryPrompt);

        return (
          <article key={msg.id} className="ai-msg ai-msg-assistant" data-ai-role="assistant" data-ai-status={msg.status}>
            {msg.reasoning && (
              <AiReasoningBlock reasoning={msg.reasoning} streaming={msg.status === "streaming"} />
            )}

            {msg.toolCalls.length > 0 && (
              <div className="ai-tool-list" aria-label={t("工具调用记录", "Tool calls")}>
                {msg.toolCalls.map(tool => (
                  <AiToolCallCard key={tool.id} tool={tool} />
                ))}
              </div>
            )}

            {msg.content ? (
              <div className="ai-msg-prose">
                <AiMarkdownContent content={msg.content} />
              </div>
            ) : msg.status === "streaming" ? (
              <div className="ai-msg-thinking">
                <Wrench size={12} className="ax-spin" aria-hidden="true" />
                <span>{t("正在思考并处理请求…", "Working on your request…")}</span>
              </div>
            ) : null}

            {(msg.status === "error" || Boolean(msg.error)) && (
              <div className="ai-msg-error" role="alert">
                <AlertTriangle size={13} aria-hidden="true" />
                <span>{msg.error || t("运行失败，请检查 CLI 引擎配置。", "Execution failed. Check CLI engine health.")}</span>
              </div>
            )}

            {msg.status === "cancelled" && (
              <div className="ai-msg-cancelled">{t("已停止生成", "Generation stopped")}</div>
            )}

            {msg.deepLinks.length > 0 && (
              <div className="ai-deeplinks" role="group" aria-label={t("快速定位", "Quick links")}>
                {msg.deepLinks.map((link, linkIdx) => (
                  <button
                    key={`${link.kind}-${linkIdx}-${link.label}`}
                    type="button"
                    className="ai-deeplink-chip"
                    onClick={() => void navigateAiDeepLink(link)}
                  >
                    <span>{sanitizeDeepLinkLabel(link.label)}</span>
                    <ArrowRight size={12} aria-hidden="true" />
                  </button>
                ))}
              </div>
            )}

            {showActionBar && (
              <div className="ai-msg-actions">
                {msg.content && msg.status !== "streaming" && (
                  <button
                    type="button"
                    className="ai-msg-action-btn"
                    title={t("复制回复", "Copy response")}
                    onClick={() => copyMessage(msg)}
                  >
                    {copiedId === msg.id ? <Check size={12} /> : <Copy size={12} />}
                    <span>{copiedId === msg.id ? t("已复制", "Copied") : t("复制", "Copy")}</span>
                  </button>
                )}
                {retryPrompt && (
                  <button
                    type="button"
                    className="ai-msg-action-btn"
                    data-ai-retry-msg={msg.id}
                    disabled={isRunning || engineUnhealthy}
                    title={t("重新发送上一条提问", "Retry previous prompt")}
                    onClick={() => onRunPrompt(retryPrompt)}
                  >
                    <RotateCcw size={12} />
                    <span>{t("重试", "Retry")}</span>
                  </button>
                )}
              </div>
            )}
          </article>
        );
      })}
    </div>
  );
}
