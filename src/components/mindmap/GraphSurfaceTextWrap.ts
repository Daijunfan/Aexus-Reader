const CJK_BREAK_RE = /^[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]$/u;
const TOKEN_RE = /\s+|[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]|[^\s\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}-]+-?|-/gu;

function tokenizeParagraph(paragraph: string): string[] {
  return paragraph.match(TOKEN_RE) ?? [];
}

function isWhitespaceToken(token: string): boolean {
  return /^\s+$/.test(token);
}

export function wrapCanvasText(
  measure: (text: string) => number,
  value: string,
  maxWidth: number,
  rows: number,
): string[] {
  const result: string[] = [];
  const limit = Math.max(1, rows);
  const fullTolerance = Math.max(1, maxWidth * 0.025);

  const push = (line: string): boolean => {
    result.push(line);
    return result.length >= limit;
  };

  for (const paragraph of value.split(/\r?\n/)) {
    if (measure(paragraph) <= maxWidth + fullTolerance) {
      if (push(paragraph.trimEnd())) break;
      continue;
    }

    let line = "";
    let full = false;
    for (const token of tokenizeParagraph(paragraph)) {
      if (isWhitespaceToken(token)) {
        if (!line) continue;
        if (measure(line + token) <= maxWidth + 1) {
          line += token;
        } else {
          full = push(line.trimEnd());
          line = "";
          if (full) break;
        }
        continue;
      }

      const candidate = line + token;
      if (measure(candidate) <= maxWidth + 1) {
        line = candidate;
        continue;
      }

      if (line) {
        full = push(line.trimEnd());
        line = "";
        if (full) break;
      }

      if (measure(token) <= maxWidth + 1 || CJK_BREAK_RE.test(token)) {
        line = token;
        continue;
      }

      for (const ch of token) {
        const next = line + ch;
        if (line && measure(next) > maxWidth + 1) {
          full = push(line.trimEnd());
          line = "";
          if (full) break;
        }
        line += ch;
      }
      if (full) break;
    }

    if (full) break;
    if (line || !paragraph) {
      if (push(line.trimEnd())) break;
    }
  }

  return result;
}
