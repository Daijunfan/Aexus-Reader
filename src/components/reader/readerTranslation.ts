import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { ReaderTranslationAnchor } from "../../types/readerTranslation";
import type { ReaderSelectionOwner, ReaderSelectionToken } from "./readerSelection";

interface TranslationRequest { id: string; token: ReaderSelectionToken; closed: boolean; native: boolean }
interface Options {
  enabled: boolean;
  selectionKey: string;
  owner: ReaderSelectionOwner;
  report: (reason: unknown) => void;
}
const maximumTextBytes = 64 * 1024;

/** Native owns the translation result; the reader owns only this presentation's request identity. */
export function useReaderTranslation({ enabled, selectionKey, owner, report }: Options) {
  const t = useText(), [available, setAvailable] = useState(false), [pending, setPending] = useState(false);
  const platform = useAexusStore(state => state.platform);
  const local = platform === "windows";
  const [offline, setOffline] = useState<{text: string; anchor: ReaderTranslationAnchor} | null>(null);
  const active = useRef<TranslationRequest | null>(null), alive = useRef(false), errorSink = useRef(report);
  useLayoutEffect(() => { errorSink.current = report; }, [report]);
  const dismiss = useCallback((request: TranslationRequest) => {
    void api.dismissReaderTranslation(request.id).catch(reason => {
      if (alive.current && owner.isCurrent(request.token)) errorSink.current(reason);
    });
  }, [owner]);
  const close = useCallback(() => {
    const request = active.current;
    active.current = null;
    if (request) {
      request.closed = true;
      if (request.native) dismiss(request);
    }
    if (alive.current) {
      setPending(false);
      setOffline(null);
    }
  }, [dismiss]);
  useLayoutEffect(() => {
    alive.current = true;
    close();
    const unsubscribe = owner.subscribe(close);
    const escape = (event: KeyboardEvent) => {
      if (event.key === "Escape" && !event.isComposing && event.keyCode !== 229 && active.current?.native) close();
    };
    window.addEventListener("keydown", escape, true);
    return () => {
      alive.current = false; unsubscribe();
      window.removeEventListener("keydown", escape, true);
      close();
    };
  }, [enabled, selectionKey, owner, close]);
  useEffect(() => {
    let current = true;
    setAvailable(false);
    if (enabled && local) {
      setAvailable(typeof WebAssembly === "object" && typeof Worker === "function" && typeof DecompressionStream === "function");
    } else if (enabled) void api.readerTranslationAvailable().then(value => {
      if (current) setAvailable(value);
    }).catch(reason => {
      if (current) errorSink.current(reason);
    });
    return () => { current = false; };
  }, [enabled, local]);
  async function present(text: string, anchor: ReaderTranslationAnchor | null) {
    if (!enabled || !available || !alive.current) return;
    const value = text.trim();
    if (!value) return;
    if (new TextEncoder().encode(value).byteLength > maximumTextBytes) {
      errorSink.current(t("所选文字超过系统翻译的 64 KiB 上限，请缩小选区。", "The selection exceeds the 64 KiB translation limit. Select a shorter passage.")); return;
    }
    if (!anchor || ![anchor.x, anchor.y, anchor.width, anchor.height].every(Number.isFinite)
      || anchor.width <= 0 || anchor.height <= 0 || anchor.x + anchor.width <= 0 || anchor.y + anchor.height <= 0
      || anchor.x >= window.innerWidth || anchor.y >= window.innerHeight) {
      errorSink.current(t("选区工具栏已离开可见视口，请重新选择后翻译。", "The selection toolbar is no longer visible. Select the passage again.")); return;
    }
    close();
    const request: TranslationRequest = { id: crypto.randomUUID(), token: owner.capture(), closed: false, native: !local };
    active.current = request;
    if (local) {
      setOffline({ text: value, anchor });
      return;
    }
    setPending(true);
    const current = () => alive.current && !request.closed && active.current === request && owner.isCurrent(request.token);
    try {
      await api.presentReaderTranslation(request.id, value, anchor);
    } catch (reason) {
      if (current()) errorSink.current(reason);
    } finally {
      // A prior dismiss can reach native before present; repeat by the same old UUID after settlement.
      if (!current()) dismiss(request);
      else setPending(false);
    }
  }
  return { available: enabled && available, pending, present, offline, close };
}
