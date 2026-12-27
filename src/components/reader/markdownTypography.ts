export const MARKDOWN_LATIN_FONT_KEY = "reader.markdown-latin-font";
export const MARKDOWN_CJK_FONT_KEY = "reader.markdown-cjk-font";
export const MARKDOWN_CODE_FONT_KEY = "reader.markdown-code-font";
export const MARKDOWN_FALLBACK_FONT_KEY = "reader.markdown-font-fallback";
export const MARKDOWN_WIDTH_KEY = "reader.markdown-width";
export const UI_LATIN_FONT_KEY = "ui.latin-font";
export const UI_CJK_FONT_KEY = "ui.cjk-font";

export const MARKDOWN_WIDTH_MIN = 55;
export const MARKDOWN_WIDTH_DEFAULT = 75;
export const MARKDOWN_WIDTH_FULL = 165;

export interface FontPresetOption {
  readonly id: string;
  readonly zh: string;
  readonly en: string;
  readonly stack: string;
}

export const LATIN_FONT_PRESETS: readonly FontPresetOption[] = [
  { id: "auto", zh: "自动（跟随兜底）", en: "Auto (Fallback)", stack: "" },
  { id: "system-sans", zh: "系统无衬线 (SF Pro / Segoe UI)", en: "System Sans (SF Pro / Segoe UI)", stack: '-apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI"' },
  { id: "inter", zh: "Inter", en: "Inter", stack: '"Inter", "SF Pro Text", "Segoe UI"' },
  { id: "helvetica", zh: "Helvetica Neue / Arial", en: "Helvetica Neue / Arial", stack: '"Helvetica Neue", Helvetica, Arial' },
  { id: "georgia", zh: "Georgia / Cambria", en: "Georgia / Cambria", stack: 'Georgia, Cambria, "Times New Roman"' },
  { id: "times", zh: "Times New Roman", en: "Times New Roman", stack: '"Times New Roman", Times, Georgia' },
  { id: "palatino", zh: "Palatino", en: "Palatino", stack: 'Palatino, "Palatino Linotype", Georgia' },
  { id: "mono", zh: "等宽 (JetBrains Mono / Consolas)", en: "Monospace (JetBrains Mono / Consolas)", stack: '"JetBrains Mono", "SFMono-Regular", Menlo, Consolas' },
];

export const CJK_FONT_PRESETS: readonly FontPresetOption[] = [
  { id: "auto", zh: "自动（跟随兜底）", en: "Auto (Fallback)", stack: "" },
  { id: "system-sans", zh: "系统黑体 (苹方 / 微软雅黑)", en: "System CJK Sans (PingFang / YaHei)", stack: '"PingFang SC", "Hiragino Sans GB", "Microsoft YaHei UI", "Microsoft YaHei"' },
  { id: "noto-sans", zh: "思源黑体 (Noto Sans CJK)", en: "Noto Sans CJK SC", stack: '"Noto Sans CJK SC", "Source Han Sans SC", "PingFang SC", "Microsoft YaHei UI"' },
  { id: "noto-serif", zh: "思源宋体 (Noto Serif CJK)", en: "Noto Serif CJK SC", stack: '"Noto Serif CJK SC", "Source Han Serif SC", "Songti SC", "SimSun"' },
  { id: "songti", zh: "宋体 (Songti / SimSun)", en: "Songti / SimSun", stack: '"Songti SC", "STSong", "SimSun", "Noto Serif CJK SC"' },
  { id: "kaiti", zh: "楷体 (Kaiti / 楷体)", en: "Kaiti", stack: '"Kaiti SC", "STKaiti", "KaiTi", "LXGW WenKai"' },
  { id: "fangsong", zh: "仿宋 (FangSong)", en: "FangSong", stack: '"STFangsong", "FangSong", "Songti SC"' },
  { id: "lxgw", zh: "霞鹜文楷 (LXGW WenKai)", en: "LXGW WenKai", stack: '"LXGW WenKai", "LXGW WenKai Screen", "Kaiti SC", "KaiTi"' },
  { id: "heiti", zh: "黑体 (Heiti / SimHei)", en: "Heiti / SimHei", stack: '"Heiti SC", "STHeiti", "SimHei", "Microsoft YaHei UI"' },
];

export const CODE_FONT_PRESETS: readonly FontPresetOption[] = [
  { id: "auto", zh: "自动（默认等宽 + 中文字体）", en: "Auto (Default Mono + CJK)", stack: "" },
  { id: "cascadia", zh: "Cascadia Code / Mono", en: "Cascadia Code / Mono", stack: '"Cascadia Code", "Cascadia Mono", Consolas' },
  { id: "jetbrains", zh: "JetBrains Mono", en: "JetBrains Mono", stack: '"JetBrains Mono", "Cascadia Code", Consolas' },
  { id: "fira-code", zh: "Fira Code", en: "Fira Code", stack: '"Fira Code", "Cascadia Code", Consolas' },
  { id: "sf-mono", zh: "SF Mono / Menlo", en: "SF Mono / Menlo", stack: '"SF Mono", Menlo, Monaco, Consolas' },
  { id: "consolas", zh: "Consolas", en: "Consolas", stack: 'Consolas, "Courier New"' },
  { id: "source-code", zh: "Source Code Pro", en: "Source Code Pro", stack: '"Source Code Pro", Menlo, Consolas' },
];

export const FALLBACK_FONT_PRESETS = [
  {
    id: "sans",
    zh: "无衬线兜底 (Sans-serif)",
    en: "Sans-serif fallback",
    stack: '-apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei UI", "Noto Sans CJK SC", sans-serif',
  },
  {
    id: "serif",
    zh: "衬线兜底 (Serif)",
    en: "Serif fallback",
    stack: 'Georgia, Cambria, "Times New Roman", "Songti SC", "Noto Serif CJK SC", "STSong", "SimSun", serif',
  },
  {
    id: "mono",
    zh: "等宽兜底 (Monospace)",
    en: "Monospace fallback",
    stack: '"Cascadia Code", "JetBrains Mono", "SF Mono", Menlo, Consolas, ui-monospace, "PingFang SC", "Microsoft YaHei UI", monospace',
  },
] as const;

export type MarkdownFallbackId = (typeof FALLBACK_FONT_PRESETS)[number]["id"];

const DEFAULT_CODE_LATIN_STACK = '"Cascadia Code", "JetBrains Mono", "SF Mono", Menlo, Consolas, ui-monospace';
const DEFAULT_CODE_CJK_FALLBACK = '"PingFang SC", "Hiragino Sans GB", "Microsoft YaHei UI", "Noto Sans CJK SC", monospace';
const GENERIC_FAMILIES = new Set(["serif", "sans-serif", "monospace", "cursive", "fantasy", "system-ui", "ui-sans-serif", "ui-serif", "ui-monospace", "ui-rounded"]);
const LATIN_BY_ID = new Map(LATIN_FONT_PRESETS.map(item => [item.id, item]));
const CJK_BY_ID = new Map(CJK_FONT_PRESETS.map(item => [item.id, item]));
const CODE_BY_ID = new Map(CODE_FONT_PRESETS.map(item => [item.id, item]));
const FALLBACK_BY_ID = new Map<string, (typeof FALLBACK_FONT_PRESETS)[number]>(FALLBACK_FONT_PRESETS.map(item => [item.id, item]));

export function sanitizeFontName(raw: string | undefined): string {
  const cleaned = (raw ?? "").trim().replace(/[\u0000-\u001f\u007f;{}<>"'\\]/g, "").slice(0, 120).trim();
  return cleaned.length === 0 || cleaned.toLowerCase() === "auto" ? "auto" : cleaned;
}

export function isLatinPreset(value: string): boolean {
  return LATIN_BY_ID.has(value);
}

export function isCjkPreset(value: string): boolean {
  return CJK_BY_ID.has(value);
}

export function isCodePreset(value: string): boolean {
  return CODE_BY_ID.has(value);
}

export function resolveFallbackId(value: string | undefined): MarkdownFallbackId {
  const key = (value ?? "").trim().toLowerCase();
  return FALLBACK_BY_ID.has(key) ? (key as MarkdownFallbackId) : "sans";
}

function quoteCustomFamily(name: string): string {
  return name
    .split(",")
    .map(part => part.trim())
    .filter(Boolean)
    .map(part => GENERIC_FAMILIES.has(part.toLowerCase()) ? part.toLowerCase() : `"${part}"`)
    .join(", ");
}

function resolveSegment(value: string | undefined, presets: Map<string, FontPresetOption>): string {
  const clean = sanitizeFontName(value);
  if (clean === "auto") return "";
  const preset = presets.get(clean);
  return preset ? preset.stack : quoteCustomFamily(clean);
}

function mergeFontSegments(segments: string[]): string {
  const seen = new Set<string>();
  const families: string[] = [];
  for (const segment of segments) {
    if (!segment) continue;
    for (const part of segment.split(",")) {
      const token = part.trim();
      if (!token) continue;
      const key = token.replace(/^"|"$/g, "").toLowerCase();
      if (seen.has(key)) continue;
      seen.add(key);
      families.push(token);
    }
  }
  return families.join(", ");
}

export function composeMarkdownFontFamily(latin?: string, cjk?: string, fallback?: string): string {
  const fallbackPreset = FALLBACK_BY_ID.get(resolveFallbackId(fallback)) ?? FALLBACK_FONT_PRESETS[0];
  return mergeFontSegments([
    resolveSegment(latin, LATIN_BY_ID),
    resolveSegment(cjk, CJK_BY_ID),
    fallbackPreset.stack,
  ]);
}

export function composeMarkdownCodeFontFamily(code?: string, cjk?: string): string {
  const codeSegment = resolveSegment(code, CODE_BY_ID);
  const cjkSegment = resolveSegment(cjk, CJK_BY_ID);
  return mergeFontSegments([
    codeSegment,
    DEFAULT_CODE_LATIN_STACK,
    cjkSegment,
    DEFAULT_CODE_CJK_FALLBACK,
  ]);
}

export function composeUiFontFamily(latin?: string, cjk?: string): string | null {
  const latinClean = sanitizeFontName(latin);
  const cjkClean = sanitizeFontName(cjk);
  if (latinClean === "auto" && cjkClean === "auto") return null;
  return mergeFontSegments([
    resolveSegment(latinClean, LATIN_BY_ID),
    resolveSegment(cjkClean, CJK_BY_ID),
    FALLBACK_FONT_PRESETS[0].stack,
  ]);
}

export function applyUiTypography(settings: Record<string, string>) {
  if (typeof document === "undefined") return;
  const family = composeUiFontFamily(
    settings[UI_LATIN_FONT_KEY] ?? settings["ui.latin_font"],
    settings[UI_CJK_FONT_KEY] ?? settings["ui.cjk_font"],
  );
  const root = document.documentElement;
  if (family) root.style.setProperty("--font-sans", family);
  else root.style.removeProperty("--font-sans");
}

export function resolveMarkdownWidth(raw: string | number | undefined): number {
  const n = typeof raw === "number" ? raw : Number(raw);
  if (!Number.isFinite(n)) return MARKDOWN_WIDTH_DEFAULT;
  return Math.max(MARKDOWN_WIDTH_MIN, Math.min(MARKDOWN_WIDTH_FULL, Math.round(n)));
}

export function formatMarkdownMaxWidth(width: number): string {
  const clamped = resolveMarkdownWidth(width);
  return clamped >= MARKDOWN_WIDTH_FULL ? "100%" : `min(100%, ${clamped}ch)`;
}

export function readUiTypography(settings: Record<string, string>) {
  const latinFont = sanitizeFontName(settings[UI_LATIN_FONT_KEY] ?? settings["ui.latin_font"]);
  const cjkFont = sanitizeFontName(settings[UI_CJK_FONT_KEY] ?? settings["ui.cjk_font"]);
  return {
    latinFont,
    cjkFont,
    fontFamily: composeUiFontFamily(latinFont, cjkFont) ?? FALLBACK_FONT_PRESETS[0].stack,
  };
}

export function readMarkdownTypography(settings: Record<string, string>) {
  const latinFont = sanitizeFontName(settings[MARKDOWN_LATIN_FONT_KEY] ?? settings["reader.markdown_latin_font"]);
  const cjkFont = sanitizeFontName(settings[MARKDOWN_CJK_FONT_KEY] ?? settings["reader.markdown_cjk_font"]);
  const codeFont = sanitizeFontName(settings[MARKDOWN_CODE_FONT_KEY] ?? settings["reader.markdown_code_font"]);
  const fallback = resolveFallbackId(settings[MARKDOWN_FALLBACK_FONT_KEY] ?? settings["reader.markdown_font_fallback"]);
  const width = resolveMarkdownWidth(settings[MARKDOWN_WIDTH_KEY] ?? settings["reader.markdown_width"]);
  return {
    latinFont,
    cjkFont,
    codeFont,
    fallback,
    fontFamily: composeMarkdownFontFamily(latinFont, cjkFont, fallback),
    codeFontFamily: composeMarkdownCodeFontFamily(codeFont, cjkFont),
    width,
    maxWidth: formatMarkdownMaxWidth(width),
  };
}
