export interface ClozePart { text: string; group?: number; hint?: string; index: number }

interface Span { start: number; end: number; group: number; text: string; hint?: string }

const SCOPE_NAMESPACES = new Set([
  "std", "alloc", "crate", "Self", "fmt", "io", "fs", "mem", "ptr", "sync", "ops", "iter",
  "env", "cv", "Eigen", "tokio", "serde", "chrono", "regex", "anyhow", "rusqlite", "tauri",
  "Vec", "HashMap", "BTreeMap", "HashSet", "BTreeSet", "Rc", "RefCell", "Mutex", "PathBuf",
  "Uuid",
]);

const CSS_PSEUDO_ELEMENTS = new Set([
  "before", "after", "first-line", "first-letter", "selection", "placeholder", "marker",
  "backdrop", "part", "slotted",
]);

function isAsciiIdentChar(code: number): boolean {
  return (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122) || code === 95;
}

function isAsciiIdent(s: string): boolean {
  if (!s.length) return false;
  const c0 = s.charCodeAt(0);
  if (!((c0 >= 65 && c0 <= 90) || (c0 >= 97 && c0 <= 122) || c0 === 95)) return false;
  for (let i = 1; i < s.length; i++) if (!isAsciiIdentChar(s.charCodeAt(i))) return false;
  return true;
}

function findFencedCodeEnd(text: string, lineStart: number): number {
  const len = text.length;
  let i = lineStart, spaces = 0;
  while (i < len && text[i] === " " && spaces < 3) { i++; spaces++; }
  if (i >= len || (text[i] !== "`" && text[i] !== "~")) return -1;
  const fenceChar = text[i];
  const fenceStart = i;
  while (i < len && text[i] === fenceChar) i++;
  const fenceLen = i - fenceStart;
  if (fenceLen < 3) return -1;
  let lineEnd = i;
  while (lineEnd < len && text[lineEnd] !== "\n") {
    if (fenceChar === "`" && text[lineEnd] === "`") return -1;
    lineEnd++;
  }
  let cursor = lineEnd < len ? lineEnd + 1 : len;
  while (cursor < len) {
    let j = cursor, lead = 0;
    while (j < len && text[j] === " " && lead < 3) { j++; lead++; }
    const closeStart = j;
    while (j < len && text[j] === fenceChar) j++;
    if (j - closeStart >= fenceLen) {
      while (j < len && (text[j] === " " || text[j] === "\t" || text[j] === "\r")) j++;
      if (j === len || text[j] === "\n") return j < len ? j + 1 : len;
    }
    while (cursor < len && text[cursor] !== "\n") cursor++;
    if (cursor < len) cursor++;
  }
  return len;
}

function findInlineCodeEnd(text: string, pos: number): number {
  const len = text.length;
  let tickLen = 0;
  while (pos + tickLen < len && text[pos + tickLen] === "`") tickLen++;
  if (!tickLen) return -1;
  let j = pos + tickLen;
  while (j < len) {
    if (text[j] === "`") {
      const runStart = j;
      while (j < len && text[j] === "`") j++;
      if (j - runStart === tickLen) return j;
    } else {
      j++;
    }
  }
  return -1;
}

function isScopeSegment(seg: string): boolean {
  const lt = seg.indexOf("<");
  if (lt >= 0) return seg.endsWith(">") && isAsciiIdent(seg.slice(0, lt));
  return isAsciiIdent(seg);
}

function isScopePath(left: string): boolean {
  if (!left.length || /\s/.test(left)) return false;
  const trimmed = left.startsWith("::") ? left.slice(2) : left;
  return !!trimmed.length && trimmed.split("::").every(isScopeSegment);
}

function isCjkOrFullwidth(code: number): boolean {
  return (code >= 0x3000 && code <= 0x303f)
    || (code >= 0x3400 && code <= 0x4dbf)
    || (code >= 0x4e00 && code <= 0x9fff)
    || (code >= 0xf900 && code <= 0xfaff)
    || (code >= 0xff00 && code <= 0xffef);
}

function isAsciiDigit(code: number): boolean {
  return code >= 48 && code <= 57;
}

function isAsciiAlpha(code: number): boolean {
  return (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

function isCurrencyAfterNumber(text: string, start: number): boolean {
  if (start >= text.length || !isAsciiDigit(text.charCodeAt(start))) return false;
  let k = start;
  while (k < text.length) {
    if (isAsciiDigit(text.charCodeAt(k))) {
      k++;
    } else if ((text[k] === "." || text[k] === ",") && k + 1 < text.length && isAsciiDigit(text.charCodeAt(k + 1))) {
      k += 2;
    } else {
      break;
    }
  }
  if (k >= text.length) return true;
  const next = text[k];
  const nextCode = text.charCodeAt(k);
  if (isCjkOrFullwidth(nextCode)) return true;
  if (":;?)]}\"'".includes(next)) return true;
  if (next === "," || next === ".") {
    let m = k + 1;
    while (m < text.length && text[m] === " ") m++;
    return m >= text.length || (!isAsciiDigit(text.charCodeAt(m)) && text[m] !== "\\");
  }
  if (next === " " || next === "\t") {
    let m = k + 1;
    while (m < text.length && (text[m] === " " || text[m] === "\t")) m++;
    if (m >= text.length) return true;
    const afterCode = text.charCodeAt(m);
    if (isCjkOrFullwidth(afterCode)) return true;
    if (isAsciiAlpha(afterCode) && m + 1 < text.length && isAsciiAlpha(text.charCodeAt(m + 1))) {
      return true;
    }
  }
  return false;
}

function findDoubleDollarEnd(text: string, start: number): number {
  const len = text.length;
  let i = start;
  while (i + 1 < len) {
    if (text[i] === "\\") { i += 2; continue; }
    if (text[i] === "$" && text[i + 1] === "$") return i;
    i++;
  }
  return -1;
}

function findSingleDollarEnd(text: string, start: number): number {
  const len = text.length;
  if (start >= len || text[start] === "$" || /\s/.test(text[start])) return -1;
  if (isCurrencyAfterNumber(text, start)) return -1;
  let i = start;
  while (i < len) {
    const ch = text[i];
    if (ch === "\n" || ch === "\r") return -1;
    if (ch === "\\") { i += 2; continue; }
    if (ch === "$") {
      if (i > start && !/\s/.test(text[i - 1]) && !(i + 1 < len && isAsciiDigit(text.charCodeAt(i + 1)))) {
        return i;
      }
      return -1;
    }
    i++;
  }
  return -1;
}

function isScopeSeparator(left: string, right: string): boolean {
  if (!isScopePath(left) || !right.length) return false;
  const c0 = right.charCodeAt(0);
  if (!isAsciiIdentChar(c0)) return false;
  if (!/\s/.test(right)) {
    if (((c0 >= 65 && c0 <= 90) || (c0 >= 97 && c0 <= 122) || c0 === 95)
      && /[()<>[\];]|->|::/.test(right)) {
      return true;
    }
    if (CSS_PSEUDO_ELEMENTS.has(right)) return true;
  }
  if (isAsciiIdent(right)) {
    const sep = left.lastIndexOf("::");
    const leftSeg = sep >= 0 ? left.slice(sep + 2) : left;
    if (SCOPE_NAMESPACES.has(leftSeg) || sep >= 0) return true;
  }
  return false;
}

function splitAnswerAndHint(inner: string): { answer: string; hint?: string } {
  const len = inner.length;
  const positions: number[] = [];
  let i = 0, braceDepth = 0;
  while (i < len) {
    const ch = inner[i];
    if (ch === "\\") { i += 2; continue; }
    if (ch === "`") {
      const end = findInlineCodeEnd(inner, i);
      if (end >= 0) { i = end; continue; }
    }
    if (ch === "$") {
      if (i + 1 < len && inner[i + 1] === "$") {
        const end = findDoubleDollarEnd(inner, i + 2);
        if (end >= 0 && inner.slice(i + 2, end).trim().length > 0) {
          i = end + 2;
          continue;
        }
        i += 2;
        continue;
      }
      const end = findSingleDollarEnd(inner, i + 1);
      if (end >= 0) { i = end + 1; continue; }
      i++;
      continue;
    }
    if (ch === "{") { braceDepth++; i++; continue; }
    if (ch === "}") { if (braceDepth > 0) braceDepth--; i++; continue; }
    if (braceDepth === 0 && ch === ":" && i + 1 < len && inner[i + 1] === ":") {
      positions.push(i);
      i += 2;
      continue;
    }
    i++;
  }
  if (!positions.length) return { answer: inner };
  const pos = positions[positions.length - 1];
  const left = inner.slice(0, pos);
  const right = inner.slice(pos + 2);
  if (isScopeSeparator(left, right)) return { answer: inner };
  const trimmed = right.trim();
  return { answer: left, hint: trimmed || undefined };
}

function tryParseBracedCloze(raw: string, pos: number): { end: number; span?: Span } | null {
  const len = raw.length;
  if (pos + 6 > len || raw[pos] !== "{" || raw[pos + 1] !== "{") return null;
  const c = raw[pos + 2];
  if (c !== "c" && c !== "C") return null;
  const numStart = pos + 3;
  const d0 = raw.charCodeAt(numStart);
  if (d0 < 49 || d0 > 57) return null;
  let numEnd = numStart + 1;
  while (numEnd < len && numEnd - numStart < 3) {
    const d = raw.charCodeAt(numEnd);
    if (d < 48 || d > 57) break;
    numEnd++;
  }
  if (numEnd + 1 >= len || raw[numEnd] !== ":" || raw[numEnd + 1] !== ":") return null;
  const group = Number(raw.slice(numStart, numEnd));
  const contentStart = numEnd + 2;
  let j = contentStart, braceDepth = 0;
  while (j < len) {
    const ch = raw[j];
    if (ch === "\\") { j += 2; continue; }
    if (ch === "`") {
      const end = findInlineCodeEnd(raw, j);
      if (end >= 0) { j = end; continue; }
    }
    if (ch === "{") { braceDepth++; j++; continue; }
    if (ch === "}") {
      if (braceDepth > 0) { braceDepth--; j++; continue; }
      if (j + 1 < len && raw[j + 1] === "}") {
        const inner = raw.slice(contentStart, j);
        const { answer, hint } = splitAnswerAndHint(inner);
        return {
          end: j + 2,
          span: answer.trim() ? { start: pos, end: j + 2, group, text: answer, hint } : undefined,
        };
      }
    }
    j++;
  }
  return null;
}

function tryParseHighlightCloze(raw: string, pos: number): { end: number; span: Span } | null {
  const len = raw.length;
  if (pos + 4 > len || raw[pos] !== "=" || raw[pos + 1] !== "=") return null;
  if (pos > 0 && raw[pos - 1] === "=") return null;
  if (pos + 2 < len && raw[pos + 2] === "=") return null;
  const contentStart = pos + 2;
  if (/\s/.test(raw[contentStart])) return null;
  if (pos > 0) {
    const before = raw[pos - 1];
    if (before === ")" || before === "]"
      || (isAsciiIdentChar(before.charCodeAt(0))
        && (isAsciiIdentChar(raw.charCodeAt(contentStart)) || raw[contentStart] === "(" || raw[contentStart] === "["))) {
      return null;
    }
  }
  let j = contentStart;
  while (j < len) {
    const ch = raw[j];
    if (ch === "\n" || ch === "\r") return null;
    if (ch === "=" && j + 1 < len && raw[j + 1] === "=") {
      if (j + 2 < len && raw[j + 2] === "=") return null;
      const content = raw.slice(contentStart, j);
      if (!content.length || /\s/.test(content[content.length - 1])) return null;
      const afterPos = j + 2;
      if (afterPos < len) {
        const after = raw[afterPos];
        if (after === "(" || after === "["
          || ((isAsciiIdentChar(raw.charCodeAt(j - 1)) || raw[j - 1] === ")" || raw[j - 1] === "]")
            && isAsciiIdentChar(after.charCodeAt(0)))) {
          return null;
        }
      }
      if ((content.includes("&&") || content.includes("||"))
        && ((pos > 0 && (isAsciiIdentChar(raw.charCodeAt(pos - 1)) || raw[pos - 1] === ")" || raw[pos - 1] === "]"))
          || (afterPos < len && (isAsciiIdentChar(raw.charCodeAt(afterPos)) || "([!-".includes(raw[afterPos]))))) {
        return null;
      }
      const answer = content.trim();
      if (!answer) return null;
      return { end: afterPos, span: { start: pos, end: afterPos, group: 0, text: answer } };
    }
    j++;
  }
  return null;
}

function tryParseSpanCloze(raw: string, pos: number): { end: number; span: Span } | null {
  if (raw.slice(pos, pos + 5).toLowerCase() !== "<span") return null;
  const next = raw[pos + 5];
  if (next !== ">" && (!next || !/\s/.test(next))) return null;
  const openEnd = raw.indexOf(">", pos + 5);
  if (openEnd < 0) return null;
  const attrs = raw.slice(pos + 5, openEnd);
  const classes = /\bclass\s*=\s*(?:"([^"]+)"|'([^']+)')/i.exec(attrs);
  if (!classes || !(classes[1] ?? classes[2]).split(/[\t\n\v\f\r ]+/).some(c => c.toLowerCase() === "cloze")) {
    return null;
  }
  const bodyStart = openEnd + 1;
  const closeLt = raw.indexOf("<", bodyStart);
  if (closeLt < 0) return null;
  const body = raw.slice(bodyStart, closeLt);
  if (body.includes(">")) return null;
  if (raw.slice(closeLt, closeLt + 6).toLowerCase() !== "</span") return null;
  let j = closeLt + 6;
  while (j < raw.length && /\s/.test(raw[j])) j++;
  if (raw[j] !== ">") return null;
  const answer = body.trim();
  if (!answer) return null;
  const end = j + 1;
  return { end, span: { start: pos, end, group: 0, text: answer } };
}

function scanCodeRegionForExplicitClozes(raw: string, start: number, end: number, out: Span[]): void {
  const slice = raw.slice(0, end);
  let i = start;
  while (i < end) {
    if (raw[i] === "{" && i + 1 < end && raw[i + 1] === "{") {
      const parsed = tryParseBracedCloze(slice, i);
      if (parsed) {
        if (parsed.span) out.push(parsed.span);
        i = parsed.end;
        continue;
      }
      i += 2;
      continue;
    }
    i++;
  }
}

export function splitClozes(raw: string): ClozePart[] {
  const spans: Span[] = [];
  let i = 0, atLineStart = true;
  const len = raw.length;
  while (i < len) {
    if (atLineStart) {
      const fenceEnd = findFencedCodeEnd(raw, i);
      if (fenceEnd >= 0) {
        scanCodeRegionForExplicitClozes(raw, i, fenceEnd, spans);
        i = fenceEnd;
        atLineStart = true;
        continue;
      }
    }
    const ch = raw[i];
    if (ch === "\n") { i++; atLineStart = true; continue; }
    atLineStart = false;
    if (ch === "`") {
      const end = findInlineCodeEnd(raw, i);
      if (end >= 0) {
        scanCodeRegionForExplicitClozes(raw, i, end, spans);
        i = end;
        continue;
      }
      while (i < len && raw[i] === "`") i++;
      continue;
    }
    if (ch === "{" && i + 1 < len && raw[i + 1] === "{") {
      const parsed = tryParseBracedCloze(raw, i);
      if (parsed) {
        if (parsed.span) spans.push(parsed.span);
        atLineStart = parsed.end > 0 && raw[parsed.end - 1] === "\n";
        i = parsed.end;
        continue;
      }
      i += 2;
      continue;
    }
    if (ch === "=" && i + 1 < len && raw[i + 1] === "=") {
      const parsed = tryParseHighlightCloze(raw, i);
      if (parsed) { spans.push(parsed.span); i = parsed.end; continue; }
      while (i < len && raw[i] === "=") i++;
      continue;
    }
    if (ch === "<") {
      const parsed = tryParseSpanCloze(raw, i);
      if (parsed) { spans.push(parsed.span); i = parsed.end; continue; }
    }
    i++;
  }
  const used = new Set(spans.map(s => s.group).filter(g => g > 0));
  const parts: ClozePart[] = [];
  let cursor = 0, nextGroup = 1;
  for (const [index, c] of spans.entries()) {
    if (c.start > cursor) parts.push({ text: raw.slice(cursor, c.start), index: -1 });
    let group = c.group;
    if (!group) { while (used.has(nextGroup)) nextGroup++; group = nextGroup++; used.add(group); }
    parts.push({ text: c.text, group, hint: c.hint, index });
    cursor = c.end;
  }
  if (cursor < raw.length) parts.push({ text: raw.slice(cursor), index: -1 });
  return parts;
}
