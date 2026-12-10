import { useLayoutEffect, useRef } from "react";
import { useLiveCommands } from "../../store/liveCommands";
import { waitForLiveValue } from "../../store/liveWait";
import { useAexusStore } from "../../store/useAexusStore";

export type ReaderResearchReceipt = {
  researchEnabled: true;
  researchVisible: boolean;
  studySetID: string | null;
  documentID: string | null;
};
interface Options {
  studySetID: string | null;
  documentID: string | null;
  getHost: () => HTMLElement | null;
  onEnabled?: () => void;
}

/** Enable the native research preference while preserving immersive mode, route and open drafts. */
export function useReaderResearchCommand(options: Options): void {
  const dbPath = useAexusStore(state => state.dbPath), routeOwner = useAexusStore(state => state.route);
  const current = useRef(options), scope = useRef<object | null>(null), inFlight = useRef<object | null>(null);
  useLayoutEffect(() => { current.current = options; });
  useLayoutEffect(() => {
    scope.current = {};
    return () => { scope.current = null; inFlight.current = null; };
  }, [dbPath, routeOwner, options.studySetID, options.documentID]);
  useLiveCommands(request => {
    if (request.command !== "reader.open-research") return;
    const initial = current.current, state = useAexusStore.getState(), route = state.route;
    const ownsRoute = route.kind === "study" ? route.studySetId === initial.studySetID
      : route.kind === "document" && initial.studySetID === null && route.documentId === initial.documentID;
    if (!ownsRoute) return;
    if (Object.keys(request.args).length || request.nodeID != null || request.folderID != null
      || (request.studySetID ?? null) !== initial.studySetID || (request.documentID ?? null) !== initial.documentID)
      throw new Error("Research requires the current study/document identifiers and no arguments");
    if (inFlight.current) throw new Error("Research is already being enabled");
    const owner = scope.current, host = initial.getHost(), operation = {};
    const ensureOwner = () => {
      const latest = useAexusStore.getState(), mounted = current.current;
      if (request.signal?.aborted || !owner || scope.current !== owner || inFlight.current !== operation
        || !latest.ready || latest.dbPath !== dbPath || latest.route !== route || !host?.isConnected
        || !host.getClientRects().length || mounted.getHost() !== host
        || mounted.studySetID !== initial.studySetID || mounted.documentID !== initial.documentID
        || (initial.studySetID !== null && (!latest.studySets.some(item => item.id === initial.studySetID && !item.isTrashed)
          || host.dataset.studySetId !== initial.studySetID || (host.dataset.activeDocumentId || null) !== initial.documentID))
        || (initial.studySetID === null && host.dataset.activeDocument !== initial.documentID)
        || (initial.documentID !== null && !latest.documents.some(item => item.id === initial.documentID && !item.isTrashed)))
        throw new Error("The research request expired or its workspace changed");
      return latest;
    };
    inFlight.current = operation;
    return (async (): Promise<ReaderResearchReceipt> => {
      try {
        const before = ensureOwner();
        if (before.settings["reader.inspector-visible"] !== "true") await before.setSetting("reader.inspector-visible", "true");
        ensureOwner();
        initial.onEnabled?.();
        return await waitForLiveValue<ReaderResearchReceipt>(() => {
          const latest = ensureOwner();
          if (latest.settings["reader.inspector-visible"] !== "true" || host?.dataset.researchEnabled !== "true") return null;
          const drawer = host.querySelector<HTMLElement>(".study-research");
          if (drawer && (drawer.dataset.browserOwner !== (initial.studySetID ?? initial.documentID)
            || (drawer.dataset.browserDocument || null) !== initial.documentID))
            throw new Error("The research drawer belongs to a different source");
          const box = drawer?.getBoundingClientRect();
          const researchVisible = Boolean(box?.width && box.height && drawer && getComputedStyle(drawer).visibility === "visible");
          return { researchEnabled: true, researchVisible, studySetID: initial.studySetID, documentID: initial.documentID };
        }, request.signal);
      } finally {
        if (inFlight.current === operation) inFlight.current = null;
      }
    })();
  });
}
