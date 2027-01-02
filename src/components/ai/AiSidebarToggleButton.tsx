import { Sparkles } from "lucide-react";
import { useAiAgentStore } from "../../store/useAiAgentStore";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";

interface AiSidebarToggleButtonProps {
  className?: string;
  size?: number;
  variant?: "icon" | "study";
}

export function AiSidebarToggleButton({
  className,
  size = 16,
  variant = "icon",
}: AiSidebarToggleButtonProps) {
  const t = useText();
  const open = useAiAgentStore(s => s.open);
  const runningCount = useAiAgentStore(s => Object.keys(s.runningSessionIds).length);
  const toggleOpen = useAiAgentStore(s => s.toggleOpen);
  const platform = useAexusStore(s => s.platform);
  const shortcut = platform === "macos" ? "⌘J" : "Ctrl+J";
  const label = t(`AI 助手 (${shortcut})`, `AI Assistant (${shortcut})`);
  const isRunning = runningCount > 0;

  return (
    <button
      type="button"
      data-control-id="ai.toggle_sidebar"
      data-ai-running={isRunning ? "true" : undefined}
      className={`ai-toggle-btn${variant === "study" ? " study-control" : ""}${className ? ` ${className}` : ""}`}
      aria-label={label}
      title={label}
      aria-pressed={open}
      onClick={toggleOpen}
    >
      <Sparkles size={size} strokeWidth={1.7} aria-hidden="true" />
      {isRunning && <span className="ai-toggle-pulse" aria-hidden="true" />}
    </button>
  );
}
