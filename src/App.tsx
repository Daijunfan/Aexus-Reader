import React, { useEffect } from "react";
import { useAexusStore } from "./store/useAexusStore";
import { THEME_OPTIONS } from "./types/aexus";
import { LibraryWorkspace } from "./components/library/LibraryWorkspace";
import { StudyWorkspace } from "./components/study/StudyWorkspace";
import { DocumentWorkspace } from "./components/reader/DocumentWorkspace";
import { ReviewWorkspace } from "./components/review/ReviewWorkspace";
import { OmniSearchModal } from "./components/common/OmniSearchModal";
import { ShortcutsModal } from "./components/common/ShortcutsModal";

export const App: React.FC = () => {
  const {
    ready,
    route,
    theme,
    bootstrap,
    setRoute,
    setTheme,
    setShowOmniSearch,
    setShowShortcuts,
    toastMessage,
  } = useAexusStore();

  useEffect(() => {
    bootstrap();
  }, [bootstrap]);

  // Global cross-platform keyboard shortcuts (macOS Cmd / Windows Ctrl)
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const mod = e.metaKey || e.ctrlKey;
      if (!mod) return;
      const key = e.key.toLowerCase();
      if (key === "k") {
        e.preventDefault();
        setShowOmniSearch(true);
      } else if (key === "/") {
        e.preventDefault();
        setShowShortcuts(true);
      } else if (e.shiftKey && key === "t") {
        e.preventDefault();
        const idx = THEME_OPTIONS.findIndex((o) => o.preset === theme);
        const next = THEME_OPTIONS[(idx + 1) % THEME_OPTIONS.length].preset;
        setTheme(next);
      } else if (key === "1") {
        e.preventDefault();
        setRoute({ kind: "library", section: "documents" });
      } else if (key === "2") {
        e.preventDefault();
        setRoute({ kind: "library", section: "studySets" });
      } else if (key === "3") {
        e.preventDefault();
        setRoute({ kind: "library", section: "review" });
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [theme, setTheme, setRoute, setShowOmniSearch, setShowShortcuts]);

  if (!ready) {
    return (
      <div
        style={{
          width: "100%",
          height: "100%",
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
          background: "var(--window-bg)",
          color: "var(--secondary-text)",
          fontSize: 13.5,
        }}
      >
        正在初始化 Aexus Reader v4（Rust 核心 + SQLite WAL + PDFium）...
      </div>
    );
  }

  return (
    <div style={{ width: "100%", height: "100%", position: "relative" }}>
      {route.kind === "library" && <LibraryWorkspace />}
      {route.kind === "document" && (
        <DocumentWorkspace documentId={route.documentId} initialPage={route.initialPage} />
      )}
      {route.kind === "study" && (
        <StudyWorkspace
          studySetId={route.studySetId}
          initialDocId={route.initialDocId}
          initialPage={route.initialPage}
        />
      )}
      {route.kind === "review" && <ReviewWorkspace studySetId={route.studySetId} />}

      <OmniSearchModal />
      <ShortcutsModal />

      {toastMessage && (
        <div
          style={{
            position: "fixed",
            bottom: 24,
            left: "50%",
            transform: "translateX(-50%)",
            background: "rgba(32, 34, 38, 0.94)",
            color: "#FFFFFF",
            padding: "8px 18px",
            borderRadius: 99,
            fontSize: 12.5,
            fontWeight: 500,
            boxShadow: "0 6px 20px rgba(0,0,0,0.28)",
            zIndex: 1000,
            pointerEvents: "none",
          }}
        >
          {toastMessage}
        </div>
      )}
    </div>
  );
};
