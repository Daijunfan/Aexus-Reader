import katex from "katex";
import "katex/dist/katex.min.css";

export interface MathToken {
  raw: string;
  tex: string;
  display: boolean;
}

export interface ProtectedMarkdownMath {
  text: string;
  tokens: ReadonlyMap<string, MathToken>;
  pattern: RegExp | null;
}

export type MathSegment =
  | { kind: "text"; text: string }
  | { kind: "math"; raw: string; tex: string; display: boolean };

function hasOddTrailingBackslashes(source: string, index: number): boolean {
  let count = 0;
  for (let i = index - 1; i >= 0 && source[i] === "\\"; i--) count++;
  return count % 2 === 1;
}

function isWordChar(ch: string | undefined): boolean {
  return !!ch && /[A-Za-z0-9]/.test(ch);
}

function looksLikeCurrency(body: string): boolean {
  return /^\d[\d,.]*\s/.test(body) && !/[\\^_=+\-*/<>(){}[\]]/.test(body);
}

function stripBlockquotePrefix(source: string, openIndex: number, tex: string): string {
  if (!tex.includes("\n")) return tex;
  const lineStart = source.lastIndexOf("\n", openIndex - 1) + 1;
  const lead = source.slice(lineStart, openIndex);
  if (!/^[ \t]*(?:>[ \t]?)+$/.test(lead)) return tex;
  return tex.replace(/(\r?\n)[ \t]*(?:>[ \t]?)+/g, "$1");
}

function findClosingDelimiter(source: string, from: number, close: string, allowBlankLine: boolean): number {
  let i = from;
  while (i < source.length) {
    if (!allowBlankLine && source[i] === "\n" && source[i + 1] === "\n") return -1;
    if (source.startsWith(close, i)) {
      if (close.startsWith("\\")) {
        if (!hasOddTrailingBackslashes(source, i)) return i;
      } else if (!hasOddTrailingBackslashes(source, i)) {
        return i;
      }
    }
    i++;
  }
  return -1;
}

function findClosingFence(source: string, from: number, fenceChar: string, fenceLen: number): number {
  let lineStart = from;
  while (lineStart < source.length) {
    const nl = source.indexOf("\n", lineStart);
    const lineEnd = nl < 0 ? source.length : nl;
    const line = source.slice(lineStart, lineEnd);
    const trimmed = line.replace(/^ {0,3}/, "");
    if (trimmed.startsWith(fenceChar.repeat(fenceLen))) {
      let count = 0;
      while (count < trimmed.length && trimmed[count] === fenceChar) count++;
      if (count >= fenceLen && /^[ \t]*$/.test(trimmed.slice(count))) {
        return nl < 0 ? source.length : nl + 1;
      }
    }
    if (nl < 0) return source.length;
    lineStart = nl + 1;
  }
  return source.length;
}

export function protectMarkdownMath(source: string): ProtectedMarkdownMath {
  let prefix = "AEXUSMATH";
  while (source.includes(prefix)) prefix += "X";

  const tokens = new Map<string, MathToken>();
  let nextId = 0;
  let out = "";
  let i = 0;
  let prevLineBlank = true;

  const emitToken = (raw: string, tex: string, display: boolean) => {
    const id = `${prefix}T${nextId++}E`;
    tokens.set(id, { raw, tex, display });
    out += id;
  };

  while (i < source.length) {
    if (i === 0 || source[i - 1] === "\n") {
      const nl = source.indexOf("\n", i);
      const lineEnd = nl < 0 ? source.length : nl;
      const line = source.slice(i, lineEnd);
      if (/^[ \t]*$/.test(line)) {
        out += source.slice(i, nl < 0 ? source.length : nl + 1);
        i = nl < 0 ? source.length : nl + 1;
        prevLineBlank = true;
        continue;
      }
      const fenceMatch = /^( {0,3})(`{3,}|~{3,})([^\n]*)/.exec(line);
      if (fenceMatch) {
        const fence = fenceMatch[2];
        const info = fenceMatch[3];
        if (fence[0] === "~" || !info.includes("`")) {
          const afterOpen = nl < 0 ? source.length : nl + 1;
          const closeEnd = findClosingFence(source, afterOpen, fence[0], fence.length);
          out += source.slice(i, closeEnd);
          i = closeEnd;
          prevLineBlank = true;
          continue;
        }
      }
      if (prevLineBlank && /^(?: {4}|\t)/.test(line)) {
        out += source.slice(i, nl < 0 ? source.length : nl + 1);
        i = nl < 0 ? source.length : nl + 1;
        prevLineBlank = true;
        continue;
      }
      prevLineBlank = false;
    }

    if (source[i] === "`") {
      let ticks = 0;
      while (source[i + ticks] === "`") ticks++;
      let close = -1;
      let j = i + ticks;
      while (j < source.length) {
        if (source[j] === "`") {
          let run = 0;
          while (source[j + run] === "`") run++;
          if (run === ticks) {
            close = j + run;
            break;
          }
          j += run;
        } else {
          j++;
        }
      }
      if (close > 0) {
        out += source.slice(i, close);
        i = close;
        continue;
      }
      out += source.slice(i, i + ticks);
      i += ticks;
      continue;
    }

    if (source[i] === "\\") {
      const next = source[i + 1];
      if (next === "[") {
        const close = findClosingDelimiter(source, i + 2, "\\]", true);
        if (close > i + 2) {
          const body = stripBlockquotePrefix(source, i, source.slice(i + 2, close));
          emitToken(source.slice(i, close + 2), body, true);
          i = close + 2;
          continue;
        }
      }
      if (next === "(") {
        const close = findClosingDelimiter(source, i + 2, "\\)", false);
        if (close > i + 2) {
          emitToken(source.slice(i, close + 2), source.slice(i + 2, close), false);
          i = close + 2;
          continue;
        }
      }
      if (next && /[!"#$%&'()*+,\-./:;<=>?@[\\\]^_`{|}~]/.test(next)) {
        out += source.slice(i, i + 2);
        i += 2;
        continue;
      }
      out += source[i++];
      continue;
    }

    if (source[i] === "$") {
      if (source[i + 1] === "$") {
        const close = findClosingDelimiter(source, i + 2, "$$", true);
        if (close > i + 2) {
          const body = stripBlockquotePrefix(source, i, source.slice(i + 2, close));
          emitToken(source.slice(i, close + 2), body, true);
          i = close + 2;
          continue;
        }
        out += "$$";
        i += 2;
        continue;
      }

      const prev = i > 0 ? source[i - 1] : undefined;
      const next = source[i + 1];
      if (!next || /\s/.test(next) || isWordChar(prev)) {
        out += source[i++];
        continue;
      }
      let close = -1;
      for (let j = i + 1; j < source.length; j++) {
        if (source[j] === "\n") break;
        if (source[j] === "\\" && j + 1 < source.length) {
          j++;
          continue;
        }
        if (source[j] === "$") {
          close = j;
          break;
        }
      }
      if (close > i + 1) {
        const body = source.slice(i + 1, close);
        const after = source[close + 1];
        if (!/\s/.test(body[body.length - 1]) && !/\d/.test(after ?? "") && !looksLikeCurrency(body)) {
          emitToken(source.slice(i, close + 1), body, false);
          i = close + 1;
          continue;
        }
      }
    }

    out += source[i++];
  }

  const pattern = tokens.size ? new RegExp(`(${prefix}T\\d+E)`, "g") : null;
  return { text: out, tokens, pattern };
}

export function splitInlineDollarMath(value: string): MathSegment[] {
  if (!value.includes("$") && !value.includes("\\(") && !value.includes("\\[")) {
    return value ? [{ kind: "text", text: value }] : [];
  }
  const segments: MathSegment[] = [];
  let i = 0;
  let plain = "";
  const flushPlain = () => {
    if (plain) {
      segments.push({ kind: "text", text: plain });
      plain = "";
    }
  };

  while (i < value.length) {
    if (value[i] === "\\" && (value[i + 1] === "\\" || value[i + 1] === "$")) {
      plain += value[i + 1];
      i += 2;
      continue;
    }
    if (value[i] === "\\" && value[i + 1] === "[") {
      const close = findClosingDelimiter(value, i + 2, "\\]", true);
      if (close > i + 2) {
        flushPlain();
        segments.push({ kind: "math", raw: value.slice(i, close + 2), tex: value.slice(i + 2, close), display: true });
        i = close + 2;
        continue;
      }
    }
    if (value[i] === "\\" && value[i + 1] === "(") {
      const close = findClosingDelimiter(value, i + 2, "\\)", false);
      if (close > i + 2) {
        flushPlain();
        segments.push({ kind: "math", raw: value.slice(i, close + 2), tex: value.slice(i + 2, close), display: false });
        i = close + 2;
        continue;
      }
    }
    if (value[i] !== "$") {
      plain += value[i++];
      continue;
    }
    if (value[i + 1] === "$") {
      const close = value.indexOf("$$", i + 2);
      if (close > i + 2) {
        flushPlain();
        segments.push({ kind: "math", raw: value.slice(i, close + 2), tex: value.slice(i + 2, close), display: true });
        i = close + 2;
        continue;
      }
      plain += "$$";
      i += 2;
      continue;
    }
    const prev = i > 0 ? value[i - 1] : undefined;
    const next = value[i + 1];
    if (!next || /\s/.test(next) || isWordChar(prev)) {
      plain += value[i++];
      continue;
    }
    let close = -1;
    for (let j = i + 1; j < value.length; j++) {
      if (value[j] === "\n") break;
      if (value[j] === "\\" && j + 1 < value.length) {
        j++;
        continue;
      }
      if (value[j] === "$") {
        close = j;
        break;
      }
    }
    if (close > i + 1) {
      const body = value.slice(i + 1, close);
      const after = value[close + 1];
      if (!/\s/.test(body[body.length - 1]) && !/\d/.test(after ?? "") && !looksLikeCurrency(body)) {
        flushPlain();
        segments.push({ kind: "math", raw: value.slice(i, close + 1), tex: body, display: false });
        i = close + 1;
        continue;
      }
    }
    plain += value[i++];
  }
  flushPlain();
  return segments;
}

export function restoreProtectedMathRaw(
  value: string,
  protectedMath?: Pick<ProtectedMarkdownMath, "tokens" | "pattern">,
): string {
  if (!protectedMath?.pattern || !protectedMath.tokens.size) return value;
  return value.replace(protectedMath.pattern, token => protectedMath.tokens.get(token)?.raw ?? token);
}

export function splitProtectedMathSegments(
  value: string,
  protectedMath?: Pick<ProtectedMarkdownMath, "tokens" | "pattern">,
): MathSegment[] {
  if (!protectedMath?.pattern || !protectedMath.tokens.size) {
    return splitInlineDollarMath(value);
  }
  const parts = value.split(protectedMath.pattern);
  const out: MathSegment[] = [];
  for (const part of parts) {
    if (!part) continue;
    const token = protectedMath.tokens.get(part);
    if (token) {
      out.push({ kind: "math", raw: token.raw, tex: token.tex, display: token.display });
    } else {
      out.push(...splitInlineDollarMath(part));
    }
  }
  return out;
}

export function renderMathHtml(tex: string, displayMode: boolean): string {
  return katex.renderToString(tex, { displayMode, throwOnError: false, trust: false, errorColor: "var(--katex-error-color, var(--status-danger, #cc0000))" });
}

export function appendProtectedMathNodes(
  value: string,
  to: Node,
  protectedMath?: Pick<ProtectedMarkdownMath, "tokens" | "pattern">,
): void {
  const segments = splitProtectedMathSegments(value, protectedMath);
  for (const segment of segments) {
    if (segment.kind === "text") {
      to.appendChild(document.createTextNode(segment.text));
      continue;
    }
    const math = document.createElement("span");
    math.dataset.readerMathSource = segment.raw;
    katex.render(segment.tex, math, { displayMode: segment.display, throwOnError: false, trust: false, errorColor: "var(--katex-error-color, var(--status-danger, #cc0000))" });
    to.appendChild(math);
  }
}
