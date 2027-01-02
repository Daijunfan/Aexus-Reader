import { memo, useEffect, useRef, useState } from "react";
import { Check, Copy } from "lucide-react";
import { useText } from "../../store/i18n";
import { RichMarkdown } from "../review/ReviewContent";
import { splitMarkdownCodeBlocks } from "./aiDisplayFormat";

export { splitMarkdownCodeBlocks, type AiMarkdownSegment } from "./aiDisplayFormat";

function AiCodeBlock({ lang, code }: { lang: string; code: string }) {
  const t = useText();
  const [copied, setCopied] = useState(false);
  const timerRef = useRef<number | undefined>(undefined);

  useEffect(() => () => window.clearTimeout(timerRef.current), []);

  const handleCopy = () => {
    void navigator.clipboard?.writeText(code).then(() => {
      setCopied(true);
      window.clearTimeout(timerRef.current);
      timerRef.current = window.setTimeout(() => setCopied(false), 1600);
    }).catch(() => {});
  };

  return (
    <div className="ai-code-block">
      <div className="ai-code-header">
        <span className="ai-code-lang">{lang || "code"}</span>
        <button
          type="button"
          className="ai-code-copy-btn"
          aria-label={t("复制代码块", "Copy code block")}
          onClick={handleCopy}
        >
          {copied ? <Check size={11} aria-hidden="true" /> : <Copy size={11} aria-hidden="true" />}
          <span>{copied ? t("已复制", "Copied") : t("复制", "Copy")}</span>
        </button>
      </div>
      <pre className="ai-code-pre">
        <code className={lang ? `language-${lang}` : undefined}>{code}</code>
      </pre>
    </div>
  );
}

export const AiMarkdownContent = memo(function AiMarkdownContent({ content }: { content: string }) {
  const segments = splitMarkdownCodeBlocks(content);
  if (segments.length === 0) return null;
  if (segments.length === 1 && segments[0].kind === "prose") {
    return <RichMarkdown text={content} />;
  }
  return (
    <>
      {segments.map((seg, index) => (
        seg.kind === "code"
          ? <AiCodeBlock key={`code-${index}`} lang={seg.lang} code={seg.code} />
          : <RichMarkdown key={`prose-${index}`} text={seg.text} />
      ))}
    </>
  );
});
