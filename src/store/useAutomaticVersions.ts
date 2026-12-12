import { useEffect, useEffectEvent } from "react";
import { api } from "../api/tauri";
import { useText } from "./i18n";
import { useAexusStore } from "./useAexusStore";

// Serialize the baseline and saves, including a quick return to the same notebook.
let pending = Promise.resolve();

export function useAutomaticVersions(kind: "study" | "document", id?: string, flush?: () => Promise<boolean>) {
  const enabled = useAexusStore(state => state.settings["history.auto-versions"] === "true");
  const t = useText();
  const commitEdits = useEffectEvent(() => flush?.() ?? true);
  useEffect(() => {
    if (!enabled || !id) return;
    let active = true;
    let previous: string | undefined;
    let timer: number;
    const record = (reason?: "idle" | "leave") => {
      pending = pending.then(async () => {
        if (reason === "idle" && (!active || !await commitEdits() || !active)) return;
        const digest = await api.versionDigest(kind, id);
        previous = reason && previous && digest !== previous
          ? (await api.saveVersion(id, "", reason, kind)).digest : digest;
      }).catch(error => useAexusStore.getState().showToast(t("自动版本保存失败","Could not save automatic version")+" · "+String(error)));
    };
    record();
    const changed = () => {
      window.clearTimeout(timer);
      timer = window.setTimeout(() => record("idle"), 30_000);
    };
    const events = ["input","pointerup","keydown"];
    for (const type of events) window.addEventListener(type, changed, true);
    return () => {
      active = false;
      for (const type of events) window.removeEventListener(type, changed, true);
      window.clearTimeout(timer);
      if (useAexusStore.getState().route.kind === "library") record("leave");
    };
  }, [enabled, kind, id, t]);
}
