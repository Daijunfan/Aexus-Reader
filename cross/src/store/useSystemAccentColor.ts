import { useEffect, useState } from "react";
import { isTauri } from "@tauri-apps/api/core";
import { listen, type UnlistenFn } from "@tauri-apps/api/event";
import { getCurrentWebviewWindow } from "@tauri-apps/api/webviewWindow";
import { SYSTEM_ACCENT_INVALIDATED, systemAccentApi } from "../api/systemAccent";
import type { SystemAccentColor } from "../types/systemAccent";

/** Subscribe before reading, and never publish a result invalidated while in flight. */
export function useSystemAccentColor(enabled = true): SystemAccentColor | null {
  const [color, setColor] = useState<SystemAccentColor | null>(null);
  useEffect(() => {
    setColor(null);
    if (!enabled || !isTauri()) return;
    let live = true;
    let generation = 0;
    let pending = false;
    let reading = false;
    let unlisten: UnlistenFn | undefined;
    const drain = async () => {
      if (reading) return;
      reading = true;
      try {
        while (live && pending) {
          pending = false;
          const current = generation;
          const next = await systemAccentApi.readSystemAccentColor();
          if (live && current === generation) setColor(next);
        }
      } finally {
        reading = false;
      }
    };
    const refresh = () => {
      if (!live) return;
      generation += 1;
      pending = true;
      void drain();
    };
    void listen<void>(SYSTEM_ACCENT_INVALIDATED, refresh, {
      target: { kind: "WebviewWindow", label: getCurrentWebviewWindow().label },
    }).then(stop => {
      if (!live) { stop(); return; }
      unlisten = stop;
      refresh();
    }).catch(() => {
      // Without the native subscription, no stale value is presented as current.
      if (live) setColor(null);
    });
    return () => {
      live = false;
      generation += 1;
      pending = false;
      unlisten?.();
    };
  }, [enabled]);
  return enabled ? color : null;
}
