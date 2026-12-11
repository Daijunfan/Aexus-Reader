import { useLayoutEffect, useRef, useState, type ReactNode } from "react";
import type { Sheet, Workbook } from "../../types/aexus";
import type { TopicDetailsDraft, TopicDetailsSource, TopicDetailsTab } from "./TopicDetailsDraft";
import { entries, topicReferences } from "./workbookEditing";

type DetailsProvider = typeof import("./TopicDetailsSheet");
let provider: DetailsProvider | null = null;
let loadingProvider: Promise<DetailsProvider> | null = null;
function loadProvider(): Promise<DetailsProvider> {
  if (provider) return Promise.resolve(provider);
  if (!loadingProvider) {
    loadingProvider = import("./TopicDetailsSheet").then(value => {
      provider = value;
      return value;
    }, reason => {
      loadingProvider = null;
      throw reason;
    });
  }
  return loadingProvider;
}

export interface TopicDetailsOwnerSnapshot {
  book: Workbook;
  generation: number;
  ownerKey: string;
  dbPath: string | null;
  sheetID: string;
  ids: readonly string[];
}
export interface TopicDetailsOwner {
  read(): TopicDetailsOwnerSnapshot;
  host(): HTMLElement | null;
  active(): boolean;
  hasPendingInput(): boolean;
  prepare(): Promise<boolean>;
  showMap(): void;
  closePanels(): void;
  select(ids: string[], sheet: Sheet): void;
  /** Synchronously compare before and record at most one workbook history entry. */
  apply(before: Workbook, next: Workbook): boolean;
  /** Navigate only; the loaded details provider reveals ancestors in the same transaction. */
  reveal(id: string, nextBook: Workbook): void;
  reportError(reason: unknown): void;
}
export interface TopicDetailsController {
  /** Present already committed input once the complete details provider is available. */
  present(tab: TopicDetailsTab, boundaryOnly?: boolean, canPresent?: () => boolean): Promise<boolean>;
  open(tab: TopicDetailsTab, boundaryOnly?: boolean): Promise<boolean>;
  flush(): Promise<boolean>;
  close(): void;
  view: ReactNode;
  readonly tab: TopicDetailsTab | null;
  readonly source: Readonly<TopicDetailsSource> | null;
}

interface SelectionAnchor extends TopicDetailsOwnerSnapshot {
  host: HTMLElement;
  source: Readonly<TopicDetailsSource>;
  boundaryOnly: boolean;
}
interface DetailsRequest {
  token: number;
  host: HTMLElement;
  ownerKey: string;
  dbPath: string | null;
  source: Readonly<TopicDetailsSource>;
  initialTab: TopicDetailsTab;
  tab: TopicDetailsTab;
  provider: DetailsProvider;
}

function chooseSource(state: TopicDetailsOwnerSnapshot, boundaryOnly: boolean): TopicDetailsSource | null {
  const sheet = state.book.sheets.find(value => value.id === state.sheetID);
  if (!sheet) return null;
  const rows = entries(sheet), available = new Set(rows.map(row => row.topic.id));
  let topicID = state.ids[0];
  if (boundaryOnly) {
    const references = topicReferences(rows);
    const members = new Set(sheet.boundaries.flatMap(boundary => boundary.topics.map(id => references.get(id) ?? id)));
    // Native Workspace selects the first sorted member of selection intersected with all boundaries.
    topicID = [...new Set(state.ids)].filter(id => available.has(id) && members.has(id)).sort()[0];
  }
  return topicID && available.has(topicID) ? { sheetID: sheet.id, topicID } : null;
}

/** One mounted workbook owns presentation; a fixed source owns each details draft. */
export function useTopicDetails(owner: TopicDetailsOwner): TopicDetailsController {
  const latest = useRef(owner), alive = useRef(true), sequence = useRef(0);
  const requestRef = useRef<DetailsRequest | null>(null);
  const sheetFlushRef = useRef<(() => Promise<boolean>) | null>(null);
  const [request, setRequest] = useState<DetailsRequest | null>(null);
  useLayoutEffect(() => { latest.current = owner; });

  useLayoutEffect(() => {
    alive.current = true;
    return () => { alive.current = false; sequence.current++; requestRef.current = null; };
  }, []);

  function ownsHost(host: HTMLElement): boolean {
    return alive.current && host.isConnected && latest.current.host() === host && latest.current.active();
  }
  function capture(boundaryOnly: boolean): SelectionAnchor | null {
    const host = latest.current.host();
    if (!host || !ownsHost(host)) return null;
    const state = latest.current.read(), source = chooseSource(state, boundaryOnly);
    return source ? { ...state, ids: [...state.ids], host, source, boundaryOnly } : null;
  }
  function ownedState(anchor: Pick<SelectionAnchor, "host" | "ownerKey" | "dbPath">): TopicDetailsOwnerSnapshot | null {
    if (!ownsHost(anchor.host)) return null;
    const state = latest.current.read();
    return state.ownerKey === anchor.ownerKey && state.dbPath === anchor.dbPath ? state : null;
  }
  function sameSelection(state: TopicDetailsOwnerSnapshot, anchor: SelectionAnchor): boolean {
    return state.sheetID === anchor.sheetID && state.ids.length === anchor.ids.length
      && state.ids.every((id, index) => id === anchor.ids[index]);
  }
  function stillSelected(anchor: SelectionAnchor, expected?: TopicDetailsOwnerSnapshot): boolean {
    const state = ownedState(anchor);
    return !!state && sameSelection(state, anchor)
      && (!expected || state.book === expected.book && state.generation === expected.generation);
  }
  function readyState(anchor: SelectionAnchor, expected: TopicDetailsOwnerSnapshot): TopicDetailsOwnerSnapshot | null {
    const state = ownedState(anchor);
    if (!state || !sameSelection(state, anchor) || state.book !== expected.book || state.generation !== expected.generation
      || latest.current.hasPendingInput()) return null;
    const source = chooseSource(state, anchor.boundaryOnly);
    return source?.sheetID === anchor.source.sheetID && source.topicID === anchor.source.topicID ? state : null;
  }
  function owns(current: DetailsRequest): boolean {
    return requestRef.current?.token === current.token && !!ownedState(current);
  }
  function publish(next: DetailsRequest | null) {
    requestRef.current = next;
    setRequest(next);
  }
  function close() {
    sequence.current++;
    publish(null);
  }
  function closeRequest(current: DetailsRequest) {
    if (requestRef.current?.token === current.token) close();
  }

  async function loadAndPresent(anchor: SelectionAnchor, expected: TopicDetailsOwnerSnapshot,
    intent: number, tab: TopicDetailsTab, canPresent: () => boolean = () => true): Promise<boolean> {
    if (intent !== sequence.current || !canPresent() || !readyState(anchor, expected)) return false;
    let pendingIntent = intent;
    try {
      // Import resolves only after the component, draft operations and styles are available.
      const loaded = provider ?? await loadProvider();
      if (intent !== sequence.current || !canPresent() || !readyState(anchor, expected)) return false;
      // closePanels may recursively close this controller. No asynchronous boundary follows it.
      latest.current.closePanels();
      pendingIntent = sequence.current;
      if (!canPresent() || !readyState(anchor, expected)) return false;
      latest.current.showMap();
      const state = readyState(anchor, expected), source = anchor.source;
      const sheet = state?.book.sheets.find(value => value.id === source.sheetID);
      if (!sheet) return false;
      if (anchor.boundaryOnly) latest.current.select([source.topicID], sheet);
      const current = ownedState(anchor), selected = anchor.boundaryOnly ? [source.topicID] : anchor.ids;
      if (!current || current.book !== expected.book || current.generation !== expected.generation
        || current.sheetID !== source.sheetID || current.ids.length !== selected.length
        || current.ids.some((id, index) => id !== selected[index]) || latest.current.hasPendingInput() || !canPresent()) return false;
      publish({
        token: ++sequence.current, host: anchor.host, ownerKey: anchor.ownerKey, dbPath: anchor.dbPath,
        source: { ...source }, initialTab: tab, tab, provider: loaded,
      });
      return true;
    } catch (reason) {
      if (pendingIntent === sequence.current && canPresent() && stillSelected(anchor, expected)) latest.current.reportError(reason);
      return false;
    }
  }

  async function present(tab: TopicDetailsTab, boundaryOnly = false, canPresent: () => boolean = () => true): Promise<boolean> {
    const intent = ++sequence.current;
    if (!canPresent()) return false;
    const anchor = capture(boundaryOnly);
    return anchor ? loadAndPresent(anchor, anchor, intent, tab, canPresent) : false;
  }

  async function open(tab: TopicDetailsTab, boundaryOnly = false): Promise<boolean> {
    const intent = ++sequence.current, anchor = capture(boundaryOnly);
    if (!anchor) return false;
    try {
      if (!await latest.current.prepare() || intent !== sequence.current || !stillSelected(anchor)) return false;
      const prepared = latest.current.read();
      // A normal input commit may publish a new workbook. Returning to the old object is an ABA change.
      if (prepared.book === anchor.book && prepared.generation !== anchor.generation) return false;
      return loadAndPresent(anchor, prepared, intent, tab);
    } catch (reason) {
      if (intent === sequence.current && stillSelected(anchor)) latest.current.reportError(reason);
      return false;
    }
  }

  function changeTab(current: DetailsRequest, tab: TopicDetailsTab) {
    const selected = requestRef.current;
    if (!selected || !owns(current) || selected.tab === tab) return;
    sequence.current++;
    publish({ ...selected, tab });
  }

  function apply(current: DetailsRequest, draft: TopicDetailsDraft): boolean {
    if (!owns(current) || draft.source.sheetID !== current.source.sheetID || draft.source.topicID !== current.source.topicID) return false;
    const before = latest.current.read().book;
    if (draft.revealTopicID && !before.sheets.some(sheet => entries(sheet).some(row => row.topic.id === draft.revealTopicID))) {
      throw new Error("The linked topic is no longer in the workbook.");
    }
    // Do not prepare again: the native sheet has already committed its own inputs and owns the draft.
    const next = current.provider.applyTopicDetailsDraft(before, draft);
    if (!owns(current)) return false;
    if (next !== before && !latest.current.apply(before, next)) {
      if (!owns(current)) return false;
      throw new Error("The workbook changed before the topic details could be applied.");
    }
    if (draft.revealTopicID && owns(current)) latest.current.reveal(draft.revealTopicID, next);
    return true;
  }

  async function flush(): Promise<boolean> {
    if (!requestRef.current) return true;
    const runner = sheetFlushRef.current;
    if (!runner) return false;
    return runner();
  }
  const visible = request && requestRef.current?.token === request.token ? request : null;
  const DetailsSheet = visible?.provider.TopicDetailsSheet;
  const view = visible && DetailsSheet ? <DetailsSheet key={visible.token} source={visible.source}
    initialTab={visible.initialTab} workbook={owner.read().book}
    onApply={draft => apply(visible, draft)} onClose={() => closeRequest(visible)}
    onTabChange={tab => changeTab(visible, tab)}
    registerFlush={fn => { sheetFlushRef.current = fn; }}/> : null;

  return {
    present, open, flush, close, view,
    get tab() { return requestRef.current?.tab ?? null; },
    get source() { return requestRef.current?.source ?? null; },
  };
}
