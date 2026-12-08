import { readerFrame } from "./readerLiveControls";
import { create } from "zustand";
import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";

const useTabStore = create<{ids:string[]}>(() => ({ids:[]}));
const sameIDs = (a: string[], b: string[]) => a.length === b.length && a.every((id,i) => id === b[i]);

export function useStandaloneReaderTabs() {
  return useTabStore(state => state.ids);
}

export function getStandaloneReaderTabIDs(): string[] {
  const available = new Set(useAexusStore.getState().documents.filter(d => !d.isTrashed).map(d => d.id));
  return useTabStore.getState().ids.filter(id => available.has(id));
}

export function setStandaloneReaderTabs(update: string[] | ((ids:string[]) => string[])) {
  const next = typeof update === "function" ? update(getStandaloneReaderTabIDs()) : update;
  if (!sameIDs(next,useTabStore.getState().ids)) useTabStore.setState({ids:next.slice()});
}

useAexusStore.subscribe((state,previous) => {
  if (state.ready && state.documents !== previous.documents) setStandaloneReaderTabs(getStandaloneReaderTabIDs());
});

export function closeBackgroundStandaloneReaderTab(id: string): string[] {
  if (useAexusStore.getState().route.kind === "document") throw new Error("The mounted standalone reader owns its tabs");
  const ids = getStandaloneReaderTabIDs();
  if (!ids.includes(id)) throw new Error("Reader tab not found");
  setStandaloneReaderTabs(ids.filter(open => open !== id));
  return getStandaloneReaderTabIDs();
}

// Hidden tab strips still have a committed order in the mounted reader. When
// shown, also require the real tab controls and their selected state to agree.
export function standaloneTabResult(expectedActive: string | null, expectedIDs: string[]): LiveResult | null {
  const {route} = useAexusStore.getState();
  const ids = getStandaloneReaderTabIDs();
  if (!sameIDs(ids,expectedIDs)) return null;
  if (expectedActive === null) {
    if (ids.length || route.kind !== "library" || route.section !== "documents" ||
        !document.querySelector(".al-library")?.getClientRects().length || document.querySelector(".doc-ws")) return null;
  } else {
    const host = document.querySelector<HTMLElement>(".doc-ws");
    if (route.kind !== "document" || route.documentId !== expectedActive || !ids.includes(expectedActive) ||
        host?.dataset.activeDocument !== expectedActive || host.dataset.openReaderTabs !== JSON.stringify(ids) ||
        !host.querySelector(".ar-reader")?.getClientRects().length) return null;
    const strip = host.querySelector(".doc-ws-tabs");
    if (strip && (!sameIDs(renderedTabs(host),ids) ||
        strip.querySelector<HTMLElement>('[role="tab"][aria-selected="true"]')?.dataset.documentId !== expectedActive)) return null;
  }
  return {activeRoute:route,activeDocumentID:expectedActive,activeReaderDocumentID:expectedActive,openReaderDocumentIDs:ids};
}

export async function confirmStandaloneTabs(request: LiveRequest, active: string | null, ids: string[]) {
  const deadline=performance.now()+1600;
  for (;;) {
    if (request.signal?.aborted) throw new Error("The reader tab request expired");
    const actual=standaloneTabResult(active,ids);
    if (actual) return actual;
    await readerFrame(request.signal,deadline);
  }
}

export function assertLiveDocument(request: LiveRequest, host: HTMLElement | null, activeId: string) {
  const state = useAexusStore.getState();
  if (request.signal?.aborted || state.route.kind !== "document" || state.route.documentId !== activeId ||
      !host?.isConnected || host.dataset.activeDocument !== activeId || !host.getClientRects().length ||
      getComputedStyle(host).visibility === "hidden" || (document.visibilityState === "hidden" && state.headlessHost !== true) ||
      state.showOmniSearch || state.showShortcuts || document.querySelector('dialog[open],[aria-modal="true"]')) {
    throw new Error("No unobstructed standalone reader is available");
  }
  if (request.studySetID || request.nodeID || request.folderID) throw new Error("Unexpected standalone reader context");
  return host;
}

export function readerBoolean(value: string | undefined, current: boolean) {
  switch ((value ?? "").trim().toLowerCase()) {
    case "toggle": return !current;
    case "true": case "1": case "yes": case "on": case "show": case "open": return true;
    case "false": case "0": case "no": case "off": case "hide": case "close": return false;
    default: throw new Error("Expected on, off, or toggle");
  }
}

export function reorderedTabs(ids: string[], moving: string, args: Record<string,string>) {
  if (!ids.includes(moving)) throw new Error("The source document tab is not open");
  const destinations = ["before","after","index"].filter(key => args[key] !== undefined);
  if (destinations.length !== 1) throw new Error("Specify exactly one of before, after, or index");
  const result = ids.filter(id => id !== moving);
  let index: number;
  if (destinations[0] === "index") {
    const n = Number(args.index);
    if (!/^\d+$/.test(args.index) || !Number.isSafeInteger(n)) throw new Error("Tab index must be a nonnegative integer");
    index = Math.min(result.length,n);
  } else {
    const peer = args[destinations[0]];
    if (!ids.includes(peer)) throw new Error("The destination tab is not open");
    if (moving === peer) return ids;
    index = result.indexOf(peer) + (destinations[0] === "after" ? 1 : 0);
  }
  result.splice(index,0,moving);
  return result;
}

export function renderedTabs(host: HTMLElement) {
  return Array.from(host.querySelectorAll<HTMLElement>('.doc-ws-tabs [role="tab"]')).map(tab => tab.dataset.documentId ?? "");
}

// The persisted preference resolves before React necessarily commits the new chrome.
// Observe the real owner through that commit, including a concurrent route exit.
export async function confirmReaderChrome(request: LiveRequest, host: HTMLElement, id: string, matches: () => boolean) {
  const deadline=performance.now()+1600;
  for (;;) {
    assertLiveDocument(request,host,id);
    if (matches()) return;
    await readerFrame(request.signal,deadline);
  }
}
