import { navigateThen } from "./workspaceNavigation";
import { open } from "@tauri-apps/plugin-dialog";
import { THEME_OPTIONS } from "../types/aexus";
import { textFor } from "./i18n";
import { useAexusStore, type AppRoute } from "./useAexusStore";

type LibrarySection = Extract<AppRoute, {kind: "library"}>["section"];
const sections: Record<string, LibrarySection> = {
  "nav.documents": "documents", "nav.study_sets": "studySets", "nav.review": "review",
  "nav.versions": "versions", "nav.backup": "backup", "nav.trash": "trash",
};

let choosingWorkbook = false;
export async function openWorkbook() {
  if (choosingWorkbook) return;
  choosingWorkbook = true;
  const state = useAexusStore.getState();
  const t = textFor(state.settings.language ?? state.settings["ui.language"]);
  try {
    const path = await open({ multiple: false, directory: false,
      title: t("打开独立脑图", "Open mind map"), filters: [{ name: "XMind", extensions: ["xmind"] }] });
    if (typeof path === "string") state.setRoute({kind: "workbook", path});
  } catch (error) {
    state.showToast(String(error));
  } finally {
    choosingWorkbook = false;
  }
}

export function desktopCommand(id: string) {
  const state = useAexusStore.getState();
  if (!state.ready) return;
  if (id === "file.open_mindmap") { void openWorkbook(); return; }
  if (id in sections) {
    state.setActiveFolderId(null);
    state.setRoute({kind: "library", section: sections[id]});
    return;
  }
  if (id === "search.omni") { state.setShowOmniSearch(true); return; }
  if (id === "help.shortcuts") { state.setShowShortcuts(true); return; }
  if (id === "review.start_all") { state.setRoute({kind: "review", studySetId: null}); return; }
  if (id.startsWith("theme.")) {
    const key = id.slice(6);
    const index = THEME_OPTIONS.findIndex(option => option.preset === state.theme);
    const wanted = key === "warmPaper" ? "warmParchment" : key === "eyeGreen" ? "eyeCareGreen" : key;
    const option = key === "cycle" ? THEME_OPTIONS[(index + 1) % THEME_OPTIONS.length]
      : THEME_OPTIONS.find(item => item.preset === wanted);
    if (option) void state.setTheme(option.preset);
    return;
  }
  if (id.startsWith("file.") && state.route.kind !== "library") {
    const section = id === "file.new_study" || id === "file.import_pkg" ? "studySets" : "documents";
    navigateThen({kind: "library", section}, () =>
      window.dispatchEvent(new CustomEvent("aexus-menu-action", {detail: id})));
    return;
  }
  window.dispatchEvent(new CustomEvent("aexus-menu-action", { detail: id }));
}

const sharedAccelerators = new Set([
  "theme.cycle", "file.new_study", "file.new_folder", "file.import_docs", "file.import_pkg",
  "view.toggle_sidebar", "search.omni", "help.shortcuts",
]);

export function nativeAccelerator(id: string) {
  return sharedAccelerators.has(id)
    || (useAexusStore.getState().platform === "macos" && id in sections && id !== "nav.trash");
}

export function hasModalFocus() {
  return Boolean(document.querySelector('dialog[open], [aria-modal="true"], .modal-backdrop, [role="menu"]:not([hidden])'));
}

export function hasInputFocus(target: EventTarget | null = document.activeElement) {
  return Boolean(target instanceof Element && target.closest(
    'input, textarea, select, [contenteditable]:not([contenteditable="false"]), [role="textbox"], [role="menu"]'
  )) || hasModalFocus();
}

export function keyCommand(event: KeyboardEvent): string | undefined {
  if (event.defaultPrevented || event.isComposing || event.keyCode === 229 || event.repeat) return;
  if (hasInputFocus(event.target)) return;
  const {route, platform} = useAexusStore.getState();
  const mac = platform === "macos";
  const mod = mac ? event.metaKey : event.ctrlKey;
  if (!mod) return;
  const key = event.key.toLowerCase();
  if (event.altKey) return !event.shiftKey && (key === "i" || event.code === "KeyI") && (route.kind === "study" || route.kind === "workbook") ? "study.toggle_inspector" : undefined;
  if (event.shiftKey) {
    if (key === "f") return "search.omni";
    if (key === "t") return "theme.cycle";
    if (key === "n") return "file.new_folder";
    if (key === "i") return "file.import_pkg";
    return;
  }
  // Within a Windows study editor, Ctrl+1…6 selects the active workspace mode.
  if (!mac && route.kind === "study" && /^[1-6]$/.test(key)) return;
  return ({
    "1": "nav.documents", "2": "nav.study_sets", "3": "nav.review", "4": "nav.versions",
    "5": "nav.backup", k: "search.omni", "/": "help.shortcuts", o: "file.import_docs",
    n: "file.new_study", "\\": "view.toggle_sidebar",
  } as Record<string, string>)[key];
}
