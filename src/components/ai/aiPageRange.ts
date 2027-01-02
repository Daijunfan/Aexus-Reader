import type { AiPageScopeValidation, AiPermissionPolicy } from "../../types/aiAgent";

export interface PageInterval {
  start: number;
  end: number;
}

export interface ParsedPageRanges extends AiPageScopeValidation {
  intervals: PageInterval[];
}

export interface PageAccessResult {
  allowed: boolean;
  reason: "ok" | "read_disabled" | "page_blocked" | "other_document" | "invalid_range";
  pageNumber: number | null;
}

const MAX_SAFE_PAGE = 100_000;

export function parsePageRanges(raw: string, totalPages?: number | null): ParsedPageRanges {
  const trimmed = raw.trim();
  if (!trimmed) {
    return { valid: true, normalized: "", pageCount: 0, error: null, intervals: [] };
  }

  const tokens = trimmed
    .split(/[,，;；]+/)
    .map(part => part.trim())
    .filter(Boolean);

  if (tokens.length === 0) {
    return { valid: true, normalized: "", pageCount: 0, error: null, intervals: [] };
  }

  const rawIntervals: PageInterval[] = [];
  for (const token of tokens) {
    const match = token.match(/^(\d+)(?:\s*[-–—~～]\s*(\d+))?$/);
    if (!match) {
      return {
        valid: false,
        normalized: trimmed,
        pageCount: null,
        error: `无效页码格式 "${token}"，请使用如 1-20, 25`,
        intervals: [],
      };
    }
    const start = Number.parseInt(match[1], 10);
    const end = match[2] ? Number.parseInt(match[2], 10) : start;
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start < 1 || end < 1) {
      return {
        valid: false,
        normalized: trimmed,
        pageCount: null,
        error: "页码必须从 1 开始",
        intervals: [],
      };
    }
    if (start > end) {
      return {
        valid: false,
        normalized: trimmed,
        pageCount: null,
        error: `起止页码倒置 "${token}"`,
        intervals: [],
      };
    }
    if (end > MAX_SAFE_PAGE) {
      return {
        valid: false,
        normalized: trimmed,
        pageCount: null,
        error: `页码过大 "${token}"`,
        intervals: [],
      };
    }
    if (typeof totalPages === "number" && totalPages > 0 && end > totalPages) {
      return {
        valid: false,
        normalized: trimmed,
        pageCount: null,
        error: `页码 ${end} 超出文档总页数 (1–${totalPages})`,
        intervals: [],
      };
    }
    rawIntervals.push({ start, end });
  }

  rawIntervals.sort((a, b) => a.start - b.start || a.end - b.end);
  const merged: PageInterval[] = [];
  for (const interval of rawIntervals) {
    const prev = merged[merged.length - 1];
    if (!prev || interval.start > prev.end + 1) {
      merged.push({ ...interval });
    } else if (interval.end > prev.end) {
      prev.end = interval.end;
    }
  }

  const pageCount = merged.reduce((sum, item) => sum + (item.end - item.start + 1), 0);
  const normalized = merged.map(item => (item.start === item.end ? `${item.start}` : `${item.start}-${item.end}`)).join(", ");
  return { valid: true, normalized, pageCount, error: null, intervals: merged };
}

export function isPageNumberAllowed(
  policy: AiPermissionPolicy,
  oneBasedPage: number | null | undefined,
  documentId?: string | null,
  totalPages?: number | null,
): PageAccessResult {
  const pageNumber = typeof oneBasedPage === "number" && Number.isInteger(oneBasedPage) && oneBasedPage >= 1
    ? oneBasedPage
    : null;

  if (!policy.capabilities.read) {
    return { allowed: false, reason: "read_disabled", pageNumber };
  }

  const { mode, ranges, documentId: scopedDocId } = policy.pageScope;
  if (mode === "all") {
    return { allowed: true, reason: "ok", pageNumber };
  }

  if (scopedDocId && documentId && scopedDocId !== documentId) {
    return mode === "allowOnly"
      ? { allowed: false, reason: "other_document", pageNumber }
      : { allowed: true, reason: "ok", pageNumber };
  }

  if (pageNumber === null) {
    return { allowed: true, reason: "ok", pageNumber };
  }

  const parsed = parsePageRanges(ranges, totalPages);
  if (!parsed.valid) {
    return { allowed: false, reason: "invalid_range", pageNumber };
  }

  const inRange = parsed.intervals.some(interval => pageNumber >= interval.start && pageNumber <= interval.end);
  if (mode === "allowOnly") {
    return inRange
      ? { allowed: true, reason: "ok", pageNumber }
      : { allowed: false, reason: "page_blocked", pageNumber };
  }

  return inRange
    ? { allowed: false, reason: "page_blocked", pageNumber }
    : { allowed: true, reason: "ok", pageNumber };
}

export function isZeroBasedPageAllowed(
  policy: AiPermissionPolicy,
  pageIndex: number | null | undefined,
  documentId?: string | null,
  totalPages?: number | null,
): PageAccessResult {
  const oneBased = typeof pageIndex === "number" && Number.isInteger(pageIndex) && pageIndex >= 0
    ? pageIndex + 1
    : null;
  return isPageNumberAllowed(policy, oneBased, documentId, totalPages);
}

export function formatQuickPageRange(
  kind: "current" | "around5" | "first20",
  currentOneBasedPage: number,
  totalPages?: number | null,
): string {
  const maxPage = typeof totalPages === "number" && totalPages > 0 ? totalPages : null;
  const clampedCurrent = Math.max(1, maxPage ? Math.min(currentOneBasedPage, maxPage) : currentOneBasedPage);
  if (kind === "current") {
    return String(clampedCurrent);
  }
  if (kind === "around5") {
    const start = Math.max(1, clampedCurrent - 5);
    const end = maxPage ? Math.min(maxPage, clampedCurrent + 5) : clampedCurrent + 5;
    return start === end ? String(start) : `${start}-${end}`;
  }
  const end = maxPage ? Math.min(maxPage, 20) : 20;
  return end <= 1 ? "1" : `1-${end}`;
}

export function formatPolicyBadge(
  policy: AiPermissionPolicy,
  t: (zh: string, en: string) => string,
): { label: string; tone: "full" | "scoped" | "readonly" } {
  const { capabilities: c, pageScope: s } = policy;
  const parsed = s.mode === "all" ? null : parsePageRanges(s.ranges);
  const shortRanges = parsed?.valid && parsed.normalized ? parsed.normalized : s.ranges.trim();
  const compactRange = shortRanges.length > 14 ? `${shortRanges.slice(0, 12)}…` : shortRanges;

  if (policy.preset === "full" && s.mode === "all" && c.read && c.excerpt && c.outline && c.mindmap && c.studyset) {
    return { label: t("完全权限", "Full access"), tone: "full" };
  }
  if (!c.excerpt && !c.outline && !c.mindmap && !c.studyset) {
    if (s.mode !== "all" && compactRange) {
      return {
        label: s.mode === "deny"
          ? t(`只读 · 屏蔽 P.${compactRange}`, `Read-only · Deny P.${compactRange}`)
          : t(`只读 · P.${compactRange}`, `Read-only · P.${compactRange}`),
        tone: "scoped",
      };
    }
    return { label: t("只读导师", "Read-only"), tone: "readonly" };
  }
  if (s.mode === "allowOnly") {
    return {
      label: compactRange ? t(`限页 P.${compactRange}`, `Pages ${compactRange}`) : t("限定页码", "Scoped pages"),
      tone: "scoped",
    };
  }
  if (s.mode === "deny") {
    return {
      label: compactRange ? t(`屏蔽 P.${compactRange}`, `Deny ${compactRange}`) : t("屏蔽页码", "Blocked pages"),
      tone: "scoped",
    };
  }
  return { label: t("自定义权限", "Custom policy"), tone: "scoped" };
}
