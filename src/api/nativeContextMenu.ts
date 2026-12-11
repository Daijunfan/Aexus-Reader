import { invoke } from "@tauri-apps/api/core";

export type NativeMenuSpec =
  | {
      kind: "item";
      id: string;
      label: string;
      enabled?: boolean;
      checked?: boolean;
      accelerator?: string;
    }
  | {
      kind: "submenu";
      label: string;
      enabled?: boolean;
      items: NativeMenuSpec[];
    }
  | { kind: "separator" };

let hostModeChecked = false;
let nativeMenuAllowed = false;
let hostModePromise: Promise<boolean> | null = null;

function hasTauriRuntime(): boolean {
  return typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
}

export function warmNativeContextMenuSupport(): Promise<boolean> {
  if (!hasTauriRuntime()) {
    hostModeChecked = true;
    nativeMenuAllowed = false;
    return Promise.resolve(false);
  }
  if (hostModeChecked) {
    return Promise.resolve(nativeMenuAllowed);
  }
  if (!hostModePromise) {
    hostModePromise = invoke<{ hidden?: boolean; headless?: boolean }>("get_host_window_mode")
      .then(mode => {
        hostModeChecked = true;
        nativeMenuAllowed = !mode?.hidden && !mode?.headless;
        return nativeMenuAllowed;
      })
      .catch(() => {
        hostModeChecked = true;
        nativeMenuAllowed = false;
        return false;
      });
  }
  return hostModePromise;
}

// Kick off eagerly on startup so first right-click is synchronous-ready.
void warmNativeContextMenuSupport();

export function canUseNativeContextMenu(): boolean {
  return hasTauriRuntime() && (!hostModeChecked || nativeMenuAllowed);
}

/**
 * Show a real OS native popup menu (macOS AppKit NSMenu / Windows Win32 TrackPopupMenu).
 * Returns:
 * - `{ handled: true, selectedId }` when native menu ran (selectedId is null if user dismissed)
 * - `{ handled: false }` when running headless / outside Tauri so caller can render DOM fallback
 */
export async function showNativeContextMenu(
  items: NativeMenuSpec[],
  at?: { x: number; y: number } | null,
): Promise<{ handled: true; selectedId: string | null } | { handled: false }> {
  const allowed = await warmNativeContextMenuSupport();
  if (!allowed || !items.length) {
    return { handled: false };
  }
  try {
    const selectedId = await invoke<string | null>("popup_native_context_menu", {
      items,
      x: at ? at.x : null,
      y: at ? at.y : null,
    });
    return { handled: true, selectedId: selectedId ?? null };
  } catch {
    return { handled: false };
  }
}
