import React, { useEffect, useRef } from "react";
import { listen, type UnlistenFn } from "@tauri-apps/api/event";
import { isTauri } from "@tauri-apps/api/core";
import { useAexusStore } from "./store/useAexusStore";
import { useText } from "./store/i18n";
import { desktopCommand, hasModalFocus, keyCommand, nativeAccelerator, openWorkbook } from "./store/desktopCommands";
import { LiveWindow } from "./components/common/LiveWindow";
import { reportDesktopRootFailure, useLiveControlBridge } from "./store/liveControlBridge";
import { useNativeMenuContext } from "./store/menuContext";
import { deliverRouteAction } from "./store/workspaceNavigation";
import { clearNativePresentations, nativePresentationPending, trackNativePresentation } from "./store/presentationAck";
import { isPresentationRequest } from "./types/presentation";
import { requestPresentation } from "./store/presentation";
import { LibraryWorkspace } from "./components/library/LibraryWorkspace";
import { StudyWorkspace } from "./components/study/StudyWorkspace";
import { DocumentWorkspace } from "./components/reader/DocumentWorkspace";
import { ReviewWorkspace } from "./components/review/ReviewWorkspace";
import { OmniSearchModal } from "./components/common/OmniSearchModal";
import { ShortcutsModal } from "./components/common/ShortcutsModal";
import { StandaloneWorkbook } from "./components/common/StandaloneWorkbook";

function useDesktopEvents(ready: boolean) {
  const mounted = useRef(false);
  const pending = useRef<Array<() => void>>([]);
  useEffect(() => {
    let active = true;
    const unlisten: UnlistenFn[] = [];
    const attach = (listener: Promise<UnlistenFn>) => {
      void listener.then(stop => {
        if (active) unlisten.push(stop);
        else stop();
      }).catch(error => {
        if (active) useAexusStore.getState().showToast(String(error));
      });
    };
    const whenReady = (action: () => void) => {
      if (mounted.current) action();
      else pending.current.push(action);
    };
    if (isTauri()) {
      attach(listen<string>("aexus://menu", ({payload}) => {
        if (!active || typeof payload !== "string" || hasModalFocus()) return;
        whenReady(() => desktopCommand(payload));
      }));
      attach(listen<unknown>("aexus://presentation", ({payload}) => {
        if (!active || !isPresentationRequest(payload) || !trackNativePresentation(payload)) return;
        whenReady(() => { if (nativePresentationPending(payload)) void requestPresentation(payload); });
      }, {target:{kind:"WebviewWindow",label:"main"}}));
    }
    const onKey = (event: KeyboardEvent) => {
      const id = keyCommand(event);
      if (!id) return;
      const alternateSearch = id === "search.omni" && event.shiftKey;
      if (isTauri() && nativeAccelerator(id) && !alternateSearch) return;
      event.preventDefault();
      desktopCommand(id);
    };
    const onPresentation = (event: WindowEventMap["aexus-request-presentation"]) =>
      whenReady(() => requestPresentation(event.detail));
    const onOpen = () => { void openWorkbook(); };
    window.addEventListener("keydown", onKey);
    window.addEventListener("aexus-request-presentation", onPresentation);
    window.addEventListener("aexus-open-workbook", onOpen);
    return () => {
      active = false;
      clearNativePresentations();
      mounted.current = false;
      pending.current.length = 0;
      unlisten.forEach(stop => stop());
      window.removeEventListener("keydown", onKey);
      window.removeEventListener("aexus-request-presentation", onPresentation);
      window.removeEventListener("aexus-open-workbook", onOpen);
    };
  }, []);

  // A hidden native window may not paint a frame. Replay only after the workspace has committed.
  useEffect(() => {
    mounted.current = ready;
    if (ready) pending.current.splice(0).forEach(action => action());
  }, [ready]);
}

// Preserve React's normal uncaught-error path while the native caller retains the original reason.
class DesktopErrorReporter extends React.Component<React.PropsWithChildren> {
  componentDidCatch(error: Error, info: React.ErrorInfo) {
    reportDesktopRootFailure(error, info.componentStack);
    throw error;
  }
  render() { return this.props.children; }
}

export function App() {
  return isTauri() ? <DesktopErrorReporter><ReaderApp /></DesktopErrorReporter> : <ReaderApp />;
}

function ReaderApp() {
  const bootstrap = useAexusStore(s => s.bootstrap);
  const ready = useAexusStore(s => s.ready);
  const error = useAexusStore(s => s.bootstrapError);
  const route = useAexusStore(s => s.route);
  const toast = useAexusStore(s => s.toastMessage);
  const t = useText();
  useEffect(() => { void bootstrap(); }, [bootstrap]);
  useEffect(() => { document.documentElement.lang = t("zh-CN", "en"); }, [t]);
  useDesktopEvents(ready);
  useLiveControlBridge();
  useNativeMenuContext(ready);
  useEffect(() => { if (ready) deliverRouteAction(route); }, [ready, route]);

  return <div className="aexus-shell">
    {!ready ? <main className="aexus-startup" aria-live="polite" aria-busy={!error}>
      <div className="drag-rail" data-tauri-drag-region />
      <h1>{error ? t("文库未能打开", "Could not open the library") : t("正在打开文库", "Opening library")}</h1>
      {error ? <>
        <p>{error}</p>
        <button type="button" className="pill-btn primary" onClick={() => void bootstrap()}>{t("重试", "Retry")}</button>
      </> : <progress aria-label={t("正在载入", "Loading")} />}
    </main> : <>
      {route.kind === "library" && <LibraryWorkspace />}
      {route.kind === "document" && <DocumentWorkspace documentId={route.documentId} initialPage={route.initialPage} />}
      {route.kind === "study" && <StudyWorkspace key={route.studySetId} studySetId={route.studySetId}
        initialDocId={route.initialDocId} initialPage={route.initialPage} />}
      {route.kind === "review" && <ReviewWorkspace key={route.studySetId || "all"} studySetId={route.studySetId} />}
      {route.kind === "workbook" && <StandaloneWorkbook key={route.path} path={route.path} />}
      <LiveWindow />
      <OmniSearchModal />
      <ShortcutsModal />
    </>}
    {toast && <div className="aexus-toast" role="status">{toast}</div>}
  </div>;
}
