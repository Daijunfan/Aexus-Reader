import { isAppContextMenuReady, openAppContextMenu } from "../components/common/AppContextMenu";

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

export function warmNativeContextMenuSupport(): Promise<boolean> {
  return Promise.resolve(isAppContextMenuReady());
}

// Unified in-app themed context menu across macOS, Windows, and Linux — zero OS-native NSMenu/Win32 popups.
export function canUseNativeContextMenu(): boolean {
  return isAppContextMenuReady();
}

export async function showNativeContextMenu(
  items: NativeMenuSpec[],
  at?: { x: number; y: number } | null,
): Promise<{ handled: true; selectedId: string | null } | { handled: false }> {
  return openAppContextMenu(items, at);
}
