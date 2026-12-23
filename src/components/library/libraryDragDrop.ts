import type { AexusDocument } from "../../types/aexus";

export interface DragDropPoint { x: number; y: number }

export function resolveDragDropPlatform(storePlatform = "", userAgent = "", navPlatform = ""): string {
  const platform = storePlatform.trim().toLowerCase();
  if (platform === "win32") return "windows";
  if (platform === "darwin") return "macos";
  if (platform) return platform;

  const browser = userAgent + " " + navPlatform;
  if (/\b(windows|win32|win64)\b/i.test(browser)) return "windows";
  if (/\b(macintosh|mac os|macintel|darwin)\b/i.test(browser)) return "macos";
  if (/\blinux\b/i.test(browser)) return "linux";
  return "";
}

// Wry reports logical points on WKWebView and WebKitGTK, but physical pixels on WebView2.
export function dragDropPositionToCss(
  position: DragDropPoint | null | undefined, platform: string, devicePixelRatio = 1,
): DragDropPoint | null {
  if (!position || !Number.isFinite(position.x) || !Number.isFinite(position.y)) return null;
  const { x, y } = position;
  if (platform !== "windows" && platform !== "win32") return { x, y };
  const dpr = Number.isFinite(devicePixelRatio) && devicePixelRatio > 0 ? devicePixelRatio : 1;
  return { x: x / dpr, y: y / dpr };
}

const libraryRoot = '[data-control-id="reader.sidebar.row.documents"], [data-library-root]';
const trash = '[data-control-id="reader.sidebar.row.trash"]';
export type DropChange = { folderID: string | null } | { isTrashed: true };
export type ShelfChange = DropChange | { isPinned: boolean };

export function resolveLibraryDropDestination(target: Element | null): { element: HTMLElement; change: DropChange } | null {
  // The scroll pane carries the active folder for imports, but empty space is not a move target.
  const element = target?.closest<HTMLElement>(`[data-library-folder]:not(.al-scroll), ${libraryRoot}, ${trash}`);
  if (!element) return null;
  const change: DropChange = element.matches(trash) ? { isTrashed: true } : { folderID: element.dataset.libraryFolder ?? null };
  return { element, change };
}

export function resolveImportFolder(target: Element | null, currentFolder: string | null): string | null {
  if (target?.closest(`${libraryRoot}, [data-control-id="reader.sidebar.row.studysets"]`)) return null;
  return target?.closest<HTMLElement>("[data-library-folder]")?.dataset.libraryFolder ?? currentFolder;
}

export function shelfEntryNeedsUpdate(entry: Pick<AexusDocument, "folderID" | "isPinned" | "isTrashed">, change: ShelfChange): boolean {
  if ("folderID" in change) return (entry.folderID ?? null) !== (change.folderID ?? null);
  if ("isPinned" in change) return entry.isPinned !== change.isPinned;
  return !entry.isTrashed;
}
