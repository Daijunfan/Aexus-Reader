// AexusTokens.deriveExcerptTopicTitle counts extended graphemes, including joined emoji.
const topicLimit = 240;
const whitespace = /^\p{White_Space}/u;
const asciiWord = /^[A-Za-z0-9]$/;

function trimLine(line: string): string {
  let start = 0, end = line.length;
  while (start < end && whitespace.test(line[start])) start++;
  while (end > start && whitespace.test(line[end - 1])) end--;
  return line.slice(start, end);
}

// Only spans starting before the initial cut can move it. If an opener has no
// closer, remember that result so repeated malformed delimiters stay linear.
function protectedSpans(chars: readonly string[]) {
  const spans: {start: number; end: number}[] = [];
  const exhausted = new Set<string>();
  for (let i = 0; i < topicLimit;) {
    if (chars[i] === "\\") { i += 2; continue; }
    const cloze = chars[i] === "{" && chars[i + 1] === "{";
    if (!cloze && chars[i] !== "$") { i++; continue; }
    const close = cloze ? "}}" : chars[i + 1] === "$" ? "$$" : "$";
    const start = i;
    i += close.length;
    if (exhausted.has(close)) continue;
    let j = i;
    while (j < chars.length) {
      if (!cloze && chars[j] === "\\") { j += 2; continue; }
      if (chars[j] === close[0] && (close.length === 1 || chars[j + 1] === close[1])) break;
      j++;
    }
    if (j >= chars.length) { exhausted.add(close); continue; }
    i = j + close.length;
    spans.push({start, end: i});
  }
  return spans;
}

export function excerptTopicTitle(text: string, pageIndex: number): string {
  const collapsed = text.split(/[\n\v\f\r\u0085\u2028\u2029]/u).map(trimLine).filter(Boolean).join(" ");
  if (!collapsed) return `第 ${pageIndex + 1} 页摘录 · P.${pageIndex + 1}`;
  if (collapsed.length <= topicLimit) return collapsed;
  const graphemes = new Intl.Segmenter(undefined, {granularity: "grapheme"});
  const chars = Array.from(graphemes.segment(collapsed), part => part.segment);
  if (chars.length <= topicLimit) return collapsed;

  const spans = protectedSpans(chars);
  const enclosing = (index: number) => spans.find(span => span.start < index && index < span.end);
  let cut = topicLimit;
  const span = enclosing(cut);
  if (span) {
    const tolerance = span.start < 6 ? 48 : 28;
    cut = span.start === 0 || span.end <= topicLimit + tolerance ? span.end : span.start;
  }
  if (cut >= chars.length) return collapsed;

  if (asciiWord.test(chars[cut - 1]) && asciiWord.test(chars[cut])) {
    let back = cut - 1;
    while (back > topicLimit / 2 && !whitespace.test(chars[back])) back--;
    if (back > topicLimit / 2 && !enclosing(back)) cut = back;
  }
  while (cut && (whitespace.test(chars[cut - 1]) || "，,、:：;-—(".includes(chars[cut - 1]))) cut--;
  if (chars[cut - 1] === "$" && !spans.some(item => item.end === cut)) {
    cut -= chars[cut - 2] === "$" ? 2 : 1;
    while (cut && whitespace.test(chars[cut - 1])) cut--;
  }
  return cut ? chars.slice(0, cut).join("") + "…" : collapsed;
}
