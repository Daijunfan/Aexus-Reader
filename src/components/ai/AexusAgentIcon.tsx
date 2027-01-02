import { useId } from "react";
import type { AiEngineInfo, AiSession } from "../../types/aiAgent";

export interface AexusAgentIconProps {
  engineId?: string | null;
  size?: number;
  className?: string;
}

export interface AiEngineGlyphProps {
  engineId?: string | null;
  size?: number;
  className?: string;
}

export function resolveActiveAiEngineId(
  sessions: readonly AiSession[],
  activeSessionId: string | null,
  engines: readonly AiEngineInfo[],
): string {
  const active = activeSessionId ? sessions.find(s => s.id === activeSessionId) : undefined;
  if (active?.engineId) return active.engineId;
  const firstHealthy = engines.find(e => e.status === "ready");
  if (firstHealthy) return firstHealthy.id;
  if (engines[0]?.id) return engines[0].id;
  return "claude";
}

function normalizeEngineKind(engineId?: string | null): string {
  const id = (engineId ?? "").trim().toLowerCase();
  if (!id) return "default";
  if (id.startsWith("custom:")) return "custom";
  if (id.includes("claude")) return "claude";
  if (id.includes("codex") || id.includes("openai")) return "codex";
  if (id === "agy" || id.includes("antigravity")) return "agy";
  if (id.includes("deepseek")) return "deepseek";
  if (id === "pi") return "pi";
  if (id.includes("cline")) return "cline";
  if (id.includes("kilo")) return "kilo";
  return "default";
}

export function engineBrandColor(engineId?: string | null): string {
  switch (normalizeEngineKind(engineId)) {
    case "claude": return "#D97757";
    case "codex": return "#10A37F";
    case "agy": return "#3B82F6";
    case "deepseek": return "#4D6BFE";
    case "pi": return "#E11D48";
    case "cline": return "#7C3AED";
    case "kilo": return "#D97706";
    case "custom": return "#0284C7";
    default: return "var(--accent, #2563EB)";
  }
}

function renderEngineEmblemPaths(kind: string, color: string) {
  switch (kind) {
    case "claude":
      return (
        <g stroke={color} strokeWidth="1.25" strokeLinecap="round" fill="none">
          <line x1="0" y1="-4.2" x2="0" y2="4.2" />
          <line x1="-4.2" y1="0" x2="4.2" y2="0" />
          <line x1="-3.0" y1="-3.0" x2="3.0" y2="3.0" />
          <line x1="3.0" y1="-3.0" x2="-3.0" y2="3.0" />
          <line x1="-1.6" y1="-3.9" x2="1.6" y2="3.9" />
          <line x1="3.9" y1="-1.6" x2="-3.9" y2="1.6" />
          <circle cx="0" cy="0" r="1.15" fill={color} stroke="none" />
        </g>
      );
    case "codex":
      return (
        <g stroke={color} strokeWidth="1.25" strokeLinecap="round" strokeLinejoin="round" fill="none">
          <polygon points="0,-4.0 3.5,-2.0 3.5,2.0 0,4.0 -3.5,2.0 -3.5,-2.0" />
          <circle cx="0" cy="0" r="1.45" />
          <line x1="0" y1="-4.0" x2="0" y2="-1.45" />
          <line x1="3.5" y1="2.0" x2="1.25" y2="0.72" />
          <line x1="-3.5" y1="2.0" x2="-1.25" y2="0.72" />
        </g>
      );
    case "agy":
      return (
        <g fill="none" stroke={color} strokeWidth="1.35" strokeLinecap="round" strokeLinejoin="round">
          <path d="M-3.5 3.3 L0 -3.7 L3.5 3.3" />
          <path d="M-2.2 1.2 Q0 -0.4 2.2 1.2" />
        </g>
      );
    case "deepseek":
      return (
        <g fill="none" stroke={color} strokeWidth="1.3" strokeLinecap="round" strokeLinejoin="round">
          <path d="M-3.8 1.4 C-2.4 -2.2 0.2 -3.2 2.8 -1.8 C3.8 -1.2 3.8 0.8 2.6 2.1 C1.1 3.6 -1.9 3.4 -3.8 1.4 Z" />
          <circle cx="1.2" cy="-0.4" r="0.75" fill={color} stroke="none" />
        </g>
      );
    case "pi":
      return (
        <g stroke={color} strokeWidth="1.35" strokeLinecap="round" strokeLinejoin="round" fill="none">
          <path d="M-3.6 -2.6 H3.6" />
          <path d="M-1.7 -2.6 V3.2" />
          <path d="M1.6 -2.6 V1.9 C1.6 2.9 2.3 3.3 3.2 3.0" />
        </g>
      );
    case "cline":
      return (
        <g stroke={color} strokeWidth="1.25" strokeLinecap="round" strokeLinejoin="round" fill="none">
          <rect x="-3.4" y="-2.8" width="6.8" height="5.6" rx="1.6" />
          <circle cx="-1.3" cy="0" r="0.75" fill={color} stroke="none" />
          <circle cx="1.3" cy="0" r="0.75" fill={color} stroke="none" />
        </g>
      );
    case "kilo":
      return (
        <path
          d="M0.6 -4.1 L-3.1 0.5 H-0.2 L-0.8 4.1 L3.1 -0.6 H0.2 Z"
          fill={color}
        />
      );
    case "custom":
      return (
        <g stroke={color} strokeWidth="1.35" strokeLinecap="round" strokeLinejoin="round" fill="none">
          <polyline points="-3.3,-2.2 -0.6,0 -3.3,2.2" />
          <line x1="0.4" y1="2.2" x2="3.4" y2="2.2" />
        </g>
      );
    default:
      return (
        <path
          d="M0 -4.1 L1.1 -1.1 L4.1 0 L1.1 1.1 L0 4.1 L-1.1 1.1 L-4.1 0 L-1.1 -1.1 Z"
          fill={color}
        />
      );
  }
}

/**
 * Iconic Aexus Reader Agent emblem: our signature Open-Book-with-Bookmark app glyph
 * with a clean transparent knockout in the bottom-right corner holding the live active
 * AI engine mark (Claude starburst, Codex hex-knot, Antigravity delta, DeepSeek, etc.).
 */
export function AexusAgentIcon({ engineId, size = 18, className }: AexusAgentIconProps) {
  const maskId = useId();
  const kind = normalizeEngineKind(engineId);
  const badgeColor = engineBrandColor(engineId);

  return (
    <svg
      viewBox="0 0 24 24"
      width={size}
      height={size}
      className={className ? `aexus-agent-icon ${className}` : "aexus-agent-icon"}
      data-agent-engine-kind={kind}
      aria-hidden="true"
    >
      <defs>
        <mask id={maskId}>
          <rect x="0" y="0" width="24" height="24" fill="white" />
          <circle cx="18.1" cy="17.8" r="5.55" fill="black" />
        </mask>
      </defs>
      <g mask={`url(#${maskId})`} fill="none" stroke="currentColor" strokeLinecap="round" strokeLinejoin="round">
        {/* Outer hardcover jacket */}
        <path
          d="M3.2 7.1 C2.4 7.1 2.0 7.6 2.0 8.5 V16.9 C2.0 17.8 2.6 18.4 3.5 18.4 H10.2 C11.1 18.4 11.7 18.8 12.0 19.4 C12.3 18.8 12.9 18.4 13.8 18.4 H20.5 C21.4 18.4 22.0 17.8 22.0 16.9 V8.5 C22.0 7.6 21.6 7.1 20.8 7.1"
          strokeWidth="1.65"
        />
        {/* Left arched page */}
        <path
          d="M12.0 17.4 V6.9 C10.4 4.8 7.5 4.2 4.5 4.6 V15.4 C7.4 15.1 10.2 15.8 12.0 17.4 Z"
          strokeWidth="1.55"
        />
        {/* Right arched page */}
        <path
          d="M12.0 17.4 V6.9 C13.6 4.8 16.5 4.2 19.5 4.6 V15.4 C16.6 15.1 13.8 15.8 12.0 17.4 Z"
          strokeWidth="1.55"
        />
        {/* Signature bottom bookmark ribbon */}
        <path
          d="M12.3 18.7 V21.8 L13.4 20.9 L14.5 21.8 V18.6"
          strokeWidth="1.35"
        />
      </g>
      <g transform="translate(18.1, 17.8)">
        {renderEngineEmblemPaths(kind, badgeColor)}
      </g>
    </svg>
  );
}

/** Standalone crisp AI engine glyph for engine dropdowns and session badges. */
export function AiEngineGlyph({ engineId, size = 14, className }: AiEngineGlyphProps) {
  const kind = normalizeEngineKind(engineId);
  const color = engineBrandColor(engineId);
  return (
    <svg
      viewBox="-5 -5 10 10"
      width={size}
      height={size}
      className={className ? `ai-engine-glyph ${className}` : "ai-engine-glyph"}
      data-agent-engine-kind={kind}
      aria-hidden="true"
    >
      {renderEngineEmblemPaths(kind, color)}
    </svg>
  );
}
