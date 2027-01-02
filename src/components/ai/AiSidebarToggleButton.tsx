import { Sparkles } from "lucide-react";
import { useAiAgentStore } from "../../store/useAiAgentStore";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import "./AiSidebarToggleButton.css";

export interface AiSidebarToggleButtonProps {
  className?: string;
  size?: number;
  variant?: "icon" | "study";
  compact?: boolean;
}

export function AiSidebarToggleButton({
  className,
  size = 14,
  variant = "icon",
  compact = false,
}: AiSidebarToggleButtonProps) {
  const t = useText();
  const open = useAiAgentStore(s => s.open);
  const runningCount = useAiAgentStore(s => Object.keys(s.runningSessionIds).length);
  const toggleOpen = useAiAgentStore(s => s.toggleOpen);
  const platform = useAexusStore(s => s.platform);
  const shortcut = platform === "macos" ? "⌘J" : "Ctrl+J";
  const label = t(`AI 助手 (${shortcut})`, `AI Assistant (${shortcut})`);
  const pillText = compact ? "AI" : t("AI 助手", "AI");
  const isRunning = runningCount > 0;
  const iconSize = compact ? Math.min(size, 12) : Math.min(size, 14);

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
      <Sparkles size={iconSize} strokeWidth={1.85} aria-hidden="true" />
      <span className="ai-toggle-pill-label">{pillText}</span>
      {isRunning && <span className="ai-toggle-pulse" aria-hidden="true" />}
    </button>
  );
}
