import { open as openExternal } from "@tauri-apps/plugin-shell";
import { api } from "../../api/tauri";

export interface TopicExternalLinkDeps {
  openFile?: (url: string) => Promise<void>;
  openExternal?: (url: string) => Promise<void>;
}

export function externalTopicUrl(value: string): string | null {
  const raw = value.trim();
  if (!raw || /^xmind:/i.test(raw)) return null;
  try {
    const url = new URL(raw);
    if (url.protocol === "http:" || url.protocol === "https:") {
      return url.hostname ? url.href : null;
    }
    if (url.protocol === "file:" || url.protocol === "mailto:") {
      return url.pathname ? url.href : null;
    }
  } catch {
    return null;
  }
  return null;
}

export async function openTopicExternalLink(
  raw: string,
  deps: TopicExternalLinkDeps = {},
): Promise<boolean> {
  const url = externalTopicUrl(raw);
  if (!url) return false;
  if (new URL(url).protocol === "file:") {
    await (deps.openFile ?? api.openTopicFileLink)(url);
  } else {
    await (deps.openExternal ?? openExternal)(url);
  }
  return true;
}
