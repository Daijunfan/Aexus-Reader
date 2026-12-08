import { create } from "zustand";
import { api } from "../api/tauri";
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
  | { kind: "document"; documentId: string; initialPage?: number }
  | { kind: "study"; studySetId: string; initialDocId?: string; initialPage?: number }
  | { kind: "review"; studySetId?: string | null };

interface AexusStore {
  ready: boolean;
  appVersion: string;
  platform: string;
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

let toastTimer: number | null = null;

export const useAexusStore = create<AexusStore>((set, get) => ({
  ready: false,
  appVersion: "4.0.0",
  platform: "macos",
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

  bootstrap: async () => {
    const state = await api.bootstrap();
    document.documentElement.setAttribute("data-theme", state.theme);
    set({
      ready: true,
      appVersion: state.appVersion,
      platform: state.platform,
      pdfiumAvailable: state.pdfiumAvailable,
      dbPath: state.dbPath,
      theme: state.theme,
      folders: state.folders,
      documents: state.documents,
      studySets: state.studySets,
      stats: state.stats,
      settings: state.settings,
      skeletons: state.skeletons,
    });
  },

  refreshLibrary: async () => {
    const [folders, documents, studySets, stats] = await Promise.all([
      api.listFolders(),
      api.listDocuments(true),
      api.listStudySets(true),
      api.libraryStats(),
    ]);
    set({ folders, documents, studySets, stats });
  },

  setTheme: async (preset) => {
    document.documentElement.setAttribute("data-theme", preset);
    set({ theme: preset });
    try {
      await api.setSetting("theme", preset);
      set((s) => ({ settings: { ...s.settings, theme: preset } }));
    } catch {
      // ignore if offline
    }
  },

  setRoute: (route) => set({ route }),
  setActiveFolderId: (id) => set({ activeFolderId: id, activeTag: null }),
  setActiveTag: (tag) => set({ activeTag: tag, activeFolderId: null }),
  setShowOmniSearch: (v) => set({ showOmniSearch: v }),
  setShowShortcuts: (v) => set({ showShortcuts: v }),

  showToast: (msg) => {
    if (toastTimer) window.clearTimeout(toastTimer);
    set({ toastMessage: msg });
    toastTimer = window.setTimeout(() => set({ toastMessage: null }), 2600);
  },

  setSetting: async (key, value) => {
    const saved = await api.setSetting(key, value);
    set((s) => ({ settings: { ...s.settings, [key]: saved } }));
  },
}));
