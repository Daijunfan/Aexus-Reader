import { create } from "zustand";
import { api } from "../api/tauri";
import { THEME_OPTIONS } from "../types/aexus";
import type {
  AexusDocument,
  CategoryFolder,
  LibraryStats,
  SkeletonDescriptor,
  StudySet,
  ThemePreset,
} from "../types/aexus";

export type AppRoute =
  | { kind: "library"; section: "documents" | "studySets" | "review" | "versions" | "backup" | "trash" }
  | { kind: "workbook"; path: string }
  | { kind: "document"; documentId: string; initialPage?: number }
  | { kind: "study"; studySetId: string; initialDocId?: string; initialPage?: number }
  | { kind: "review"; studySetId?: string | null };

export interface StandaloneFileStatus {
  standalone: true;
  sessionID: string;
  filePath: string | null;
  revision: number;
  fileRevision: string | null;
  isDirty: boolean;
}

export function getStandaloneFileStatus() {
  return useAexusStore.getState().standaloneFile;
}

export function getUnavailableWorkspaceRoute(originalRoute?: AppRoute): AppRoute | null {
  const { route, documents, studySets } = useAexusStore.getState();
  if (originalRoute && route !== originalRoute) return null;
  if (route.kind === "document" && !documents.some((item) => item.id === route.documentId && !item.isTrashed)) return route;
  if ((route.kind === "study" || route.kind === "review") && route.studySetId &&
      !studySets.some((item) => item.id === route.studySetId && !item.isTrashed)) return route;
  return null;
}

interface AexusStore {
  standaloneFile: StandaloneFileStatus | null;
  ready: boolean;
  bootstrapError: string | null;
  appVersion: string;
  platform: string;
  readonly headlessHost: boolean;
  pdfiumAvailable: boolean;
  dbPath: string;
  theme: ThemePreset;
  route: AppRoute;
  folders: CategoryFolder[];
  documents: AexusDocument[];
  studySets: StudySet[];
  stats: LibraryStats | null;
  settings: Record<string, string>;
  skeletons: SkeletonDescriptor[];
  activeFolderId: string | null;
  activeTag: string | null;
  showOmniSearch: boolean;
  showShortcuts: boolean;
  toastMessage: string | null;

  bootstrap: () => Promise<void>;
  reloadWorkspace: (signal?: AbortSignal) => Promise<void>;
  refreshLibrary: () => Promise<void>;
  setTheme: (preset: ThemePreset) => Promise<void>;
  setRoute: (route: AppRoute) => void;
  setActiveFolderId: (id: string | null) => void;
  setActiveTag: (tag: string | null) => void;
  setShowOmniSearch: (v: boolean) => void;
  setShowShortcuts: (v: boolean) => void;
  showToast: (msg: string) => void;
  setSetting: (key: string, value: string) => Promise<void>;
}

let bootstrapTask: Promise<void> | undefined;
let libraryRevision = 0;
let workspaceRevision = 0;
let settingWriteRevision = 0;
let toastTimer: number | undefined;

// Serialize edits to each preference so a slower earlier write cannot overwrite a newer one.
const pendingSettings = new Map<string, Promise<string>>();

function persistSetting(key: string, value: string) {
  settingWriteRevision += 1;
  const previous = pendingSettings.get(key);
  const save = () => api.setSetting(key, value);
  const task = previous ? previous.then(save, save) : save();
  pendingSettings.set(key, task);
  const clear = () => {
    if (pendingSettings.get(key) === task) pendingSettings.delete(key);
  };
  void task.then(clear, clear);
  return task;
}

function reason(error: unknown) {
  return error instanceof Error ? error.message : String(error);
}

const reviewSettingKeys = [
  { key: "review.algorithm", native: "review_algorithm" },
  { key: "review.desired-retention", native: "review.fsrs.desiredRetention" },
] as const;

// Current backends resolve these in PreferenceCatalog. Older list_settings responses
// contain the original storage keys alongside defaults for the public keys.
function reviewSettings(settings: Record<string, string>) {
  const result = { ...settings };
  for (const { key, native } of reviewSettingKeys) {
    let value = settings[key];
    const legacy = settings[native]?.trim().toLowerCase();
    if (legacy && key === "review.algorithm") {
      if (["fsrs", "fsrs5", "fsrsv5"].includes(legacy)) value = "fsrs";
      if (legacy === "sm2" || legacy === "sm-2") value = "sm2";
    } else if (legacy && /^[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?$/i.test(legacy)) {
      const n = Number(legacy);
      if (n >= 0.7 && n <= 0.97) value = String(n);
    }
    if (value !== undefined) result[key] = result[native] = value;
  }
  return result;
}

function englishUI(settings: Record<string, string>) {
  return /^en(?:[-_]|$)/i.test(settings.language ?? settings["ui.language"] ?? "");
}

export const useAexusStore = create<AexusStore>((set, get) => ({
  ready: false,
  standaloneFile: null,
  bootstrapError: null,
  appVersion: "",
  platform: "",
  headlessHost: false,
  pdfiumAvailable: false,
  dbPath: "",
  theme: "lightWhite",
  route: { kind: "library", section: "documents" },
  folders: [],
  documents: [],
  studySets: [],
  stats: null,
  settings: {},
  skeletons: [],
  activeFolderId: null,
  activeTag: null,
  showOmniSearch: false,
  showShortcuts: false,
  toastMessage: null,

  bootstrap: () => {
    if (bootstrapTask) return bootstrapTask;
    if (get().ready) return Promise.resolve();
    set({ bootstrapError: null });
    const hostMode = api.hostWindowMode().catch(() => null);
    bootstrapTask = Promise.all([api.bootstrap(), api.listSettings(), hostMode]).then(([state, settings, mode]) => {
      const theme = THEME_OPTIONS.find((option) => option.preset === settings.theme)?.preset ?? state.theme;
      document.documentElement.dataset.theme = theme;
      const path = mode?.mindWorkbookPath;
      set({
        ...state, headlessHost: mode?.headless === true, theme, settings: reviewSettings(settings), ready: true,
        ...(path && { route: { kind: "workbook" as const, path } }),
      });
    }).catch((error: unknown) => {
      set({ bootstrapError: reason(error) });
    }).finally(() => {
      bootstrapTask = undefined;
    });
    return bootstrapTask;
  },

  reloadWorkspace: async (signal) => {
    const generation = ++workspaceRevision;
    const check = () => {
      if (signal?.aborted || generation !== workspaceRevision) {
        throw new DOMException("Workspace reload cancelled", "AbortError");
      }
    };
    for (;;) {
      check();
      if (pendingSettings.size) {
        await Promise.allSettled([...pendingSettings.values()]);
        continue;
      }
      const writeRevision = settingWriteRevision;
      const readRevision = ++libraryRevision;
      const snapshot = await api.bootstrap();
      check();
      if (readRevision !== libraryRevision || writeRevision !== settingWriteRevision) continue;
      const settings = reviewSettings(snapshot.settings);
      const theme = THEME_OPTIONS.find((option) => option.preset === settings.theme)?.preset ?? snapshot.theme;
      document.documentElement.dataset.theme = theme;
      set({ ...snapshot, settings, theme });
      return;
    }
  },

  refreshLibrary: async () => {
    const revision = ++libraryRevision;
    try {
      const [folders, documents, studySets, stats] = await Promise.all([
        api.listFolders(),
        api.listDocuments(true),
        api.listStudySets(true),
        api.libraryStats(),
      ]);
      if (revision === libraryRevision) set({ folders, documents, studySets, stats });
    } catch (error) {
      const label = englishUI(get().settings) ? "Could not refresh the library" : "文库刷新失败";
      if (revision === libraryRevision) get().showToast(`${label} · ${reason(error)}`);
      throw error;
    }
  },

  setTheme: (preset) => get().setSetting("theme", preset),

  setRoute: (route) => {
    const current = get().route;
    if (current.kind === "workbook" && (route.kind !== "workbook" || route.path !== current.path)) {
      const request = new CustomEvent<AppRoute>("aexus-leave-workbook", { detail: route, cancelable: true });
      if (!window.dispatchEvent(request)) return;
    }
    set({ route, showOmniSearch: false, showShortcuts: false });
  },
  setActiveFolderId: (id) => set({ activeFolderId: id, activeTag: null }),
  setActiveTag: (tag) => set({ activeTag: tag, activeFolderId: null }),
  setShowOmniSearch: (value) => set({ showOmniSearch: value, ...(value && { showShortcuts: false }) }),
  setShowShortcuts: (value) => set({ showShortcuts: value, ...(value && { showOmniSearch: false }) }),

  showToast: (message) => {
    window.clearTimeout(toastTimer);
    set({ toastMessage: message });
    toastTimer = window.setTimeout(() => set({ toastMessage: null }), 3200);
  },

  setSetting: async (key, value) => {
    try {
      const reviewKey = reviewSettingKeys.find((pair) => key === pair.key || key === pair.native);
      const publicKey = reviewKey?.key ?? key;
      const saved = await persistSetting(publicKey, value);
      const theme = key === "theme" ? THEME_OPTIONS.find((option) => option.preset === saved)?.preset : undefined;
      if (theme) document.documentElement.dataset.theme = theme;
      set((state) => ({
        settings: { ...state.settings, [publicKey]: saved, ...(reviewKey && { [reviewKey.native]: saved }) },
        ...(theme && { theme }),
      }));
    } catch (error) {
      const label = englishUI(get().settings) ? "Could not save the setting" : "设置保存失败";
      get().showToast(`${label} · ${reason(error)}`);
    }
  },
}));
