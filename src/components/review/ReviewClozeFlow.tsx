import { useMemo } from "react";
import { buildClozeMarkdown, escapeLatexText, RichMarkdown, RichText, type ClozePart, type Translate } from "./ReviewContent";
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

export function ReviewClozeFlow({ tokens, activeGroup, groupOnly, shown, nextIndex, working, t, toggle }: ReviewClozeFlowProps) {
  const { markedSource, clozePattern, clozeMap } = useMemo(
    () => buildClozeMarkdown(tokens, token => token.group !== undefined && (!groupOnly || token.group === activeGroup)),
    [tokens, groupOnly, activeGroup],
  );
  return <div className="rv-cloze-flow">
    <RichMarkdown
      text={markedSource}
      clozePattern={clozePattern}
      resolveClozeText={(sentinel, inMath) => {
        const entry = clozeMap.get(sentinel);
        if (!entry) return "";
        const part = entry.part;
        const visible = shown(part);
        if (!inMath) return visible ? part.text : part.hint ? "[  ••• · " + part.hint + "  ]" : "[  •••  ]";
        if (visible) return part.text;
        return part.hint ? `\\text{[••• · ${escapeLatexText(part.hint)}]}` : "\\text{[•••]}";
      }}
      renderCloze={(sentinel, key) => {
        const entry = clozeMap.get(sentinel);
        if (!entry) return null;
        const part = entry.part;
        const visible = shown(part);
        return <button key={`${key}-${part.index}`} type="button" className="rv-cloze" aria-pressed={visible}
          data-next={part.index === nextIndex || undefined} disabled={working}
          title={visible ? t("再次遮住此空", "Hide this blank") : t("揭示此空", "Reveal this blank")}
          onClick={() => toggle(part.index)}>
          {visible ? <RichText text={part.text}/> : part.hint ? "[  ••• · " + part.hint + "  ]" : "[  •••  ]"}
        </button>;
      }}
    />
  </div>;
}
