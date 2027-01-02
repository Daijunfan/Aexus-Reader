import type { AiLiveContext, AiToolCall, AiToolCallStatus } from "../../types/aiAgent";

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
    const normalized = cleaned
      .replace(/^已由权限策略拦截[:：·\-\s]*/u, "")
      .replace(/^已拦截[:：·\-\s]*/u, "")
      .replace(/^blocked by policy[:：·\-\s]*/i, "")
      .trim();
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

export function formatSessionTitle(
  title: string | null | undefined,
  t: (zh: string, en: string) => string,
): string {
  if (isDefaultSessionTitle(title)) {
    return t("新对话", "New chat");
  }
  return (title ?? "").trim();
}

export function classifyToolDomain(
  tool: Pick<AiToolCall, "name" | "command" | "summary" | "status">,
  t: (zh: string, en: string) => string,
): { icon: string; badge: string } {
  if (tool.status === "denied") {
    return { icon: "🚫", badge: t("权限拦截", "Blocked") };
  }
  const haystack = `${tool.name} ${tool.command ?? ""} ${tool.summary}`.toLowerCase();
  if (/\btrash\b|restore-trash|empty-trash|回收站/.test(haystack)) {
    return { icon: "🗑", badge: t("回收站", "Trash") };
  }
  if (/\bfolder\b|\blibrary\b|文件夹/.test(haystack)) {
    return { icon: "📁", badge: t("文库", "Library") };
  }
  if (
    /\bdoc[.\s]+(rename|move|delete|tag|pin|bookmark)\b/.test(haystack)
    || /\b(rename|move|delete|tag|pin|bookmark)\b.*\bdoc\b/.test(haystack)
  ) {
    return { icon: "📁", badge: t("文档管理", "Doc manage") };
  }
  if (/toc|outline/.test(haystack)) return { icon: "📑", badge: t("目录", "TOC") };
  if (/excerpt|annotation|note|highlight/.test(haystack)) return { icon: "✂️", badge: t("摘录", "Excerpt") };
  if (/mindmap|import-tree|node|frame|link/.test(haystack)) return { icon: "🧠", badge: t("脑图", "Mind map") };
  if (/study|review|flashcard|deck/.test(haystack)) return { icon: "📚", badge: t("学习集", "Study") };
  if (/page-text|render-page|ocr|search|doc\b|read/.test(haystack)) return { icon: "📖", badge: t("读取", "Read") };
  return { icon: "⚙️", badge: t("工具", "Tool") };
}

export function formatLibrarySectionLabel(
  section: string | null | undefined,
  t: (zh: string, en: string) => string,
): string {
  switch (section) {
    case "documents":
      return t("文档", "Documents");
    case "studySets":
      return t("学习集", "Study Sets");
    case "review":
      return t("复习", "Review");
    case "versions":
      return t("版本", "Versions");
    case "backup":
      return t("备份", "Backup");
    case "trash":
      return t("回收站", "Trash");
    default:
      return t("文库", "Library");
  }
}

export function formatContextMetaParts(
  ctx: AiLiveContext | null | undefined,
  t: (zh: string, en: string) => string,
): string[] {
  if (!ctx) return [];
  const parts: string[] = [];

  if (ctx.workspace === "library") {
    parts.push(`${t("文库", "Library")} · ${formatLibrarySectionLabel(ctx.librarySection, t)}`);
    if (ctx.folderName) parts.push(ctx.folderName);
    if (ctx.activeTag) parts.push(`#${ctx.activeTag}`);
    if (ctx.selectedItems && ctx.selectedItems.length > 0) {
      parts.push(t(`已选 ${ctx.selectedItems.length} 项`, `${ctx.selectedItems.length} selected`));
    }
  }

  if (ctx.workspace === "review") {
    const deck = ctx.reviewDeckName || ctx.studySetTitle;
    if (deck) parts.push(`${t("复习", "Review")} · ${deck}`);
    if (ctx.activeCard) {
      const title = ctx.activeCard.frontTitle?.trim() || ctx.activeCard.frontPrompt?.trim() || "";
      if (title) {
        const short = title.length > 24 ? `${title.slice(0, 24)}…` : title;
        parts.push(t(`卡片：${short}`, `Card: ${short}`));
      }
    }
  }

  if (ctx.documentTitle) {
    const pageStr = ctx.pageIndex != null ? ` · P.${ctx.pageIndex + 1}` : "";
    parts.push(`${ctx.documentTitle}${pageStr}`);
  }

  if (ctx.workspace !== "review" && ctx.studySetTitle) {
    parts.push(ctx.studySetTitle);
  }

  if (ctx.selectedNodeTitles && ctx.selectedNodeTitles.length > 0) {
    parts.push(
      ctx.selectedNodeTitles.length === 1
        ? ctx.selectedNodeTitles[0]
        : t(`已选 ${ctx.selectedNodeTitles.length} 个节点`, `${ctx.selectedNodeTitles.length} nodes`),
    );
  }

  if (ctx.workspace === "workbook" && ctx.workbookPath) {
    const base = ctx.workbookPath.split(/[\\/]/).pop() || ctx.workbookPath;
    parts.push(base);
  }

  return parts;
}

export function formatSessionTimestamp(
  iso: string | null | undefined,
  t: (zh: string, en: string) => string,
  nowMs: number = Date.now(),
): string {
  if (!iso) return "";
  const ms = Date.parse(iso);
  if (!Number.isFinite(ms)) return "";
  const diffSec = Math.max(0, Math.floor((nowMs - ms) / 1000));
  if (diffSec < 60) return t("刚刚", "Just now");
  const diffMin = Math.floor(diffSec / 60);
  if (diffMin < 60) return t(`${diffMin} 分钟前`, `${diffMin}m ago`);
  const d = new Date(ms);
  const now = new Date(nowMs);
  const sameDay = d.getFullYear() === now.getFullYear()
    && d.getMonth() === now.getMonth()
    && d.getDate() === now.getDate();
  const hh = String(d.getHours()).padStart(2, "0");
  const mm = String(d.getMinutes()).padStart(2, "0");
  if (sameDay) return `${hh}:${mm}`;
  const mon = d.getMonth() + 1;
  const day = d.getDate();
  return `${mon}/${day} ${hh}:${mm}`;
}

export type AiMarkdownSegment =
  | { kind: "prose"; text: string }
  | { kind: "code"; lang: string; code: string };

const FENCE_OPEN_RE = /^[ \t]{0,3}(`{3,}|~{3,})[ \t]*([^\s`~]*).*$/;

export function splitMarkdownCodeBlocks(markdown: string): AiMarkdownSegment[] {
  const lines = markdown.split(/\r?\n/);
  const segments: AiMarkdownSegment[] = [];
  let proseLines: string[] = [];
  let fenceChar = "";
  let fenceLen = 0;
  let codeLang = "";
  let codeLines: string[] = [];

  const flushProse = () => {
    if (proseLines.length === 0) return;
    const text = proseLines.join("\n");
    proseLines = [];
    if (text.trim().length > 0) {
      segments.push({ kind: "prose", text });
    }
  };

  for (const line of lines) {
    if (!fenceChar) {
      const open = FENCE_OPEN_RE.exec(line);
      if (open) {
        flushProse();
        fenceChar = open[1][0];
        fenceLen = open[1].length;
        codeLang = open[2]?.trim() ?? "";
        codeLines = [];
        continue;
      }
      proseLines.push(line);
    } else {
      const trimmed = line.trim();
      if (
        trimmed.length >= fenceLen
        && trimmed[0] === fenceChar
        && [...trimmed].every(ch => ch === fenceChar)
      ) {
        segments.push({ kind: "code", lang: codeLang, code: codeLines.join("\n") });
        fenceChar = "";
        fenceLen = 0;
        codeLang = "";
        codeLines = [];
      } else {
        codeLines.push(line);
      }
    }
  }

  if (fenceChar) {
    segments.push({ kind: "code", lang: codeLang, code: codeLines.join("\n") });
  } else {
    flushProse();
  }

  return segments;
}
