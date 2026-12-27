import { invoke, isTauri } from "@tauri-apps/api/core";

let cachedFonts: string[] | null = null;
let inflight: Promise<string[]> | null = null;

export async function listSystemFonts(): Promise<string[]> {
  if (cachedFonts) return cachedFonts;
  if (!isTauri()) return [];
  if (!inflight) {
    inflight = invoke<unknown>("list_system_fonts")
      .then(result => {
        if (!Array.isArray(result)) return [];
        const fonts = result.filter((item): item is string => typeof item === "string" && item.trim().length > 0);
        cachedFonts = fonts;
        return fonts;
      })
      .catch(() => [])
      .finally(() => { inflight = null; });
  }
  return inflight;
}
