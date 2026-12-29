import { open as openExternal } from "@tauri-apps/plugin-shell";

export interface ExternalUrlDeps {
  openExternal?: (url: string) => Promise<void>;
  openBrowserWindow?: (url: string) => void;
}

/** Validates untrusted document hyperlinks (Markdown, EPUB, PDF): only http(s) and mailto. */
export function parseSafeDocumentExternalUrl(raw: string): string | null {
  const trimmed = raw.trim();
  if (!trimmed || /[\u0000-\u001f\u007f]/.test(trimmed)) return null;
  try {
    const parsed = new URL(trimmed);
    if (parsed.protocol === "http:" || parsed.protocol === "https:") {
      return parsed.hostname ? parsed.href : null;
    }
    if (parsed.protocol === "mailto:") {
      return parsed.pathname.trim() ? parsed.href : null;
    }
  } catch {
    return null;
  }
  return null;
}

function inTauriRuntime(): boolean {
  return typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
}

/** Opens a validated external document URL in the OS default browser (or new tab in web mode). */
export async function openSafeExternalUrl(
  raw: string,
  deps: ExternalUrlDeps = {},
): Promise<boolean> {
  const url = parseSafeDocumentExternalUrl(raw);
  if (!url) return false;
  if (deps.openExternal) {
    await deps.openExternal(url);
    return true;
  }
  if (inTauriRuntime()) {
    await openExternal(url);
    return true;
  }
  const openWin =
    deps.openBrowserWindow ??
    ((target: string) => {
      window.open(target, "_blank", "noopener,noreferrer");
    });
  openWin(url);
  return true;
}
