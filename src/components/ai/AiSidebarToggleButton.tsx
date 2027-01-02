import { useAiAgentStore } from "../../store/useAiAgentStore";
import { readAiPreference } from "../../store/aiAgentStreamReducer";
import { isMacPlatform } from "../../store/desktopCommands";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { AexusAgentIcon, resolveActiveAiEngineId } from "./AexusAgentIcon";
import "./AiSidebarToggleButton.css";

export interface AiSidebarToggleButtonProps {
  className?: string;
  size?: number;
  variant?: "icon" | "study";
  compact?: boolean;
}

export function AiSidebarToggleButton({
  className,
  size = 18,
  variant = "icon",
  compact = false,
}: AiSidebarToggleButtonProps) {
  const t = useText();
  const open = useAiAgentStore(s => s.open);
  const runningCount = useAiAgentStore(s => Object.keys(s.runningSessionIds).length);
  const defaultEngineSetting = useAexusStore(s => s.settings["ai.default-engine"]);
  const preferredEngineId = defaultEngineSetting ?? readAiPreference("ai.default-engine");
  const activeEngineId = useAiAgentStore(s =>
    resolveActiveAiEngineId(s.sessions, s.activeSessionId, s.engines, preferredEngineId),
  );
  const activeEngineKind = useAiAgentStore(s => s.engines.find(e => e.id === activeEngineId)?.kind ?? null);
  const toggleOpen = useAiAgentStore(s => s.toggleOpen);
  const platform = useAexusStore(s => s.platform);
  const shortcut = isMacPlatform(platform) ? "⌘J" : "Ctrl+J";
  const label = t(`AI 助手 (${shortcut})`, `AI Assistant (${shortcut})`);
  const pillText = compact ? "AI" : t("AI 助手", "AI");
  const isRunning = runningCount > 0;
  const iconSize = compact ? Math.min(size, 16) : Math.min(size, 18);

  return (
    <button
      type="button"
      data-control-id="ai.toggle_sidebar"
      data-ai-running={isRunning ? "true" : undefined}
      data-ai-compact={compact ? "true" : undefined}
      className={`ai-toggle-btn ai-toggle-pill${compact ? " is-compact" : ""}${variant === "study" ? " study-control" : ""}${className ? ` ${className}` : ""}`}
      aria-label={label}
      title={label}
      aria-pressed={open}
      onClick={toggleOpen}
    >
      <AexusAgentIcon engineId={activeEngineId} engineKind={activeEngineKind} size={iconSize} />
      <span className="ai-toggle-pill-label">{pillText}</span>
      {isRunning && <span className="ai-toggle-pulse" aria-hidden="true" />}
    </button>
  );
}
