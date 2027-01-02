import type { AiToolCallStatus } from "../../types/aiAgent";

const SEMVER_RE = /(?:^|[^0-9A-Za-z])v?(\d+\.\d+(?:\.\d+)?(?:-[0-9A-Za-z.-]+)?)/;
const LEADING_EMOJI_RE = /^(?:[\p{Extended_Pictographic}\uFE0F\u200D\u20E3\u2600-\u27BF]+|\s)+/u;
const TRAILING_ARROWS_RE = /(?:\s*[→↗➔➜➝➞⇒⇨]+)+\s*$/u;

export function formatEngineVersion(version?: string | null): string {
  const raw = version?.trim();
  if (!raw || raw.startsWith("-")) return "";
  const match = SEMVER_RE.exec(raw);
  return match ? `v${match[1]}` : "";
}

export function sanitizeToolSummary(
  summary: string | null | undefined,
  status: AiToolCallStatus,
  statusLabel: string,
  fallbackName: string,
): string {
  const cleaned = (summary ?? "").replace(LEADING_EMOJI_RE, "").trim();
  if (!cleaned) return fallbackName;
  if (status === "denied") {
    const normalized = cleaned.replace(/^已由权限策略拦截[:：·\-\s]*/u, "").replace(/^blocked by policy[:：·\-\s]*/i, "").trim();
    if (!normalized) return fallbackName;
    return normalized;
  }
  if (cleaned === statusLabel) return fallbackName;
  return cleaned;
}

export function sanitizeDeepLinkLabel(label: string): string {
  const stripped = label.replace(TRAILING_ARROWS_RE, "").trim();
  return stripped || label.trim();
}

export function isDefaultSessionTitle(title?: string | null): boolean {
  const normalized = (title ?? "").trim().toLowerCase();
  return !normalized || normalized === "新对话" || normalized === "new chat" || normalized === "未命名对话";
}
