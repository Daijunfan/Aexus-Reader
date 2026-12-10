import { useLayoutEffect, useRef } from "react";
import type { Workbook } from "../../types/aexus";
import {
  captureStudyCardTitle, matchesStudyCardTitle, type StudyCardTitleEdit,
  type StudyCardTitleBaseline, type StudyCardTitleEditOwner, type StudyCardTitleOptions,
  type StudyCardTitleOwnerSnapshot, type StudyCardTitleReceipt, type StudyCardTitleSession, type StudyCardTitleSource,
} from "./StudyCardTitleEdit";

const coalescingIntervalMs = 1500;
interface TitleAnchor extends StudyCardTitleOwnerSnapshot {
  revision: number;
  baseline: StudyCardTitleBaseline;
}
type Failure =
  | { kind: "receipt"; receipt: StudyCardTitleReceipt }
  | { kind: "error"; reason: unknown };

// Event consumers may observe the same promise later through finish().
function observed<T>(promise: Promise<T>): Promise<T> {
  void promise.catch(() => undefined);
  return promise;
}
const sourceChanged = () => new Error("The card title source changed. Your draft is retained.");

export function useStudyCardTitleEdit(owner: StudyCardTitleEditOwner): {
  begin(source: StudyCardTitleSource, options: StudyCardTitleOptions): Promise<StudyCardTitleSession>;
} {
  const latest = useRef(owner), alive = useRef(true), disposers = useRef(new Set<() => void>());
  useLayoutEffect(() => { latest.current = owner; });
  useLayoutEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
      for (const dispose of [...disposers.current]) dispose();
    };
  }, []);

  async function begin(input: StudyCardTitleSource, options: StudyCardTitleOptions): Promise<StudyCardTitleSession> {
    // Copy the caller's address and capture every baseline before the first await.
    const source = {...input}, initialOwner = latest.current, host = initialOwner.host(), initial = {...initialOwner.read()};
    const baseline = captureStudyCardTitle(initial.book, source);
    const {signal, ownsSource} = options;
    if (!alive.current || !host?.isConnected || !initialOwner.active() || signal?.aborted || !ownsSource() ||
      initial.studySetID !== source.studySetID || !baseline || baseline.title !== source.expectedTitle) throw sourceChanged();

    let leased = true, accepting = false, released = false;
    let anchor: TitleAnchor | null = null, failure: Failure | null = null;
    let tail: Promise<void> = Promise.resolve(), finishing: Promise<StudyCardTitleReceipt> | null = null;
    let lastReceipt: StudyCardTitleReceipt = {committed: false}, lastRequested = source.expectedTitle;
    let lastRequestedAt: number | null = null;
    let group = Symbol("study-card-title"), lastChangedAt: number | null = null;
    const groups = new Set<symbol>();

    function readScoped(): StudyCardTitleOwnerSnapshot | null {
      try {
        const current = latest.current;
        if (!leased || !alive.current || signal?.aborted || !host?.isConnected || current.host() !== host ||
          !current.active() || !ownsSource()) return null;
        const state = current.read();
        return state.ownerKey === initial.ownerKey && state.dbPath === initial.dbPath &&
          state.studySetID === source.studySetID ? state : null;
      } catch { return null; }
    }
    function valid(expected: TitleAnchor): boolean {
      const state = readScoped();
      return state !== null && state.book === expected.book && state.generation === expected.generation &&
        state.revision === expected.revision && matchesStudyCardTitle(state.book, source, expected.baseline);
    }
    function release() {
      if (released) return;
      released = true; leased = false; accepting = false;
      signal?.removeEventListener("abort", dispose);
      disposers.current.delete(dispose);
      for (const ownedGroup of groups) initialOwner.finish(ownedGroup);
    }
    function releaseAfterQueue() { observed(tail.then(release, release)); }
    function stop(receipt: StudyCardTitleReceipt) {
      accepting = false; leased = false;
      // A cancellation cannot erase the real receipt of an already committed operation.
      if (!failure || receipt.committed && failure.kind === "receipt" && !failure.receipt.committed)
        failure = {kind: "receipt", receipt};
      releaseAfterQueue();
      return receipt;
    }
    function stopWithError(reason: unknown) {
      accepting = false; leased = false; failure = {kind: "error", reason};
      releaseAfterQueue();
    }
    function dispose() { accepting = false; leased = false; releaseAfterQueue(); }
    disposers.current.add(dispose);
    signal?.addEventListener("abort", dispose, {once: true});

    try {
      const prepared = await initialOwner.prepare(), state = readScoped();
      if (!prepared || !state || prepared.source !== initial.book || prepared.workbook !== state.book ||
        prepared.revision !== state.revision || prepared.generation !== initial.generation ||
        state.generation !== initial.generation || state.revision === null) throw sourceChanged();
      const preparedBaseline = state.book === initial.book ? baseline : captureStudyCardTitle(state.book, source);
      // An owned flush may mirror a pending canvas rename into the native title.
      if (!preparedBaseline || preparedBaseline.title !== source.expectedTitle ||
        preparedBaseline.expectedNative?.nodeId !== baseline.expectedNative?.nodeId ||
        (preparedBaseline.expectedNative?.title !== baseline.expectedNative?.title &&
          preparedBaseline.expectedNative?.title !== source.expectedTitle) ||
        !matchesStudyCardTitle(state.book, source, preparedBaseline)) throw sourceChanged();
      anchor = {...state, revision: state.revision, baseline: preparedBaseline};
      lastReceipt = {committed: true, adopted: true, revision: state.revision, title: preparedBaseline.title, changed: false};
      accepting = true;
    } catch (reason) {
      stopWithError(reason);
      throw reason;
    }

    async function applyUpdate(expectedTitle: string, nextTitle: string, requestedAt: number): Promise<StudyCardTitleReceipt> {
      if (failure) {
        if (failure.kind === "error") throw failure.reason;
        return {committed: false};
      }
      try {
        const before = anchor;
        if (!before || expectedTitle !== before.baseline.title || !valid(before)) return stop({committed: false});
        // Blur with unchanged text must not repair a legacy record or start a new group.
        if (nextTitle === expectedTitle) {
          lastReceipt = {committed: true, adopted: true, revision: before.revision, title: nextTitle, changed: false};
          return lastReceipt;
        }
        if (lastChangedAt !== null && requestedAt - lastChangedAt > coalescingIntervalMs)
          group = Symbol("study-card-title");
        const operationGroup = group;
        groups.add(operationGroup);
        const edit: StudyCardTitleEdit = {
          kind: "cardTitle", sheetId: source.sheetID, topicId: source.topicID,
          expectedTitle, expectedNative: before.baseline.expectedNative, nextTitle,
        };
        // The same canonical object is checked before publication and again after adoption.
        let checked: {book: Workbook; baseline: StudyCardTitleBaseline} | null = null;
        const acceptedTitle = (canonical: Workbook): StudyCardTitleBaseline | null => {
          if (checked?.book === canonical)
            return matchesStudyCardTitle(canonical, source, checked.baseline) ? checked.baseline : null;
          const next = captureStudyCardTitle(canonical, source);
          if (!next || next.title !== nextTitle || next.expectedNative?.nodeId !== edit.expectedNative?.nodeId ||
            (next.expectedNative && next.legacyTitle !== nextTitle)) return null;
          checked = {book: canonical, baseline: next};
          return next;
        };
        const canCommit = () => valid(before);
        const canAdopt = (canonical: Workbook) => valid(before) && acceptedTitle(canonical) !== null;
        const stored = await latest.current.apply(before.book, edit, before.revision, canCommit, canAdopt, operationGroup);
        if (!stored.committed) return stop(stored);

        const state = readScoped(), nextBaseline = acceptedTitle(stored.workbook);
        const adopted = stored.adopted && state !== null && state.book === stored.workbook &&
          state.generation === before.generation + 1 && state.revision === stored.revision && nextBaseline !== null;
        const receipt: StudyCardTitleReceipt = {
          committed: true, adopted, revision: stored.revision, title: nextTitle, changed: stored.revision !== before.revision,
        };
        lastReceipt = receipt;
        if (!adopted || !state || !nextBaseline) return stop(receipt);
        // Advance only from this operation's actual storage and mounted-history receipt.
        anchor = {...state, revision: stored.revision, baseline: nextBaseline};
        if (receipt.changed) lastChangedAt = requestedAt;
        return receipt;
      } catch (reason) {
        stopWithError(reason);
        throw reason;
      }
    }

    function update(expectedTitle: string, nextTitle: string, requestedAt?: number): Promise<StudyCardTitleReceipt> {
      if (!accepting) return Promise.resolve({committed: false});
      const now = performance.now(), inputAt = requestedAt === undefined ? now : requestedAt;
      if (!Number.isFinite(inputAt) || inputAt < 0 || inputAt > now ||
        (lastRequestedAt !== null && inputAt < lastRequestedAt)) return Promise.resolve(stop({committed: false}));
      if (expectedTitle !== lastRequested) return Promise.resolve(stop({committed: false}));
      lastRequested = nextTitle; lastRequestedAt = inputAt;
      // A -> B -> A stays queued even when the final value matches the initial title.
      const result = tail.then(() => applyUpdate(expectedTitle, nextTitle, inputAt));
      tail = result.then(() => undefined, () => undefined);
      return observed(result);
    }
    function finish(): Promise<StudyCardTitleReceipt> {
      if (finishing) return finishing;
      accepting = false;
      finishing = observed(tail.then(() => {
        if (failure?.kind === "error") throw failure.reason;
        return failure?.kind === "receipt" ? failure.receipt : lastReceipt;
      }).finally(release));
      return finishing;
    }
    return {update, finish, dispose};
  }

  return {begin: (source, options) => observed(begin(source, options))};
}
