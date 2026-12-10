export interface ClozePart { text: string; group?: number; hint?: string; index: number }

export function splitClozes(raw: string): ClozePart[] {
  // JavaScript match offsets and slices both use UTF-16. Keep the original ranges
  // through overlap resolution, including surrounding non-BMP characters.
  const candidates: { start: number; end: number; group: number; text: string; hint?: string }[] = [];
  for (const m of raw.matchAll(/\{\{(?:[cC]([1-9][0-9]{0,2})::)?([^{}]+)\}\}/g)) {
    const inner = m[2], i = inner.indexOf("::");
    const answer = i < 0 ? inner : inner.slice(0,i);
    if (!answer.trim()) continue;
    candidates.push({ start: m.index!, end: m.index! + m[0].length, group: Number(m[1] ?? 0),
      text: answer, hint: i < 0 ? undefined : inner.slice(i+2).trim() || undefined });
  }
  for (const m of raw.matchAll(/==([^=\r\n]+)==/g)) {
    if (m[1].trim()) candidates.push({ start: m.index!, end: m.index! + m[0].length, group: 0, text: m[1].trim() });
  }
  for (const m of raw.matchAll(/<span\b([^>]*)>([^<>]+)<\/span\s*>/gi)) {
    const classes = /\bclass\s*=\s*(?:"([^"]+)"|'([^']+)')/i.exec(m[1]);
    if (classes && (classes[1] ?? classes[2]).split(/[\t\n\v\f\r ]+/).some(c => c.toLowerCase() === "cloze") && m[2].trim())
      candidates.push({ start: m.index!, end: m.index! + m[0].length, group: 0, text: m[2].trim() });
  }
  candidates.sort((a,b) => a.start - b.start || b.end - a.end);
  let end = 0;
  const spans = candidates.filter(c => { if (c.start < end) return false; end = c.end; return true; });
  const used = new Set(spans.map(c => c.group));
  const parts: ClozePart[] = [];
  let cursor = 0, nextGroup = 1;
  for (const [index,c] of spans.entries()) {
    if (c.start > cursor) parts.push({ text: raw.slice(cursor,c.start), index: -1 });
    let group = c.group;
    if (!group) { while (used.has(nextGroup)) nextGroup++; group = nextGroup++; used.add(group); }
    parts.push({ text:c.text, group, hint:c.hint, index }); cursor = c.end;
  }
  if (cursor < raw.length) parts.push({ text:raw.slice(cursor), index:-1 });
  return parts;
}

