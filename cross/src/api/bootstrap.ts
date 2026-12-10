import { invoke } from "@tauri-apps/api/core";
import type { BootstrapState } from "../types/aexus";
import { validateSkeletonCatalog } from "../types/mapSkeletons";
import { requireThemePreset } from "../types/themePresets";

/** Normalize known legacy preferences once, before they enter component state. */
export async function loadBootstrapState(): Promise<BootstrapState> {
  const state = await invoke<BootstrapState>("get_bootstrap_state");
  const wireTheme = requireThemePreset(state.theme);
  // Older hosts can expose the native storage key instead of the public preference key.
  const storedTheme = state.settings.theme ?? state.settings.theme_preset;
  const theme = storedTheme === undefined ? wireTheme : requireThemePreset(storedTheme);
  const settings: Record<string, string> = { ...state.settings, theme };
  if (Object.hasOwn(settings, "theme_preset")) settings.theme_preset = theme;
  return {
    ...state,
    settings,
    theme,
    skeletons: validateSkeletonCatalog(state.skeletons),
  };
}
