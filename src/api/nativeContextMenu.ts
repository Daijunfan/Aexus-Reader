import { isAppContextMenuReady, openAppContextMenu } from "../components/common/AppContextMenu";

export type NativeMenuSpec =
  | {
      kind: "item";
      id: string;
      label: string;
      enabled?: boolean;
      checked?: boolean;
      destructive?: boolean;
      accelerator?: string;
    }
  | {
      kind: "submenu";
      label: string;
      enabled?: boolean;
      items: NativeMenuSpec[];
    }
  | { kind: "separator" };

export function canUseNativeContextMenu(): boolean {
  return isAppContextMenuReady();
}

export async function showNativeContextMenu(
  items: NativeMenuSpec[],
  at?: { x: number; y: number } | null,
): Promise<{ handled: true; selectedId: string | null } | { handled: false }> {
  return openAppContextMenu(items, at);
}
