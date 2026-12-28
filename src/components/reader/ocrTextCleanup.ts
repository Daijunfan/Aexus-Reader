export type OcrLanguagePreset =
  | "auto"
  | "zh-Hans+en"
  | "zh-Hant+en"
  | "en"
  | "ja"
  | "ko";

export const OCR_LANGUAGE_PRESETS: readonly {
  id: OcrLanguagePreset;
  tags: readonly string[];
  labelZh: string;
  labelEn: string;
}[] = [
  { id: "auto", tags: [], labelZh: "自动", labelEn: "Auto" },
  { id: "zh-Hans+en", tags: ["zh-Hans", "en"], labelZh: "中英", labelEn: "ZH+EN" },
  { id: "zh-Hant+en", tags: ["zh-Hant", "en"], labelZh: "繁英", labelEn: "TW+EN" },
  { id: "en", tags: ["en"], labelZh: "English", labelEn: "English" },
  { id: "ja", tags: ["ja"], labelZh: "日本語", labelEn: "日本語" },
  { id: "ko", tags: ["ko"], labelZh: "한국어", labelEn: "한국어" },
];

const HEADING_RE = /^#{1,6}\s/;
const LIST_ITEM_RE = /^(?:[-*+•▪◦‣]\s+|•\S|\d+[.)、]\s+|\([0-9a-zA-Z]+\)\s+|[a-zA-Z][.)]\s+)/;
const BLOCKQUOTE_RE = /^>\s?/;
const HR_RE = /^(?:[-*_]\s*){3,}$/;
const HYPHEN_END_RE = /(?:^|[^-\s])[A-Za-z]-$/;
const LATIN_START_RE = /^[A-Za-z]/;
const CJK_CHAR_RE = /[\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF]/;
const CJK_PUNCT_RE = /[\u3000-\u303F\uFF00-\uFFEF]/;

export function parseOcrLanguageSetting(raw?: string): string[] {
  if (!raw) return [];
  const trimmed = raw.trim();
  if (!trimmed || trimmed.toLowerCase() === "auto") return [];
  const seen = new Set<string>();
  const tags: string[] = [];
  for (const part of trimmed.split(/[,+]+/)) {
    const token = part.trim();
    if (!token || token.toLowerCase() === "auto" || seen.has(token)) continue;
    seen.add(token);
    tags.push(token);
  }
  return tags;
}

export function presetToOcrLanguageSetting(preset: string): string {
  const tags = parseOcrLanguageSetting(preset);
  return tags.length === 0 ? "auto" : tags.join(",");
}

export function resolveOcrLanguagePreset(raw?: string): OcrLanguagePreset {
  const tags = parseOcrLanguageSetting(raw);
  if (tags.length === 0) return "auto";
  const key = tags.join("+");
  const matched = OCR_LANGUAGE_PRESETS.find((item) => item.id === key);
  return matched ? matched.id : "auto";
}

function isHeading(line: string): boolean {
  return HEADING_RE.test(line);
}

function isStandaloneBoundary(line: string): boolean {
  return isHeading(line) || LIST_ITEM_RE.test(line) || BLOCKQUOTE_RE.test(line) || HR_RE.test(line);
}

function isCjkJoin(prev: string, next: string): boolean {
  const lastChar = prev.charAt(prev.length - 1);
  const firstChar = next.charAt(0);
  if (CJK_CHAR_RE.test(lastChar) && CJK_CHAR_RE.test(firstChar)) return true;
  if (CJK_PUNCT_RE.test(lastChar) || CJK_PUNCT_RE.test(firstChar)) return true;
  return false;
}

function joinWrappedLine(prev: string, next: string): string {
  if (HYPHEN_END_RE.test(prev) && LATIN_START_RE.test(next)) {
    return prev.slice(0, -1) + next;
  }
  return isCjkJoin(prev, next) ? prev + next : `${prev} ${next}`;
}

export function cleanOcrText(text: string): string {
  if (!text) return "";
  const normalized = text.replace(/\r\n?/g, "\n");
  const rawLines = normalized.split("\n");
  const output: string[] = [];
  let prevWasHeadingOrHr = false;

  for (const rawLine of rawLines) {
    const line = rawLine.trim();
    if (line.length === 0) {
      if (output.length > 0 && output[output.length - 1] !== "") {
        output.push("");
      }
      prevWasHeadingOrHr = false;
      continue;
    }

    const headingOrHr = isHeading(line) || HR_RE.test(line);
    if (
      output.length === 0 ||
      output[output.length - 1] === "" ||
      prevWasHeadingOrHr ||
      isStandaloneBoundary(line)
    ) {
      output.push(line);
      prevWasHeadingOrHr = headingOrHr;
      continue;
    }

    output[output.length - 1] = joinWrappedLine(output[output.length - 1], line);
    prevWasHeadingOrHr = false;
  }

  while (output.length > 0 && output[output.length - 1] === "") {
    output.pop();
  }
  return output.join("\n");
}
