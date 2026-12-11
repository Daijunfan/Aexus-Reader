import { invoke, isTauri } from "@tauri-apps/api/core";
import type { SystemAccentColor } from "../types/systemAccent";

export const SYSTEM_ACCENT_INVALIDATED = "aexus://system-accent-invalidated";

function component(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 && value <= 1;
}

export const systemAccentApi = {
  async readSystemAccentColor(): Promise<SystemAccentColor | null> {
    if (!isTauri()) return null;
    try {
      const value: unknown = await invoke("get_system_accent_color");
      if (!value || typeof value !== "object"
        || !("r" in value) || !("g" in value) || !("b" in value) || !("a" in value)) return null;
      const { r, g, b, a } = value;
      return component(r) && component(g) && component(b) && component(a) ? { r, g, b, a } : null;
    } catch {
      return null;
    }
  },
};
