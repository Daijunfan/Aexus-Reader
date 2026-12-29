import { useEffect, useState } from "react";
import { ArrowLeftRight, Copy, X } from "lucide-react";
import { AxSelect } from "../common/AxSelect";
import { CommonDialog } from "../common/CommonDialog";
import { useText } from "../../store/i18n";
import type { ReaderTranslationAnchor } from "../../types/readerTranslation";
import {
  createOfflineReaderTranslator, offlineTranslationLanguages, suggestedTranslationSource, translationLanguageLabel,
} from "./readerOfflineTranslation";
import "./ReaderTranslationPanel.css";

interface Props {
  text: string;
  anchor: ReaderTranslationAnchor;
  onDismiss: () => void;
}

type Result = { text: string; error?: string } | null;

export default function ReaderTranslationPanel({ text, anchor, onDismiss }: Props) {
  const t = useText();
  const preferred = t("zh", "en");
  const [source, setSource] = useState(() => suggestedTranslationSource(text));
  const [target, setTarget] = useState(() => source === preferred ? (preferred === "zh" ? "en" : "zh") : preferred);
  const [result, setResult] = useState<Result>(null);
  const [retry, setRetry] = useState(0);
  const [copyStatus, setCopyStatus] = useState("");
  const [position, setPosition] = useState(() => panelPosition(anchor));

  useEffect(() => {
    const resize = () => setPosition(panelPosition(anchor));
    window.addEventListener("resize", resize);
    return () => window.removeEventListener("resize", resize);
  }, [anchor]);

  useEffect(() => {
    const request = new AbortController();
    const engine = createOfflineReaderTranslator(request.signal);
    setResult(null);
    setCopyStatus("");
    const watchdog = window.setTimeout(() => {
      request.abort();
      engine.close();
      setResult({ text: "", error: t("翻译超时，请重试。", "Translation timed out. Please retry.") });
    }, 130_000);
    void engine.translate(source, target, text).then(value => {
      if (!request.signal.aborted) setResult({ text: value });
    }).catch(reason => {
      if (!request.signal.aborted) setResult({ text: "", error: reason instanceof Error ? reason.message : String(reason) });
    }).finally(() => window.clearTimeout(watchdog));
    return () => {
      window.clearTimeout(watchdog);
      request.abort();
      engine.close();
    };
  }, [source, target, text, retry, t]);

  const title = t("翻译选中文字", "Translate selected text");
  const locale = t("zh-CN", "en");
  const languages = offlineTranslationLanguages.map(language => ({ language, label: translationLanguageLabel(language, locale) }))
    .sort((a, b) => a.label.localeCompare(b.label, locale));
  const options = (exclude: string) => languages.filter(({ language }) => language !== exclude)
    .map(({ language, label }) => ({ value: language, label }));

  return <CommonDialog title={title} variant="reader-translation" position={position} onDismiss={onDismiss}>
    <header className="ax-head">
      <h2>{title}</h2>
      <button type="button" className="ax-icon" aria-label={t("关闭", "Close")} onClick={onDismiss}><X size={15}/></button>
    </header>
    <div className="ar-translation-languages">
      <AxSelect size="sm" aria-label={t("原文语言", "Source language")} value={source} options={options(target)} onChange={setSource}/>
      <button
        type="button"
        className="ar-translation-swap"
        aria-label={t("互换语言", "Swap languages")}
        title={t("互换语言", "Swap languages")}
        onClick={() => { setSource(target); setTarget(source); }}
      >
        <ArrowLeftRight size={13} aria-hidden="true"/>
      </button>
      <AxSelect size="sm" aria-label={t("译文语言", "Target language")} value={target} options={options(source)} onChange={setTarget}/>
    </div>
    <div className="ar-translation-output" aria-busy={result === null}>
      {result === null ? <p role="status">{t("正在加载本地模型并翻译…", "Loading the local model and translating…")}</p>
        : result.error ? <div role="alert">
          <p>{t("翻译失败。", "Translation failed.")} {result.error}</p>
          <button type="button" className="ax-link" onClick={() => setRetry(count => count + 1)}>{t("重试", "Retry")}</button>
        </div> : <p data-translation-result>{result.text}</p>}
    </div>
    <footer className="ar-translation-footer">
      <button type="button" className="ax-link" disabled={!result?.text} onClick={() => {
        const value = result?.text;
        if (value) void navigator.clipboard.writeText(value).then(
          () => setCopyStatus(t("已复制", "Copied")),
          () => setCopyStatus(t("无法复制译文", "Could not copy the translation")),
        );
      }}><Copy size={13}/>{t("复制译文", "Copy translation")}</button>
      <span role="status">{copyStatus}</span>
    </footer>
  </CommonDialog>;
}

function panelPosition(anchor: ReaderTranslationAnchor) {
  const width = Math.min(360, window.innerWidth - 32);
  const below = anchor.y + anchor.height + 8;
  return {
    left: Math.max(16, Math.min(window.innerWidth - width - 16, anchor.x + (anchor.width - width) / 2)),
    top: below + 206 > window.innerHeight - 16 ? Math.max(16, anchor.y - 214) : below,
  };
}
