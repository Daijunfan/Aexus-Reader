import { Fragment, memo } from "react";
import katex from "katex";
import "katex/dist/katex.min.css";
import type { Flashcard } from "../../types/aexus";

export type Translate = (zh: string, en: string) => string;

export { useResource } from "../common/useResource";

import { splitClozes } from "../common/clozeText";
export { splitClozes, type ClozePart } from "../common/clozeText";

export function cardClozes(card: Flashcard) {
  for (const source of [card.clozeMarkup,card.frontPrompt,card.backContent]) {
    if (!source) continue;
    const parts = splitClozes(source);
    if (parts.some(p=>p.group !== undefined)) return parts;
  }
  return splitClozes(card.frontPrompt);
}

export const RichText = memo(function RichText({ text }: { text: string }) {
  const parts = text.split(/(\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$(?:\\.|[^$\n])+?\$)/g);
  return <>{parts.map((part, i) => {
    if (i % 2 === 0) return <Fragment key={i}>{part.split(/(\n)/).map((line,j) => {
      // Native review answers can contain a bare LaTeX paragraph after the excerpt.
      if (/^\s*[A-Za-z\\][^=\n]{0,80}=/.test(line) && /\\(?:cdot|frac|sqrt|sum|int|left|right)\b/.test(line)) {
        const html = katex.renderToString(line.trim(), { throwOnError: false, trust: false });
        return <span key={j} dangerouslySetInnerHTML={{ __html: html }}/>;
      }
      return <Fragment key={j}>{line.split(/(\*\*[^*\n]+\*\*)/g).map((s,k) => k % 2 ? <strong key={k}>{s.slice(2,-2)}</strong> : s)}</Fragment>;
    })}</Fragment>;
    const display = part.startsWith("$$") || part.startsWith("\\[");
    const trim = display || part.startsWith("\\(") ? 2 : 1;
    // Only KaTeX output enters HTML, never the original imported card text.
    const html = katex.renderToString(part.slice(trim, -trim), { displayMode: display, throwOnError: false, trust: false });
    return <span key={i} dangerouslySetInnerHTML={{ __html: html }} />;
  })}</>;
});
