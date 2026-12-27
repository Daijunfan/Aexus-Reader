export interface ProtectedMathToken {
  readonly display: boolean;
  readonly body: string;
  readonly raw: string;
}

const TOKEN_START = "\uE000AEXUSMATH";
const TOKEN_END = "\uE001";
const TOKEN_REGEX = /\uE000AEXUSMATH(\d+)\uE001/g;

function isAsciiWord(ch: string | undefined): boolean {
  return Boolean(ch && /[A-Za-z0-9]/.test(ch));
}

function isCurrencySpan(body: string, after: string | undefined): boolean {
  if (/\d/.test(after ?? "")) return true;
  return /^\d[\d,.]*\s/.test(body) && !/[\\^_=+\-*/<>(){}[\]]/.test(body);
}

/**
 * Replaces Markdown math spans (`$$...$$` and `$...$`) with Private-Use-Area tokens
 * before `marked.parse()`, while leaving fenced/inline code spans untouched.
 * Prevents Markdown emphasis (`_`, `*`) and backslash escapes from corrupting LaTeX.
 */
export function protectMarkdownMath(source: string): { text: string; tokens: ProtectedMathToken[] } {
  if (!source.includes("$")) return { text: source, tokens: [] };
  const tokens: ProtectedMathToken[] = [];
  let out = "";
  let i = 0;
  let lineStart = true;

  const pushToken = (display: boolean, body: string, raw: string) => {
    const id = tokens.length;
    tokens.push({ display, body, raw });
    out += `${TOKEN_START}${id}${TOKEN_END}`;
  };

  while (i < source.length) {
    // Skip fenced code blocks (``` or ~~~) at start of line.
    if (lineStart) {
      let lead = i;
      while (lead < source.length && lead - i < 3 && source[lead] === " ") lead++;
      const fenceChar = source[lead];
      if (fenceChar === "`" || fenceChar === "~") {
        let fenceEnd = lead;
        while (fenceEnd < source.length && source[fenceEnd] === fenceChar) fenceEnd++;
        const fenceLen = fenceEnd - lead;
        if (fenceLen >= 3) {
          let cursor = source.indexOf("\n", fenceEnd);
          if (cursor < 0) {
            out += source.slice(i);
            return { text: out, tokens };
          }
          cursor += 1;
          while (cursor < source.length) {
            let closeLead = cursor;
            while (closeLead < source.length && closeLead - cursor < 3 && source[closeLead] === " ") closeLead++;
            let closeEnd = closeLead;
            while (closeEnd < source.length && source[closeEnd] === fenceChar) closeEnd++;
            const nextNl = source.indexOf("\n", closeEnd);
            const lineRest = source.slice(closeEnd, nextNl < 0 ? source.length : nextNl);
            if (closeEnd - closeLead >= fenceLen && /^[ \t\r]*$/.test(lineRest)) {
              cursor = nextNl < 0 ? source.length : nextNl + 1;
              break;
            }
            if (nextNl < 0) {
              cursor = source.length;
              break;
            }
            cursor = nextNl + 1;
          }
          out += source.slice(i, cursor);
          i = cursor;
          lineStart = true;
          continue;
        }
      }
    }

    const ch = source[i];
    if (ch === "\n") {
      out += ch;
      i++;
      lineStart = true;
      continue;
    }

    // Skip inline code spans (`...`).
    if (ch === "`") {
      let ticksEnd = i;
      while (ticksEnd < source.length && source[ticksEnd] === "`") ticksEnd++;
      const ticks = source.slice(i, ticksEnd);
      const close = source.indexOf(ticks, ticksEnd);
      if (close >= 0) {
        out += source.slice(i, close + ticks.length);
        i = close + ticks.length;
        lineStart = false;
        continue;
      }
      out += ticks;
      i = ticksEnd;
      lineStart = false;
      continue;
    }

    // Preserve escaped dollar signs for Markdown.
    if (ch === "\\" && source[i + 1] === "$") {
      out += "\\$";
      i += 2;
      lineStart = false;
      continue;
    }

    if (ch !== "$") {
      out += ch;
      i++;
      lineStart = false;
      continue;
    }

    // Display math: $$...$$
    if (source[i + 1] === "$") {
      let close = -1;
      for (let j = i + 2; j + 1 < source.length; j++) {
        if (source[j] === "\\" && j + 1 < source.length) {
          j++;
          continue;
        }
        if (source[j] === "$" && source[j + 1] === "$") {
          close = j;
          break;
        }
      }
      if (close > i + 2) {
        const body = source.slice(i + 2, close);
        pushToken(true, body, source.slice(i, close + 2));
        i = close + 2;
        lineStart = false;
        continue;
      }
      out += "$$";
      i += 2;
      lineStart = false;
      continue;
    }

    // Inline math: $...$
    const prev = i > 0 ? source[i - 1] : undefined;
    const next = source[i + 1];
    if (!next || /\s/.test(next) || isAsciiWord(prev)) {
      out += ch;
      i++;
      lineStart = false;
      continue;
    }
    let close = -1;
    for (let j = i + 1; j < source.length; j++) {
      if (source[j] === "`" || (source[j] === "\n" && source[j + 1] === "\n")) break;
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
      if (!/\s/.test(body[body.length - 1]) && !isCurrencySpan(body, after)) {
        pushToken(false, body, source.slice(i, close + 1));
        i = close + 1;
        lineStart = false;
        continue;
      }
    }

    out += ch;
    i++;
    lineStart = false;
  }

  return { text: out, tokens };
}

export function splitProtectedMathText(
  value: string,
  tokens: readonly ProtectedMathToken[],
): Array<string | ProtectedMathToken> {
  if (!tokens.length || !value.includes(TOKEN_START)) return [value];
  const parts: Array<string | ProtectedMathToken> = [];
  let last = 0;
  TOKEN_REGEX.lastIndex = 0;
  let match: RegExpExecArray | null;
  while ((match = TOKEN_REGEX.exec(value)) !== null) {
    if (match.index > last) parts.push(value.slice(last, match.index));
    const token = tokens[Number(match[1])];
    if (token) parts.push(token);
    last = match.index + match[0].length;
  }
  if (last < value.length) parts.push(value.slice(last));
  return parts;
}
