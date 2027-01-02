import { BatchTranslator, TranslatorBacking } from "@mkljczk/bergamot-translator";
import { franc } from "franc-min";
import publishedModels from "./readerOfflineTranslationModels.json";

type ModelFiles = {
  model: string;
  modelSHA256: string;
  lexicalShortlist: string;
} & ({ vocab: string } | { srcVocab: string; trgVocab: string });

// Desktop releases from Mozilla's public model catalog, limited to the
// languages offered by the macOS Reader. Non-English pairs can pivot through English.
const models: Readonly<Record<string, ModelFiles>> = publishedModels;
const pairs = Object.keys(models).map(key => {
  const [from, to] = key.split("-");
  return { from, to, files: {} };
});
const modelStore = "https://storage.googleapis.com/download/storage/v1/b/moz-fx-translations-data--303e-prod-translations-data/o/";

export const offlineTranslationLanguages = Array.from(new Set(pairs.flatMap(({ from, to }) => [from, to])));

export function translationLanguageLabel(language: string, locale: string) {
  const tag = language === "zh" ? "zh-Hans" : language.replace("_", "-");
  return new Intl.DisplayNames([locale], { type: "language" }).of(tag) ?? tag;
}

const languageCodes: Record<string, string> = {
  arb: "ar", cmn: "zh", deu: "de", eng: "en", fra: "fr", hin: "hi", ind: "id", ita: "it",
  jpn: "ja", kor: "ko", nld: "nl", pol: "pl", por: "pt", rus: "ru", spa: "es", tha: "th",
  tur: "tr", ukr: "uk", vie: "vi",
};

export function suggestedTranslationSource(text: string) {
  if (/[\u3040-\u30ff]/u.test(text)) return "ja";
  if (/\p{Script=Hangul}/u.test(text)) return "ko";
  if (/\p{Script=Han}/u.test(text)) return "zh";
  if (/\p{Script=Arabic}/u.test(text)) return "ar";
  if (/\p{Script=Devanagari}/u.test(text)) return "hi";
  if (/\p{Script=Thai}/u.test(text)) return "th";
  if (/[ієїґ]/iu.test(text)) return "uk";
  if (/\p{Script=Cyrillic}/u.test(text)) return "ru";
  return languageCodes[franc(text, { only: Object.keys(languageCodes) })] ?? "en";
}

async function modelBuffer(path: string, signal: AbortSignal, expectedHash?: string) {
  const url = modelStore + encodeURIComponent(path) + "?alt=media";
  const cache = await caches.open("aexus-reader-translation-models-v1").catch(() => undefined);
  const cached = await cache?.match(url);
  const response = cached ?? await fetch(url, { signal, credentials: "omit" });
  if (!response.ok || !response.body) throw new Error(`Model download failed (HTTP ${response.status}).`);
  const archive = !cached && cache ? response.clone() : undefined;
  const bytes = await new Response(response.body.pipeThrough(new DecompressionStream("gzip"))).arrayBuffer();
  signal.throwIfAborted();
  if (expectedHash) {
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
    const hex = Array.from(digest, value => value.toString(16).padStart(2, "0")).join("");
    if (hex !== expectedHash) {
      await cache?.delete(url);
      throw new Error("The downloaded model did not match its published checksum.");
    }
  }
  if (archive && cache) await cache.put(url, archive).catch(() => undefined);
  return bytes;
}

class ReaderTranslationBacking extends TranslatorBacking {
  constructor(workerUrl: string, private readonly signal: AbortSignal) {
    super({ workerUrl });
  }

  override async loadModelRegistry() { return pairs; }

  override async loadWorker() {
    const worker = await super.loadWorker();
    if (this.signal.aborted) worker.worker.terminate();
    this.signal.throwIfAborted();
    return worker;
  }

  override async loadTranslationModel({ from, to }: { from: string; to: string }) {
    const files = models[`${from}-${to}`];
    if (!files) throw new Error("No offline model is available for this language pair.");
    const signal = AbortSignal.any([this.signal, AbortSignal.timeout(120_000)]);
    const vocabulary = "vocab" in files ? [files.vocab] : [files.srcVocab, files.trgVocab];
    const [model, shortlist, ...vocabs] = await Promise.all([
      modelBuffer(files.model, signal, files.modelSHA256),
      modelBuffer(files.lexicalShortlist, signal),
      ...vocabulary.map(path => modelBuffer(path, signal)),
    ]);
    return { model, shortlist, vocabs };
  }
}

export function createOfflineReaderTranslator(signal: AbortSignal) {
  const workerUrl = new URL("reader-translation/translator-worker.js", location.origin + "/").href;
  const backing = new ReaderTranslationBacking(workerUrl, signal);
  let rejectWorker!: (reason: unknown) => void;
  const workerFailure = new Promise<never>((_, reject) => { rejectWorker = reject; });
  void workerFailure.catch(() => undefined);
  const abort = () => rejectWorker(signal.reason);
  backing.onerror = rejectWorker;
  const translator = new BatchTranslator({ workers: 1, onerror: rejectWorker }, backing);
  return {
    async translate(from: string, to: string, text: string) {
      signal.throwIfAborted();
      signal.addEventListener("abort", abort, { once: true });
      try {
        const result = await Promise.race([translator.translate({ from, to, text, html: false }), workerFailure]);
        return result.target.text;
      } finally {
        signal.removeEventListener("abort", abort);
      }
    },
    close: () => {
      backing.onerror = () => undefined;
      void translator.delete().catch(() => undefined);
    },
  };
}
