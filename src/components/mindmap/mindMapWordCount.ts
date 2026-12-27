const CJK_CHAR_RE = /\p{Script=Han}|\p{Script=Hiragana}|\p{Script=Katakana}|\p{Script=Hangul}/gu;
const NON_CJK_WORD_RE = /\S*[\p{L}\p{N}]\S*/gu;

export function countMindMapWords(text: string): number {
  const trimmed = text.trim();
  if (!trimmed) return 0;
  const cjk = trimmed.match(CJK_CHAR_RE)?.length ?? 0;
  const nonCjk = trimmed.replace(CJK_CHAR_RE, " ");
  const latin = nonCjk.match(NON_CJK_WORD_RE)?.length ?? 0;
  return cjk + latin;
}
