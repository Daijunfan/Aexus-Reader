import { useSyncExternalStore } from "react";

// This application-wide display preference belongs to the webview profile, outside workbook undo and study data.
const key = "aexus.adaptiveDarkCanvas";
const changed = "AexusAdaptiveDarkCanvasChanged";

function getAdaptiveDarkCanvas(): boolean {
  try { return window.localStorage.getItem(key) !== "false"; }
  catch { return true; }
}

function subscribe(listener: () => void) {
  const fromOtherWindow = (event: StorageEvent) => {
    if (event.key === key || event.key === null) listener();
  };
  window.addEventListener(changed, listener);
  window.addEventListener("storage", fromOtherWindow);
  return () => {
    window.removeEventListener(changed, listener);
    window.removeEventListener("storage", fromOtherWindow);
  };
}

export function useAdaptiveDarkCanvas(): boolean {
  return useSyncExternalStore(subscribe, getAdaptiveDarkCanvas, () => true);
}

export function setAdaptiveDarkCanvas(value: boolean): void {
  if (getAdaptiveDarkCanvas() === value) return;
  window.localStorage.setItem(key, String(value));
  window.dispatchEvent(new Event(changed));
}
