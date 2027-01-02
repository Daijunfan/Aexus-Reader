import { useLayoutEffect, useRef, useState } from "react";

export function MiddleEllipsis({ text }: { text: string }) {
  const host = useRef<HTMLSpanElement>(null);
  const [visible, setVisible] = useState(text);
  useLayoutEffect(() => {
    const element = host.current;
    const context = document.createElement("canvas").getContext("2d");
    if (!element || !context) return;
    const graphemes = Array.from(new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(text), part => part.segment);
    const shortened = (count: number) => {
      const head = Math.ceil(count / 2), tail = Math.floor(count / 2);
      return graphemes.slice(0, head).join("") + "…" + (tail ? graphemes.slice(-tail).join("") : "");
    };
    const fit = () => {
      const style = getComputedStyle(element);
      context.font = style.font || style.fontStyle + " " + style.fontWeight + " " + style.fontSize + " " + style.fontFamily;
      const spacing = Number.parseFloat(style.letterSpacing) || 0;
      const measure = (value: string) => context.measureText(value).width + Math.max(0, Array.from(value).length - 1) * spacing;
      const available = element.clientWidth;
      if (!available || measure(text) <= available) { setVisible(text); return; }
      let low = 0, high = Math.max(0, graphemes.length - 1);
      while (low < high) {
        const middle = Math.ceil((low + high) / 2);
        if (measure(shortened(middle)) <= available) low = middle; else high = middle - 1;
      }
      setVisible(shortened(low));
    };
    fit();
    const observer = new ResizeObserver(fit);
    observer.observe(element);
    document.fonts.addEventListener("loadingdone", fit);
    return () => {
      observer.disconnect();
      document.fonts.removeEventListener("loadingdone", fit);
    };
  }, [text]);
  return <span ref={host} title={visible !== text ? text : undefined} style={{ display: "block", minWidth: 0, overflow: "hidden", whiteSpace: "nowrap", position: "relative" }}>
    {visible !== text ? <>
      <span aria-hidden="true">{visible}</span>
      <span style={{ position: "absolute", width: 1, height: 1, margin: -1, overflow: "hidden", clipPath: "inset(50%)" }}>{text}</span>
    </> : text}
  </span>;
}
