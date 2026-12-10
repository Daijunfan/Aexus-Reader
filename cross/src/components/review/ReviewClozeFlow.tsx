import { memo, useMemo } from "react";
import { RichText, type ClozePart, type Translate } from "./ReviewContent";
import "./ReviewClozeFlow.css";

interface ReviewClozeFlowProps {
  tokens: ClozePart[];
  activeGroup: number | undefined;
  groupOnly: boolean;
  shown: (token: ClozePart) => boolean;
  nextIndex: number | undefined;
  working: boolean;
  t: Translate;
  toggle: (index: number) => void;
}

type Segment = string | ClozePart;

// Split only text segments. A blank remains one control even when its answer
// spans lines. Leave multiline math delimiters intact for RichText.
function clozeLines(tokens: ClozePart[], groupOnly: boolean, activeGroup?: number) {
  const lines: Segment[][] = [[]];
  let line = lines[0];
  for (const token of tokens) {
    if (token.group !== undefined && (!groupOnly || token.group === activeGroup)) {
      line.push(token);
      continue;
    }
    const text = token.text.replace(/\r\n?/g, "\n");
    if (!text.includes("\n")) {
      if (text) line.push(text);
      continue;
    }
    let start = 0;
    for (const match of text.matchAll(/\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\n/g)) {
      if (match[0] !== "\n" || match.index === undefined) continue;
      const end = match.index;
      if (end > start) line.push(text.slice(start, end));
      line = [];
      lines.push(line);
      start = end + 1;
    }
    if (start < text.length) line.push(text.slice(start));
  }
  return lines;
}

// Keep words and continuous Han text in native text runs for selection and
// shaping. Only full-width punctuation needs a separate font feature.
const ClozeText = memo(function ClozeText({ text }: { text: string }) {
  if (text.includes("**") || /[\\$]/.test(text)) return <RichText text={text}/>;
  return <>{text.split(/([，。；：、！？）」]+)/u).map((part, i) =>
    i % 2 ? <span key={i} className="rv-cloze-punctuation">{part}</span> : part)}</>;
});

export function ReviewClozeFlow({ tokens, activeGroup, groupOnly, shown, nextIndex, working, t, toggle }: ReviewClozeFlowProps) {
  const lines = useMemo(() => clozeLines(tokens, groupOnly, activeGroup), [tokens, groupOnly, activeGroup]);
  return <div className="rv-cloze-flow">
    {lines.map((line, row) => line.length === 0
      ? <div key={row} className="rv-cloze-empty"><br/></div>
      : <div key={row} className="rv-cloze-line">{line.map((part, i) => {
        if (typeof part === "string") return <ClozeText key={"text-" + i} text={part}/>;
        const visible = shown(part);
        return <button key={part.index} type="button" className="rv-cloze" aria-pressed={visible}
          data-next={part.index === nextIndex || undefined} disabled={working}
          title={visible ? t("再次遮住此空", "Hide this blank") : t("揭示此空", "Reveal this blank")}
          onClick={() => toggle(part.index)}>
          {visible ? part.text : part.hint ? "[  ••• · " + part.hint + "  ]" : "[  •••  ]"}
        </button>;
      })}</div>)}
  </div>;
}
