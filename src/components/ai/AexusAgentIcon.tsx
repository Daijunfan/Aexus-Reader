import { useId } from "react";
import type { AiEngineInfo, AiSession } from "../../types/aiAgent";

export interface AexusAgentIconProps {
  engineId?: string | null;
  engineKind?: string | null;
  size?: number;
  className?: string;
}

export interface AiEngineGlyphProps {
  engineId?: string | null;
  engineKind?: string | null;
  size?: number;
  className?: string;
}

export function resolveActiveAiEngineId(
  sessions: readonly AiSession[],
  activeSessionId: string | null,
  engines: readonly AiEngineInfo[],
  preferredEngineId?: string | null,
): string {
  const active = activeSessionId ? sessions.find(s => s.id === activeSessionId) : undefined;
  if (active?.engineId) return active.engineId;
  const persisted = preferredEngineId?.trim();
  if (engines.length === 0) {
    return persisted || "default";
  }
  if (persisted && engines.some(e => e.id === persisted)) {
    return persisted;
  }
  const firstHealthy = engines.find(e => e.status === "ready");
  if (firstHealthy) return firstHealthy.id;
  if (engines[0]?.id) return engines[0].id;
  return "default";
}

export function normalizeEngineKind(engineId?: string | null, engineKind?: string | null): string {
  const explicitKind = (engineKind ?? "").trim().toLowerCase();
  if (explicitKind === "custom") return "custom";
  const id = (engineId ?? "").trim().toLowerCase();
  if (id.startsWith("custom-") || id.startsWith("custom:")) return "custom";
  const probe = explicitKind || id;
  if (!probe || probe === "default") return "default";
  if (probe.includes("claude")) return "claude";
  if (probe.includes("codex") || probe.includes("openai")) return "codex";
  if (probe === "agy" || probe.includes("antigravity")) return "agy";
  if (probe.includes("deepseek")) return "deepseek";
  if (probe === "pi") return "pi";
  if (probe.includes("cline")) return "cline";
  if (probe.includes("kilo")) return "kilo";
  return "default";
}

export function engineBrandColor(engineId?: string | null, engineKind?: string | null): string {
  switch (normalizeEngineKind(engineId, engineKind)) {
    case "claude": return "var(--ai-engine-claude, #B84A24)";
    case "codex": return "var(--ai-engine-codex, #047857)";
    case "agy": return "var(--ai-engine-agy, #1D4ED8)";
    case "deepseek": return "var(--ai-engine-deepseek, #3446D9)";
    case "pi": return "var(--ai-engine-pi, #BE123C)";
    case "cline": return "var(--ai-engine-cline, #6D28D9)";
    case "kilo": return "var(--ai-engine-kilo, #A15C00)";
    case "custom": return "var(--ai-engine-custom, #0369A1)";
    default: return "var(--accent-text, #1D4ED8)";
  }
}

function renderEngineEmblemPaths(kind: string, color: string, compact: boolean) {
  switch (kind) {
    case "claude":
      return compact ? (
        <g stroke={color} strokeWidth="1.45" strokeLinecap="round" fill="none">
          <line x1="0" y1="-3.5" x2="0" y2="3.5" />
          <line x1="-3.03" y1="-1.75" x2="3.03" y2="1.75" />
          <line x1="3.03" y1="-1.75" x2="-3.03" y2="1.75" />
          <circle cx="0" cy="0" r="1.05" fill={color} stroke="none" />
        </g>
      ) : (
        <g stroke={color} strokeWidth="1.25" strokeLinecap="round" fill="none">
          <line x1="0" y1="-3.7" x2="0" y2="3.7" />
          <line x1="-3.7" y1="0" x2="3.7" y2="0" />
          <line x1="-2.65" y1="-2.65" x2="2.65" y2="2.65" />
          <line x1="2.65" y1="-2.65" x2="-2.65" y2="2.65" />
          <circle cx="0" cy="0" r="1.05" fill={color} stroke="none" />
        </g>
      );
    case "codex":
      return compact ? (
        <g stroke={color} strokeWidth="1.4" strokeLinecap="round" strokeLinejoin="round" fill="none">
          <polygon points="0,-3.4 2.95,-1.7 2.95,1.7 0,3.4 -2.95,1.7 -2.95,-1.7" />
          <circle cx="0" cy="0" r="1.1" fill={color} stroke="none" />
        </g>
      ) : (
        <g stroke={color} strokeWidth="1.25" strokeLinecap="round" strokeLinejoin="round" fill="none">
          <polygon points="0,-3.6 3.12,-1.8 3.12,1.8 0,3.6 -3.12,1.8 -3.12,-1.8" />
          <circle cx="0" cy="0" r="1.3" />
          <line x1="0" y1="-3.6" x2="0" y2="-1.3" />
          <line x1="3.12" y1="1.8" x2="1.12" y2="0.65" />
          <line x1="-3.12" y1="1.8" x2="-1.12" y2="0.65" />
        </g>
      );
    case "agy":
      return (
        <g fill="none" stroke={color} strokeWidth={compact ? "1.45" : "1.35"} strokeLinecap="round" strokeLinejoin="round">
          <path d="M-3.1 2.9 L0 -3.3 L3.1 2.9" />
          <path d="M-1.9 1.0 Q0 -0.4 1.9 1.0" />
        </g>
      );
    case "deepseek":
      return (
        <g fill="none" stroke={color} strokeWidth={compact ? "1.4" : "1.3"} strokeLinecap="round" strokeLinejoin="round">
          <path d="M-3.3 1.2 C-2.1 -2.0 0.2 -2.9 2.5 -1.6 C3.4 -1.0 3.4 0.7 2.3 1.9 C1.0 3.2 -1.6 3.0 -3.3 1.2 Z" />
          <circle cx="1.05" cy="-0.35" r="0.72" fill={color} stroke="none" />
        </g>
      );
    case "pi":
      return (
        <g stroke={color} strokeWidth={compact ? "1.45" : "1.35"} strokeLinecap="round" strokeLinejoin="round" fill="none">
          <path d="M-3.2 -2.3 H3.2" />
          <path d="M-1.5 -2.3 V2.9" />
          <path d="M1.4 -2.3 V1.7 C1.4 2.6 2.0 3.0 2.9 2.7" />
        </g>
      );
    case "cline":
      return (
        <g stroke={color} strokeWidth={compact ? "1.35" : "1.25"} strokeLinecap="round" strokeLinejoin="round" fill="none">
          <rect x="-3.1" y="-2.5" width="6.2" height="5.0" rx="1.45" />
          <circle cx="-1.15" cy="0" r="0.72" fill={color} stroke="none" />
          <circle cx="1.15" cy="0" r="0.72" fill={color} stroke="none" />
        </g>
      );
    case "kilo":
      return (
        <path
          d="M0.5 -3.6 L-2.8 0.4 H-0.2 L-0.7 3.6 L2.8 -0.5 H0.2 Z"
          fill={color}
        />
      );
    case "custom":
      return (
        <g stroke={color} strokeWidth={compact ? "1.45" : "1.35"} strokeLinecap="round" strokeLinejoin="round" fill="none">
          <polyline points="-2.9,-2.0 -0.5,0 -2.9,2.0" />
          <line x1="0.3" y1="2.0" x2="3.0" y2="2.0" />
        </g>
      );
    default:
      return (
        <path
          d="M0 -3.6 L1.0 -1.0 L3.6 0 L1.0 1.0 L0 3.6 L-1.0 1.0 L-3.6 0 L-1.0 -1.0 Z"
          fill={color}
        />
      );
  }
}

/**
 * Iconic Aexus Reader Agent emblem: Open-Book-with-Bookmark app glyph with a crisp
 * knockout in the bottom-right corner holding a high-contrast circular plate and
 * the active AI engine mark.
 */
export function AexusAgentIcon({ engineId, engineKind, size = 18, className }: AexusAgentIconProps) {
  const maskId = `aexus-agent-mask-${useId().replace(/:/g, "")}`;
  const kind = normalizeEngineKind(engineId, engineKind);
  const badgeColor = engineBrandColor(engineId, engineKind);
  const compact = size <= 16;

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
        <path
          d="M3.2 7.1 C2.4 7.1 2.0 7.6 2.0 8.5 V16.9 C2.0 17.8 2.6 18.4 3.5 18.4 H10.2 C11.1 18.4 11.7 18.8 12.0 19.4 C12.3 18.8 12.9 18.4 13.8 18.4 H20.5 C21.4 18.4 22.0 17.8 22.0 16.9 V8.5 C22.0 7.6 21.6 7.1 20.8 7.1"
          strokeWidth="1.65"
        />
        <path
          d="M12.0 17.4 V6.9 C10.4 4.8 7.5 4.2 4.5 4.6 V15.4 C7.4 15.1 10.2 15.8 12.0 17.4 Z"
          strokeWidth="1.55"
        />
        <path
          d="M12.0 17.4 V6.9 C13.6 4.8 16.5 4.2 19.5 4.6 V15.4 C16.6 15.1 13.8 15.8 12.0 17.4 Z"
          strokeWidth="1.55"
        />
        <path
          d="M9.6 18.5 V21.9 L10.7 21.0 L11.8 21.9 V18.6"
          strokeWidth="1.35"
        />
      </g>
      <g transform="translate(18.1, 17.8)">
        <circle
          className="aexus-agent-badge-plate"
          cx="0"
          cy="0"
          r="5.0"
          fill="var(--card-elevated)"
          stroke="color-mix(in srgb, var(--card-border) 65%, transparent)"
          strokeWidth="0.55"
        />
        <g className="aexus-agent-badge-emblem">
          {renderEngineEmblemPaths(kind, badgeColor, compact)}
        </g>
      </g>
    </svg>
  );
}

/** Standalone crisp AI engine glyph for engine dropdowns and session badges. */
export function AiEngineGlyph({ engineId, engineKind, size = 14, className }: AiEngineGlyphProps) {
  const kind = normalizeEngineKind(engineId, engineKind);
  const color = engineBrandColor(engineId, engineKind);
  const compact = size <= 16;
  return (
    <svg
      viewBox="-5 -5 10 10"
      width={size}
      height={size}
      className={className ? `ai-engine-glyph ${className}` : "ai-engine-glyph"}
      data-agent-engine-kind={kind}
      aria-hidden="true"
    >
      {renderEngineEmblemPaths(kind, color, compact)}
    </svg>
  );
}
